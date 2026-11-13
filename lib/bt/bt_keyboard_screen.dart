import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'hid_channel.dart';
import 'hid_codes.dart';
import 'hid_protocol.dart';
import 'key_layouts.dart';

/// 软件 B 的唯一界面：独立横屏蓝牙键盘页（弹出式触控板版）。
/// 不 import 软件 A 的任何界面、WS 服务或设置。
class BtKeyboardScreen extends StatefulWidget {
  /// 从主界面蓝牙图标进来时直接展开弹出式触控板；/bt 路由直达则不展开。
  final bool initialPadOpen;

  const BtKeyboardScreen({super.key, this.initialPadOpen = false});

  @override
  State<BtKeyboardScreen> createState() => _BtKeyboardScreenState();
}

class _BtKeyboardScreenState extends State<BtKeyboardScreen> {
  final BtHidChannel _hid = BtHidChannel.instance;
  StreamSubscription<Map<String, dynamic>>? _sub;

  Map<String, dynamic> _state = <String, dynamic>{'state': 'idle'};
  NavScheme _nav = kNavRemote;
  bool _padOpen = false;
  int _modifier = 0;
  final Set<int> _sticky = <int>{};
  String _lastReport = '';
  String _message = '';
  List<Map<String, String>> _devices = <Map<String, String>>[];

  static const Color _bg = Color(0xFF141A20);
  static const Color _cap = Color(0xFFE6DED1);
  static const Color _capInk = Color(0xFF3A3128);
  static const Color _fn = Color(0xFF4B3627);
  static const Color _fnInk = Color(0xFFEFE4D3);
  static const Color _accent = Color(0xFFD9A05B);
  static const Color _accentInk = Color(0xFF2C2115);

  @override
  void initState() {
    super.initState();
    _padOpen = widget.initialPadOpen;
    // 页面自己负责横屏：无论从 openBtKeyboard() 还是 /bt 路由进来都一致。
    SystemChrome.setPreferredOrientations(<DeviceOrientation>[
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
    _sub = _hid.states.listen(
      (Map<String, dynamic> s) {
        if (mounted) setState(() => _state = s);
      },
      onError: (Object e) {
        if (mounted) setState(() => _message = '状态通道错误: $e');
      },
    );
    _boot();
  }

  Future<void> _boot() async {
    try {
      await _hid.start();
    } catch (e) {
      if (mounted) setState(() => _message = '启动失败: $e');
    }
    await _loadDevices();
  }

  Future<void> _loadDevices() async {
    final List<Map<String, String>> d = await _hid.pairedDevices();
    if (mounted) setState(() => _devices = d);
  }

  @override
  void dispose() {
    _sub?.cancel();
    // 退出软件 B：注销 HID 注册，避免抢占系统单例（Bluke 之类的 app 会冲突）
    _hid.stop();
    SystemChrome.setPreferredOrientations(<DeviceOrientation>[
      DeviceOrientation.portraitUp,
      DeviceOrientation.portraitDown,
    ]);
    super.dispose();
  }

  HidAction? _actionOf(KeyDef k) =>
      k.navRole != null ? _nav.actions[k.navRole] : k.action;

  Future<void> _send(int id, List<int> bytes) async {
    if (mounted) setState(() => _lastReport = 'ID=$id  ${hexOf(bytes)}');
    try {
      final bool ok = await _hid.sendReport(id, bytes);
      if (!ok && mounted) {
        setState(() => _message = '报文未送出：还没连上主机');
      }
    } catch (e) {
      if (mounted) setState(() => _message = '发送失败: $e');
    }
  }

  Future<void> _press(KeyDef k, int index) async {
    if (k.modifier != null) {
      final int mod = k.modifier!;
      setState(() {
        if (_sticky.contains(index)) {
          _sticky.remove(index);
          _modifier &= ~mod;
        } else {
          _sticky.add(index);
          _modifier |= mod;
        }
      });
      return;
    }
    final HidAction? a = _actionOf(k);
    if (a == null) return;
    final List<int> bytes = a.report == kReportKeyboard
        ? keyboardReport(modifier: _modifier | a.modifier, keys: <int>[a.code])
        : consumerReport(a.code);
    await _send(a.report, bytes);
  }

  Future<void> _release(KeyDef k) async {
    if (k.modifier != null) return;
    final HidAction? a = _actionOf(k);
    if (a == null) return;
    final List<int> bytes = a.report == kReportKeyboard
        ? keyboardReport(modifier: _modifier)
        : consumerReport(0);
    await _send(a.report, bytes);
  }

  /// 短按一下导航键：按下 + 释放。浮动触控板与三键条都走这里。
  Future<void> _tapNav(String role) async {
    final HidAction? a = _nav.actions[role];
    if (a == null) return;
    await _send(a.report, pressReport(a));
    await Future<void>.delayed(const Duration(milliseconds: 45));
    await _send(a.report, releaseReport(a.report));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _bg,
      body: Stack(
        children: <Widget>[
          SafeArea(
            child: Column(
              children: <Widget>[
                _buildStatusBar(),
                _buildDiagnostics(),
                Expanded(child: _buildKeyboard()),
                _buildDock(),
              ],
            ),
          ),
          if (_padOpen) _buildTouchpad(context),
        ],
      ),
    );
  }

  Widget _buildStatusBar() {
    final String st = _state['state']?.toString() ?? 'idle';
    final String device = _state['device']?.toString() ?? '';
    final bool caps = _state['caps'] == true;
    final bool num = _state['num'] == true;
    final String label = <String, String>{
          'idle': '未注册',
          'registering': '注册中',
          'registered': '等待主机',
          'connecting': '连接中',
          'connected': '已连接',
          'disconnected': '已断开',
          'error': '出错',
        }[st] ??
        st;
    return Container(
      height: 38,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Row(
        children: <Widget>[
          Text(
            'Keyboard Mode · ${device.isEmpty ? '未连接设备' : device}',
            style: const TextStyle(color: Color(0xFFB9C1C8), fontSize: 12),
          ),
          const SizedBox(width: 12),
          _dot(st == 'connected'),
          Text(' $label', style: const TextStyle(color: Color(0xFF8B939B), fontSize: 12)),
          const Spacer(),
          Text(
            'CAPS ${caps ? '●' : '○'}   NUM ${num ? '●' : '○'}',
            style: const TextStyle(color: Color(0xFF7C858E), fontSize: 12),
          ),
          const SizedBox(width: 12),
          _navSelector(),
          IconButton(
            icon: const Icon(Icons.bluetooth, color: Colors.white70, size: 18),
            tooltip: '配对 / 连接',
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 32),
            onPressed: _showPairing,
          ),
          IconButton(
            icon: const Icon(Icons.close, color: Colors.white70, size: 18),
            tooltip: '退出蓝牙键盘',
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 32),
            onPressed: () => Navigator.of(context).pop(),
          ),
        ],
      ),
    );
  }

  Widget _dot(bool on) => Container(
        width: 7,
        height: 7,
        decoration: BoxDecoration(
          color: on ? const Color(0xFF5DCAA5) : const Color(0xFF59646D),
          shape: BoxShape.circle,
        ),
      );

  Widget _navSelector() => PopupMenuButton<NavScheme>(
        initialValue: _nav,
        tooltip: '导航键报文逻辑（在电视上逐个试）',
        onSelected: (NavScheme v) => setState(() => _nav = v),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(
            border: Border.all(color: const Color(0xFF3C4650)),
            borderRadius: BorderRadius.circular(6),
          ),
          child: Row(
            children: <Widget>[
              Text('逻辑: ${_nav.label}',
                  style: const TextStyle(color: Color(0xFFD9A05B), fontSize: 12)),
              const Icon(Icons.arrow_drop_down, color: Color(0xFF8B939B), size: 14),
            ],
          ),
        ),
        itemBuilder: (BuildContext context) => <PopupMenuEntry<NavScheme>>[
          for (final NavScheme s in kNavSchemes)
            PopupMenuItem<NavScheme>(
              value: s,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(s.label, style: const TextStyle(fontSize: 13)),
                  Text(s.hint, style: const TextStyle(fontSize: 11, color: Colors.grey)),
                ],
              ),
            ),
        ],
      );

  Widget _buildDiagnostics() {
    final String msg = _message.isEmpty
        ? (_state['message']?.toString() ?? '')
        : _message;
    return Container(
      height: 22,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      alignment: Alignment.centerLeft,
      child: Row(
        children: <Widget>[
          Text(
            _lastReport.isEmpty ? '报文: 等待按键' : '报文: $_lastReport',
            style: const TextStyle(
                color: Color(0xFF6F7A83), fontSize: 11, fontFamily: 'monospace'),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Text(
              msg,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Color(0xFF8B939B), fontSize: 11),
            ),
          ),
          Text(_nav.hint,
              style: const TextStyle(color: Color(0xFF6F7A83), fontSize: 11)),
        ],
      ),
    );
  }

  Widget _buildKeyboard() {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints c) {
        final double u = math.min(
          c.maxWidth / kPopupLayout.cols,
          c.maxHeight / kPopupLayout.rows,
        );
        final double gap = math.max(1.2, u * 0.045);
        final double w = u * kPopupLayout.cols;
        final double h = u * kPopupLayout.rows;
        return Center(
          child: SizedBox(
            width: w,
            height: h,
            child: Stack(
              children: <Widget>[
                for (int i = 0; i < kPopupLayout.keys.length; i++)
                  _buildKey(kPopupLayout.keys[i], i, u, gap),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildKey(KeyDef k, int index, double u, double gap) {
    final bool isSticky = _sticky.contains(index);
    Color bg = _cap;
    Color ink = _capInk;
    if (k.visual == KeyVisual.fn) {
      bg = _fn;
      ink = _fnInk;
    } else if (k.visual == KeyVisual.accent) {
      bg = _accent;
      ink = _accentInk;
    }
    if (isSticky) bg = const Color(0xFF8C6A3F);
    return Positioned(
      left: k.x * u + gap,
      top: k.y * u + gap,
      width: k.w * u - gap * 2,
      height: k.h * u - gap * 2,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => _press(k, index),
        onTapUp: (_) => _release(k),
        onTapCancel: () => _release(k),
        child: Container(
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(u * 0.10),
          ),
          alignment: Alignment.center,
          child: Text(
            k.label,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: ink,
              fontSize: math.max(9, math.min(u * 0.30, (k.w * u) / (k.label.length * 0.62 + 1))),
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildDock() => SizedBox(
        height: 40,
        child: Center(
          child: GestureDetector(
            onTap: () => setState(() => _padOpen = !_padOpen),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              decoration: BoxDecoration(
                color: const Color(0xFF222A31),
                border: Border.all(color: const Color(0xFF3C4650)),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      color: _padOpen ? _accent : const Color(0xFF59646D),
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    _padOpen ? '收起触控板' : '触控板',
                    style: const TextStyle(color: Color(0xFFDFE4E8), fontSize: 12),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

  Widget _buildTouchpad(BuildContext context) {
    final double w = math.min(MediaQuery.of(context).size.width * 0.56, 470);
    return Center(
      child: Material(
        color: Colors.transparent,
        child: Container(
          width: w,
          height: 215,
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: const Color(0xFF1B2229),
            border: Border.all(color: const Color(0xFF4A5560)),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Row(
                children: <Widget>[
                  const Text('浮动触控板 · 滑动 = 方向键',
                      style: TextStyle(color: Color(0xFF93A0AA), fontSize: 12)),
                  const Spacer(),
                  GestureDetector(
                    onTap: () => setState(() => _padOpen = false),
                    child: Container(
                      width: 24,
                      height: 24,
                      alignment: Alignment.center,
                      decoration: const BoxDecoration(
                          color: Color(0xFF2B353D), shape: BoxShape.circle),
                      child: const Text('×',
                          style: TextStyle(color: Color(0xFFCFD6DC), fontSize: 15)),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              SizedBox(
                height: 16,
                child: Row(
                  children: <Widget>[
                    _padButton('确认', 'ok'),
                    const SizedBox(width: 6),
                    _padButton('主页', 'home'),
                    const SizedBox(width: 6),
                    _padButton('返回', 'back'),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              Expanded(child: _buildSurface()),
              const SizedBox(height: 6),
              const Text('双指滑动 → 上下方向；三键 = 确认 / 主页 / 返回',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Color(0xFF6F7A83), fontSize: 11)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _padButton(String label, String role) => Expanded(
        child: GestureDetector(
          onTap: () => _tapNav(role),
          child: Container(
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: const Color(0xFF3B454E),
              borderRadius: BorderRadius.circular(4),
            ),
            child: Text(label,
                style: const TextStyle(color: Color(0xFFCFD6DC), fontSize: 11)),
          ),
        ),
      );

  double _dx = 0;
  double _dy = 0;

  Widget _buildSurface() => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onPanUpdate: (DragUpdateDetails d) {
          _dx += d.delta.dx;
          _dy += d.delta.dy;
          const double threshold = 22;
          if (_dx.abs() > threshold) {
            _tapNav(_dx > 0 ? 'right' : 'left');
            _dx = 0;
          }
          if (_dy.abs() > threshold) {
            _tapNav(_dy > 0 ? 'down' : 'up');
            _dy = 0;
          }
        },
        onPanEnd: (_) {
          _dx = 0;
          _dy = 0;
        },
        child: Container(
          decoration: BoxDecoration(
            color: const Color(0xFF10151A),
            border: Border.all(color: const Color(0xFF3A444E)),
            borderRadius: BorderRadius.circular(8),
          ),
          alignment: Alignment.center,
          child: const Text('滑动控制方向',
              style: TextStyle(color: Color(0xFF6F7A83), fontSize: 12)),
        ),
      );

  void _showPairing() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF1B2229),
      builder: (BuildContext ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              const Text('蓝牙配对',
                  style: TextStyle(color: Colors.white, fontSize: 15)),
              const SizedBox(height: 8),
              const Text(
                '电视上若显示已配对但没反应：两端都「忘记此设备」，再从这里重新连一次（主机会缓存旧 SDP）。',
                style: TextStyle(color: Color(0xFF9AA4AD), fontSize: 12),
              ),
              const SizedBox(height: 12),
              if (_devices.isEmpty)
                const Text('没有已配对设备，请先到系统蓝牙设置里配对。',
                    style: TextStyle(color: Color(0xFF9AA4AD), fontSize: 12))
              else
                for (final Map<String, String> d in _devices)
                  ListTile(
                    dense: true,
                    title: Text(d['name'] ?? '',
                        style: const TextStyle(color: Colors.white, fontSize: 13)),
                    subtitle: Text(d['address'] ?? '',
                        style: const TextStyle(color: Color(0xFF7C858E), fontSize: 11)),
                    onTap: () async {
                      Navigator.of(ctx).pop();
                      await _hid.connect(d['address'] ?? '');
                      await _loadDevices();
                    },
                  ),
              const SizedBox(height: 8),
              ElevatedButton(
                onPressed: () => _hid.openBluetoothSettings(),
                child: const Text('打开系统蓝牙设置'),
              ),
              TextButton(
                onPressed: () async {
                  Navigator.of(ctx).pop();
                  await _loadDevices();
                },
                child: const Text('刷新已配对列表'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
