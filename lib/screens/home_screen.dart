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
import '../models/machine.dart';
import '../services/app_log.dart';
import '../services/orientation.dart';
import '../services/pad_bridge.dart';
import '../services/settings.dart';
import '../services/storage.dart';
import '../version.dart';
import '../widgets/lcd_panel.dart';
import '../widgets/wave_scope.dart';
import 'machine_screen.dart';
import 'qr_scanner_screen.dart';
import 'settings_screen.dart';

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
      // 手柄桥接开关同步给单例（手柄页跨页发送用）。
      PadBridge.I.enabled = s.padBridge;
      // 主机位点击重连的回调（键盘屏触发，见 PadBridge.onReconnectRequest）
      PadBridge.I.onReconnectRequest = () {
        _manualDisconnect = false;
        _connect();
      };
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
    // 退出时仍锁竖屏（不是放开方向）：避免从键盘页等横屏页面回来时残留横屏。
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
    final List<(InputMode, IconData, String)> categories = [
      (
        InputMode.tvKeyboard,
        Icons.keyboard_outlined,
        '电视 / 投影遥控键位，方向 + 确认 + 返回',
      ),
      (
        InputMode.pcKeyboard,
        Icons.computer_outlined,
        'PC 自定义键位，真 F 行 + 导航列 + Win',
      ),
      (
        InputMode.gamepad,
        Icons.sports_esports_outlined,
        'Xbox 布局；PC 在线走 WSS 桥接（虚拟 X360）',
      ),
      (
        InputMode.flightStick,
        Icons.flight_outlined,
        '摇杆轴 + HAT，飞行游戏键位',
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
              for (final (InputMode mode, IconData icon, String desc)
                  in categories)
                ListTile(
                  dense: true,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                  leading: Container(
                    width: 38,
                    height: 38,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: const Color(0xFF24313D),
                      shape: BoxShape.circle,
                    ),
                    child: Icon(icon, size: 20, color: const Color(0xFF4ECCA3)),
                  ),
                  title: Text(
                    mode.chipLabel,
                    style: const TextStyle(
                      color: Color(0xFFE7EBEF),
                      fontSize: 15,
                    ),
                  ),
                  subtitle: Text(
                    desc,
                    style: const TextStyle(
                      color: Color(0xFF6F7A83),
                      fontSize: 12,
                    ),
                  ),
                  trailing: const Icon(
                    Icons.chevron_right,
                    size: 18,
                    color: Color(0xFF4ECCA3),
                  ),
                  onTap: () {
                    Navigator.of(ctx).pop();
                    openBtKeyboard(context, initialMode: mode);
                  },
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
