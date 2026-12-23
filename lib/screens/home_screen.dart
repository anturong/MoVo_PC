import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:record/record.dart';
import 'package:uuid/uuid.dart';
import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../bt/bt_mode.dart';
import '../bt/input_mode.dart';
import '../ime/ime_policy.dart';
import '../macro/macro_mode.dart';
import '../models/machine.dart';
import '../services/app_log.dart';
import '../services/orientation.dart';
import '../services/link_mode.dart';
import '../services/pad_bridge.dart';
import '../services/settings.dart';
import '../services/storage.dart';
import '../version.dart';
import '../widgets/lcd_panel.dart';
import '../widgets/wave_scope.dart';
import 'machine_screen.dart';
import 'qr_scanner_screen.dart';
import 'settings_screen.dart';

/// 连接主机类别弹层的全局入口钩子：MacroDeck 面板的连接 chip 复用主页弹层。
/// 由 _HomeScreenState 在 initState 注册、dispose 注销。
ValueChanged<BuildContext>? hostCategorySheetOpener;

/// 「直连默认主机」的全局入口钩子（2026-11-18 用户纠正：连接 chip 点一下
/// 就该连上默认选中的那台，而不是弹类别卡或进机器管理）。
/// WS 通道只有主页持有，面板页通过它复用主页的 `_connect()`。
Future<void> Function()? hostConnectOpener;

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  static const _ime = ImePolicy.standard();

  final _storage = MachineStorage();
  final _settingsStorage = SettingsStorage();
  List<Machine> _machines = [];
  Machine? _selected;

  // 面板/发送设置
  LcdSettings _settings = const LcdSettings();

  // 连接
  WebSocketChannel? _channel;
  StreamSubscription? _wsSub;
  bool _connected = false;
  String _statusText = '未连接';

  // 意外断线自动重连（指数退避，用户主动断开不触发）
  Timer? _reconnectTimer;
  int _reconnectAttempt = 0;
  bool _manualDisconnect = false;
  int _connectGen = 0; // 连接代际：旧代回调不触发重连

  // 键入模式：点「开启键盘」后展开键盘，文字出现后自动发送
  Timer? _autoSendTimer;

  // 麦克风模式：手机当电脑麦克风，PCM 流直播到 PC
  final _recorder = AudioRecorder();
  StreamSubscription<Uint8List>? _micSub;
  bool _micActive = false;

  // 音频示波：直接从手机采到的 PCM 算，不依赖 PC 回传
  final _wave = ValueNotifier<WaveFrame>(WaveFrame.silent);
  int _waveLastMs = 0;
  double _waveGain = 1.0;
  static const _waveCols = 72;

  // 识别与输入
  String _resultText = '开启键盘';
  bool _resultIsError = false;
  final List<String> _history = [];
  final _draftCtrl = TextEditingController();
  final _draftFocus = FocusNode();

  // 调试模式（日志通过 WS 发到 PC）
  bool _debugMode = false;

  @override
  void initState() {
    super.initState();
    hostCategorySheetOpener = (BuildContext c) => _openHostCategorySheet(c);
    hostConnectOpener = _connect;
    // 首页固定竖屏（用户要求）：横过来只剩半个面板且会弹系统输入法。
    lockPortraitOnly();
    _draftCtrl.addListener(_onDraftChanged);
    _loadMachines();
    _loadSettings();
  }

  Future<void> _loadSettings() async {
    final s = await _settingsStorage.load();
    if (!mounted) return;
    final old = _settings;
    setState(() {
      _settings = s;
      // 调试模式开关已移入设置页，返回主页时同步回来。
      _debugMode = s.debugMode;
      // 链路档位（蓝牙/自动/WSS）是桥接开关的唯一来源（1.30.0 计划 ④）：
      // 旧「手柄桥接」开关已由档位推导，这里确保档位已读盘并落到单例。
      LinkModeStore.ensureLoaded();
      // 主机位点击重连的回调（键盘屏触发，见 PadBridge.onReconnectRequest）
      PadBridge.I.onReconnectRequest = () {
        _manualDisconnect = false;
        _connect();
      };
    });
    // 剪贴板同步开关：连接中就即时下发
    if (_connected && old.clipboardSync != s.clipboardSync) {
      _sendClipmon(s.clipboardSync);
    }
    // 工作模式切换：连接中立即切流
    if (_connected && old.micMode != s.micMode) {
      if (s.micMode) {
        await _startMic();
      } else {
        _stopMic(notifyPc: true);
      }
    }
  }

  Future<void> _openSettings() async {
    await Navigator.of(context).push<LcdSettings>(
      MaterialPageRoute(
        builder: (_) => SettingsScreen(initial: _settings),
      ),
    );
    await _loadSettings();
  }

  String get _autoSendHint {
    final ms = _settings.autoSendMs;
    final sec = ms % 1000 == 0 ? '${ms ~/ 1000}' : (ms / 1000).toStringAsFixed(1);
    return '键入文字，停 $sec 秒自动发送到 PC';
  }

  void _setError(String msg) {
    if (!mounted) return;
    setState(() {
      _resultIsError = true;
      _resultText = msg;
    });
  }

  void _setResult(String msg) {
    if (!mounted) return;
    setState(() {
      _resultIsError = false;
      _resultText = msg;
    });
  }

  void _onDraftChanged() {
    // 已连接时打字停 N 毫秒自动发送（设置页可调 500~2500ms）
    if (!_connected) return;
    if (_draftCtrl.text.trim().isEmpty) return;
    // 中文输入法拼音组合中（未上屏）不计时，避免把拼音字母发出去
    if (_draftCtrl.value.composing != TextRange.empty) return;
    _autoSendTimer?.cancel();
    _autoSendTimer = Timer(Duration(milliseconds: _settings.autoSendMs), () {
      if (!mounted) return;
      // 上屏后（组合已结束）才发送
      if (_draftCtrl.value.composing != TextRange.empty) return;
      _sendDraft(fromAutoSend: true);
    });
  }

  Future<void> _loadMachines() async {
    final list = await _storage.load();
    if (!mounted) return;
    setState(() {
      _machines = list;
      final last = _machines
          .where((m) => m.lastConnected != null)
          .toList()
        ..sort((a, b) => b.lastConnected!.compareTo(a.lastConnected!));
      if (last.isNotEmpty) _selected = last.first;
    });
  }

  Future<void> _saveMachines() async {
    await _storage.save(_machines);
  }

  void _updateLastConnected(Machine m) {
    m.lastConnected = DateTime.now();
    _saveMachines();
  }

  @override
  void dispose() {

    hostCategorySheetOpener = null;    // 退出时仍锁竖屏（不是放开方向）：避免从键盘页等横屏页面回来时残留横屏。
    hostConnectOpener = null;
    lockPortraitOnly();
    _reconnectTimer?.cancel();
    _autoSendTimer?.cancel();
    _micSub?.cancel();
    _recorder.stop();
    _wsSub?.cancel();
    _channel?.sink.close();
    _draftCtrl.dispose();
    _draftFocus.dispose();
    _wave.dispose();
    super.dispose();
  }

  // ── 机器管理 ──

  Future<void> _openMachineManager() async {
    final result = await Navigator.of(context).push<Map<String, dynamic>>(
      MaterialPageRoute(
        builder: (_) => MachineScreen(
          machines: _machines,
          selectedId: _selected?.id,
        ),
      ),
    );
    if (result != null) {
      final list = result['machines'] as List<Machine>;
      final selectedId = result['selectedId'] as String?;
      setState(() {
        _machines = list;
        _selected = list.cast<Machine?>().firstWhere(
              (m) => m!.id == selectedId,
              orElse: () => null,
            );
      });
      _saveMachines();
      if (_selected != null && !_connected) {
        _connect();
      }
    }
  }

  // ── 二维码扫描 ──

  Future<void> _openScanner() async {
    final data = await Navigator.of(context).push<Map<String, Object>>(
      MaterialPageRoute(builder: (_) => const QRScannerScreen()),
    );
    if (data == null) return;
    final ip = data['ip'] as String;
    final port = data['port'] as int;

    final existing = _machines.cast<Machine?>().firstWhere(
          (m) => m!.ip == ip && m.port == port,
          orElse: () => null,
        );
    if (existing != null) {
      setState(() => _selected = existing);
      _connect();
      return;
    }

    final machine = Machine(
      id: const Uuid().v4(),
      name: 'PC ($ip)',
      ip: ip,
      port: port,
    );
    setState(() {
      _machines.add(machine);
      _selected = machine;
    });
    _saveMachines();
    _connect();
  }

  // ── WebSocket 连接 ──

  Future<void> _toggleConnect() async {
    if (_connected) {
      _disconnect();
      return;
    }
    if (_selected == null) {
      _setError('ERR 请先添加或选择机器');
      return;
    }
    await _connect();
  }

  void _disconnect() {
    _manualDisconnect = true;
    _reconnectTimer?.cancel();
    _reconnectAttempt = 0;
    _stopMic(notifyPc: false);
    _wsSub?.cancel();
    _wsSub = null;
    _channel?.sink.close();
    _channel = null;
    // 2026-11-25：手动断开同样要摘掉桥接通道，否则 PadBridge.connected
    // 会一直是 true（假在线），PC/飞行面板顶栏与主机卡都判错。
    PadBridge.I.attach(null);
    if (mounted) {
      setState(() {
        _connected = false;
        _statusText = '已断开';
      });
    }
  }

  Future<void> _connect() async {
    final m = _selected;
    if (m == null || !mounted) return;

    _manualDisconnect = false;
    _reconnectTimer?.cancel();
    // 重连风暴修复（2026-11-16）：换连接前先把旧连接干净退场——
    // 否则旧 socket 被 GC 关闭时其 onDone 迟到触发 _onDisconnected，
    // 把"旧连接的死亡"当成"当前断线"，引发每秒重连风暴。
    final int gen = ++_connectGen;
    try {
      await _wsSub?.cancel();
    } catch (_) {}
    try {
      await _channel?.sink.close();
    } catch (_) {}
    _wsSub = null;
    _channel = null;
    // 旧连接退场时同步摘掉桥接通道：重连握手期间 PadBridge.connected 必须
    // 是 false，否则 PC/飞行面板会把「正在重连」误判成「已在线」。
    PadBridge.I.attach(null);
    setState(() => _statusText = '连接中...');
    _sendDebugLog('Connecting to ${m.ip}:${m.port} ...');

    try {
      final httpClient = HttpClient()
        ..badCertificateCallback = (_, __, ___) => true;
      final ws = await WebSocket.connect(
        'wss://${m.ip}:${m.port}/ws',
        customClient: httpClient,
      );
      _channel = IOWebSocketChannel(ws);
      PadBridge.I.attach(_channel);

      _wsSub = _channel!.stream.listen(
        (data) {
          if (data is String) _onMessage(data);
        },
        onDone: () {
          // 只有当前一代连接的 onDone 才算真断线；旧代的迟到回调直接忽略。
          if (gen == _connectGen) _onDisconnected('连接已关闭');
        },
        onError: (e) {
          if (gen == _connectGen) _onDisconnected('连接错误: $e');
        },
      );

      _updateLastConnected(m);
      _sendDebugLog('WS connected to ${m.ip}:${m.port}');
      _reconnectAttempt = 0;
      _reconnectTimer?.cancel();
      if (mounted) {
        setState(() {
          _connected = true;
          _statusText = '已连接';
        });
        // 剪贴板同步开关已开：连接后立即让 PC 开始监听
        if (_settings.clipboardSync) _sendClipmon(true);
        // 麦克风模式：连接后立即开麦
        if (_settings.micMode) await _startMic();
      }
    } catch (e) {
      _sendDebugLog('WS connect failed: $e');
      if (mounted) {
        setState(() => _statusText = '连接失败');
        _setError(_friendlyConnectError(e));
      }
      _scheduleReconnect();
    }
  }

  /// 把 socket 报错翻译成面板上的人话。
  String _friendlyConnectError(Object e) {
    final s = e.toString();
    if (s.contains('Connection refused')) {
      return 'ERR 电脑拒接：PC端服务没开？';
    }
    if (s.contains('TimedOut') || s.toLowerCase().contains('timeout')) {
      return 'ERR 超时：IP不对或不在同一网络';
    }
    if (s.contains('Unreachable')) {
      return 'ERR 网络不可达：检查 WiFi';
    }
    if (s.contains('Failed host lookup')) {
      return 'ERR 找不到地址：检查 IP';
    }
    if (s.contains('certificate') || s.contains('handshake')) {
      return 'ERR 握手失败：证书异常';
    }
    return 'ERR 连接失败';
  }

  void _onDisconnected(String reason) {
    _sendDebugLog('WS disconnected: $reason');
    _stopMic(notifyPc: false);
    // 2026-11-25 根因修复：断线只清本页 _channel 的话，PadBridge 仍握着旧
    // 通道 → connected 永远 true，PC(WSS) 面板顶栏与主机卡都是假在线。
    PadBridge.I.attach(null);
    if (mounted) {
      setState(() {
        _connected = false;
        _channel = null;
        _statusText = reason;
      });
    }
    _scheduleReconnect();
  }

  /// 意外断线后指数退避重连：1s → 2s → 4s → 8s → 上限 10s。
  /// 用户主动点「断开连接」不重连；连接成功后计数归零。
  void _scheduleReconnect() {
    _reconnectTimer?.cancel();
    if (_manualDisconnect || _selected == null || !mounted) return;
    _reconnectAttempt += 1;
    final seconds = math.min(1 << math.min(_reconnectAttempt - 1, 4), 10);
    setState(() => _statusText = '断线重连中… ${seconds}s');
    _sendDebugLog('Auto reconnect in ${seconds}s (attempt $_reconnectAttempt)');
    _reconnectTimer = Timer(Duration(seconds: seconds), () {
      if (!mounted || _manualDisconnect || _connected) return;
      _connect();
    });
  }

  void _onMessage(String data) {
    try {
      final msg = jsonDecode(data);
      final type = msg['type'] ?? '';
      final text = msg['text'] ?? '';

      switch (type) {
        case 'connected':
          setState(() => _statusText = '已连接');
        case 'partial':
          setState(() => _resultText = text);
        case 'final':
          _sendDebugLog('Result: ${text.isNotEmpty ? text : "(empty)"}');
          if (text.isNotEmpty) {
            setState(() {
              _resultIsError = false;
              _resultText = text;
              _history.insert(0, '$text ⏎');
              if (_history.length > 50) _history.removeLast();
            });
          } else {
            _setError('ERR 未识别到内容');
          }
        case 'from_pc':
          _receiveFromPc(text);
        case 'error':
          _sendDebugLog('Server error: $text');
          _setError('ERR $text');
        case 'interlock':
          _sendDebugLog('Interlock: $text');
          _setError('ERR $text');
      }
    } catch (_) {}
  }

  // ── PC 剪贴板同步 ──

  void _sendClipmon(bool on) {
    if (!_connected || _channel == null) return;
    _sendDebugLog('Clipmon ${on ? 'ON' : 'OFF'}');
    try {
      _channel!.sink.add(jsonEncode({'type': 'clipmon', 'on': on}));
    } catch (_) {}
  }

  /// 收到 PC 推来的文字：液晶显示 PC> 前缀，进历史，并自动写入剪贴板。
  void _receiveFromPc(String text) {
    if (text.isEmpty) return;
    Clipboard.setData(ClipboardData(text: text));
    _sendDebugLog('From PC (copied): $text');
    if (mounted) {
      setState(() {
        _resultIsError = false;
        _resultText = 'PC> $text';
        _history.insert(0, 'PC> $text');
        if (_history.length > 50) _history.removeLast();
      });
    }
  }

  /// 点历史条目 → 复制原文到剪贴板，液晶给确认。
  void _copyHistory(String entry) {
    var t = entry;
    if (t.startsWith('PC> ')) t = t.substring(4);
    if (t.endsWith(' ⏎')) t = t.substring(0, t.length - 2);
    if (t.isEmpty) return;
    Clipboard.setData(ClipboardData(text: t));
    HapticFeedback.selectionClick();
    _setResult('已复制 ✓');
  }

  // ── 麦克风模式 ──

  static const _micSampleRate = 44100;

  Future<void> _startMic() async {
    if (_micActive) return;
    if (!_connected || _channel == null) {
      _setError('ERR 未连接：请先连接 PC');
      return;
    }
    try {
      final ok = await _recorder.hasPermission();
      if (!ok) {
        _setError('ERR 麦克风权限被拒');
        return;
      }
      // 先让 PC 开播放流，再推音频
      _channel!.sink.add(jsonEncode(
          {'type': 'mic', 'on': true, 'rate': _micSampleRate}));
      final stream = await _recorder.startStream(const RecordConfig(
        encoder: AudioEncoder.pcm16bits,
        sampleRate: _micSampleRate,
        numChannels: 1,
        autoGain: true,
        echoCancel: false,
        noiseSuppress: true,
      ));
      _micSub = stream.listen((chunk) {
        try {
          _channel?.sink.add(chunk);
        } catch (_) {}
        _feedWave(chunk);
      });
      _micActive = true;
      _setResult('🎙 麦克风直播中');
      _sendDebugLog('Mic ON ${_micSampleRate}Hz');
    } catch (e) {
      _setError('ERR 麦克风启动失败');
      _sendDebugLog('Mic start failed: $e');
    }
  }

  void _stopMic({bool notifyPc = true}) {
    if (!_micActive && notifyPc) return;
    _micSub?.cancel();
    _micSub = null;
    _recorder.stop();
    _micActive = false;
    _waveGain = 1.0;
    _wave.value = WaveFrame.silent;
    if (notifyPc && _connected && _channel != null) {
      try {
        _channel!.sink.add(jsonEncode({'type': 'mic', 'on': false}));
      } catch (_) {}
      _sendDebugLog('Mic OFF');
    }
    if (mounted && _settings.micMode) {
      _setResult(_connected ? '麦克风已停' : '未连接');
    }
  }

  /// 把一段 PCM16LE 单声道数据压成 [_waveCols] 列峰值，喂给点阵示波器。
  ///
  /// 每列取该区间内绝对值最大的采样（保留符号），画出来就是真实波形；
  /// 附带自动增益，正常说话音量就能铺满整个高度，音量骤增时立即回落防削顶。
  void _feedWave(Uint8List chunk) {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - _waveLastMs < 40) return; // 上限约 25fps，省电
    _waveLastMs = now;

    final n = chunk.length ~/ 2;
    if (n < _waveCols) return;
    final data = ByteData.sublistView(chunk);
    final cols = Float32List(_waveCols);
    var sumSq = 0.0;
    var framePeak = 0.0;

    final per = n / _waveCols;
    for (var i = 0; i < _waveCols; i++) {
      final start = (i * per).floor();
      final end = math.min(n, ((i + 1) * per).floor());
      var peak = 0.0;
      for (var k = start; k < end; k++) {
        final v = data.getInt16(k * 2, Endian.little) / 32768.0;
        if (v.abs() > peak.abs()) peak = v;
        sumSq += v * v;
      }
      cols[i] = peak;
      if (peak.abs() > framePeak) framePeak = peak.abs();
    }

    // 显示自动增益（只影响显示，不影响送给 PC 的原始音频）
    if (framePeak > 0.002) {
      final target = math.min(14.0, 0.88 / framePeak);
      _waveGain = target < _waveGain
          ? target
          : _waveGain * 0.75 + target * 0.25;
    } else {
      _waveGain = (_waveGain * 0.92).clamp(1.0, 14.0);
    }

    final prev = _wave.value.cols;
    final out = Float32List(_waveCols);
    for (var i = 0; i < _waveCols; i++) {
      final scaled = (cols[i] * _waveGain).clamp(-1.0, 1.0);
      final p = i < prev.length ? prev[i] : 0.0;
      out[i] = scaled * 0.7 + p * 0.3; // 轻微平滑，避免逐帧跳动太碎
    }
    _wave.value = WaveFrame(cols: out, rms: math.sqrt(sumSq / n));
  }

  // ── 远端文字 ──

  void _sendText(String text) {
    if (!_connected || _channel == null) {
      _setError('ERR 未连接：请先连接 PC');
      return;
    }
    if (text.isEmpty) return;
    _sendDebugLog('Text: $text');
    try {
      _channel!.sink.add(jsonEncode({'type': 'text', 'text': text}));
    } catch (_) {}
  }

  /// 发单个按键到 PC（MacroDeck 面板页复用这条链路）。
  /// PC 端 server.py 已有 `key` 分支 → input_ops.combo_for + send_combo，零改动。
  Future<void> _sendKey(String key, List<String> mods) async {
    if (!_connected || _channel == null) return;
    if (key.isEmpty) return;
    try {
      _channel!.sink.add(
        jsonEncode(<String, dynamic>{'type': 'key', 'key': key, 'mods': mods}),
      );
    } catch (_) {}
  }

  /// 让 PC 启动一个程序（MacroDeck 桌面快捷启动键复用这条链路）。
  /// PC 端 server.py 的 `launch` 分支：只认绝对路径 / URI，失败写 PC 日志。
  Future<void> _sendLaunch(String path, String args, bool admin) async {
    if (!_connected || _channel == null) {
      _setError('ERR 未连接：请先连接 PC');
      return;
    }
    if (path.trim().isEmpty) return;
    _sendDebugLog('Launch: $path $args'.trimRight());
    try {
      _channel!.sink.add(
        jsonEncode(<String, dynamic>{
          'type': 'launch',
          'path': path,
          'args': args,
          'admin': admin,
        }),
      );
    } catch (_) {}
  }

  void _sendDraft({bool fromAutoSend = false}) {
    _autoSendTimer?.cancel();
    _autoSendTimer = null;
    final text = _draftCtrl.text.trim();
    if (text.isEmpty) {
      if (!fromAutoSend) _setError('ERR 输入框是空的');
      return;
    }
    if (!_connected || _channel == null) {
      _setError('ERR 未连接：请先连接 PC');
      return;
    }
    _sendText(text);
    final marked = '$text ⏎';
    setState(() {
      _resultIsError = false;
      _resultText = marked;
      _history.insert(0, marked);
      if (_history.length > 50) _history.removeLast();
    });
    _draftCtrl.clear();
    _draftFocus.requestFocus();
  }

  // ── 键盘键入模式 ──

  void _openKeyboard() {
    HapticFeedback.selectionClick();
    _setResult(_connected
        ? _autoSendHint
        : '键入文字（未连接，连接后自动发送）');
    _draftFocus.requestFocus();
    // 模拟器/部分机型上 requestFocus 不会自动弹键盘，显式拉起输入法
    Future.delayed(const Duration(milliseconds: 100), () {
      if (!mounted) return;
      SystemChannels.textInput.invokeMethod('TextInput.show');
    });
  }

  void _sendDebugLog(String msg) {
    AppLog.add(msg);
    if (!_debugMode) return;
    if (!_connected || _channel == null) return;
    try {
      _channel!.sink.add(jsonEncode({'type': 'debug_log', 'text': msg}));
    } catch (_) {}
  }

  // ── UI ──

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF121212),
      appBar: _buildAppBar(),
      body: SafeArea(
        child: Column(
          children: [
            _buildMachineRow(),
            Expanded(
              child: LcdPanel(
                statusText: _resultText,
                history: _history
                    .where((h) => h != _resultText)
                    .take(_settings.micMode ? 3 : 6)
                    .toList(),
                onTap: _settings.micMode ? _micTapHint : _openKeyboard,
                onHistoryTap: _copyHistory,
                dotRadius: _settings.dotRadius,
                dotSpacing: _settings.dotSpacing,
                textScale: _settings.textScale,
                error: _resultIsError,
                wave: _settings.micMode ? _wave : null,
              ),
            ),
            if (_settings.micMode) _buildMicBar() else _buildDraftRow(),
            const SizedBox(
              height: 14,
              child: Center(
                child: Text(
                  'MoVo PC v${AppVersion.shortVersion}',
                  style: TextStyle(fontSize: 10, color: Color(0xFF555555)),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  PreferredSizeWidget _buildAppBar() {
    return AppBar(
      backgroundColor: const Color(0xFF1A1A2E),
      title: GestureDetector(
        onTap: _openSettings,
        child: const Text('MoVo PC',
            style: TextStyle(
                fontWeight: FontWeight.bold, color: Color(0xFF4ECCA3))),
      ),
      centerTitle: false,
      actions: [
        // 三颗图标等距排布（用户要求「等分、蓝牙别贴边」）：
        // 统一 40×40 命中框 + 统一 8dp 间隔 → 中心间距恒为 48dp；
        // 末尾再留 8dp，最右那颗图标距屏幕右缘 = 8 + (40-22)/2 = 17dp，
        // 与标题左侧 titleSpacing(16) 基本对称，360/412dp 都不会贴边。
        _appBarAction(
          icon: Icons.qr_code_scanner,
          tooltip: '扫码连接',
          onPressed: _openScanner,
        ),
        const SizedBox(width: 8),
        _appBarAction(
          icon: Icons.devices,
          tooltip: '机器管理',
          onPressed: _openMachineManager,
        ),
        const SizedBox(width: 8),
        // 入口语义从「蓝牙」升级为「连接主机」（2026-11-16 用户要求）：
        // 蓝牙只是传输方式之一（另有 WSS 桥接），图标不能再暗示单一链路。
        // 点开先弹「连接什么」类别卡片（1.30.0-①：TV / PC / 手柄 / 飞行手柄），
        // 选完带着模式进选主机页；调试模式收在「设置 > 调试」。
        _appBarAction(
          icon: Icons.cast_connected,
          tooltip: '连接主机 / 手机当键盘手柄',
          onPressed: () => _openHostCategorySheet(context),
        ),
        const SizedBox(width: 8),
      ],
    );
  }

  /// 顶栏图标：固定 40×40 命中框、零内边距，尺寸与间距完全由外部控制，
  /// 保证三颗图标的中心严格等距（40 + 8 = 48dp），换屏宽也不挤压。
  Widget _appBarAction({
    required IconData icon,
    required String tooltip,
    required VoidCallback onPressed,
  }) {
    // 必须显式 shrinkWrap：IconButton 默认最小点击区域 48dp，会把 40dp 顶大，
    // 三颗图标的中心间距就变成 48+8=56 而不是设计的 40+8=48。
    return SizedBox(
      width: 40,
      height: 40,
      child: IconButton(
        icon: Icon(icon, color: Colors.white70),
        tooltip: tooltip,
        iconSize: 22,
        style: IconButton.styleFrom(
          padding: EdgeInsets.zero,
          minimumSize: const Size(40, 40),
          maximumSize: const Size(40, 40),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        onPressed: onPressed,
      ),
    );
  }

  /// 入口类别卡片（1.30.0-①）：点「连接主机」先问「连什么」，选完带着
  /// 初始模式进选主机页 → 键盘页直接落位该模式，不用进面板后再切。
  /// 卡片 = InputMode 四模式（产品脑图定的类别：TV / PC / 手柄 / 飞行手柄）。
  void _openHostCategorySheet(BuildContext context) {
    final List<({
      InputMode mode,
      String title,
      String desc,
      Widget preview,
      String? badge
    })> categories = [
      (
        mode: InputMode.tvKeyboard,
        title: 'TV / 投影键盘',
        desc: '遥控键位：方向 + 确认 + 返回',
        preview: const _MiniKeysPreview(pc: false),
        badge: null,
      ),
      (
        mode: InputMode.pcKeyboard,
        title: 'PC 键盘',
        desc: '真 F 行 + 导航列 + Win，键位可自定义',
        preview: const _MiniKeysPreview(pc: true),
        badge: null,
      ),
      // 游戏手柄入口隐藏（uiVisible=false）：卡片不显示，代码保留可恢复。
      if (InputMode.gamepad.uiVisible)
        (
          mode: InputMode.gamepad,
          title: '游戏手柄',
          desc: 'Xbox 布局；PC 在线走 WSS 桥接（虚拟 X360）',
          preview: const _MiniPadPreview(),
          badge: '测试中',
        ),
      (
        mode: InputMode.flightStick,
        title: '飞行手柄',
        desc: '摇杆轴 + 油门杆，飞行游戏键位预设',
        preview: const _MiniStickPreview(),
        badge: '测试中',
      ),
    ];
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF1B2229),
      builder: (BuildContext ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              const Padding(
                padding: EdgeInsets.only(left: 4, bottom: 10),
                child: Text(
                  '连接主机',
                  style: TextStyle(
                    color: Color(0xFF4ECCA3),
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              // 2×2 图形卡片（2026-11-16 用户要求：做成各模式界面的样子，
              // 并标文字说明）——预览小样 + 标题 + 说明。
              GridView.count(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                crossAxisCount: 2,
                childAspectRatio: 1.45,
                mainAxisSpacing: 10,
                crossAxisSpacing: 10,
                children: <Widget>[
                  for (final c in categories)
                    _HostCategoryCard(
                      title: c.title,
                      desc: c.desc,
                      preview: c.preview,
                      badge: c.badge,
                      onTap: () {
                        Navigator.of(ctx).pop();
                        openBtKeyboard(context, initialMode: c.mode);
                      },
                    ),
                  // 第五卡（2026-11-18 用户要求）：MacroDeck 与其它四卡显示方式
                  // 统一成同款 2×2 网格卡，缩略图用面板实拍（assets/images/…）。
                  // 独立页、独立链路：读便携包 zip 渲染按钮，点击复用主页 WS 的
                  // key 消息（PC 端零改动），与 InputMode 四模式无关。
                  _HostCategoryCard(
                    title: 'MacroDeck',
                    desc: '导入面板 zip，把按键变成手机触控键',
                    preview: Image.asset(
                      'assets/images/macrodeck_thumb.jpg',
                      fit: BoxFit.cover,
                      width: double.infinity,
                      height: double.infinity,
                      errorBuilder:
                          (_, __, ___) => const Center(
                        child: Icon(
                          Icons.dashboard_customize,
                          color: Color(0xFF4ECCA3),
                          size: 30,
                        ),
                      ),
                    ),
                    onTap: () {
                      Navigator.of(ctx).pop();
                      openMacroPanel(
                        context,
                        onKey: _sendKey,
                        onLaunch: _sendLaunch,
                      );
                    },
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildMachineRow() {
    final m = _selected;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 12, 0),
      child: Row(
        children: [
          Expanded(
            child: GestureDetector(
              onTap: _openMachineManager,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    m?.name ?? '未选择机器（点此添加）',
                    style: TextStyle(
                      color: m != null ? Colors.white : const Color(0xFF9E9E9E),
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  if (m != null)
                    Text('${m.ip}:${m.port}',
                        style: const TextStyle(
                            color: Color(0xFF757575), fontSize: 13)),
                ],
              ),
            ),
          ),
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: _connected
                  ? const Color(0xFF1B5E20)
                  : const Color(0xFFB71C1C),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(_statusText,
                style: const TextStyle(fontSize: 12, color: Colors.white)),
          ),
          IconButton(
            icon: m == null
                ? const Icon(Icons.add_link, color: Color(0xFF4ECCA3))
                : Icon(
                    _connected ? Icons.link_off : Icons.link,
                    color: _connected ? Colors.red[300] : Colors.green[300],
                  ),
            tooltip: m == null
                ? '手动添加机器'
                : (_connected ? '断开连接' : '连接'),
            onPressed: m == null
                ? _openMachineManager
                : _toggleConnect,
          ),
        ],
      ),
    );
  }

  void _micTapHint() {
    _setResult('🎙 麦克风模式（设置页可切回文字模式）');
  }

  /// 麦克风模式下的状态条：显示直播状态 + 开/停按钮。
  Widget _buildMicBar() {
    final active = _micActive;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 4, 12, 4),
      child: Row(
        children: [
          Icon(Icons.mic,
              size: 20,
              color: active ? const Color(0xFF4ECCA3) : const Color(0xFF555555)),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              active ? '手机麦克风 → 电脑扬声器' : '麦克风已停',
              style: TextStyle(
                  fontSize: 13,
                  color: active ? Colors.white70 : const Color(0xFF757575)),
            ),
          ),
          TextButton.icon(
            onPressed: () {
              if (active) {
                _stopMic();
              } else {
                _startMic();
              }
            },
            icon: Icon(active ? Icons.stop : Icons.play_arrow, size: 18),
            label: Text(active ? '停止' : '开始',
                style: const TextStyle(fontSize: 13)),
            style: TextButton.styleFrom(
              foregroundColor: active ? Colors.red[300] : const Color(0xFF4ECCA3),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDraftRow() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 4, 12, 4),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: _draftCtrl,
              focusNode: _draftFocus,
              style: const TextStyle(fontSize: 15, color: Colors.white),
              keyboardType: _ime.keyboardType,
              autocorrect: _ime.autocorrect,
              enableSuggestions: _ime.enableSuggestions,
              textInputAction: TextInputAction.send,
              onSubmitted: (_) => _sendDraft(),
              minLines: 1,
              maxLines: 2,
              decoration: InputDecoration(
                hintText: _connected ? '键入文字，发送到 PC' : '未连接',
                hintStyle:
                    const TextStyle(fontSize: 13, color: Color(0xFF757575)),
                isDense: true,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: const BorderSide(color: Color(0xFF333333)),
                ),
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                filled: true,
                fillColor: const Color(0xFF1A1A1A),
              ),
            ),
          ),
        ],
      ),
    );
  }

}


// ---- 连接主机类别卡片（1.30.0-①）----
// 卡片 = 各模式界面的迷你预览小样（用户要求「做成这些界面的样子」）
// + 文字说明（标题 + 一句话）。全部纯 Container/Icon 拼装，不引图片资源。

/// 类别卡片：上预览下文字，整卡可点。
class _HostCategoryCard extends StatelessWidget {
  const _HostCategoryCard({
    required this.title,
    required this.desc,
    required this.preview,
    required this.onTap,
    this.badge,
  });

  final String title;
  final String desc;
  final Widget preview;
  final VoidCallback onTap;

  /// 右上角小胶囊角标（如「测试中」）；null 表示不显示，不影响其它调用点。
  final String? badge;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: const Color(0xFF222B33),
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            // 有角标时顶部多留 10dp 空带，角标不压预览/标题/说明。
            Padding(
              padding: EdgeInsets.fromLTRB(10, badge == null ? 10 : 22, 10, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Expanded(
                    child: Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(6),
                      decoration: BoxDecoration(
                        color: const Color(0xFF181F26),
                        borderRadius: BorderRadius.circular(9),
                      ),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(6),
                        child: preview,
                      ),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Color(0xFFE7EBEF),
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    desc,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Color(0xFF6F7A83),
                      fontSize: 10,
                      height: 1.25,
                    ),
                  ),
                ],
              ),
            ),
            if (badge != null)
              Positioned(
                top: 4,
                right: 6,
                // 角标不抢点击：整卡仍可点。
                child: IgnorePointer(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFF9800),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      badge!,
                      style: const TextStyle(
                        color: Color(0xFF261700),
                        fontSize: 9,
                        fontWeight: FontWeight.w700,
                        height: 1.2,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// 迷你键帽：预览键盘用的一颗小方键。
Widget _miniKey(double w, double h, {Color? color}) => Container(
      width: w,
      height: h,
      margin: const EdgeInsets.all(1),
      decoration: BoxDecoration(
        color: color ?? const Color(0xFF2C363F),
        borderRadius: BorderRadius.circular(3),
      ),
    );

/// 迷你键盘预览：pc=false 是 TV 遥控板（紧凑方块 + 大 Enter）；
/// pc=true 是 PC 75%（顶部 F 行 + 右侧导航列 + Win 键高亮）。
class _MiniKeysPreview extends StatelessWidget {
  const _MiniKeysPreview({required this.pc});

  final bool pc;

  static const Color _hot = Color(0xFFF06292); // Dracula 粉（Esc/Enter 同款）

  @override
  Widget build(BuildContext context) {
    // FittedBox 自适应缩放（2026-11-16 用户反馈「展示全点」）：
    // 小卡片里整幅键盘等比缩小显示，绝不裁边。
    Widget child;
    if (pc) {
      child = Column(
        children: <Widget>[
          // F 行
          Row(children: <Widget>[
            for (int i = 0; i < 8; i++) _miniKey(11, 7, color: _hot),
          ]),
          const SizedBox(height: 2),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              // 主键区 3 行
              Expanded(
                child: Column(
                  children: <Widget>[
                    Row(children: <Widget>[
                      for (int i = 0; i < 9; i++) _miniKey(11, 9),
                    ]),
                    Row(children: <Widget>[
                      _miniKey(16, 9),
                      for (int i = 0; i < 8; i++) _miniKey(11, 9),
                    ]),
                    Row(children: <Widget>[
                      _miniKey(20, 9),
                      for (int i = 0; i < 6; i++) _miniKey(11, 9),
                      _miniKey(18, 9, color: _hot),
                    ]),
                  ],
                ),
              ),
              const SizedBox(width: 3),
              // 导航列
              Column(
                children: <Widget>[
                  _miniKey(10, 9),
                  _miniKey(10, 9),
                  _miniKey(10, 9),
                  _miniKey(10, 9),
                ],
              ),
            ],
          ),
        ],
      );
    } else {
      // TV：紧凑四行，Esc 粉 + 长空格 + 右下方向键区
      child = Column(
        children: <Widget>[
          Row(children: <Widget>[
            _miniKey(14, 9, color: _hot),
            for (int i = 0; i < 8; i++) _miniKey(11, 9),
          ]),
          Row(children: <Widget>[
            _miniKey(18, 9),
            for (int i = 0; i < 7; i++) _miniKey(11, 9),
          ]),
          Row(children: <Widget>[
            _miniKey(22, 9),
            for (int i = 0; i < 5; i++) _miniKey(11, 9),
            _miniKey(20, 9, color: _hot),
          ]),
          Row(children: <Widget>[
            _miniKey(40, 9),
            _miniKey(11, 9),
            _miniKey(11, 9, color: _hot),
            _miniKey(11, 9),
          ]),
        ],
      );
    }
    return Center(
      child: FittedBox(fit: BoxFit.scaleDown, child: child),
    );
  }
}

/// 迷你手柄预览：双摇杆 + 十字键 + ABXY 四色点 + 肩键横条。
class _MiniPadPreview extends StatelessWidget {
  const _MiniPadPreview();

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (BuildContext ctx, BoxConstraints c) {
        final double w = c.maxWidth;
        final double h = c.maxHeight;
        Widget dot(Color color) => Container(
              width: 11,
              height: 11,
              decoration: BoxDecoration(
                color: color,
                shape: BoxShape.circle,
              ),
            );
        // 十字键
        Widget dpad() => SizedBox(
              width: 30,
              height: 30,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: <Widget>[
                  Container(width: 10, height: 10, color: const Color(0xFF2C363F)),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: <Widget>[
                      Container(width: 10, height: 10, color: const Color(0xFF2C363F)),
                      Container(width: 10, height: 10, color: const Color(0xFF242E37)),
                      Container(width: 10, height: 10, color: const Color(0xFF2C363F)),
                    ],
                  ),
                  Container(width: 10, height: 10, color: const Color(0xFF2C363F)),
                ],
              ),
            );
        Widget stick() => Container(
              width: 30,
              height: 30,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: const Color(0xFF151B21),
                border: Border.all(color: const Color(0xFF2C363F), width: 3),
              ),
            );
        return Stack(
          alignment: Alignment.center,
          children: <Widget>[
            Positioned(
              left: 6,
              top: 4,
              child: Container(
                width: w * 0.28,
                height: 6,
                decoration: BoxDecoration(
                  color: const Color(0xFF2C363F),
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
            ),
            Positioned(
              right: 6,
              top: 4,
              child: Container(
                width: w * 0.28,
                height: 6,
                decoration: BoxDecoration(
                  color: const Color(0xFF2C363F),
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
            ),
            Positioned(left: 8, bottom: 6, child: dpad()),
            Positioned(right: 8, bottom: 6, child: stick()),
            Positioned(
              left: w * 0.42,
              bottom: h * 0.30,
              child: stick(),
            ),
            Positioned(
              right: w * 0.24,
              top: h * 0.24,
              child: Column(
                children: <Widget>[
                  dot(const Color(0xFFFFCA28)),
                  Row(children: <Widget>[
                    dot(const Color(0xFF42A5F5)),
                    const SizedBox(width: 2),
                    dot(const Color(0xFFEF5350)),
                  ]),
                  dot(const Color(0xFF66BB6A)),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

/// 迷你飞行摇杆预览：四根油门/微调滑条 + 右侧大旋钮 + 左上小十字。
class _MiniStickPreview extends StatelessWidget {
  const _MiniStickPreview();

  @override
  Widget build(BuildContext context) {
    Widget slider(double v, {Color? thumb}) => SizedBox(
          width: 10,
          child: Stack(
            alignment: Alignment.bottomCenter,
            children: <Widget>[
              Container(
                width: 5,
                height: double.infinity,
                decoration: BoxDecoration(
                  color: const Color(0xFF2C363F),
                  borderRadius: BorderRadius.circular(2.5),
                ),
              ),
              Positioned(
                bottom: v * 34,
                child: Container(
                  width: 10,
                  height: 4,
                  decoration: BoxDecoration(
                    color: thumb ?? const Color(0xFF9AA4AD),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
            ],
          ),
        );
    return Row(
      children: <Widget>[
        const SizedBox(width: 6),
        // 小十字（微调）
        SizedBox(
          width: 30,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              Icon(Icons.keyboard_arrow_up,
                  size: 10, color: const Color(0xFF9AA4AD)),
              Icon(Icons.keyboard_arrow_left,
                  size: 10, color: const Color(0xFF9AA4AD)),
              Icon(Icons.keyboard_arrow_right,
                  size: 10, color: const Color(0xFF9AA4AD)),
              Icon(Icons.keyboard_arrow_down,
                  size: 10, color: const Color(0xFF9AA4AD)),
            ].map<Widget>((Widget i) => i).toList(),
          ),
        ),
        const Spacer(),
        slider(0.2),
        const SizedBox(width: 6),
        slider(0.5),
        const SizedBox(width: 6),
        slider(0.8, thumb: const Color(0xFFF06292)),
        const SizedBox(width: 6),
        slider(0.35),
        const Spacer(),
        // 右侧大旋钮
        Container(
          width: 40,
          height: 40,
          margin: const EdgeInsets.only(right: 8),
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: const Color(0xFF151B21),
            border: Border.all(color: const Color(0xFF2C363F), width: 5),
          ),
          child: Center(
            child: Container(
              width: 12,
              height: 12,
              decoration: const BoxDecoration(
                shape: BoxShape.circle,
                color: Color(0xFF2C363F),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
