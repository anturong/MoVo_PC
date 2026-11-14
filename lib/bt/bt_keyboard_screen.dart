import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'flight_stick_panel.dart';
import 'gamepad_panel.dart';
import 'hid_channel.dart';
import 'hid_codes.dart';
import 'hid_protocol.dart';
import 'key_layouts.dart';
import 'input_mode.dart';
import 'key_sound.dart';

/// 软件 B 的唯一界面：独立横屏蓝牙键盘页。
///
/// 版式来自设计稿（16 列、木框 + 奶油键帽、左侧竖排触控板按钮、顶栏 chip），
/// 网格模型沿用 Bluke：全局单位坐标 + 绝对定位，保证列对齐与正方形键帽。
/// 不 import 软件 A 的任何界面、WS 服务或设置。
class BtKeyboardScreen extends StatefulWidget {
  /// 从主机选择页进来时触控板默认收起，要用时点左侧竖条展开。
  final bool initialPadOpen;

  /// 主机选择页已经做过 start + connect，这里不要重复注册（会掉线）。
  final bool alreadyStarted;

  const BtKeyboardScreen({
    super.key,
    this.initialPadOpen = false,
    this.alreadyStarted = false,
  });

  @override
  State<BtKeyboardScreen> createState() => _BtKeyboardScreenState();
}

class _BtKeyboardScreenState extends State<BtKeyboardScreen> {
  final BtHidChannel _hid = BtHidChannel.instance;
  StreamSubscription<Map<String, dynamic>>? _sub;

  Map<String, dynamic> _state = <String, dynamic>{'state': 'idle'};
  NavScheme _nav = kNavRemote;
  KeyLayout _layout = kKeyLayouts.first;
  bool _padOpen = false;
  int _modifier = 0;
  final Set<int> _sticky = <int>{};

  /// Fn 层：粘滞切换。按一下 Fn，F 行整体换成音量/播放等 Consumer 键。
  bool _fnLatch = false;

  String _lastReport = '';
  String _message = '';
  List<Map<String, String>> _devices = <Map<String, String>>[];
  String _lastAddress = '';
  final TextEditingController _addrCtrl = TextEditingController();

  KeyDef? _pressedKey;
  HidAction? _activeAction;

  /// 当前输入模式（四种规划，当前版本只有电视键盘可用）。
  InputMode _mode = InputMode.tvKeyboard;

  /// 手柄的 D-pad 输出档位。原来放在手柄面板内部的一行 chip 里，
  /// 那块和顶栏重复，改成提到顶栏右上（原版也是顶栏那颗「Mode: Android」）。
  GamepadDpadMode _dpadMode = GamepadDpadMode.native;

  /// 手柄面板与顶栏共用的 UI 状态（编辑态 / 主机 / 震动 / 布局）。
  final GamepadController _pad = GamepadController();

  /// 按键音开关（顶栏喇叭 chip）。真实状态在 KeySound 里，这里只做界面同步。
  bool _soundOn = KeySound.enabled;

  /// 旧主机兼容（顶栏 Host chip）。真状态在原生侧，这里跟随上报。
  bool _legacyHost = false;

  Future<void> _toggleLegacy() async {
    final bool next = !_legacyHost;
    await _hid.setLegacy(next);
    if (mounted) setState(() => _legacyHost = next);
  }

  /// 触控板模式：true = 真鼠标指针（Report 3，宿主肯建鼠标设备时出光标）；
  /// false = 方向键降级（给不认鼠标集合的主机兜底）。
  bool _padPointer = true;

  final Map<int, Offset> _padPointers = <int, Offset>{};
  Offset? _glowAt;
  bool _glowOn = false;
  Timer? _glowOff;
  Timer? _holdTimer;

  /// 荧光指针位置：归一化到触控板可用区（0..1），窗口尺寸变化不会丢。
  Offset _cursorPos = const Offset(0.5, 0.5);
  Size _padSize = Size.zero;
  double _moveAccX = 0;
  double _moveAccY = 0;
  double _wheelAcc = 0;
  double _padTravel = 0;
  int _padButtons = 0;
  bool _padWheeled = false;
  DateTime _padDownAt = DateTime.now();
  double _dx = 0;
  double _dy = 0;

  // ---------- 配色（Cafe）----------
  static const Color _page = Color(0xFF0B1015);
  static const Color _app = Color(0xFF1A2430);
  static const Color _chipBg = Color(0xFF2B3743);
  static const Color _plateTop = Color(0xFF4F3B2B);
  static const Color _plateBottom = Color(0xFF42301F);
  static const Color _plateEdge = Color(0xFF7B5F47);
  static const Color _capTop = Color(0xFFF6EEE1);
  static const Color _capBottom = Color(0xFFE7DED0);
  static const Color _capInk = Color(0xFF3A2D21);
  static const Color _capEdge = Color(0xFFCEC4B4);
  static const Color _capSub = Color(0xFF9D8E79);
  static const Color _fnTop = Color(0xFF5C4330);
  static const Color _fnBottom = Color(0xFF483222);
  static const Color _fnInk = Color(0xFFF1E6D6);
  static const Color _acTop = Color(0xFFE8B173);
  static const Color _acBottom = Color(0xFFD99A56);
  static const Color _acInk = Color(0xFF342619);
  static const Color _accent = Color(0xFFE0A463);
  static const Color _ink = Color(0xFFE7EBEF);
  static const Color _ok = Color(0xFF3FD07C);
  static const Color _warn = Color(0xFFFF9800);

  @override
  void initState() {
    super.initState();
    // 顶栏那几颗手柄设置项读的是同一份 controller，状态一变要跟着重建。
    _pad.addListener(_onPadChanged);
    _padOpen = widget.initialPadOpen;
    SystemChrome.setPreferredOrientations(<DeviceOrientation>[
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
    // 沉浸式全屏：横屏遥控面板是「一直按着拖」的界面，系统手势条必须收起来。
    // 否则从屏幕下缘起手的竖向拖动会被系统抢走（上滑 = 回桌面 / 上滑停 = 最近任务），
    // 表现就是「油门一推就切出 app」。immersiveSticky 下首次上滑只唤出临时系统栏，不会退出。
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    _sub = _hid.states.listen(
      (Map<String, dynamic> s) {
        if (mounted) {
          setState(() {
            _state = s;
            if (s['legacy'] is bool) _legacyHost = s['legacy'] as bool;
          });
        }
      },
      onError: (Object e) {
        if (mounted) setState(() => _message = '状态通道错误: $e');
      },
    );
    _boot();
  }

  Future<void> _boot() async {
    if (!widget.alreadyStarted) {
      try {
        await _hid.start();
      } catch (e) {
        if (mounted) setState(() => _message = '启动失败: $e');
      }
    }
    await _loadDevices();
  }

  Future<void> _loadDevices() async {
    final List<Map<String, String>> d = await _hid.pairedDevices();
    String saved = '';
    try {
      saved = await _hid.lastHost();
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _devices = d;
      if (saved.isNotEmpty) _lastAddress = saved;
    });
  }

  void _onPadChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _sub?.cancel();
    _hid.stop();
    _pad.removeListener(_onPadChanged);
    _pad.dispose();
    _addrCtrl.dispose();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    SystemChrome.setPreferredOrientations(<DeviceOrientation>[
      DeviceOrientation.portraitUp,
      DeviceOrientation.portraitDown,
    ]);
    super.dispose();
  }

  HidAction? _actionOf(KeyDef k) {
    if (k.navRole != null) return _nav.actions[k.navRole];
    if (_fnLatch && k.label.startsWith('F')) {
      final HidAction? fn = fnActionOf(k.label);
      if (fn != null) return fn;
    }
    return k.action;
  }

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

  void _onKeyDown(KeyDef k) {
    KeySound.tap();
    setState(() {
      _pressedKey = k;
      _message = '';
    });

    if (k.local) {
      setState(() => _padOpen = !_padOpen);
      return;
    }
    if (k.label == 'Fn') {
      setState(() => _fnLatch = !_fnLatch);
      return;
    }
    if (k.modifier != null) {
      final int m = k.modifier!;
      setState(() {
        if (_sticky.contains(m)) {
          _sticky.remove(m);
          _modifier &= ~m;
        } else {
          _sticky.add(m);
          _modifier |= m;
        }
      });
      return;
    }
    final HidAction? a = _actionOf(k);
    if (a == null) return;
    _activeAction = a;
    _send(
      a.report,
      a.report == kReportKeyboard
          ? keyboardReport(
            modifier: _modifier | a.modifier,
            keys: <int>[a.code],
          )
          : pressReport(a),
    );
  }

  void _onKeyUp(KeyDef k) {
    setState(() => _pressedKey = null);
    if (k.local || k.label == 'Fn' || k.modifier != null) return;
    final HidAction? a = _activeAction;
    _activeAction = null;
    if (a == null) return;
    _send(
      a.report,
      a.report == kReportKeyboard
          ? keyboardReport(modifier: _modifier)
          : consumerReport(0),
    );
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
    final double s =
        (MediaQuery.of(context).size.width / 900).clamp(0.82, 1.3).toDouble();
    return Scaffold(
      backgroundColor: _page,
      body: SafeArea(
        child: Container(
          margin: EdgeInsets.all(4 * s),
          padding: EdgeInsets.fromLTRB(8 * s, 6 * s, 8 * s, 10 * s),
          decoration: BoxDecoration(
            color: _app,
            borderRadius: BorderRadius.circular(14 * s),
          ),
          child: Column(
            children: <Widget>[
              _buildTopBar(s),
              SizedBox(height: 8 * s),
              Expanded(child: _modeBody(s)),
              if (_message.isNotEmpty) _buildMessage(s),
            ],
          ),
        ),
      ),
    );
  }

  /// 按当前模式换主体。四种模式共用同一份描述符、同一次注册，
  /// 所以这里只是换「画什么、发什么报文」，不重启蓝牙也不重配。
  Widget _modeBody(double s) {
    switch (_mode) {
      case InputMode.gamepad:
        return GamepadPanel(
          scale: s,
          controller: _pad,
          deviceName: _state['device']?.toString() ?? '',
          // 报文出口暂不接：描述符里还没有 Gamepad 集合（Report 4），
          // 现在发出去会被主机丢弃，等扩集合后打开。
        );
      case InputMode.flightStick:
        return FlightStickPanel(
          scale: s,
          deviceName: _state['device']?.toString() ?? '',
          // onChannels 暂不接：描述符里还没有 Joystick 集合（Report 5）。
        );
      case InputMode.tvKeyboard:
      case InputMode.pcKeyboard:
        return _keyboardBody(s);
    }
  }

  Widget _keyboardBody(double s) => Row(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: <Widget>[
      _buildRail(s),
      SizedBox(width: 6 * s),
      Expanded(
        child: Stack(
          children: <Widget>[
            Positioned.fill(child: _buildBoard()),
            if (_padOpen) Positioned.fill(child: _buildPadPanel(s)),
          ],
        ),
      ),
    ],
  );

  // ---------------- 顶栏 ----------------

  Widget _buildTopBar(double s) {
    final String st = _state['state']?.toString() ?? 'idle';
    final String device = _state['device']?.toString() ?? '';
    final bool connected = st == 'connected';
    final bool caps = _state['caps'] == true;
    final bool num = _state['num'] == true;
    final bool scr = _state['scroll'] == true;

    // 照 Bluke 原版（GamepadScreen 顶部）的排法：单行、左右两组、中间留空。
    // 左边是「这是哪台设备、连没连上」，右边是「面板怎么显示」。
    // 原来九颗 chip 一路排到底、还把 Cafe 那颗挤掉半个，就是没有分组造成的。
    final Widget left = Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        _chip(
          s,
          icon: Icons.close,
          label: 'Close',
          onTap: () => Navigator.of(context).maybePop(),
        ),
        _chip(
          s,
          icon: switch (_mode) {
            InputMode.gamepad => Icons.sports_esports,
            InputMode.flightStick => Icons.flight,
            InputMode.pcKeyboard => Icons.computer,
            InputMode.tvKeyboard => Icons.keyboard,
          },
          label: _mode.shortLabel,
          active: true,
          onTap: _cycleMode,
          onLongPress: _showModeSheet,
        ),
        _chip(
          s,
          label: device.isEmpty ? '未连接设备' : device,
          dot: connected ? _ok : _warn,
          onTap: _showPairing,
          onLongPress: _showDebug,
        ),
        // 手柄模式下顶栏要挤进四颗手柄设置项，照原版把 Reconnect 收成图标、
        // 去掉 CAPS/NUM/SCR（手柄用不到指示灯）。
        if (_mode == InputMode.gamepad)
          _iconChip(s, Icons.refresh, _reconnect)
        else ...<Widget>[
          _chip(s, icon: Icons.refresh, label: 'Reconnect', onTap: _reconnect),
          _ledChip(s, caps, num, scr),
        ],
      ],
    );

    final Widget right = Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        // 手柄的四颗设置项照原版并进这一行（原版就是单行：
        // Mode / Edit Layout / 主机 / 震动），面板里不再单开一条设置条。
        if (_mode == InputMode.gamepad) ...<Widget>[
          _chip(
            s,
            icon: switch (_dpadMode) {
              GamepadDpadMode.web => Icons.language,
              GamepadDpadMode.android => Icons.android,
              GamepadDpadMode.native => Icons.gamepad,
            },
            label: 'Mode: ${_dpadMode.label}',
            onTap: () => setState(() => _dpadMode = _dpadMode.next()),
          ),
          if (_pad.edit && _pad.modified)
            _chip(
              s,
              icon: Icons.refresh,
              label: 'Reset Defaults',
              onTap: _pad.resetLayout,
            ),
          _chip(
            s,
            icon: _pad.edit ? Icons.check : Icons.edit,
            label: _pad.edit ? 'Done' : 'Edit Layout',
            onTap: _pad.toggleEdit,
          ),
          _chip(
            s,
            icon: Icons.sports_esports,
            label: _pad.consoleName,
            onTap: _pad.cycleConsole,
          ),
          _vibrationChip(s),
        ],
        // 旧主机兼容开关：TV 键盘也要能看见（老电视把报文当成鼠标的兜底）
        _chip(
          s,
          icon: Icons.usb,
          label: _legacyHost ? 'Compat' : 'Std',
          active: _legacyHost,
          onTap: _toggleLegacy,
        ),
        _chip(
          s,
          icon: Icons.music_note,
          label: KeySound.packLabel,
          onTap: _cycleSoundPack,
          onLongPress: _toggleSound,
        ),
        _iconChip(
          s,
          _soundOn ? Icons.volume_up : Icons.volume_off,
          _toggleSound,
          on: _soundOn,
        ),
      ],
    );

    return SizedBox(
      height: 30 * s,
      child: Row(children: <Widget>[left, const Spacer(), right]),
    );
  }

  /// 震动开关：照原版做成素色方块（开＝白图标，关＝半透明图标加斜杠），
  /// 不用 _iconChip 的橙色描边，那颗描边是应用自己的「选中态」语义。
  Widget _vibrationChip(double s) {
    final bool on = _pad.vibration;
    return Padding(
      padding: EdgeInsets.only(right: 6 * s),
      child: GestureDetector(
        onTap: _pad.toggleVibration,
        child: Container(
          width: 34 * s,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: _chipBg,
            borderRadius: BorderRadius.circular(8 * s),
          ),
          child: Stack(
            alignment: Alignment.center,
            children: <Widget>[
              Icon(
                Icons.vibration,
                size: 15 * s,
                color: _ink.withValues(alpha: on ? 1 : 0.35),
              ),
              if (!on)
                Transform.rotate(
                  angle: 0.7854,
                  child: Container(
                    width: 18 * s,
                    height: 1.4 * s,
                    color: _ink.withValues(alpha: 0.75),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _iconChip(
    double s,
    IconData icon,
    VoidCallback onTap, {
    bool on = false,
    VoidCallback? onLongPress,
  }) {
    return Padding(
      padding: EdgeInsets.only(right: 6 * s),
      child: GestureDetector(
        onTap: onTap,
        onLongPress: onLongPress,
        child: Container(
          width: 34 * s,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: _chipBg,
            borderRadius: BorderRadius.circular(8 * s),
            border: Border.all(
              color: on ? _accent : Colors.transparent,
              width: 0.8,
            ),
          ),
          child: Icon(icon, size: 15 * s, color: on ? _accent : _ink),
        ),
      ),
    );
  }

  Widget _chip(
    double s, {
    IconData? icon,
    String? label,
    Color? dot,
    Color? swatch,
    bool active = false,
    VoidCallback? onTap,
    VoidCallback? onLongPress,
  }) {
    final Color tint = active ? _accent : _ink;
    return Padding(
      padding: EdgeInsets.only(right: 6 * s),
      child: GestureDetector(
        onTap: onTap,
        onLongPress: onLongPress,
        child: Container(
          padding: EdgeInsets.symmetric(horizontal: 9 * s),
          decoration: BoxDecoration(
            color: _chipBg,
            borderRadius: BorderRadius.circular(8 * s),
            border: Border.all(
              color: active ? _accent : Colors.transparent,
              width: 0.8,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              if (dot != null) ...<Widget>[
                Container(
                  width: 6 * s,
                  height: 6 * s,
                  decoration: BoxDecoration(color: dot, shape: BoxShape.circle),
                ),
                SizedBox(width: 5 * s),
              ],
              if (swatch != null) ...<Widget>[
                Container(
                  width: 10 * s,
                  height: 10 * s,
                  decoration: BoxDecoration(
                    color: swatch,
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: const Color(0xFFF5DBAB),
                      width: 1,
                    ),
                  ),
                ),
                SizedBox(width: 5 * s),
              ],
              if (icon != null) ...<Widget>[
                Icon(icon, size: 13 * s, color: tint),
                if (label != null) SizedBox(width: 4 * s),
              ],
              if (label != null)
                Text(
                  label,
                  maxLines: 1,
                  style: TextStyle(
                    color: tint,
                    fontSize: 10.5 * s,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.2,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _ledChip(double s, bool caps, bool num, bool scr) {
    Widget led(bool on, String name, int code) => GestureDetector(
      onTap: () => _tapLock(code),
      behavior: HitTestBehavior.opaque,
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: 4 * s),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Container(
              width: 6 * s,
              height: 6 * s,
              decoration: BoxDecoration(
                color: on ? _ok : const Color(0x33FFFFFF),
                shape: BoxShape.circle,
              ),
            ),
            SizedBox(width: 3 * s),
            Text(
              name,
              style: TextStyle(
                color: on ? _ink : const Color(0x66FFFFFF),
                fontSize: 9 * s,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
    return Padding(
      padding: EdgeInsets.only(right: 6 * s),
      child: Container(
        padding: EdgeInsets.symmetric(horizontal: 5 * s),
        decoration: BoxDecoration(
          color: _chipBg,
          borderRadius: BorderRadius.circular(8 * s),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            led(caps, 'CAPS', 0x39),
            led(num, 'NUM', 0x53),
            led(scr, 'SCR', 0x47),
          ],
        ),
      ),
    );
  }

  /// 顶栏 LED 不是只用来看的：点一下真的把锁键发过去（和 Bluke 一致）。
  Future<void> _tapLock(int code) async {
    KeySound.tap();
    await _send(kReportKeyboard, keyboardReport(keys: <int>[code]));
    await Future<void>.delayed(const Duration(milliseconds: 40));
    await _send(kReportKeyboard, keyboardReport(modifier: _modifier));
  }

  Widget _buildMessage(double s) => Padding(
    padding: EdgeInsets.only(top: 4 * s),
    child: Align(
      alignment: Alignment.centerLeft,
      child: Text(
        _message,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: _accent, fontSize: 10.5 * s),
      ),
    ),
  );

  void _toast(String text) {
    final ScaffoldMessengerState m = ScaffoldMessenger.of(context);
    m.hideCurrentSnackBar();
    m.showSnackBar(
      SnackBar(
        // 深色胶囊，不用默认白底横条：白条横跨整块面板，挡键帽又跳眼。
        content: Text(
          text,
          style: const TextStyle(fontSize: 12, color: Color(0xFFE7EBEF)),
        ),
        backgroundColor: const Color(0xF21B2229),
        elevation: 0,
        width: 360,
        duration: const Duration(milliseconds: 1400),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  /// 四模式循环。界面没做的模式只提示、不切走 —— 宁可让用户看到边界，
  /// 也不要给一个「切过去什么都不动」的空壳。
  void _cycleMode() {
    final int i = InputMode.values.indexOf(_mode);
    final InputMode next = InputMode.values[(i + 1) % InputMode.values.length];
    if (!next.uiReady) {
      _toast('${next.description}：下一版');
      return;
    }
    setState(() => _mode = next);
    if (!next.hidReady) {
      _toast('${next.description}：界面可用，HID 报文待接');
    }
  }

  void _showModeSheet() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF1B2229),
      builder:
          (BuildContext ctx) => SafeArea(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                for (final InputMode m in InputMode.values)
                  ListTile(
                    dense: true,
                    leading: Icon(
                      m == InputMode.gamepad
                          ? Icons.sports_esports
                          : m == InputMode.flightStick
                          ? Icons.flight
                          : m == InputMode.pcKeyboard
                          ? Icons.computer
                          : Icons.keyboard,
                      size: 18,
                      color: m.uiReady ? _accent : const Color(0xFF6F7A83),
                    ),
                    title: Text(
                      m.description,
                      style: TextStyle(
                        fontSize: 13,
                        color:
                            m.uiReady ? Colors.white : const Color(0xFF6F7A83),
                      ),
                    ),
                    subtitle:
                        m.hidReady
                            ? null
                            : Text(
                              m.uiReady ? '界面可用 · HID 报文待接' : '下一版',
                              style: const TextStyle(
                                fontSize: 11,
                                color: Color(0xFF59646D),
                              ),
                            ),
                    trailing:
                        m == _mode
                            ? const Icon(
                              Icons.check,
                              size: 16,
                              color: Color(0xFFE0A463),
                            )
                            : null,
                    onTap: () {
                      Navigator.of(ctx).pop();
                      if (!m.uiReady) {
                        _toast('${m.description}：下一版');
                        return;
                      }
                      setState(() => _mode = m);
                    },
                  ),
                const Divider(height: 1, color: Color(0xFF2A333B)),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                  child: Row(
                    children: <Widget>[
                      const Text(
                        '键盘版式',
                        style: TextStyle(
                          fontSize: 12,
                          color: Color(0xFF8B959D),
                        ),
                      ),
                      const SizedBox(width: 14),
                      for (final KeyLayout l in kKeyLayouts)
                        Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: GestureDetector(
                            onTap: () {
                              Navigator.of(ctx).pop();
                              setState(() => _layout = l);
                              _toast(l.description);
                            },
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 7,
                              ),
                              decoration: BoxDecoration(
                                color:
                                    l.id == _layout.id
                                        ? _accent.withValues(alpha: 0.18)
                                        : const Color(0xFF232B33),
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(
                                  color:
                                      l.id == _layout.id
                                          ? _accent
                                          : Colors.transparent,
                                  width: 0.8,
                                ),
                              ),
                              child: Text(
                                l.label,
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color:
                                      l.id == _layout.id
                                          ? _accent
                                          : const Color(0xFFB7C0C7),
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
    );
  }

  void _toggleSound() {
    setState(() {
      KeySound.enabled = !KeySound.enabled;
      _soundOn = KeySound.enabled;
    });
    if (KeySound.enabled) KeySound.tap();
  }

  void _cycleSoundPack() {
    final int i = KeySound.packs.indexOf(KeySound.pack);
    KeySound.pack = KeySound.packs[(i + 1) % KeySound.packs.length];
    setState(() => _soundOn = KeySound.enabled);
    KeySound.tap();
    _toast('按键音：${KeySound.packLabel}');
  }

  Future<void> _reconnect() async {
    final String addr =
        _lastAddress.isNotEmpty
            ? _lastAddress
            : (_devices.isNotEmpty ? (_devices.first['address'] ?? '') : '');
    if (addr.isEmpty) {
      _showPairing();
      return;
    }
    await _hid.connect(addr);
    await _loadDevices();
  }

  // ---------------- 左侧竖排按钮 ----------------

  Widget _buildRail(double s) {
    return SizedBox(
      width: 38 * s,
      child: Center(
        child: GestureDetector(
          onTap: () => setState(() => _padOpen = !_padOpen),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 150),
            width: 32 * s,
            height: 150 * s,
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: <Color>[Color(0xFF2C3844), Color(0xFF202B35)],
              ),
              borderRadius: BorderRadius.circular(15 * s),
              border: Border.all(
                color: _padOpen ? _accent : const Color(0x33FFFFFF),
                width: 1.2,
              ),
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: <Widget>[
                Container(
                  width: 8 * s,
                  height: 8 * s,
                  decoration: BoxDecoration(
                    color: _padOpen ? _accent : const Color(0xFF59646D),
                    shape: BoxShape.circle,
                  ),
                ),
                SizedBox(height: 10 * s),
                RotatedBox(
                  quarterTurns: 1,
                  child: Text(
                    _padOpen ? '收起' : '触控板',
                    style: TextStyle(
                      color: const Color(0xFFE5EAEE),
                      fontSize: 12 * s,
                      letterSpacing: 3,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ---------------- 键盘 ----------------

  Widget _buildBoard() {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints c) {
        const double platePad = 9;
        final double usableW = c.maxWidth - platePad * 2;
        final double usableH = c.maxHeight - platePad * 2;
        // 用键位实际包围盒兜底：_layout.cols/rows 若算错（右列/底行漏算），
        // 就会出现「右侧一列或最底一行被裁掉」。
        double spanX = 0;
        double spanY = 0;
        for (final KeyDef k in _layout.keys) {
          if (k.x + k.w > spanX) spanX = k.x + k.w;
          if (k.y + k.h > spanY) spanY = k.y + k.h;
        }
        final double cols = math.max(spanX, _layout.cols);
        final double rows = math.max(spanY, _layout.rows);
        // 留 1.5% 余量：宽度受限时板宽会正好等于可用宽，右侧圆角与阴影
        // 紧贴屏幕边缘，视觉上就像右边最后一列被裁掉了。
        final double u = math.min(usableW / cols, usableH / rows) * 0.985;
        final double boardW = u * cols + platePad * 2;
        final double boardH = u * rows + platePad * 2;
        final double gap = math.max(2.0, u * 0.055);
        debugPrint(
          'MoVoBoard box=${c.maxWidth.toStringAsFixed(1)}x${c.maxHeight.toStringAsFixed(1)} '
          'span=${spanX.toStringAsFixed(2)}x${spanY.toStringAsFixed(2)} '
          'cols=$cols rows=$rows u=${u.toStringAsFixed(2)} '
          'board=${boardW.toStringAsFixed(1)}x${boardH.toStringAsFixed(1)}',
        );
        // 双重保险：外框严格不超过可用约束，FittedBox 只负责在内部等比缩放。
        // 之前直接把 FittedBox 放在 Center 里，某些约束下板子会画到父级外面去
        // （右列「桌面/语音/静音/播放」被屏幕边缘切掉 1/4 键宽）。
        return Center(
          child: SizedBox(
            width: math.min(boardW, c.maxWidth),
            height: math.min(boardH, c.maxHeight),
            child: FittedBox(
              fit: BoxFit.contain,
              alignment: Alignment.center,
              child: SizedBox(
                width: boardW,
                height: boardH,
                child: Container(
                  decoration: BoxDecoration(
                    gradient: const LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: <Color>[_plateTop, _plateBottom],
                    ),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: _plateEdge, width: 1),
                    boxShadow: const <BoxShadow>[
                      BoxShadow(
                        color: Color(0x99000000),
                        offset: Offset(0, 8),
                        blurRadius: 18,
                      ),
                    ],
                  ),
                  padding: const EdgeInsets.all(platePad),
                  child: Stack(
                    children: <Widget>[
                      for (final KeyDef k in _layout.keys)
                        Positioned(
                          left: k.x * u + gap / 2,
                          top: k.y * u + gap / 2,
                          width: k.w * u - gap,
                          height: k.h * u - gap,
                          child: _keycap(k, u),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _keycap(KeyDef k, double u) {
    final bool pressed = identical(k, _pressedKey);
    final bool sticky = k.modifier != null && _sticky.contains(k.modifier);
    final bool caps = _state['caps'] == true;
    final bool shift =
        _sticky.contains(kModLShift) || _sticky.contains(kModRShift);

    Color top = _capTop;
    Color bottom = _capBottom;
    Color ink = _capInk;
    Color sub = _capSub;
    double lift = 1.0;
    if (k.visual == KeyVisual.fn) {
      top = _fnTop;
      bottom = _fnBottom;
      ink = _fnInk;
      sub = const Color(0x8CF1E6D6);
    } else if (k.visual == KeyVisual.accent) {
      top = _acTop;
      bottom = _acBottom;
      ink = _acInk;
      sub = const Color(0x99342619);
      lift = 1.03;
    }
    if (sticky || (k.local && _padOpen)) {
      top = const Color(0xFF8C6A3F);
      bottom = const Color(0xFF74542F);
      ink = const Color(0xFFF7EEDF);
    }

    // 字母键大小写：带 F 行版按设计稿恒为大写（像实体键帽印字），
    // 无 F 行版跟随 Shift / Caps 实时变化。
    String legend = k.label;
    final bool isLetter =
        k.label.length == 1 && RegExp('[a-zA-Z]').hasMatch(k.label);
    if (isLetter) {
      final bool upper = _layout.id == 'full' || caps || shift;
      legend = upper ? k.label.toUpperCase() : k.label.toLowerCase();
    }

    final String? fnLegend = _fnLatch ? fnLegendOf(k.label) : null;
    if (fnLegend != null) legend = fnLegend;

    final bool capsGlow = k.label == 'Caps Lock' && caps;
    final double fontSize = math.min(
      u * 0.34,
      (k.w * u) / (math.max(1, legend.length) * 0.62 + 1),
    );

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (TapDownDetails d) {
        debugPrint(
          'MoVoKey tap=${k.label} code=${k.action?.code} '
          'g=${d.globalPosition.dx.toStringAsFixed(0)},${d.globalPosition.dy.toStringAsFixed(0)} '
          'l=${d.localPosition.dx.toStringAsFixed(0)},${d.localPosition.dy.toStringAsFixed(0)}',
        );
        _onKeyDown(k);
      },
      onTapUp: (_) => _onKeyUp(k),
      onTapCancel: () => _onKeyUp(k),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 70),
        transform: Matrix4.translationValues(0, pressed ? 2.5 : 0, 0),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: <Color>[top, bottom],
          ),
          borderRadius: BorderRadius.circular(math.max(4.0, u * 0.16)),
          border: Border.all(
            color: capsGlow ? _accent : _capEdge,
            width: capsGlow ? 1.4 : 0.8,
          ),
          boxShadow:
              pressed
                  ? const <BoxShadow>[]
                  : <BoxShadow>[
                    BoxShadow(
                      color: const Color(0xBF1A120A),
                      offset: Offset(0, 3 * lift),
                      blurRadius: 0,
                    ),
                    BoxShadow(
                      color: const Color(0x59000000),
                      offset: Offset(0, 5 * lift),
                      blurRadius: 6,
                    ),
                  ],
        ),
        alignment: Alignment.center,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: <Widget>[
            if (k.sub.isNotEmpty && fnLegend == null)
              Text(
                k.sub,
                style: TextStyle(
                  color: sub,
                  fontSize: math.max(7.0, fontSize * 0.62),
                  height: 1,
                  fontWeight: FontWeight.w600,
                ),
              ),
            if (legend.isNotEmpty)
              Padding(
                padding: EdgeInsets.only(top: k.sub.isEmpty ? 0 : 2),
                child: Text(
                  legend,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: ink,
                    fontSize: math.max(8.0, fontSize),
                    height: 1,
                    fontWeight:
                        k.visual == KeyVisual.accent
                            ? FontWeight.w700
                            : FontWeight.w600,
                    letterSpacing: 0.1,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  // ---------------- 触控板 ----------------

  /// 触控板弹出面板（原型 `键盘1/2` 的 `.padpanel`）：
  /// 铺满整个键盘区，标题 + 状态 + 「返回键盘」在顶部，三键条在其下，
  /// 剩下全部留给触控面——之前只给 46% 宽的一条，滑动行程太短，指针根本走不动。
  Widget _buildPadPanel(double s) {
    return Container(
      padding: EdgeInsets.fromLTRB(12 * s, 10 * s, 12 * s, 8 * s),
      decoration: BoxDecoration(
        color: const Color(0xFF0F151B),
        borderRadius: BorderRadius.circular(12 * s),
        border: Border.all(color: const Color(0x33FFFFFF)),
        boxShadow: const <BoxShadow>[
          BoxShadow(
            color: Color(0xB3000000),
            offset: Offset(0, 10),
            blurRadius: 26,
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    '触控板',
                    style: TextStyle(
                      color: const Color(0xFFE8ECEF),
                      fontSize: 15 * s,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  SizedBox(height: 2 * s),
                  Text(
                    _padPointer
                        ? '单指滑 = 指针 · 轻点 = 左键'
                        : '滑动 = 方向键 · 三键 = 确认 / 主页 / 返回',
                    style: TextStyle(
                      color: const Color(0xFF828D97),
                      fontSize: 10 * s,
                    ),
                  ),
                ],
              ),
              const Spacer(),
              _padModeChip('指针', true, s),
              SizedBox(width: 5 * s),
              _padModeChip('方向键', false, s),
              SizedBox(width: 8 * s),
              GestureDetector(
                onTap: () => setState(() => _padOpen = false),
                child: Container(
                  height: 30 * s,
                  padding: EdgeInsets.symmetric(horizontal: 12 * s),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: const Color(0xFF243039),
                    borderRadius: BorderRadius.circular(15 * s),
                    border: Border.all(color: const Color(0x1FFFFFFF)),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text(
                        '×',
                        style: TextStyle(
                          color: const Color(0xFFDFE4E8),
                          fontSize: 13 * s,
                        ),
                      ),
                      SizedBox(width: 6 * s),
                      Text(
                        '返回键盘',
                        style: TextStyle(
                          color: const Color(0xFFDFE4E8),
                          fontSize: 11 * s,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          SizedBox(height: 8 * s),
          SizedBox(
            height: 34 * s,
            child: Row(
              children: <Widget>[
                _padButton('左键', 'ok', s),
                SizedBox(width: 6 * s),
                _padButton('中键', 'home', s),
                SizedBox(width: 6 * s),
                _padButton('右键', 'back', s),
              ],
            ),
          ),
          SizedBox(height: 8 * s),
          Expanded(child: _buildSurface(s)),
        ],
      ),
    );
  }

  Widget _padModeChip(String label, bool pointer, double s) {
    final bool on = _padPointer == pointer;
    return GestureDetector(
      onTap: () => setState(() {
        _padPointer = pointer;
        // 切回指针模式时把荧光点放回中心，免得它停在上次边缘位置让人以为没动
        if (pointer) _cursorPos = const Offset(0.5, 0.5);
      }),
      child: Container(
        padding: EdgeInsets.symmetric(horizontal: 8 * s, vertical: 3 * s),
        decoration: BoxDecoration(
          color: on ? _accent : const Color(0xFF2B353D),
          borderRadius: BorderRadius.circular(10 * s),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: on ? _acInk : const Color(0xFF9AA4AD),
            fontSize: 10 * s,
          ),
        ),
      ),
    );
  }

  Widget _padButton(String label, String role, double s) => Expanded(
    child: GestureDetector(
      onTap: () {
        KeySound.tap();
        _tapNav(role);
      },
      child: Container(
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: const Color(0xFF3B454E),
          borderRadius: BorderRadius.circular(5 * s),
        ),
        child: Text(
          label,
          style: TextStyle(color: const Color(0xFFCFD6DC), fontSize: 10 * s),
        ),
      ),
    ),
  );

  /// 压感 → 指针速度增益。设备不报压感（pressureMax - pressureMin 几乎为 0）时恒为 1。
  double _pressGain(double p, double pMin, double pMax) {
    if (pMax - pMin < 0.05) return 1.0;
    final double t = ((p - pMin) / (pMax - pMin)).clamp(0.0, 1.0).toDouble();
    return 0.55 + t * 1.45;
  }

  Widget _buildSurface(double s) => Container(
    decoration: BoxDecoration(
      color: const Color(0xFF10161C),
      border: Border.all(color: const Color(0x22FFFFFF)),
      borderRadius: BorderRadius.circular(8 * s),
    ),
    child: ClipRRect(
      borderRadius: BorderRadius.circular(8 * s),
      child: LayoutBuilder(
        builder: (BuildContext ctx, BoxConstraints c) {
          _padSize = Size(c.maxWidth, c.maxHeight);
          return Listener(
            behavior: HitTestBehavior.opaque,
            onPointerDown: _padDown,
            onPointerMove: _padMove,
            onPointerUp: _padUp,
            onPointerCancel: _padUp,
            child: Stack(
              fit: StackFit.expand,
              children: <Widget>[
                Center(
                  child: Text(
                    _padPointer ? '滑动移动指针' : '滑动控制方向',
                    style: TextStyle(
                      color: const Color(0xFF6E7A84),
                      fontSize: 10.5 * s,
                    ),
                  ),
                ),
                // 指针模式：荧光点常驻，跟着相对位移走（宿主不画光标，这里给本地反馈）；
                // 方向键模式：只有按住时的指尖光晕，避免两套指示混在一起。
                if (_padPointer)
                  _cursorDot(s, c)
                else if (_glowAt != null)
                  _glowDot(),
              ],
            ),
          );
        },
      ),
    ),
  );

  /// 常驻荧光点：位置用归一化坐标存，窗口尺寸变化（旋转/分屏）不会丢。
  Widget _cursorDot(double s, BoxConstraints c) {
    final double x = (_cursorPos.dx * c.maxWidth).clamp(0.0, c.maxWidth);
    final double y = (_cursorPos.dy * c.maxHeight).clamp(0.0, c.maxHeight);
    final bool pressed = _padButtons != 0;
    final double halo = (pressed ? 64.0 : 54.0) * s;
    final double core = 11 * s;
    return Positioned(
      left: x - halo / 2,
      top: y - halo / 2,
      child: IgnorePointer(
        child: SizedBox(
          width: halo,
          height: halo,
          child: Stack(
            alignment: Alignment.center,
            children: <Widget>[
              // 外层荧光晕
              Container(
                decoration: const BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(
                    colors: <Color>[
                      Color(0x884DFFC2),
                      Color(0x2E4DFFC2),
                      Color(0x004DFFC2),
                    ],
                  ),
                ),
              ),
              // 按下时加一圈脉冲环
              if (pressed)
                Container(
                  width: halo * 0.52,
                  height: halo * 0.52,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(color: const Color(0xCC4DFFC2), width: 1.4 * s),
                  ),
                ),
              Container(
                width: core,
                height: core,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: const Color(0xFFD8FFF0),
                  boxShadow: <BoxShadow>[
                    BoxShadow(
                      color: const Color(0xCC4DFFC2),
                      blurRadius: 12 * s,
                      spreadRadius: 3 * s,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _padDown(PointerDownEvent e) {
    _padPointers[e.pointer] = e.localPosition;
    _glowOff?.cancel();
    if (mounted) {
      setState(() {
        _glowAt = e.localPosition;
        _glowOn = true;
      });
    }
    if (!_padPointer) return;
    if (_padPointers.length == 1) {
      _padDownAt = DateTime.now();
      _padTravel = 0;
      _padWheeled = false;
      _holdTimer?.cancel();
      _holdTimer = Timer(const Duration(milliseconds: 380), () {
        if (!mounted || _padPointers.length > 1 || _padTravel >= 10) return;
        if (_padButtons != 0) return;
        _padButtons = kMouseLeft;
        _send(kReportMouse, mouseReport(buttons: _padButtons));
      });
    } else {
      _holdTimer?.cancel();
      _padWheeled = true;
    }
  }

  void _padMove(PointerMoveEvent e) {
    final Offset? prev = _padPointers[e.pointer];
    if (prev == null) return;
    _padPointers[e.pointer] = e.localPosition;
    final Offset d = e.localPosition - prev;
    _glowOff?.cancel();
    if (mounted) setState(() => _glowAt = e.localPosition);

    if (!_padPointer) {
      _dx += d.dx;
      _dy += d.dy;
      const double threshold = 22;
      if (_dx.abs() > threshold) {
        _tapNav(_dx > 0 ? 'right' : 'left');
        _dx = 0;
      }
      if (_dy.abs() > threshold) {
        _tapNav(_dy > 0 ? 'down' : 'up');
        _dy = 0;
      }
      return;
    }

    if (_padPointers.length > 1) {
      _wheelAcc -= d.dy / 26;
      final int w = _wheelAcc.truncate();
      if (w != 0) {
        _wheelAcc -= w;
        final int clamped = w > 4 ? 4 : (w < -4 ? -4 : w);
        _send(kReportMouse, mouseReport(buttons: _padButtons, wheel: clamped));
      }
      return;
    }

    _padTravel += d.distance;
    final double gain = _pressGain(e.pressure, e.pressureMin, e.pressureMax);
    _moveAccX += d.dx * gain;
    _moveAccY += d.dy * gain;
    // 荧光点只做视觉反馈：按板面像素归一化跟手移动，边到边钳住不越界。
    if (_padSize.width > 8 && _padSize.height > 8) {
      _cursorPos = Offset(
        (_cursorPos.dx + d.dx / _padSize.width).clamp(0.02, 0.98),
        (_cursorPos.dy + d.dy / _padSize.height).clamp(0.02, 0.98),
      );
    }
    _flushPadMove();
  }

  /// 把累积的亚像素位移凑成整数再发，避免碎报文把蓝牙带宽吃满。
  void _flushPadMove() {
    final int dx = _moveAccX.truncate();
    final int dy = _moveAccY.truncate();
    if (dx == 0 && dy == 0) return;
    _moveAccX -= dx;
    _moveAccY -= dy;
    _send(kReportMouse, mouseReport(buttons: _padButtons, dx: dx, dy: dy));
  }

  void _padUp(PointerEvent e) {
    _holdTimer?.cancel();
    final bool wasDragging = _padButtons != 0;
    final bool multi = _padPointers.length > 1;
    _padPointers.remove(e.pointer);
    if (_padPointer) {
      if (wasDragging) {
        _padButtons = 0;
        _send(kReportMouse, mouseReport());
      } else if (!multi &&
          !_padWheeled &&
          _padTravel < 9 &&
          DateTime.now().difference(_padDownAt) <
              const Duration(milliseconds: 340)) {
        _send(kReportMouse, mouseReport(buttons: kMouseLeft));
        _send(kReportMouse, mouseReport());
      }
    }
    _dx = 0;
    _dy = 0;
    _glowOff?.cancel();
    _glowOff = Timer(const Duration(milliseconds: 200), () {
      if (mounted) setState(() => _glowOn = false);
    });
  }

  Widget _glowDot() {
    final Offset? p = _glowAt;
    if (p == null) return const SizedBox.shrink();
    return Positioned(
      left: p.dx - 26,
      top: p.dy - 26,
      child: IgnorePointer(
        child: AnimatedOpacity(
          opacity: _glowOn ? 1 : 0,
          duration: const Duration(milliseconds: 160),
          child: Container(
            width: 52,
            height: 52,
            alignment: Alignment.center,
            decoration: const BoxDecoration(
              shape: BoxShape.circle,
              gradient: RadialGradient(
                colors: <Color>[
                  Color(0x77E0A463),
                  Color(0x22E0A463),
                  Color(0x00E0A463),
                ],
              ),
            ),
            child: Container(
              width: 10,
              height: 10,
              decoration: const BoxDecoration(
                color: Color(0xFFF4CE96),
                shape: BoxShape.circle,
                boxShadow: <BoxShadow>[
                  BoxShadow(
                    color: Color(0x99E0A463),
                    blurRadius: 10,
                    spreadRadius: 2,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  // ---------------- 配对 / 调试 ----------------

  void _showPairing() {
    if (_addrCtrl.text.isEmpty && _lastAddress.isNotEmpty) {
      _addrCtrl.text = _lastAddress;
    }
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF1B2229),
      isScrollControlled: true,
      builder:
          (BuildContext ctx) => SafeArea(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.of(ctx).size.height * 0.72,
              ),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    const Text(
                      '蓝牙配对',
                      style: TextStyle(color: Colors.white, fontSize: 15),
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      '电视上若显示已配对但没反应：两端都「忘记此设备」，再从这里重新连一次（主机会缓存旧 SDP）。',
                      style: TextStyle(color: Color(0xFF9AA4AD), fontSize: 12),
                    ),
                    const SizedBox(height: 12),
                    if (_devices.isEmpty)
                      const Text(
                        '没有已配对设备，请先到系统蓝牙设置里配对。',
                        style: TextStyle(
                          color: Color(0xFF9AA4AD),
                          fontSize: 12,
                        ),
                      )
                    else
                      Flexible(
                        child: ListView(
                          shrinkWrap: true,
                          children: <Widget>[
                            for (final Map<String, String> d in _devices)
                              ListTile(
                                dense: true,
                                title: Text(
                                  d['name'] ?? '',
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 13,
                                  ),
                                ),
                                subtitle: Text(
                                  d['address'] ?? '',
                                  style: const TextStyle(
                                    color: Color(0xFF7C858E),
                                    fontSize: 11,
                                  ),
                                ),
                                onTap: () async {
                                  Navigator.of(ctx).pop();
                                  _lastAddress = d['address'] ?? '';
                                  await _hid.connect(_lastAddress);
                                  await _loadDevices();
                                },
                              ),
                          ],
                        ),
                      ),
                    const SizedBox(height: 8),
                    Row(
                      children: <Widget>[
                        Expanded(
                          child: TextField(
                            controller: _addrCtrl,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 12,
                            ),
                            decoration: const InputDecoration(
                              isDense: true,
                              hintText: '主机 MAC（列表里没有时可手填）',
                              hintStyle: TextStyle(
                                color: Color(0xFF6E7A84),
                                fontSize: 12,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        TextButton(
                          onPressed: () async {
                            final String a =
                                _addrCtrl.text.trim().toUpperCase();
                            if (a.isEmpty) return;
                            Navigator.of(ctx).pop();
                            _lastAddress = a;
                            await _hid.connect(a);
                            await _loadDevices();
                          },
                          child: const Text('直连'),
                        ),
                      ],
                    ),
                    OutlinedButton(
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
          ),
    );
  }

  /// 长按设备 chip：报文 / 状态 / 导航逻辑切换（现场排障用，不占主界面）。
  void _showDebug() {
    final String st = _state['state']?.toString() ?? 'idle';
    showDialog<void>(
      context: context,
      builder:
          (BuildContext ctx) => AlertDialog(
            backgroundColor: const Color(0xFF1B2229),
            title: const Text('连接诊断', style: TextStyle(fontSize: 15)),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  '状态：$st',
                  style: const TextStyle(
                    fontSize: 12,
                    color: Color(0xFF9AA4AD),
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  _lastReport.isEmpty ? '报文：等待按键' : '报文：$_lastReport',
                  style: const TextStyle(
                    fontSize: 11,
                    fontFamily: 'monospace',
                    color: Color(0xFF7C858E),
                  ),
                ),
                const SizedBox(height: 12),
                const Text(
                  '导航键报文逻辑',
                  style: TextStyle(fontSize: 12, color: Color(0xFF9AA4AD)),
                ),
                const SizedBox(height: 4),
                Wrap(
                  spacing: 8,
                  children: <Widget>[
                    for (final NavScheme s in kNavSchemes)
                      ChoiceChip(
                        label: Text(
                          s.label,
                          style: const TextStyle(fontSize: 11),
                        ),
                        selected: _nav.id == s.id,
                        onSelected: (_) {
                          setState(() => _nav = s);
                          Navigator.of(ctx).pop();
                        },
                      ),
                  ],
                ),
              ],
            ),
            actions: <Widget>[
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: const Text('关闭'),
              ),
            ],
          ),
    );
  }
}
