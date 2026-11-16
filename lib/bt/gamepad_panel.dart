import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/pad_bridge.dart';
import 'gamepad_form.dart';
import 'hid_codes.dart';
import 'hid_protocol.dart';

/// 游戏手柄模式（Report 4 / Generic Desktop · Gamepad）。
///
/// 界面照 Bluke（`ui/GamepadView.kt`，AGPL-3.0）1:1 复刻：同一套三列版面、
/// 圆盘键的三层画法（凹槽 / 盘体 / 斜面高光）、十字键的 3D 倾斜、摇杆的
/// 凹陷行程，以及原版那套「拖动 + 双指缩放」的 Edit Layout 模式。
/// **控制代码不复制**：报文编码全部在 hid_protocol.dart（gamepadReport），
/// 原生描述符 gamepadCollection（Report ID 4）与之配套，按键/摇杆/十字键
/// 实时发 Report 4；宿主缓存过旧描述符（如坚果 H70）需删除配对重连。
///
/// 位索引沿用 Bluke 的 UI 位定义：
///   0 A / 1 B / 2 X / 3 Y / 4 LB / 5 RB / 6 LT / 7 RT / 8 View / 9 Menu
///   10 L3 / 11 R3 / 16 Guide / 17 Share / 18 Touchpad

// ---- UI 位索引 ----
const int kPadA = 0;
const int kPadB = 1;
const int kPadX = 2;
const int kPadY = 3;
const int kPadLb = 4;
const int kPadRb = 5;
const int kPadLt = 6;
const int kPadRt = 7;
const int kPadView = 8;
const int kPadMenu = 9;
const int kPadL3 = 10;
const int kPadR3 = 11;
const int kPadGuide = 16;
const int kPadShare = 17;
const int kPadTouchpad = 18;

/// D-pad 输出模式：同一份描述符，只换报文里 D-pad 的编码方式。
/// 这三档就是 Bluke 的 Native / Android / Web，切换不需要重配蓝牙。
enum GamepadDpadMode {
  native('Native', '标准 HID hat · Windows / Linux / 模拟器'),
  android('Android', 'Android 游戏 · Z/Rz 右摇杆 + Android 键位'),
  web('Web', '浏览器游戏 · D-pad 走 Button 12–15');

  const GamepadDpadMode(this.label, this.description);
  final String label;
  final String description;

  GamepadDpadMode next() {
    // Web 档入口已隐藏（2026-11-16 用户决策：浏览器游戏场景未用到；
    // 枚举与编码逻辑保留，需要时把 web 加回 [visible] 即可）。
    // 历史状态/档案重放落在已隐藏的 web 档时，下一次点击直接回到 native。
    if (!visible.contains(this)) return GamepadDpadMode.native;
    return visible[(visible.indexOf(this) + 1) % visible.length];
  }

  /// 顶栏 Mode chip 可循环的档位（Web 已隐藏，见 [next] 注释）。
  static const List<GamepadDpadMode> visible = <GamepadDpadMode>[
    GamepadDpadMode.native,
    GamepadDpadMode.android,
  ];
}

// ---- 配色（全部取自原版）----
const Color _casing = Color(0xFF28282A); // 外壳
const Color _well = Color(0xFF1B1B1C); // 键位凹槽
const Color _disk = Color(0xFF333336); // 圆盘键面
const Color _bezel = Color(0xFF1F1F21); // 盘体侧边
const Color _ink = Color(0xFFE7EBEF);
// 编辑框颜色 = 原版 MaterialTheme.colorScheme.primary（M3 深色主题的淡紫罗兰）
const Color _accent = Color(0xFFD0BCFF);

/// 单个按键定义：文案 + 报文字位 + 面键符号色。
class _Btn {
  const _Btn(this.label, this.bit, [this.color]);
  final String label;
  final int bit;
  final Color? color;
}

/// 一台「主机」的键位表与版面取向，对应原版 CONSOLES。
class _Console {
  const _Console({
    required this.id,
    required this.name,
    required this.faceTop,
    required this.faceRight,
    required this.faceBottom,
    required this.faceLeft,
    required this.lb,
    required this.rb,
    required this.lt,
    required this.rt,
    required this.select,
    required this.start,
    required this.guide,
    required this.leftStickAboveDpad,
    required this.hasTouchpad,
  });

  final String id;
  final String name;
  final _Btn faceTop;
  final _Btn faceRight;
  final _Btn faceBottom;
  final _Btn faceLeft;
  final _Btn lb;
  final _Btn rb;
  final _Btn lt;
  final _Btn rt;
  final _Btn select;
  final _Btn start;
  final _Btn guide;
  final bool leftStickAboveDpad;
  final bool hasTouchpad;
}

const List<_Console> _consoles = <_Console>[
  _Console(
    id: 'xbox_series',
    name: 'Xbox Series',
    faceTop: _Btn('Y', kPadY, Color(0xFFFFCA28)),
    faceRight: _Btn('B', kPadB, Color(0xFFEF5350)),
    faceBottom: _Btn('A', kPadA, Color(0xFF66BB6A)),
    faceLeft: _Btn('X', kPadX, Color(0xFF42A5F5)),
    lb: _Btn('LB', kPadLb),
    rb: _Btn('RB', kPadRb),
    lt: _Btn('LT', kPadLt),
    rt: _Btn('RT', kPadRt),
    select: _Btn('VIEW', kPadView),
    start: _Btn('MENU', kPadMenu),
    guide: _Btn('XBOX', kPadGuide, Color(0xFF2E7D32)),
    leftStickAboveDpad: true,
    hasTouchpad: false,
  ),
  _Console(
    id: 'playstation_5',
    name: 'PlayStation 5',
    faceTop: _Btn('△', kPadY, Color(0xFF4DB6AC)),
    faceRight: _Btn('◯', kPadB, Color(0xFFEF5350)),
    faceBottom: _Btn('✕', kPadA, Color(0xFF5C6BC0)),
    faceLeft: _Btn('☐', kPadX, Color(0xFFEC407A)),
    lb: _Btn('L1', kPadLb),
    rb: _Btn('R1', kPadRb),
    lt: _Btn('L2', kPadLt),
    rt: _Btn('R2', kPadRt),
    select: _Btn('CREATE', kPadView),
    start: _Btn('OPTIONS', kPadMenu),
    guide: _Btn('PS', kPadGuide, Color(0xFF1565C0)),
    leftStickAboveDpad: false,
    hasTouchpad: true,
  ),
];

/// 单个控件的编辑变换：位移（设计单位）+ 缩放。
class _Xf {
  _Xf([this.dx = 0, this.dy = 0]);
  double dx;
  double dy;
  double scale = 1;
}

/// 手柄的共享 UI 状态：设置项在键盘页顶栏（照 Bluke 的单行排法），
/// 面板本体只负责画控件，两边读同一份状态。
class GamepadController extends ChangeNotifier {
  int _consoleIndex = 0;
  bool _editOn = false;
  bool _vibOn = true;
  final Map<String, Map<String, _Xf>> _layouts = <String, Map<String, _Xf>>{};

  /// 手柄形态预设（1.30.0-③）：游戏手柄 / 飞行手柄。
  /// 只换键位映射与轴分配（见 [GamepadForm]），Report 4 结构不变。
  GamepadForm _form = GamepadForm.gamepad;

  GamepadController() {
    _loadForm();
  }

  GamepadForm get form => _form;

  Future<void> _loadForm() async {
    try {
      final SharedPreferences sp = await SharedPreferences.getInstance();
      final String v = sp.getString('gamepad_form') ?? '';
      if (v == 'flight') _form = GamepadForm.flight;
    } catch (_) {}
    // 形态同步进桥接单例：pad_state 报文带 form 字段，PC 端按形态路由轴位。
    PadBridge.I.form = _form == GamepadForm.flight ? 'flight' : 'gamepad';
    notifyListeners();
  }

  Future<void> setForm(GamepadForm f) async {
    if (f == _form) return;
    _form = f;
    PadBridge.I.form = f == GamepadForm.flight ? 'flight' : 'gamepad';
    try {
      final SharedPreferences sp = await SharedPreferences.getInstance();
      await sp.setString(
          'gamepad_form', f == GamepadForm.flight ? 'flight' : 'gamepad');
    } catch (_) {}
    notifyListeners();
  }

  _Console get _cfg => _consoles[_consoleIndex];
  String get consoleName => _cfg.name;
  bool get edit => _editOn;
  bool get vibration => _vibOn;

  void toggleEdit() {
    _editOn = !_editOn;
    notifyListeners();
  }

  void toggleVibration() {
    _vibOn = !_vibOn;
    notifyListeners();
  }

  void cycleConsole() {
    _consoleIndex = (_consoleIndex + 1) % _consoles.length;
    notifyListeners();
  }

  Map<String, _Xf> _layout(String id) =>
      _layouts.putIfAbsent(id, () => _seed(id));

  /// 原版每台主机的默认偏移（Xbox 十字键右下、PS 十字键左上）。
  Map<String, _Xf> _seed(String id) {
    if (id == 'playstation_5') {
      return <String, _Xf>{
        'dpad': _Xf(-24, 0),
        'left_stick': _Xf(45, 20),
        'right_stick': _Xf(-45, 20),
      };
    }
    return <String, _Xf>{
      'dpad': _Xf(32, 20),
      'right_stick': _Xf(-45, 20),
    };
  }

  _Xf _xf(String key) => _layout(_cfg.id).putIfAbsent(key, () => _Xf());

  /// 是否动过布局（顶栏据此决定要不要出 Reset Defaults）。
  bool get modified {
    final Map<String, _Xf> seed = _seed(_cfg.id);
    final Map<String, _Xf> cur = _layout(_cfg.id);
    final Set<String> keys = <String>{...seed.keys, ...cur.keys};
    for (final String key in keys) {
      final _Xf a = seed[key] ?? _Xf();
      final _Xf b = cur[key] ?? _Xf();
      if ((a.dx - b.dx).abs() > 0.5 ||
          (a.dy - b.dy).abs() > 0.5 ||
          (a.scale - b.scale).abs() > 0.01) {
        return true;
      }
    }
    return false;
  }

  void resetLayout() {
    _layouts[_cfg.id] = _seed(_cfg.id);
    notifyListeners();
  }

  /// 拖动/缩放后的落点，统一从这里通知，顶栏的 Reset 也跟着亮。
  void touch() => notifyListeners();
}

class GamepadPanel extends StatefulWidget {
  const GamepadPanel({
    super.key,
    required this.scale,
    required this.controller,
    this.deviceName = '',
    this.dpadMode = GamepadDpadMode.native,
    this.onSend,
  });

  /// 外层给的基准缩放（按屏宽算出来的），只用于圆角这类外壳装饰。
  final double scale;
  final GamepadController controller;
  final String deviceName;

  /// D-pad 输出档位（顶栏 Mode chip 切换），只影响报文编码，不改描述符。
  final GamepadDpadMode dpadMode;

  /// 报文出口：接 bt_keyboard_screen 的 _send（Report 4 透传到原生 sendReport）。
  /// 为 null 时退回「只做本地视觉反馈」。
  final void Function(int reportId, List<int> bytes)? onSend;

  @override
  State<GamepadPanel> createState() => _GamepadPanelState();
}

class _GamepadPanelState extends State<GamepadPanel> {
  /// 位掩码：肩键/扳机/中键/Guide/L3/R3 + 面键（报文用，UI 位索引）。
  int _mask = 0;
  int _dpad = 0;
  double _lx = 0;
  double _ly = 0;
  double _rx = 0;
  double _ry = 0;

  /// 摇杆归一化行程（-1..1），与视觉位移 [_lx] 等分开：视觉封顶 22、
  /// 输入行程 32，超过行程后方向保持、幅度饱和到 1。
  double _lxN = 0;
  double _lyN = 0;
  double _rxN = 0;
  double _ryN = 0;
  bool _l3Held = false;
  bool _r3Held = false;

  /// 摇杆拖动报文的最小间隔（约一帧）。视觉位移仍每帧更新，只有发报文被节流。
  static const int _kStickThrottleMs = 16;
  DateTime _lastStickSendAt = DateTime.fromMillisecondsSinceEpoch(0);
  Timer? _stickSendTimer;

  /// 面键多指区：原版按「接近半径」判定，拇指压两键也能同时命中。
  final Map<int, Offset> _facePointers = <int, Offset>{};
  final Set<int> _faceActive = <int>{};

  /// 编辑态手势起点，仅用于把「累计缩放」换算成绝对值。
  double _scaleBase = 1;

  GamepadController get _c => widget.controller;

  bool _isDown(int bit) => (_mask & (1 << bit)) != 0;

  /// 把当前手柄状态发成 Report 4。所有交互（按键/摇杆/十字键）都汇到这里。
  void _sendState() {
    final void Function(int, List<int>)? cb = widget.onSend;
    if (cb == null) return;
    // 飞行手柄形态（1.30.0-③）：LX=副翼 / LY=俯仰 / RX=方向舵不变；
    // 右摇杆 Y 变油门——轴槽 3 照发（旧 PC 端当右摇杆 Y）、轴槽 4 由
    // throttle 参数写 Z/Rz（新 PC 端映射右扳机）。Report 4 结构不变。
    final bool flight = _c.form == GamepadForm.flight;
    cb(
      kReportGamepad,
      gamepadReport(
        buttonMask: _mask,
        dpadMask: _dpad,
        leftX: _lxN,
        leftY: _lyN,
        rightX: _rxN,
        rightY: _ryN,
        dpadMode: widget.dpadMode.index,
        throttle: flight ? (_ryN + 1) / 2 : null,
      ),
    );
  }

  /// 回中报文：摇杆抬起 / 面板退出时发，避免主机认为按键一直按着。
  void _sendNeutral() {
    final void Function(int, List<int>)? cb = widget.onSend;
    if (cb == null) return;
    cb(kReportGamepad, gamepadReport(dpadMode: widget.dpadMode.index));
  }

  /// 摇杆 onPanUpdate 的报文节流：>= 16ms 才发一帧 14B 报文。
  /// 被跳过的帧不丢终态 —— 只保留一个尾部 timer，回调里读的是摇杆最新的
  /// 归一化值（_lxN/_lyN/_rxN/_ryN），拖到最后一次位移一定会补发出去。
  /// 按键按下/抬起、十字键、L3/R3、回中都不走这里，保持零延迟。
  void _sendStickThrottled() {
    final DateTime now = DateTime.now();
    final int elapsed = now.difference(_lastStickSendAt).inMilliseconds;
    if (elapsed >= _kStickThrottleMs) {
      _stickSendTimer?.cancel();
      _stickSendTimer = null;
      _lastStickSendAt = now;
      _sendState();
      return;
    }
    if (_stickSendTimer != null) return;
    _stickSendTimer = Timer(
      Duration(milliseconds: _kStickThrottleMs - elapsed),
      () {
        _stickSendTimer = null;
        _lastStickSendAt = DateTime.now();
        _sendState();
      },
    );
  }

  void _press(int bit) {
    setState(() => _mask |= 1 << bit);
    if (_c.vibration) HapticFeedback.lightImpact();
    _sendState();
  }

  void _release(int bit) {
    setState(() => _mask &= ~(1 << bit));
    _sendState();
  }

  @override
  void dispose() {
    // 先掐掉待补发的尾部报文，再发回中，避免 dispose 之后又冒出一帧旧状态。
    _stickSendTimer?.cancel();
    _stickSendTimer = null;
    // 离开手柄模式时补一帧全 0 报文，别让主机的按键/摇杆停在最后状态。
    _mask = 0;
    _dpad = 0;
    _lxN = _lyN = _rxN = _ryN = 0;
    _sendNeutral();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _c,
      builder: (BuildContext ctx, Widget? _) {
        return LayoutBuilder(
          builder: (BuildContext ctx2, BoxConstraints cs) {
            // 原版主体高度 276（38 + 108 + 16 + 114）；屏够高就 1:1，不够等比收。
            final double k =
                math.min(1.0, (cs.maxHeight - 2) / 276).clamp(0.62, 1.0);
            return Container(
              decoration: BoxDecoration(
                color: _casing,
                borderRadius: BorderRadius.circular(12 * widget.scale),
              ),
              padding: EdgeInsets.symmetric(horizontal: 8 * k, vertical: 2 * k),
              child: _body(k),
            );
          },
        );
      },
    );
  }

  Widget _body(double k) {
    final _Console c = _c._cfg;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: 8 * k),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Expanded(
            flex: 3,
            child: c.leftStickAboveDpad ? _xboxLeft(k) : _psLeft(k),
          ),
          Expanded(flex: 4, child: _centerColumn(k)),
          Expanded(flex: 3, child: _rightColumn(k)),
        ],
      ),
    );
  }

  /// Xbox：左列「左摇杆在上、十字键在下」。
  Widget _xboxLeft(double k) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        SizedBox(height: 28 * k),
        _editWrap(k, 'left_stick', _stick(k, 'L', true)),
        SizedBox(height: 8 * k),
        _editWrap(k, 'dpad', _dpadView(k)),
      ],
    );
  }

  /// PS：左列「十字键在上、左摇杆在下」，对称布局。
  Widget _psLeft(double k) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        SizedBox(height: 26 * k),
        _editWrap(k, 'dpad', _dpadView(k)),
        SizedBox(height: 16 * k),
        _editWrap(k, 'left_stick', _stick(k, 'L', true)),
      ],
    );
  }

  Widget _centerColumn(double k) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        SizedBox(height: (_c._cfg.leftStickAboveDpad ? 14 : 16) * k),
        FractionallySizedBox(
          widthFactor: 0.95,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: <Widget>[
              Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  _editWrap(k, 'left_trigger', _trigger(k, _c._cfg.lt, true)),
                  SizedBox(height: 4 * k),
                  _editWrap(k, 'left_bumper', _bumper(k, _c._cfg.lb, true)),
                ],
              ),
              Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  _editWrap(k, 'right_trigger', _trigger(k, _c._cfg.rt, false)),
                  SizedBox(height: 4 * k),
                  _editWrap(k, 'right_bumper', _bumper(k, _c._cfg.rb, false)),
                ],
              ),
            ],
          ),
        ),
        SizedBox(height: (_c._cfg.leftStickAboveDpad ? 12 : 14) * k),
        _editWrap(k, 'guide', _guide(k)),
        // PS5 风格面板补 bit18 Touchpad 按键。放在 Guide 与中键行之间：
        // 中心列原本比左右两列矮，插入后仍不超过左列总高，不会顶破外壳。
        if (_c._cfg.hasTouchpad) ...<Widget>[
          SizedBox(height: 8 * k),
          _editWrap(k, 'touchpad', _touchpadBtn(k)),
        ],
        SizedBox(height: 12 * k),
        FractionallySizedBox(
          widthFactor: 0.75,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: <Widget>[
              _editWrap(k, 'select', _centerBtn(k, _c._cfg.select)),
              _editWrap(
                k,
                'share',
                _centerBtn(k, const _Btn('SHARE', kPadShare)),
              ),
              _editWrap(k, 'start', _centerBtn(k, _c._cfg.start)),
            ],
          ),
        ),
      ],
    );
  }

  Widget _rightColumn(double k) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        SizedBox(height: 16 * k),
        _editWrap(k, 'face_buttons', _diamond(k)),
        SizedBox(height: 6 * k),
        _editWrap(k, 'right_stick', _stick(k, 'R', false)),
        SizedBox(height: 12 * k),
      ],
    );
  }

  // ───────────────────────── 编辑模式包装 ─────────────────────────

  /// 原版 `EditableComponentWrapper`：非编辑态完全透明；
  /// 编辑态加一圈描边拦截手势（拖动移动 / 双指缩放），
  /// 右下角再挂一个 22dp 的缩放手柄。
  Widget _editWrap(double k, String key, Widget child) {
    final _Xf xf = _c._xf(key);
    Widget core = child;

    if (_c.edit) {
      core = Stack(
        clipBehavior: Clip.none,
        children: <Widget>[
          child,
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onScaleStart: (_) => _scaleBase = xf.scale,
              onScaleUpdate: (ScaleUpdateDetails d) {
                setState(() {
                  xf.dx += d.focalPointDelta.dx / k;
                  xf.dy += d.focalPointDelta.dy / k;
                  xf.scale = (_scaleBase * d.scale).clamp(0.6, 1.8);
                });
              },
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: _accent.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(8 * k),
                    border: Border.all(
                      color: _accent.withValues(alpha: 0.8),
                      width: 1.2 * k,
                    ),
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            right: -6 * k,
            bottom: -6 * k,
            child: GestureDetector(
              onPanUpdate: (DragUpdateDetails d) => setState(() {
                xf.scale =
                    (xf.scale + (d.delta.dx + d.delta.dy) / 150).clamp(0.6, 1.8);
              }),
              child: Container(
                width: 22 * k,
                height: 22 * k,
                alignment: Alignment.center,
                decoration: const BoxDecoration(
                  color: _accent,
                  shape: BoxShape.circle,
                ),
                child:
                    Icon(Icons.open_in_full, size: 11 * k, color: Colors.white),
              ),
            ),
          ),
        ],
      );
    }

    return Transform.translate(
      offset: Offset(xf.dx * k, xf.dy * k),
      child: Transform.scale(scale: xf.scale, child: core),
    );
  }

  // ───────────────────────── 肩键 / 扳机 ─────────────────────────

  Widget _trigger(double k, _Btn b, bool isLeft) {
    final bool p = _isDown(b.bit);
    final BorderRadius outer = BorderRadius.only(
      topLeft: Radius.circular((isLeft ? 10 : 6) * k),
      topRight: Radius.circular((isLeft ? 6 : 10) * k),
      bottomLeft: Radius.circular((isLeft ? 14 : 8) * k),
      bottomRight: Radius.circular((isLeft ? 8 : 14) * k),
    );
    final BorderRadius inner = BorderRadius.only(
      topLeft: Radius.circular((isLeft ? 8 : 4) * k),
      topRight: Radius.circular((isLeft ? 4 : 8) * k),
      bottomLeft: Radius.circular((isLeft ? 12 : 6) * k),
      bottomRight: Radius.circular((isLeft ? 6 : 12) * k),
    );
    return _touch(
      b.bit,
      SizedBox(
        width: 120 * k,
        height: 48 * k,
        child: Container(
          decoration: BoxDecoration(
            color: _well,
            borderRadius: outer,
            border: Border.all(
              color: Colors.black.withValues(alpha: 0.5),
              width: 1.2 * k,
            ),
          ),
          padding: EdgeInsets.all(2 * k),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 80),
            decoration: BoxDecoration(
              borderRadius: inner,
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: p
                    ? const <Color>[Color(0xFF202022), Color(0xFF19191B)]
                    : const <Color>[Color(0xFF38383B), Color(0xFF2D2D30)],
              ),
              border: Border.all(
                color: Colors.white.withValues(alpha: 0.15),
                width: 0.8 * k,
              ),
            ),
            alignment: Alignment.center,
            child: Text(
              b.label,
              style: TextStyle(
                fontSize: 10 * k,
                fontWeight: FontWeight.bold,
                color: Colors.white.withValues(alpha: 0.85),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _bumper(double k, _Btn b, bool isLeft) {
    final bool p = _isDown(b.bit);
    final BorderRadius outer = BorderRadius.only(
      topLeft: Radius.circular((isLeft ? 14 : 6) * k),
      topRight: Radius.circular((isLeft ? 6 : 14) * k),
      bottomLeft: Radius.circular((isLeft ? 6 : 10) * k),
      bottomRight: Radius.circular((isLeft ? 10 : 6) * k),
    );
    final BorderRadius inner = BorderRadius.only(
      topLeft: Radius.circular((isLeft ? 12 : 4) * k),
      topRight: Radius.circular((isLeft ? 4 : 12) * k),
      bottomLeft: Radius.circular((isLeft ? 4 : 8) * k),
      bottomRight: Radius.circular((isLeft ? 8 : 4) * k),
    );
    return _touch(
      b.bit,
      SizedBox(
        width: 120 * k,
        height: 34 * k,
        child: Container(
          decoration: BoxDecoration(
            color: _well,
            borderRadius: outer,
            border: Border.all(
              color: Colors.black.withValues(alpha: 0.5),
              width: 1.2 * k,
            ),
          ),
          padding: EdgeInsets.all(2 * k),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 70),
            decoration: BoxDecoration(
              borderRadius: inner,
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: p
                    ? const <Color>[Color(0xFF202022), Color(0xFF19191B)]
                    : const <Color>[Color(0xFF38383B), Color(0xFF2D2D30)],
              ),
              border: Border.all(
                color: Colors.white.withValues(alpha: 0.15),
                width: 0.8 * k,
              ),
            ),
            alignment: Alignment.center,
            child: Text(
              b.label,
              style: TextStyle(
                fontSize: 10 * k,
                fontWeight: FontWeight.bold,
                color: Colors.white.withValues(alpha: 0.85),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 按下即亮、抬手即灭的通用包装（只做视觉，不发报文）。
  Widget _touch(int bit, Widget child) {
    return Listener(
      onPointerDown: (_) => _press(bit),
      onPointerUp: (_) => _release(bit),
      onPointerCancel: (_) => _release(bit),
      child: child,
    );
  }

  // ───────────────────────── 面键四键 ─────────────────────────

  Widget _faceButton(double k, _Btn b, bool pressed) {
    final bool ps = _c._cfg.id == 'playstation_5';
    return SizedBox(
      width: 48 * k,
      height: 48 * k,
      child: Stack(
        alignment: Alignment.center,
        children: <Widget>[
          // 1. 凹槽
          Container(
            decoration: BoxDecoration(
              color: _well,
              shape: BoxShape.circle,
              border: Border.all(
                color: Colors.black.withValues(alpha: 0.25),
                width: 0.8 * k,
              ),
            ),
          ),
          // 2. 盘体 + 符号
          AnimatedContainer(
            duration: const Duration(milliseconds: 65),
            width: 45 * k,
            height: 45 * k,
            transform: Matrix4.translationValues(0, pressed ? 0.6 * k : 0, 0),
            transformAlignment: Alignment.center,
            child: ClipOval(
              child: CustomPaint(
                painter: _DiskPainter(pressed: pressed, k: k, edge: 1.8),
                child: Center(
                  child: ps
                      ? CustomPaint(
                          size: Size(24 * k, 24 * k),
                          painter: _SymbolPainter(b.label, b.color ?? _ink, k),
                        )
                      : Text(
                          b.label,
                          style: TextStyle(
                            fontSize: 18 * k,
                            height: 1,
                            fontWeight: FontWeight.w900,
                            color: b.color ?? _ink,
                          ),
                        ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 面键菱形：按「接近半径」收多指，拇指压两键也能同时命中。
  Widget _diamond(double k) {
    final double sp = 40 * k;
    final double center = 67 * k;
    final double radius = 35 * k;

    void recompute() {
      final Set<int> next = <int>{};
      final List<MapEntry<int, Offset>> centers = <MapEntry<int, Offset>>[
        MapEntry<int, Offset>(_c._cfg.faceTop.bit, Offset(center, center - sp)),
        MapEntry<int, Offset>(_c._cfg.faceRight.bit, Offset(center + sp, center)),
        MapEntry<int, Offset>(_c._cfg.faceBottom.bit, Offset(center, center + sp)),
        MapEntry<int, Offset>(_c._cfg.faceLeft.bit, Offset(center - sp, center)),
      ];
      for (final Offset p in _facePointers.values) {
        for (final MapEntry<int, Offset> e in centers) {
          if ((p - e.value).distance <= radius) next.add(e.key);
        }
      }
      if (next.length == _faceActive.length && next.containsAll(_faceActive)) {
        return;
      }
      setState(() {
        _faceActive
          ..clear()
          ..addAll(next);
        // 面键按下状态同步进报文位图：接近半径命中即按下。
        for (final MapEntry<int, Offset> e in centers) {
          final int bit = e.key;
          if (next.contains(bit)) {
            _mask |= 1 << bit;
          } else {
            _mask &= ~(1 << bit);
          }
        }
      });
      _sendState();
    }

    bool isOn(int bit) => _isDown(bit);

    return SizedBox(
      width: 134 * k,
      height: 134 * k,
      child: Listener(
        onPointerDown: (PointerDownEvent e) {
          _facePointers[e.pointer] = e.localPosition;
          recompute();
        },
        onPointerMove: (PointerMoveEvent e) {
          _facePointers[e.pointer] = e.localPosition;
          recompute();
        },
        onPointerUp: (PointerUpEvent e) {
          _facePointers.remove(e.pointer);
          recompute();
        },
        onPointerCancel: (PointerCancelEvent e) {
          _facePointers.remove(e.pointer);
          recompute();
        },
        child: Stack(
          alignment: Alignment.center,
          children: <Widget>[
            Transform.translate(
              offset: Offset(0, -sp),
              child: _faceButton(k, _c._cfg.faceTop, isOn(_c._cfg.faceTop.bit)),
            ),
            Transform.translate(
              offset: Offset(sp, 0),
              child: _faceButton(k, _c._cfg.faceRight, isOn(_c._cfg.faceRight.bit)),
            ),
            Transform.translate(
              offset: Offset(0, sp),
              child: _faceButton(k, _c._cfg.faceBottom, isOn(_c._cfg.faceBottom.bit)),
            ),
            Transform.translate(
              offset: Offset(-sp, 0),
              child: _faceButton(k, _c._cfg.faceLeft, isOn(_c._cfg.faceLeft.bit)),
            ),
          ],
        ),
      ),
    );
  }

  // ───────────────────────── 中键 / Guide ─────────────────────────

  Widget _centerBtn(double k, _Btn b) {
    final bool p = _isDown(b.bit);
    return _touch(
      b.bit,
      SizedBox(
        width: 32 * k,
        height: 32 * k,
        child: Stack(
          alignment: Alignment.center,
          children: <Widget>[
            Container(
              decoration: BoxDecoration(
                color: _well,
                shape: BoxShape.circle,
                border: Border.all(
                  color: Colors.black.withValues(alpha: 0.25),
                  width: 0.8 * k,
                ),
              ),
            ),
            AnimatedContainer(
              duration: const Duration(milliseconds: 65),
              width: 29 * k,
              height: 29 * k,
              transform: Matrix4.translationValues(0, p ? 0.6 * k : 0, 0),
              transformAlignment: Alignment.center,
              child: ClipOval(
                child: CustomPaint(
                  painter: _DiskPainter(pressed: p, k: k, edge: 1.5),
                  child: Center(child: _centerGlyph(k, b.label)),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _centerGlyph(double k, String label) {
    final Color c = Colors.white.withValues(alpha: 0.75);
    if (label == 'VIEW' || label == 'CREATE') {
      return SizedBox(
        width: 12 * k,
        height: 12 * k,
        child: CustomPaint(painter: _ViewGlyphPainter(k)),
      );
    }
    if (label == 'SHARE') {
      return Icon(Icons.ios_share, size: 12 * k, color: c);
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        for (int i = 0; i < 3; i++)
          Container(
            width: 10 * k,
            height: 1.6 * k,
            margin: EdgeInsets.symmetric(vertical: 1.1 * k),
            color: c,
          ),
      ],
    );
  }

  Widget _guide(double k) {
    final _Btn b = _c._cfg.guide;
    final bool p = _isDown(b.bit);
    final bool ps = _c._cfg.id == 'playstation_5';
    return _touch(
      b.bit,
      SizedBox(
        width: 50 * k,
        height: 50 * k,
        child: Stack(
          alignment: Alignment.center,
          children: <Widget>[
            Container(
              decoration: BoxDecoration(
                color: _well,
                shape: BoxShape.circle,
                border: Border.all(
                  color: Colors.black.withValues(alpha: 0.25),
                  width: 0.8 * k,
                ),
              ),
            ),
            AnimatedContainer(
              duration: const Duration(milliseconds: 65),
              width: 47 * k,
              height: 47 * k,
              transform: Matrix4.translationValues(0, p ? 0.6 * k : 0, 0),
              transformAlignment: Alignment.center,
              child: ClipOval(
                child: CustomPaint(
                  painter: _DiskPainter(pressed: p, k: k, edge: 1.8),
                  child: Center(
                    child: ps
                        ? Text(
                            'PS',
                            style: TextStyle(
                              fontSize: 13 * k,
                              height: 1,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 0.5 * k,
                              color: Colors.white.withValues(alpha: 0.9),
                            ),
                          )
                        // Guide/Home 键用标准小房子图标（2026-11-16 用户要求，
                        // 原来的 _XGlyphPainter ✕ 让人以为是关闭/取消）。
                        : Icon(
                            Icons.home_outlined,
                            size: 24 * k,
                            color: Colors.white.withValues(alpha: 0.9),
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

  /// PS5 触摸板按键：UI 位索引 [kPadTouchpad] = 18（描述符 bit18 已预留）。
  /// 按下 / 抬起走 _press / _release → _sendState() 的现有 Report 4 链路，
  /// 不经过摇杆节流；Android 模式下该位原样保留（见 hid_protocol.dart）。
  Widget _touchpadBtn(double k) {
    final bool p = _isDown(kPadTouchpad);
    return _touch(
      kPadTouchpad,
      SizedBox(
        width: 86 * k,
        height: 26 * k,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 70),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: p ? const Color(0xFF3A3A3E) : _well,
            borderRadius: BorderRadius.circular(7 * k),
            border: Border.all(
              color: p
                  ? _accent.withValues(alpha: 0.9)
                  : Colors.white.withValues(alpha: 0.18),
              width: 0.9 * k,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(
                Icons.touch_app_outlined,
                size: 11 * k,
                color: Colors.white.withValues(alpha: 0.8),
              ),
              SizedBox(width: 4 * k),
              Text(
                '触摸板',
                style: TextStyle(
                  fontSize: 9 * k,
                  fontWeight: FontWeight.w600,
                  color: Colors.white.withValues(alpha: 0.85),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ───────────────────────── 摇杆 ─────────────────────────

  /// 单个摇杆：底座凹槽（手势层）+ 视差投影 + 帽体 + L3/R3 保持键。
  ///
  /// **装饰层（投影 / 帽体）必须包 IgnorePointer**：Stack 的命中测试从最后一个
  /// child 往前找，而 Flutter 的 `RenderCustomPaint.hitTestSelf` 是
  /// `_painter != null && (_painter!.hitTest(position) ?? true)`——`CustomPainter.hitTest`
  /// 默认返回 null，`?? true` 就把整块 CustomPaint 区域算成命中。于是帽体那层
  /// （76*k）会先吃掉指针，下面的 GestureDetector 永远收不到 onPanStart/Update。
  /// 真机现象（PHW110 横屏，HID 四集合枚举正常）：从摇杆**圆心**按下拖动完全
  /// 没反应、帽体不跟手也不发报文；改从帽体之外、底座之内的环带起拖则立刻正常
  /// （`00 00 00 0F FB FF 32 7E FF 7F`）——正是「帽体圆形区域被吃掉、环带漏给
  /// 手势层」的特征。
  ///
  /// 只包装饰层：手势层（第 1 层）要接 pan，L3/R3（第 4 层）要接 tap，都不能包。
  Widget _stick(double k, String label, bool isLeft) {
    final bool held = isLeft ? _l3Held : _r3Held;
    final double ox = isLeft ? _lx : _rx;
    final double oy = isLeft ? _ly : _ry;
    final bool ps = _c._cfg.id == 'playstation_5';
    // PS 左摇杆在下，L3 贴右上角，避免顶到上方的十字键。
    final Alignment holdAlign =
        (ps && isLeft) ? Alignment.topRight : Alignment.topLeft;
    final double holdDx = (ps && isLeft) ? 10 * k : -10 * k;

    void update(Offset local) {
      final double cx = 45 * k;
      final double dx = local.dx - cx;
      final double dy = local.dy - cx;
      final double dist = math.sqrt(dx * dx + dy * dy);
      // 输入行程 32（k 缩放后的像素）：归一化 -1..1；超过行程后方向保持、
      // 幅度饱和到 1。
      final double travel = 32 * k;
      double mag = 0;
      if (dist > 0) mag = math.min(dist, travel) / travel;
      setState(() {
        if (dist == 0) {
          if (isLeft) {
            _lx = 0;
            _ly = 0;
            _lxN = 0;
            _lyN = 0;
          } else {
            _rx = 0;
            _ry = 0;
            _rxN = 0;
            _ryN = 0;
          }
          return;
        }
        // 视觉位移封顶 22，输入行程 32（归一化发给主机）。
        final double visual = math.min(dist, 22 * k);
        final double nx = dx / dist;
        final double ny = dy / dist;
        if (isLeft) {
          _lx = nx * visual;
          _ly = ny * visual;
          _lxN = nx * mag;
          _lyN = ny * mag;
        } else {
          _rx = nx * visual;
          _ry = ny * visual;
          _rxN = nx * mag;
          _ryN = ny * mag;
        }
      });
      // 位移每帧都更新视觉，只有 14B 报文按 16ms 节流（尾部补发保终态）。
      _sendStickThrottled();
    }

    void reset() => setState(() {
          if (isLeft) {
            _lx = 0;
            _ly = 0;
            _lxN = 0;
            _lyN = 0;
          } else {
            _rx = 0;
            _ry = 0;
            _rxN = 0;
            _ryN = 0;
          }
        });
    // 摇杆抬起必须发回中报文，否则游戏里会一直漂；回中不受节流影响。
    void resetAndSend() {
      _stickSendTimer?.cancel();
      _stickSendTimer = null;
      _lastStickSendAt = DateTime.now();
      reset();
      _sendState();
    }

    return SizedBox(
      width: 108 * k,
      height: 108 * k,
      child: Stack(
        clipBehavior: Clip.none,
        children: <Widget>[
          // 1. 底座凹槽（手势层：pan 全靠这一层；坐标系是 90*k，
          //    update() 里的圆心 45*k 与之配套，改尺寸必须同步改那个算式）
          Center(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onPanStart: (DragStartDetails d) => update(d.localPosition),
              onPanUpdate: (DragUpdateDetails d) => update(d.localPosition),
              onPanEnd: (_) => resetAndSend(),
              onPanCancel: resetAndSend,
              child: SizedBox(
                width: 90 * k,
                height: 90 * k,
                child: CustomPaint(painter: _StickWellPainter(k)),
              ),
            ),
          ),
          // 2. 视差投影（跟手但只走 60%）——纯装饰，IgnorePointer 让指针穿过。
          Center(
            child: IgnorePointer(
              child: Transform.translate(
                offset: Offset(ox * 0.6, oy * 0.6),
                child: SizedBox(
                  width: 82 * k,
                  height: 82 * k,
                  child: CustomPaint(painter: _StickShadowPainter()),
                ),
              ),
            ),
          ),
          // 3. 帽体（不裁剪，允许压出凹槽边缘）——纯装饰，同样不能吃掉手势，
          //    否则圆心处按下会被这层 CustomPaint 命中（见 _stick 的注释）。
          Center(
            child: IgnorePointer(
              child: Transform.translate(
                offset: Offset(ox, oy),
                child: AnimatedScale(
                  scale: held ? 0.9 : 1.0,
                  duration: const Duration(milliseconds: 120),
                  child: SizedBox(
                    width: 76 * k,
                    height: 76 * k,
                    child: CustomPaint(
                      painter: _StickThumbPainter(
                        k: k,
                        clicked: held,
                        cup: Offset(ox * 0.12, oy * 0.12),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          // 4. L3 / R3 保持键
          Align(
            alignment: holdAlign,
            child: Transform.translate(
              offset: Offset(holdDx, -10 * k),
              child: GestureDetector(
                onTap: () {
                  setState(() {
                    if (isLeft) {
                      _l3Held = !_l3Held;
                      // L3/R3 也是报文里的按钮位（bit10/11），同步进位图。
                      if (_l3Held) {
                        _mask |= 1 << kPadL3;
                      } else {
                        _mask &= ~(1 << kPadL3);
                      }
                    } else {
                      _r3Held = !_r3Held;
                      if (_r3Held) {
                        _mask |= 1 << kPadR3;
                      } else {
                        _mask &= ~(1 << kPadR3);
                      }
                    }
                  });
                  if (_c.vibration) HapticFeedback.lightImpact();
                  _sendState();
                },
                child: _holdKey(k, label == 'L' ? 'L3' : 'R3', held),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _holdKey(double k, String label, bool held) {
    return SizedBox(
      width: 30 * k,
      height: 30 * k,
      child: Stack(
        alignment: Alignment.center,
        children: <Widget>[
          Container(
            decoration: BoxDecoration(
              color: const Color(0xFF171718),
              shape: BoxShape.circle,
              border: Border.all(
                color: Colors.black.withValues(alpha: 0.5),
                width: 0.8 * k,
              ),
            ),
          ),
          Container(
            width: 26 * k,
            height: 26 * k,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: held ? const Color(0xFF3A3A3E) : const Color(0xFF28282B),
              border: Border.all(
                color: held
                    ? const Color(0xFFE5E5EA)
                    : Colors.white.withValues(alpha: 0.15),
                width: (held ? 1 : 0.8) * k,
              ),
            ),
            alignment: Alignment.center,
            child: Text(
              label,
              style: TextStyle(
                fontSize: 8 * k,
                fontWeight: FontWeight.bold,
                color: Colors.white.withValues(alpha: held ? 1 : 0.7),
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ───────────────────────── 十字键 ─────────────────────────

  Widget _dpadView(double k) {
    double rx = 0;
    double ry = 0;
    if (_dpad & 0x01 != 0) rx = 12;
    if (_dpad & 0x02 != 0) rx = -12;
    if (_dpad & 0x04 != 0) ry = -12;
    if (_dpad & 0x08 != 0) ry = 12;

    int bitAt(Offset p, double size) {
      final double half = size / 2;
      final double dx = p.dx - half;
      final double dy = p.dy - half;
      if (math.sqrt(dx * dx + dy * dy) < size * 0.08) return 0;
      final double band = size * 0.15;
      final int h = dx < -band ? 0x04 : (dx > band ? 0x08 : 0);
      final int v = dy < -band ? 0x01 : (dy > band ? 0x02 : 0);
      if (h != 0 && v != 0) return h | v;
      if (h != 0) return h;
      if (v != 0) return v;
      return dx.abs() > dy.abs()
          ? (dx > 0 ? 0x08 : 0x04)
          : (dy > 0 ? 0x02 : 0x01);
    }

    return SizedBox(
      width: 104 * k,
      height: 104 * k,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onPanStart: (DragStartDetails d) {
          setState(() => _dpad = bitAt(d.localPosition, 104 * k));
          if (_dpad != 0 && _c.vibration) HapticFeedback.lightImpact();
          _sendState();
        },
        onPanUpdate: (DragUpdateDetails d) {
          final int b = bitAt(d.localPosition, 104 * k);
          if (b != _dpad) {
            setState(() => _dpad = b);
            if (b != 0 && _c.vibration) HapticFeedback.lightImpact();
            _sendState();
          }
        },
        onPanEnd: (_) {
          setState(() => _dpad = 0);
          _sendState();
        },
        onPanCancel: () {
          setState(() => _dpad = 0);
          _sendState();
        },
        child: Stack(
          children: <Widget>[
            CustomPaint(
              size: Size(104 * k, 104 * k),
              painter: _DpadWellPainter(k),
            ),
            CustomPaint(
              size: Size(104 * k, 104 * k),
              painter: _DpadShadowPainter(k, _dpad),
            ),
            Transform(
              alignment: Alignment.center,
              transform: Matrix4.identity()
                ..setEntry(3, 2, 0.0012)
                ..rotateX(rx * math.pi / 180)
                ..rotateY(ry * math.pi / 180),
              child: CustomPaint(
                size: Size(104 * k, 104 * k),
                painter: _DpadBodyPainter(k, _dpad),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ─────────────────── 画法（色值 / 参数照原版 Canvas） ───────────────────

Color _lighten(Color c, double f) => Color.fromARGB(
      255,
      (c.r * 255 + (255 - c.r * 255) * f).clamp(0, 255).round(),
      (c.g * 255 + (255 - c.g * 255) * f).clamp(0, 255).round(),
      (c.b * 255 + (255 - c.b * 255) * f).clamp(0, 255).round(),
    );

Color _darken(Color c, double f) => Color.fromARGB(
      255,
      (c.r * 255 * (1 - f)).clamp(0, 255).round(),
      (c.g * 255 * (1 - f)).clamp(0, 255).round(),
      (c.b * 255 * (1 - f)).clamp(0, 255).round(),
    );

/// 圆盘键三层：侧边暗环 → 盘面竖向渐变 → 斜面高光 + 外圈阴影。
class _DiskPainter extends CustomPainter {
  _DiskPainter({required this.pressed, required this.k, required this.edge});
  final bool pressed;
  final double k;
  final double edge;

  @override
  void paint(Canvas canvas, Size size) {
    final double w = size.width;
    final double r = w / 2;
    final Offset c = Offset(r, r);
    final double maxOffset = 0.6 * k;
    final double edgeOffset = (pressed ? 0.3 : edge) * k;
    final double edgeR = r - edgeOffset / 2 - 0.5 * k;
    final double faceR = r - maxOffset - 0.5 * k;
    final double faceOffset = pressed ? 0 : maxOffset;

    canvas.drawCircle(
      c + Offset(0, edgeOffset / 2),
      edgeR,
      Paint()..color = _bezel,
    );

    final Color faceColor = pressed ? const Color(0xFF232325) : _disk;
    canvas.drawCircle(
      c - Offset(0, faceOffset),
      faceR,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: <Color>[_lighten(faceColor, 0.08), _darken(faceColor, 0.12)],
        ).createShader(Rect.fromCircle(center: c, radius: faceR)),
    );

    canvas.drawCircle(
      c - Offset(0, faceOffset),
      faceR - 0.5 * k,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.8 * k
        ..color = Colors.white.withValues(alpha: pressed ? 0.05 : 0.15),
    );
    canvas.drawCircle(
      c - Offset(0, faceOffset),
      faceR,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.8 * k
        ..color = Colors.black.withValues(alpha: pressed ? 0.10 : 0.25),
    );
  }

  @override
  bool shouldRepaint(_DiskPainter old) =>
      old.pressed != pressed || old.k != k || old.edge != edge;
}

/// 摇杆底座：外圈亮边 + 内凹井 + 3dp 内阴影。
class _StickWellPainter extends CustomPainter {
  _StickWellPainter(this.k);
  final double k;

  @override
  void paint(Canvas canvas, Size size) {
    final double w = size.width;
    final Offset c = Offset(w / 2, w / 2);
    final double r = w / 2;

    canvas.drawCircle(
      c,
      r + 3 * k,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[Color(0xFF3B3B3E), Color(0xFF1B1B1C)],
        ).createShader(Rect.fromCircle(center: c, radius: r + 3 * k)),
    );
    canvas.drawCircle(
      c,
      r + 3 * k,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.8 * k
        ..color = const Color(0xFF121213),
    );
    canvas.drawCircle(
      c,
      r - 1 * k,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: <Color>[Color(0xFF141416), Color(0xFF222224)],
        ).createShader(Rect.fromCircle(center: c, radius: r - 1 * k)),
    );
    canvas.drawCircle(
      c,
      r - 2 * k,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3 * k
        ..color = Colors.black.withValues(alpha: 0.45),
    );
  }

  @override
  bool shouldRepaint(_StickWellPainter old) => old.k != k;
}

/// 摇杆投影：径向渐变，比帽体走得慢（视差）。
class _StickShadowPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final double r = size.width / 2;
    final Offset c = Offset(r, r);
    canvas.drawCircle(
      c,
      r,
      Paint()
        ..shader = const RadialGradient(
          colors: <Color>[
            Color(0x99000000),
            Color(0x33000000),
            Color(0x00000000),
          ],
          stops: <double>[0, 0.6, 1],
        ).createShader(Rect.fromCircle(center: c, radius: r)),
    );
  }

  @override
  bool shouldRepaint(_StickShadowPainter old) => false;
}

/// 摇杆帽：外环 + 斜坡（Difference 出来的环形）+ 内凹杯。
class _StickThumbPainter extends CustomPainter {
  _StickThumbPainter({
    required this.k,
    required this.clicked,
    required this.cup,
  });
  final double k;
  final bool clicked;
  final Offset cup;

  @override
  void paint(Canvas canvas, Size size) {
    final double w = size.width;
    final double r = w / 2;
    final Offset c = Offset(r, r);

    canvas.drawCircle(c, r, Paint()..color = const Color(0xFF161719));
    canvas.drawCircle(
      c,
      r - 0.5 * k,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1 * k
        ..color = Colors.white.withValues(alpha: 0.08),
    );

    final Offset cupC = c + cup + Offset(0, clicked ? 1.2 * k : 0);
    final double cupR = r * 0.58;

    final Path ring = Path.combine(
      PathOperation.difference,
      Path()..addOval(Rect.fromCircle(center: c, radius: r - 1 * k)),
      Path()..addOval(Rect.fromCircle(center: cupC, radius: cupR)),
    );
    canvas.drawPath(
      ring,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: <Color>[Color(0xFF38383B), Color(0xFF232325)],
        ).createShader(Rect.fromCircle(center: c, radius: r)),
    );

    canvas.drawCircle(
      cupC,
      cupR,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: <Color>[Color(0xFF1B1C1E), Color(0xFF292A2E)],
        ).createShader(Rect.fromCircle(center: cupC, radius: cupR)),
    );
    canvas.drawCircle(
      cupC,
      cupR,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2 * k
        ..color = const Color(0xFF141517),
    );
    canvas.drawCircle(
      cupC,
      cupR - 0.6 * k,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.8 * k
        ..color = Colors.white.withValues(alpha: 0.09),
    );
  }

  @override
  bool shouldRepaint(_StickThumbPainter old) =>
      old.clicked != clicked || old.cup != cup || old.k != k;
}

/// 十字键凹槽（十字孔 + 描边 + 内阴影）。
class _DpadWellPainter extends CustomPainter {
  _DpadWellPainter(this.k);
  final double k;

  Path _plus(double w, double barRatio, double radius) {
    final double barW = w * barRatio;
    final double off = (w - barW) / 2;
    final Path a = Path()
      ..addRRect(RRect.fromLTRBR(
          w * 0.02, off, w * 0.98, off + barW, Radius.circular(radius)));
    final Path b = Path()
      ..addRRect(RRect.fromLTRBR(
          off, w * 0.02, off + barW, w * 0.98, Radius.circular(radius)));
    return Path.combine(PathOperation.union, a, b);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final Path well = _plus(size.width, 0.36, 8 * k);
    canvas.drawPath(well, Paint()..color = _well);
    canvas.drawPath(
      well,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2 * k
        ..color = Colors.black.withValues(alpha: 0.5),
    );
    canvas.drawPath(
      well,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3 * k
        ..color = Colors.black.withValues(alpha: 0.2),
    );
  }

  @override
  bool shouldRepaint(_DpadWellPainter old) => old.k != k;
}

/// 十字键投影：随按下方向反向偏移。
class _DpadShadowPainter extends CustomPainter {
  _DpadShadowPainter(this.k, this.active);
  final double k;
  final int active;

  @override
  void paint(Canvas canvas, Size size) {
    final double w = size.width;
    final double barW = w * 0.28;
    final double off = (w - barW) / 2;
    final Path a = Path()
      ..addRRect(RRect.fromLTRBR(
          w * 0.06, off, w * 0.94, off + barW, Radius.circular(4 * k)));
    final Path b = Path()
      ..addRRect(RRect.fromLTRBR(
          off, w * 0.06, off + barW, w * 0.94, Radius.circular(4 * k)));
    final Path cross = Path.combine(PathOperation.union, a, b);

    double ox = 0;
    double oy = 1.5 * k;
    if (active & 0x01 != 0) oy += 2 * k;
    if (active & 0x02 != 0) oy -= 2 * k;
    if (active & 0x04 != 0) ox += 2 * k;
    if (active & 0x08 != 0) ox -= 2 * k;

    canvas.save();
    canvas.translate(ox, oy);
    canvas.drawPath(cross, Paint()..color = Colors.black.withValues(alpha: 0.4));
    canvas.restore();
  }

  @override
  bool shouldRepaint(_DpadShadowPainter old) =>
      old.active != active || old.k != k;
}

/// 十字键本体：十字体渐变 + 斜面高光 + 中央凹陷 + 四个细箭头。
class _DpadBodyPainter extends CustomPainter {
  _DpadBodyPainter(this.k, this.active);
  final double k;
  final int active;

  @override
  void paint(Canvas canvas, Size size) {
    final double w = size.width;
    final double cx = w / 2;
    final double cy = w / 2;
    final double barW = w * 0.28;
    final double off = (w - barW) / 2;

    final Path a = Path()
      ..addRRect(RRect.fromLTRBR(
          w * 0.06, off, w * 0.94, off + barW, Radius.circular(4 * k)));
    final Path b = Path()
      ..addRRect(RRect.fromLTRBR(
          off, w * 0.06, off + barW, w * 0.94, Radius.circular(4 * k)));
    final Path cross = Path.combine(PathOperation.union, a, b);

    canvas.drawPath(
      cross,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: <Color>[Color(0xFF38383B), Color(0xFF2D2D30)],
        ).createShader(Offset.zero & size),
    );
    canvas.drawPath(
      cross,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.8 * k
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: <Color>[Color(0x26FFFFFF), Color(0x00FFFFFF)],
        ).createShader(Offset.zero & size),
    );
    canvas.drawPath(
      cross,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2 * k
        ..color = Colors.black.withValues(alpha: 0.35),
    );

    // 中央凹陷碟
    canvas.drawCircle(
      Offset(cx, cy),
      barW / 1.8,
      Paint()
        ..shader = const RadialGradient(
          colors: <Color>[Color(0xFF1B1B1D), Color(0xFF2C2C30)],
        ).createShader(
            Rect.fromCircle(center: Offset(cx, cy), radius: barW / 1.5)),
    );
    canvas.drawCircle(
      Offset(cx, cy),
      barW / 1.8,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.8 * k
        ..color = Colors.white.withValues(alpha: 0.04),
    );

    // 四个方向箭头
    final double dist = w * 0.34;
    final double as = w * 0.04;
    Color arrow(int bit) =>
        Colors.white.withValues(alpha: (active & bit) != 0 ? 0.45 : 0.15);

    void tri(double x1, double y1, double x2, double y2, double x3, double y3,
        Color c) {
      final Path p = Path()
        ..moveTo(x1, y1)
        ..lineTo(x2, y2)
        ..lineTo(x3, y3)
        ..close();
      canvas.drawPath(p, Paint()..color = c);
    }

    tri(cx, cy - dist, cx - as, cy - dist + as * 1.1, cx + as,
        cy - dist + as * 1.1, arrow(0x01));
    tri(cx, cy + dist, cx - as, cy + dist - as * 1.1, cx + as,
        cy + dist - as * 1.1, arrow(0x02));
    tri(cx - dist, cy, cx - dist + as * 1.1, cy - as, cx - dist + as * 1.1,
        cy + as, arrow(0x04));
    tri(cx + dist, cy, cx + dist - as * 1.1, cy - as, cx + dist - as * 1.1,
        cy + as, arrow(0x08));
  }

  @override
  bool shouldRepaint(_DpadBodyPainter old) =>
      old.active != active || old.k != k;
}

/// PS 面键符号：△ ◯ ✕ ☐，2.8dp 描边。
class _SymbolPainter extends CustomPainter {
  _SymbolPainter(this.symbol, this.color, this.k);
  final String symbol;
  final Color color;
  final double k;

  @override
  void paint(Canvas canvas, Size size) {
    final double cx = size.width / 2;
    final double cy = size.height / 2;
    final double r = 6.5 * k;
    final Paint stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.6 * k
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    switch (symbol) {
      case '△':
        canvas.drawPath(
          Path()
            ..moveTo(cx, cy - r)
            ..lineTo(cx + r, cy + r * 0.5)
            ..lineTo(cx - r, cy + r * 0.5)
            ..close(),
          stroke,
        );
      case '◯':
        canvas.drawCircle(Offset(cx, cy), r, stroke);
      case '✕':
        canvas.drawLine(Offset(cx - r, cy - r), Offset(cx + r, cy + r), stroke);
        canvas.drawLine(Offset(cx + r, cy - r), Offset(cx - r, cy + r), stroke);
      case '☐':
        final double side = r * 1.5;
        canvas.drawRect(
          Rect.fromCenter(center: Offset(cx, cy), width: side, height: side),
          stroke,
        );
    }
  }

  @override
  bool shouldRepaint(_SymbolPainter old) =>
      old.symbol != symbol || old.color != color || old.k != k;
}

/// View / Create 键：两个错位小窗口。
class _ViewGlyphPainter extends CustomPainter {
  _ViewGlyphPainter(this.k);
  final double k;

  @override
  void paint(Canvas canvas, Size size) {
    final double w = size.width;
    final double h = size.height;
    final Paint p = Paint()
      ..color = Colors.white.withValues(alpha: 0.75)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5 * k;
    canvas.drawRect(Rect.fromLTWH(w * 0.25, 0, w * 0.75, h * 0.75), p);
    canvas.drawRect(Rect.fromLTWH(0, h * 0.25, w * 0.75, h * 0.75), p);
  }

  @override
  bool shouldRepaint(_ViewGlyphPainter old) => old.k != k;
}
