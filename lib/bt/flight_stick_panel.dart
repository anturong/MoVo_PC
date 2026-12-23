import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import 'keyboard_theme.dart';

/// 飞行手柄界面（美国手 Mode 2）。
///
/// 2026-12 按定稿稿 `flight-pad-mockup-v9.html` 重做，替换掉旧的穿越机面板
/// （油门滑杆 + 云台轮 + MODE 拨杆）：
///
///   左云台   上下 = 油门（松手保留）    左右 = 偏航（松手回中）
///   右云台   上下 = 俯仰（松手回中）    左右 = 横滚（松手回中）
///   中控     ARM 解锁开关 · 起飞 / 降落 · 模式三档 · 镜头俯仰滚轮
///
/// 云台照真实遥控器的「裸露云台」画：一块带四颗螺丝的法兰，中间圆窗里横着一根
/// 黑色滚筒。**上下推 = 整根滚筒滚转**（横槽跟着走），**左右推 = 帽在横槽里滑**；
/// 刻度固定在滚筒两端的框架上，所以推到头也不会消失。
///
/// 版面固定留出左右各 52 逻辑单位的「握把区」，不放任何控件，避开系统手势。
/// 所有尺寸按设计稿（820×360、云台 238）等比缩放，系数 [k] 由可用区域决定。
///
/// 报文：通道表经 [onChannels] 交给 `hid_protocol.flightChannelsReport`，
/// 落到 Report 4 的左/右摇杆（PC 端虚拟 Xbox 手柄直接读）。
class FlightStickPanel extends StatefulWidget {
  const FlightStickPanel({
    super.key,
    required this.scale,
    required this.theme,
    this.deviceName = '',
    this.onChannels,
  });

  /// 父级缩放系数（保留参数；本面板内部按可用区域自己算等比系数）。
  final double scale;

  /// 当前键盘皮肤：机身底色 / 文字 / 强调色 / 解锁绿 / 告警色都跟皮肤走。
  /// 云台的金属件（法兰、螺丝、滚筒、摇杆帽）是「实物颜色」，不随皮肤变。
  final KeyboardTheme theme;

  /// 已连接的主机名，显示在状态条右端。
  final String deviceName;

  /// 通道输出：{'CH1': 1500, ...}，每次摇杆/开关变化都会回调（已按约 16ms 节流）。
  final ValueChanged<Map<String, int>>? onChannels;

  @override
  State<FlightStickPanel> createState() => _FlightStickPanelState();
}

// ---------------------------------------------------------------------------
// 云台几何（单位 = 设计稿像素，云台 238×238）
// ---------------------------------------------------------------------------

/// 帽在横槽里的左右可视行程。
const double _kTravelX = 40.5;

/// 滚筒上下可视滚转量。
const double _kRollMax = 30.9;

/// 手指相对云台中心的满行程 = 云台边长 × 0.24。
const double _kTouchTravel = 0.24;

/// 镜头俯仰范围（度）：0 = 平视，负 = 低头，正 = 抬头。
const double _kCamMin = -90;
const double _kCamMax = 30;

/// 一根云台的两个轴。x：左右（右为正），y：上下（上为正）。
///
/// 松手不是瞬间跳回去，而是按 rAF 弹簧回中：左右轴 k=190 / ζ=1.0（顺、不回弹），
/// 上下轴 k=160 / ζ=0.9（沉、至多一次小回弹）。
class _StickModel extends ChangeNotifier {
  double x = 0;
  double y = 0;
  double vx = 0;
  double vy = 0;
  double tx = 0;
  double ty = 0;

  /// 左右位移：帽在槽里走多远。
  double get kx => x.clamp(-1.0, 1.0) * _kTravelX;

  /// 上下位移：曲率映射 θ = asin(y)，行程两端走得慢，观感像在曲面上滚。
  double get roll =>
      -(math.asin(y.clamp(-1.0, 1.0)) / (math.pi / 2)) * _kRollMax;

  bool get moving =>
      (x - tx).abs() > 0.0015 ||
      vx.abs() > 0.01 ||
      (y - ty).abs() > 0.0015 ||
      vy.abs() > 0.01;

  /// 手指按下：直接跳到手指位置，清掉回弹速度。
  void jumpTo(double nx, double ny) {
    x = nx;
    y = ny;
    vx = 0;
    vy = 0;
    notifyListeners();
  }

  /// 设定回弹目标（不改变当前位置）。
  void setTarget(double nx, double ny) {
    tx = nx;
    ty = ny;
    notifyListeners();
  }

  /// 推进一步弹簧；到位后贴齐目标并停住。
  void step(double dt) {
    if (dt <= 0) {
      notifyListeners();
      return;
    }
    final double kx = 190;
    final double cx = 2 * 1.0 * math.sqrt(kx);
    vx += (-kx * (x - tx) - cx * vx) * dt;
    x += vx * dt;
    final double ky = 160;
    final double cy = 2 * 0.9 * math.sqrt(ky);
    vy += (-ky * (y - ty) - cy * vy) * dt;
    y += vy * dt;
    if (!moving) {
      x = tx;
      y = ty;
      vx = 0;
      vy = 0;
    }
    notifyListeners();
  }
}

class _FlightStickPanelState extends State<FlightStickPanel> {
  // ---- 状态 ----
  bool _armed = false;
  int _mode = 0; // 0 自稳 / 1 特技 / 2 手动
  double _camPitch = 0; // 度，_kCamMin.._kCamMax
  double _ridge = 0; // 镜头滚轮的滚花位移（只管视觉）
  bool _takeHeld = false;
  bool _landHeld = false;

  /// 左云台：y = 油门（−1..1，油门 = (y+1)/2），x = 偏航。初始油门收到底。
  final _StickModel _left =
      _StickModel()
        ..y = -1
        ..ty = -1;

  /// 右云台：x = 横滚，y = 俯仰。
  final _StickModel _right = _StickModel();

  static const List<String> _modeCn = <String>['自稳', '特技', '手动'];

  /// 面板内提示（替代 SnackBar 白条），1.6s 自动清空。
  String _msg = '';
  Timer? _msgTimer;

  /// 摇杆报文节流：≥ 16ms 发一帧，跳过的帧挂一个尾部 timer 补发终态。
  static const int _kSendThrottleMs = 16;
  DateTime _lastSendAt = DateTime.fromMillisecondsSinceEpoch(0);
  Timer? _sendTimer;

  int _pwm(double v) => (1500 + v.clamp(-1.0, 1.0) * 500).round();

  int _pwm01(double v) => (1000 + v.clamp(0.0, 1.0) * 1000).round();

  Map<String, int> get _channels => <String, int>{
    'CH1': _pwm(_right.x), // 横滚
    'CH2': _pwm(_right.y), // 俯仰
    'CH3': _pwm01((_left.y + 1) / 2), // 油门
    'CH4': _pwm(_left.x), // 偏航
    'CH5': _armed ? 2000 : 1000, // 解锁
    'CH6': <int>[1250, 1500, 1750][_mode],
    'CH7':
        (1000 + (_camPitch - _kCamMin) / (_kCamMax - _kCamMin) * 1000)
            .round(), // 镜头俯仰
  };

  @override
  void initState() {
    super.initState();
    // 状态条的油门读数跟着左云台走（只重建那一小块）。
    _left.addListener(_syncThrottle);
  }

  void _syncThrottle() => _throttle.value = (_left.y + 1) / 2;

  @override
  void dispose() {
    _msgTimer?.cancel();
    _sendTimer?.cancel();
    _left.removeListener(_syncThrottle);
    _throttle.dispose();
    // 离开飞行面板补一帧「收油 + 上锁」，别让主机的摇杆停在最后位置。
    widget.onChannels?.call(<String, int>{
      'CH1': 1500,
      'CH2': 1500,
      'CH3': 1000,
      'CH4': 1500,
      'CH5': 1000,
      'CH6': <int>[1250, 1500, 1750][_mode],
      'CH7':
          (1000 + (_camPitch - _kCamMin) / (_kCamMax - _kCamMin) * 1000)
              .round(),
    });
    _left.dispose();
    _right.dispose();
    super.dispose();
  }

  void _emitThrottled() {
    final DateTime now = DateTime.now();
    if (now.difference(_lastSendAt).inMilliseconds >= _kSendThrottleMs) {
      _sendTimer?.cancel();
      _sendTimer = null;
      _lastSendAt = now;
      widget.onChannels?.call(_channels);
      return;
    }
    _sendTimer ??= Timer(const Duration(milliseconds: 16), () {
      _sendTimer = null;
      _lastSendAt = DateTime.now();
      widget.onChannels?.call(_channels);
    });
  }

  void _snack(String text) {
    _msgTimer?.cancel();
    setState(() => _msg = text);
    _msgTimer = Timer(const Duration(milliseconds: 1600), () {
      if (mounted) setState(() => _msg = '');
    });
  }

  void _click() => HapticFeedback.selectionClick();

  // ---- 中控动作 ----

  void _toggleArm() {
    _click();
    if (_armed) {
      setState(() => _armed = false);
      _emitThrottled();
      _snack('已上锁 · 电机停转');
      return;
    }
    if ((_left.y + 1) / 2 > 0.30) {
      _snack('油门 ${(((_left.y + 1) / 2) * 100).round()}%，先收到底再解锁');
      return;
    }
    setState(() => _armed = true);
    _emitThrottled();
    _snack('已解锁 · 桨叶怠速');
  }

  /// 平滑地把油门送到指定值（0..1），偏航顺带回中。
  void _animateThrottle(double v) {
    _left.setTarget(0, v.clamp(0.0, 1.0) * 2 - 1);
    _emitThrottled();
  }

  void _takeOff() {
    _click();
    if (!_armed) {
      _snack('先解锁再起飞');
      return;
    }
    _animateThrottle(0.56);
    _snack('起飞 · 油门 56% 悬停');
  }

  void _land() {
    _click();
    if (!_armed) {
      _snack('电机没转，不用降落');
      return;
    }
    _animateThrottle(0);
    _snack('降落 · 落地断油门');
  }

  void _pickMode(int i) {
    if (i == _mode) return;
    _click();
    setState(() => _mode = i);
    _emitThrottled();
    _snack('模式 · ${_modeCn[i]}');
  }

  // ---- 绘制 ----

  @override
  Widget build(BuildContext context) {
    final KeyboardTheme t = widget.theme;
    return LayoutBuilder(
      builder: (BuildContext ctx, BoxConstraints c) {
        // 设计稿纵向占位：状态条 6+38、主区上下留白 4+6、云台 238+间距 4.8+说明 ≈ 318
        // （说明那一行按实际字高算，别留得太紧）；
        // 横向：握把 58×2 + 云台 238×2 + 中控 200 + 间距 16 = 808。
        // 机身有一圈 1px 描边，算可用区域时先扣掉，否则宽度受限时会差 2px 溢出。
        final double k = math.min(
          (c.maxHeight - 2) / 318,
          (c.maxWidth - 2) / 808,
        );
        // 文字色取皮肤的「顶栏文字」（浅色）。别用 capInk——那是键帽上的字，
        // 在浅色键帽上是深色，放到深色机身上就看不见了。
        final Color ink = t.ink;
        final Color dim = ink.withValues(alpha: 0.66);
        final Color accent = t.accent;
        return CustomPaint(
          foregroundPainter: _GripPainter(
            k: k,
            color: accent.withValues(alpha: 0.24),
          ),
          child: Container(
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                // 机身从皮肤色往页面底色压一档：遥控器是深色哑光机身，
                // 直接用皮肤原色会发浅，灰字就看不清了。
                colors: <Color>[
                  Color.lerp(t.caseColor, t.page, 0.25)!,
                  Color.lerp(t.app, t.page, 0.4)!,
                  t.page,
                ],
              ),
              borderRadius: BorderRadius.circular(22 * k),
              border: Border.all(color: const Color(0x17FFFFFF)),
              boxShadow: const <BoxShadow>[
                BoxShadow(color: Color(0x8C000000), blurRadius: 30),
              ],
            ),
            child: Stack(
              children: <Widget>[
                Positioned.fill(
                  child: Column(
                    children: <Widget>[
                      SizedBox(height: 6 * k),
                      _statusBar(k, ink, dim, accent),
                      Expanded(
                        child: Padding(
                          padding: EdgeInsets.fromLTRB(
                            58 * k,
                            4 * k,
                            58 * k,
                            6 * k,
                          ),
                          child: Row(
                            children: <Widget>[
                              _gimbalWrap(k, _left, true, ink, dim),
                              SizedBox(width: 8 * k),
                              _midColumn(k, ink, dim, accent),
                              SizedBox(width: 8 * k),
                              _gimbalWrap(k, _right, false, ink, dim),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                if (_msg.isNotEmpty)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 8 * k,
                    child: Center(child: _msgPill(k, accent)),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _msgPill(double k, Color accent) => Container(
    padding: EdgeInsets.symmetric(horizontal: 14 * k, vertical: 4 * k),
    decoration: BoxDecoration(
      color: const Color(0xE60B1014),
      borderRadius: BorderRadius.circular(13 * k),
      border: Border.all(color: accent.withValues(alpha: 0.45)),
    ),
    child: Text(
      _msg,
      style: TextStyle(
        color: accent,
        fontSize: 11 * k,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.3,
      ),
    ),
  );

  // ---------------- 顶部状态条 ----------------

  Widget _statusBar(double k, Color ink, Color dim, Color accent) {
    final Color ok = widget.theme.ok;
    final Color warn = widget.theme.warn;
    final String host =
        widget.deviceName.trim().isEmpty ? 'MoVo TX' : widget.deviceName.trim();
    return Container(
      height: 38 * k,
      margin: EdgeInsets.symmetric(horizontal: 60 * k),
      padding: EdgeInsets.symmetric(horizontal: 10 * k),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: <Color>[Color(0xFF0C1824), Color(0xFF0A141E)],
        ),
        borderRadius: BorderRadius.circular(6 * k),
        border: Border.all(color: const Color(0xFF04070A), width: 2),
      ),
      child: Row(
        children: <Widget>[
          Container(
            width: 6 * k,
            height: 6 * k,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: accent,
              boxShadow: <BoxShadow>[
                BoxShadow(color: accent.withValues(alpha: 0.8), blurRadius: 6),
              ],
            ),
          ),
          SizedBox(width: 6 * k),
          Text(
            '飞行手柄',
            style: TextStyle(
              color: ink,
              fontSize: 11 * k,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.6,
            ),
          ),
          SizedBox(width: 6 * k),
          Text(
            'MODE 2',
            style: TextStyle(
              color: dim,
              fontSize: 9 * k,
              letterSpacing: 1.2,
              fontFamily: 'monospace',
            ),
          ),
          SizedBox(width: 14 * k),
          Text(
            'THR',
            style: TextStyle(
              color: dim,
              fontSize: 10 * k,
              letterSpacing: 0.6,
              fontFamily: 'monospace',
            ),
          ),
          SizedBox(width: 7 * k),
          // 油门 20 段：只重建这一小块，摇杆每帧刷新不拖累整块面板。
          ValueListenableBuilder<double>(
            valueListenable: _throttle,
            builder:
                (BuildContext ctx, double thr, Widget? _) =>
                    _throttleBar(k, thr, accent),
          ),
          const Spacer(),
          _pill(
            k,
            _armed ? 'ARMED' : 'SAFE',
            _armed ? ok : warn,
            armed: _armed,
          ),
          SizedBox(width: 8 * k),
          Container(
            height: 22 * k,
            padding: EdgeInsets.symmetric(horizontal: 8 * k),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: const Color(0xFF132030),
              borderRadius: BorderRadius.circular(5 * k),
              border: Border.all(color: const Color(0x12FFFFFF)),
            ),
            child: Text(
              '模式 ${_modeCn[_mode]}',
              style: TextStyle(
                color: ink,
                fontSize: 10.5 * k,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          SizedBox(width: 8 * k),
          Flexible(
            child: Text(
              host,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: dim,
                fontSize: 9.5 * k,
                fontFamily: 'monospace',
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 油门读数（0..1），与 [_left] 的 y 轴同步。
  final ValueNotifier<double> _throttle = ValueNotifier<double>(0);

  Widget _throttleBar(double k, double thr, Color accent) {
    const int segs = 20;
    final int lit = (thr * segs).round();
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        for (int i = 0; i < segs; i++) ...<Widget>[
          if (i > 0) SizedBox(width: 1.5 * k),
          Container(
            width: 5 * k,
            height: 11 * k,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(1 * k),
              gradient:
                  i < lit
                      ? LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: <Color>[
                          Color.lerp(accent, Colors.white, 0.28)!,
                          Color.lerp(accent, Colors.black, 0.28)!,
                        ],
                      )
                      : null,
              color: i < lit ? null : const Color(0xFF152230),
              border: Border.all(
                color:
                    i < lit
                        ? accent.withValues(alpha: 0.55)
                        : const Color(0x0FFFFFFF),
              ),
            ),
          ),
        ],
        SizedBox(width: 7 * k),
        SizedBox(
          width: 34 * k,
          child: Text(
            '${(thr * 100).round()}%',
            textAlign: TextAlign.right,
            style: TextStyle(
              color: Color.lerp(accent, Colors.white, 0.55),
              fontSize: 11 * k,
              fontWeight: FontWeight.w700,
              fontFamily: 'monospace',
            ),
          ),
        ),
      ],
    );
  }

  Widget _pill(double k, String text, Color color, {bool armed = false}) {
    return AnimatedContainer(
      duration: const Duration(milliseconds: 150),
      height: 22 * k,
      padding: EdgeInsets.symmetric(horizontal: 9 * k),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: armed ? color : color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(11 * k),
        border: Border.all(
          color:
              armed
                  ? color.withValues(alpha: 0.7)
                  : color.withValues(alpha: 0.45),
        ),
        boxShadow:
            armed
                ? <BoxShadow>[
                  BoxShadow(
                    color: color.withValues(alpha: 0.22),
                    spreadRadius: 1.5,
                  ),
                  BoxShadow(
                    color: color.withValues(alpha: 0.35),
                    blurRadius: 10,
                  ),
                ]
                : null,
      ),
      child: Text(
        text,
        style: TextStyle(
          color: armed ? const Color(0xFF07130C) : color,
          fontSize: 10 * k,
          fontWeight: FontWeight.w700,
          letterSpacing: 1,
          fontFamily: 'monospace',
        ),
      ),
    );
  }

  // ---------------- 云台 ----------------

  Widget _gimbalWrap(double k, _StickModel m, bool left, Color ink, Color dim) {
    final double g = 238 * k;
    final String caption = left ? 'THR ↑↓　YAW ←→' : 'PIT ↑↓　ROL ←→';
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        _Gimbal(
          model: m,
          size: g,
          left: left,
          holdY: left,
          onTick: _emitThrottled,
        ),
        SizedBox(height: 4.8 * k),
        Text.rich(
          TextSpan(
            children: <InlineSpan>[
              TextSpan(
                text: left ? '左云台' : '右云台',
                style: TextStyle(
                  color: ink.withValues(alpha: 0.85),
                  fontWeight: FontWeight.w600,
                ),
              ),
              TextSpan(
                text: '　$caption',
                style: TextStyle(
                  color: dim,
                  fontFamily: 'monospace',
                  fontSize: 11.3 * k,
                ),
              ),
            ],
          ),
          style: TextStyle(color: dim, fontSize: 13 * k, letterSpacing: 1.2),
        ),
      ],
    );
  }

  // ---------------- 中控列 ----------------

  Widget _midColumn(double k, Color ink, Color dim, Color accent) {
    final Color ok = widget.theme.ok;
    final Color warn = widget.theme.warn;
    final double w = 154 * k;

    final Widget etch = SizedBox(
      height: 12 * k,
      child: Center(
        child: Text(
          'ARM · 解锁上锁',
          style: TextStyle(
            color: dim,
            fontSize: 9 * k,
            letterSpacing: 1.3 * k,
            fontFamily: 'monospace',
          ),
        ),
      ),
    );

    // ARM 滑动开关：扁轨道 + 左侧滚花金属滑块，点一下切换。
    final Widget armSwitch = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _toggleArm,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 170),
        height: 30 * k,
        width: w,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(8 * k),
          gradient: const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: <Color>[Color(0xFF0A0F15), Color(0xFF141C24)],
          ),
          border: Border.all(color: const Color(0xBF000000)),
          boxShadow:
              _armed
                  ? <BoxShadow>[
                    const BoxShadow(
                      color: Color(0xE6000000),
                      offset: Offset(0, 2),
                    ),
                    BoxShadow(
                      color: ok.withValues(alpha: 0.45),
                      spreadRadius: 1.5,
                    ),
                    const BoxShadow(
                      color: Color(0x12FFFFFF),
                      offset: Offset(0, 1),
                    ),
                  ]
                  : <BoxShadow>[
                    const BoxShadow(
                      color: Color(0xE6000000),
                      offset: Offset(0, 2),
                    ),
                    const BoxShadow(
                      color: Color(0x12FFFFFF),
                      offset: Offset(0, 1),
                    ),
                  ],
        ),
        child: Stack(
          children: <Widget>[
            AnimatedPositioned(
              duration: const Duration(milliseconds: 170),
              curve: const Cubic(0.3, 1.25, 0.5, 1),
              left: _armed ? 118 * k : 4 * k,
              top: 3 * k,
              width: 32 * k,
              height: 22 * k,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(5 * k),
                  gradient: const LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: <Color>[
                      Color(0xFFB4BEC7),
                      Color(0xFF79858F),
                      Color(0xFF4A555F),
                    ],
                    stops: <double>[0, 0.48, 1],
                  ),
                  border: Border.all(color: const Color(0x57FFFFFF)),
                  boxShadow:
                      _armed
                          ? <BoxShadow>[
                            BoxShadow(
                              color: ok.withValues(alpha: 0.85),
                              spreadRadius: 1,
                            ),
                            BoxShadow(
                              color: ok.withValues(alpha: 0.55),
                              blurRadius: 8,
                            ),
                          ]
                          : const <BoxShadow>[
                            BoxShadow(
                              color: Color(0xB3000000),
                              offset: Offset(0, 2),
                              blurRadius: 4,
                            ),
                          ],
                ),
                child: CustomPaint(painter: _KnurlPainter(k: k)),
              ),
            ),
            Positioned.fill(
              child: Center(
                child: Text(
                  _armed ? 'ARMED' : 'SAFE',
                  style: TextStyle(
                    color: _armed ? const Color(0xFF9DF0C0) : warn,
                    fontSize: 11 * k,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 1.6 * k,
                    fontFamily: 'monospace',
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );

    Widget flatButton(
      String label,
      bool held,
      Color onTint,
      VoidCallback onTap,
      ValueChanged<bool> onHold,
    ) {
      return Expanded(
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (_) {
            onHold(true);
            onTap();
          },
          onTapUp: (_) => onHold(false),
          onTapCancel: () => onHold(false),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 60),
            height: 40 * k,
            transform: Matrix4.translationValues(0, held ? 3 * k : 0, 0),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10 * k),
              gradient: const LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: <Color>[
                  Color(0xFF3D4956),
                  Color(0xFF2B3641),
                  Color(0xFF222C36),
                ],
                stops: <double>[0, 0.55, 1],
              ),
              border: Border.all(
                color:
                    _armed
                        ? onTint.withValues(alpha: 0.6)
                        : const Color(0x24FFFFFF),
              ),
              boxShadow:
                  held
                      ? <BoxShadow>[
                        const BoxShadow(
                          color: Color(0x1AFFFFFF),
                          offset: Offset(0, 1),
                        ),
                        const BoxShadow(
                          color: Color(0xFF0D1319),
                          offset: Offset(0, 1),
                        ),
                      ]
                      : <BoxShadow>[
                        const BoxShadow(
                          color: Color(0x1AFFFFFF),
                          offset: Offset(0, 1),
                        ),
                        const BoxShadow(
                          color: Color(0xFF0D1319),
                          offset: Offset(0, 4),
                        ),
                        const BoxShadow(
                          color: Color(0x80000000),
                          offset: Offset(0, 7),
                          blurRadius: 6,
                        ),
                      ],
            ),
            child: Text(
              label,
              style: TextStyle(
                color: _armed ? onTint : const Color(0xFFE3E9EE),
                fontSize: 14 * k,
                fontWeight: FontWeight.w700,
                letterSpacing: 2 * k,
              ),
            ),
          ),
        ),
      );
    }

    final Widget modeSeg = Container(
      width: w,
      height: 27 * k,
      decoration: BoxDecoration(
        color: const Color(0xFF0B1117),
        borderRadius: BorderRadius.circular(7 * k),
        border: Border.all(color: const Color(0xBF000000)),
        boxShadow: const <BoxShadow>[
          BoxShadow(
            color: Color(0xCC000000),
            offset: Offset(0, 2),
            blurRadius: 5,
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Row(
        children: <Widget>[
          for (int i = 0; i < 3; i++)
            Expanded(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => _pickMode(i),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 120),
                  alignment: Alignment.center,
                  color:
                      _mode == i ? const Color(0xFF89959F) : Colors.transparent,
                  child: Text(
                    _modeCn[i],
                    style: TextStyle(
                      color: _mode == i ? const Color(0xFF10161C) : dim,
                      fontSize: 12 * k,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 1 * k,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            SizedBox(
              width: w,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  etch,
                  SizedBox(height: 5 * k),
                  armSwitch,
                  SizedBox(height: 16 * k),
                  SizedBox(
                    height: 40 * k,
                    child: Row(
                      children: <Widget>[
                        flatButton(
                          '起飞',
                          _takeHeld,
                          const Color(0xFF8FF0B6),
                          _takeOff,
                          (bool v) => setState(() => _takeHeld = v),
                        ),
                        SizedBox(width: 8 * k),
                        flatButton(
                          '降落',
                          _landHeld,
                          const Color(0xFFFFC08A),
                          _land,
                          (bool v) => setState(() => _landHeld = v),
                        ),
                      ],
                    ),
                  ),
                  SizedBox(height: 10 * k),
                  modeSeg,
                ],
              ),
            ),
            SizedBox(width: 8 * k),
            SizedBox(
              width: 38 * k,
              child: Column(
                children: <Widget>[
                  SizedBox(height: 17 * k),
                  _camWheel(k, accent),
                  SizedBox(height: 10 * k),
                  SizedBox(
                    height: 27 * k,
                    child: Center(
                      child: Text(
                        '${_camPitch.round()}°',
                        style: TextStyle(
                          color: accent,
                          fontSize: 11 * k,
                          fontWeight: FontWeight.w700,
                          fontFamily: 'monospace',
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        SizedBox(height: 12 * k),
        Container(
          width: 200 * k,
          padding: EdgeInsets.symmetric(vertical: 2 * k),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: <Color>[Color(0xFF3A4652), Color(0xFF222C36)],
            ),
            borderRadius: BorderRadius.circular(3 * k),
            border: Border.all(color: const Color(0x1AFFFFFF)),
          ),
          child: Text(
            'MoVo TX · MODE 2',
            style: TextStyle(
              color: ink.withValues(alpha: 0.62),
              fontSize: 8.5 * k,
              letterSpacing: 1.6 * k,
              fontFamily: 'monospace',
            ),
          ),
        ),
      ],
    );
  }

  /// 镜头俯仰滚轮：竖椭圆滚花轮，上下拖动改俯仰角，松手停。
  Widget _camWheel(double k, Color accent) {
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: (PointerDownEvent e) {
        _wheelPid = e.pointer;
        _wheelLastY = e.localPosition.dy;
      },
      onPointerMove: (PointerMoveEvent e) {
        if (e.pointer != _wheelPid) return;
        final double dy = e.localPosition.dy - _wheelLastY;
        _wheelLastY = e.localPosition.dy;
        final int before = (_camPitch / 10).floor();
        setState(() {
          _camPitch =
              (_camPitch - dy * 0.45 / k).clamp(_kCamMin, _kCamMax).toDouble();
          _ridge = (_ridge - dy / k) % 8;
          if (_ridge < 0) _ridge += 8;
        });
        if ((_camPitch / 10).floor() != before) _click();
        _emitThrottled();
      },
      onPointerUp: (PointerUpEvent e) {
        if (e.pointer == _wheelPid) _wheelPid = null;
      },
      onPointerCancel: (PointerCancelEvent e) {
        if (e.pointer == _wheelPid) _wheelPid = null;
      },
      child: SizedBox(
        width: 38 * k,
        height: 86 * k,
        child: CustomPaint(
          painter: _CamWheelPainter(k: k, ridge: _ridge, accent: accent),
        ),
      ),
    );
  }

  int? _wheelPid;
  double _wheelLastY = 0;
}

// ---------------------------------------------------------------------------
// 云台：触摸 + 弹簧驱动 + CustomPainter
// ---------------------------------------------------------------------------

class _Gimbal extends StatefulWidget {
  const _Gimbal({
    required this.model,
    required this.size,
    required this.left,
    required this.holdY,
    required this.onTick,
  });

  final _StickModel model;
  final double size;
  final bool left;

  /// 松手后 y 轴是否停在原位（左云台油门保留；右云台回中）。
  final bool holdY;
  final VoidCallback? onTick;

  @override
  State<_Gimbal> createState() => _GimbalState();
}

class _GimbalState extends State<_Gimbal> with SingleTickerProviderStateMixin {
  // 不能写成 late 惰性创建：面板没动过就被切走时，dispose 里的 _ticker.dispose()
  // 会第一次触发 createTicker，而那时已经不允许查祖先了。
  late final Ticker _ticker;
  Duration? _last;
  int? _pid;
  double _sx = 0; // 上一次过零判断用的符号
  double _sy = 0;

  @override
  void initState() {
    super.initState();
    _ticker = createTicker(_onTick);
    widget.model.addListener(_sync);
  }

  @override
  void didUpdateWidget(_Gimbal oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.model != widget.model) {
      oldWidget.model.removeListener(_sync);
      widget.model.addListener(_sync);
    }
  }

  @override
  void dispose() {
    widget.model.removeListener(_sync);
    _ticker.dispose();
    super.dispose();
  }

  /// 有回弹要做就开 ticker，到位就停：静止时不占一帧。
  void _sync() {
    if (widget.model.moving) {
      if (!_ticker.isActive) {
        _last = null;
        _ticker.start();
      }
    } else if (_ticker.isActive) {
      _ticker.stop();
      _last = null;
    }
  }

  void _onTick(Duration now) {
    final Duration? last = _last;
    _last = now;
    double dt = last == null ? 0 : (now - last).inMicroseconds / 1e6;
    if (dt > 0.02) dt = 0.02;
    widget.model.step(dt);
    widget.onTick?.call();
    _sync();
  }

  void _update(Offset p) {
    final double c = widget.size / 2;
    final double r = widget.size * _kTouchTravel;
    final double nx = ((p.dx - c) / r).clamp(-1.0, 1.0).toDouble();
    final double ny = (-(p.dy - c) / r).clamp(-1.0, 1.0).toDouble();
    // 过零震一下：手指推过中心时有「咔」的手感。
    if ((_sx == 0 || _sx * nx < 0) && nx != 0) HapticFeedback.selectionClick();
    if ((_sy == 0 || _sy * ny < 0) && ny != 0) HapticFeedback.selectionClick();
    _sx = nx;
    _sy = ny;
    widget.model.jumpTo(nx, ny);
  }

  @override
  Widget build(BuildContext context) {
    final double k = widget.size / 238;
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: (PointerDownEvent e) {
        _pid = e.pointer;
        _sx = 0;
        _sy = 0;
        _update(e.localPosition);
      },
      onPointerMove: (PointerMoveEvent e) {
        if (e.pointer != _pid) return;
        _update(e.localPosition);
      },
      onPointerUp: (PointerUpEvent e) {
        if (e.pointer != _pid) return;
        _pid = null;
        widget.model.setTarget(0, widget.holdY ? widget.model.y : 0);
        widget.onTick?.call();
      },
      onPointerCancel: (PointerCancelEvent e) {
        if (e.pointer != _pid) return;
        _pid = null;
        widget.model.setTarget(0, widget.holdY ? widget.model.y : 0);
        widget.onTick?.call();
      },
      child: SizedBox(
        width: widget.size,
        height: widget.size,
        child: CustomPaint(
          painter: _GimbalPainter(model: widget.model, k: k, left: widget.left),
        ),
      ),
    );
  }
}

/// 云台外观。坐标一律用设计稿单位（238×238），整体乘 [k]。
class _GimbalPainter extends CustomPainter {
  _GimbalPainter({required this.model, required this.k, required this.left})
    : super(repaint: model);

  final _StickModel model;
  final double k;
  final bool left;

  // 法兰 238×238；圆窗中心 (119,119) 半径 90.45；滚筒贯穿圆窗。
  static const double _cylTop = 61.85;
  static const double _cylBottom = 176.05;
  static const double _cylLeft = 14.08;
  static const double _cylRight = 223.92;
  static const Offset _center = Offset(119, 119);
  static const Rect _win = Rect.fromLTRB(28.55, 28.55, 209.45, 209.45);

  static Color _a(Color c, double alpha) => c.withValues(alpha: alpha);

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(k, k);

    _flange(canvas);
    _window(canvas, Offset(model.kx, model.roll));
    _cap(canvas, Offset(119 + model.kx, 119 + model.roll));
    _etchings(canvas);

    canvas.restore();
  }

  void _flange(Canvas canvas) {
    final RRect body = RRect.fromRectAndRadius(
      const Rect.fromLTWH(0, 0, 238, 238),
      const Radius.circular(28.6),
    );
    final Path bodyPath = Path()..addRRect(body);
    // 软投影 + 贴底硬投影。
    canvas.save();
    canvas.translate(0, 7);
    canvas.drawPath(
      bodyPath,
      Paint()
        ..color = const Color(0x73000000)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 12),
    );
    canvas.restore();
    canvas.save();
    canvas.translate(0, 3.6);
    canvas.drawPath(bodyPath, Paint()..color = const Color(0x8C000000));
    canvas.restore();

    canvas.drawPath(
      bodyPath,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[
            Color(0xFF313D49),
            Color(0xFF202A34),
            Color(0xFF131A21),
          ],
          stops: <double>[0, 0.46, 1],
        ).createShader(const Rect.fromLTWH(0, 0, 238, 238)),
    );
    canvas.drawPath(
      bodyPath,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..color = const Color(0x1AFFFFFF),
    );

    // 四角螺丝。
    const List<Offset> screws = <Offset>[
      Offset(17.25, 17.25),
      Offset(220.75, 17.25),
      Offset(17.25, 220.75),
      Offset(220.75, 220.75),
    ];
    for (final Offset o in screws) {
      final Rect r = Rect.fromCircle(center: o, radius: 6.55);
      canvas.drawCircle(
        o + const Offset(0, 1.2),
        6.55,
        Paint()
          ..color = const Color(0xB3000000)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 1.2),
      );
      canvas.drawCircle(
        o,
        6.55,
        Paint()
          ..shader = const RadialGradient(
            center: Alignment(-0.3, -0.4),
            radius: 0.75,
            colors: <Color>[
              Color(0xFF98A3AC),
              Color(0xFF58636D),
              Color(0xFF262E35),
            ],
            stops: <double>[0, 0.55, 1],
          ).createShader(r),
      );
      canvas.drawCircle(
        o,
        6.55,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1
          ..color = const Color(0x40FFFFFF),
      );
      canvas.save();
      canvas.translate(o.dx, o.dy);
      canvas.rotate(math.pi / 4);
      canvas.drawLine(
        const Offset(-2.95, 0),
        const Offset(2.95, 0),
        Paint()
          ..color = const Color(0xFF1A2128)
          ..strokeWidth = 1.5
          ..strokeCap = StrokeCap.round,
      );
      canvas.restore();
    }
  }

  void _window(Canvas canvas, Offset move) {
    final Path winPath = Path()..addOval(_win);
    canvas.save();
    canvas.clipPath(winPath);

    // 圆窗内底：上亮下暗的凹陷。
    canvas.drawRect(
      _win,
      Paint()
        ..shader = const RadialGradient(
          center: Alignment(0, -0.48),
          radius: 0.64,
          colors: <Color>[
            Color(0xFF1B242D),
            Color(0xFF0D1319),
            Color(0xFF06090C),
          ],
          stops: <double>[0, 0.58, 1],
        ).createShader(_win),
    );

    // 滚筒（横置圆柱）：两端伸出圆窗，被圆窗裁掉。
    final RRect cyl = RRect.fromRectAndCorners(
      const Rect.fromLTRB(_cylLeft, _cylTop, _cylRight, _cylBottom),
      topLeft: const Radius.circular(57.1),
      topRight: const Radius.circular(57.1),
      bottomLeft: const Radius.circular(57.1),
      bottomRight: const Radius.circular(57.1),
    );
    final Path cylPath = Path()..addRRect(cyl);
    canvas.drawPath(
      cylPath,
      Paint()
        ..color = const Color(0xCC000000)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 11.9),
    );
    canvas.drawPath(cylPath, Paint()..color = const Color(0xFF070A0D));

    canvas.save();
    canvas.clipPath(cylPath);

    // ---- 动的一层：横槽 / 银垫圈 / 短轴 / 接触阴影，随 (左右位移, 滚转) 走 ----
    canvas.save();
    canvas.translate(move.dx, move.dy);
    _slot(canvas);
    canvas.restore();

    // ---- 静止的光照层：光源固定，只有上面那层在走 —— 「像圆柱」的关键 ----
    final Rect cylRect = cyl.outerRect;
    final Rect leftShade = Rect.fromLTWH(
      cylRect.left,
      cylRect.top,
      cylRect.width * 0.6,
      cylRect.height,
    );
    canvas.drawRect(
      leftShade,
      Paint()
        ..shader = RadialGradient(
          colors: <Color>[const Color(0xBF000000), _a(Colors.black, 0)],
          stops: const <double>[0, 0.6],
        ).createShader(leftShade),
    );
    final Rect rightShade = Rect.fromLTWH(
      cylRect.right - cylRect.width * 0.6,
      cylRect.top,
      cylRect.width * 0.6,
      cylRect.height,
    );
    canvas.drawRect(
      rightShade,
      Paint()
        ..shader = RadialGradient(
          colors: <Color>[const Color(0xBF000000), _a(Colors.black, 0)],
          stops: const <double>[0, 0.6],
        ).createShader(rightShade),
    );
    canvas.drawRect(
      cylRect,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: <Color>[
            Color(0xFF000000),
            Color(0xFF3A3D40),
            Color(0x4DFFFFFF),
            Color(0x14FFFFFF),
            Color(0xFF17181A),
            Color(0xFF0A0A0B),
            Color(0x1AFFFFFF),
            Color(0xFF000000),
          ],
          stops: <double>[0, 0.12, 0.30, 0.40, 0.61, 0.83, 0.91, 1],
        ).createShader(cylRect),
    );

    // ---- 刻度：固定在滚筒两端的框架上，不随滚筒滚，所以推到头也在 ----
    _ticks(canvas);

    // ---- 红色十字标记：竖线跟左右位移，横线跟滚筒滚转 ----
    final Paint redFill =
        Paint()
          ..color = const Color(0xFFFF3B30)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3.5);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(119 + move.dx - 0.95, _cylTop, 1.9, _cylBottom - _cylTop),
        const Radius.circular(1.2),
      ),
      redFill,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(
          _cylLeft,
          118.95 + move.dy - 0.95,
          _cylRight - _cylLeft,
          1.9,
        ),
        const Radius.circular(1.2),
      ),
      redFill,
    );
    final Paint redCore =
        Paint()
          ..color = const Color(0xFFFF3B30)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.9
          ..maskFilter = null;
    canvas.drawLine(
      Offset(119 + move.dx, _cylTop),
      Offset(119 + move.dx, _cylBottom),
      redCore,
    );
    canvas.drawLine(
      Offset(_cylLeft, 118.95 + move.dy),
      Offset(_cylRight, 118.95 + move.dy),
      redCore,
    );

    // ---- 圆窗内缘暗角：法兰对滚筒的遮光 ----
    canvas.drawRect(
      _win,
      Paint()
        ..shader = const RadialGradient(
          colors: <Color>[
            Color(0x00000000),
            Color(0x8C000000),
            Color(0xD9000000),
          ],
          stops: <double>[0.58, 0.88, 1],
        ).createShader(_win),
    );
    canvas.restore(); // 圆窗裁剪
    canvas.drawCircle(
      _center,
      90.45,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..color = const Color(0xB3000000),
    );
    canvas.restore();
  }

  /// 横槽 + 槽里的银垫圈 / 短轴 / 接触阴影（已处于位移坐标系内）。
  void _slot(Canvas canvas) {
    final RRect slot = RRect.fromRectAndRadius(
      const Rect.fromLTWH(51.15, 76.15, 135.7, 19),
      const Radius.circular(9.5),
    );
    final Rect slotRect = slot.outerRect;
    canvas.drawRRect(
      slot,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: <Color>[
            Color(0xFF030507),
            Color(0xFF090E13),
            Color(0xFF141C23),
          ],
          stops: <double>[0, 0.58, 1],
        ).createShader(slotRect),
    );
    // 槽口上沿的投影。
    canvas.save();
    canvas.clipRRect(slot, doAntiAlias: true);
    canvas.drawRect(
      Rect.fromLTWH(
        slotRect.left,
        slotRect.top,
        slotRect.width,
        slotRect.height * 0.5,
      ),
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: <Color>[Color(0xF5000000), Color(0x00000000)],
        ).createShader(
          Rect.fromLTWH(
            slotRect.left,
            slotRect.top,
            slotRect.width,
            slotRect.height * 0.5,
          ),
        ),
    );
    canvas.restore();
    // 槽外沿的一道高光。
    canvas.drawRRect(
      RRect.fromRectAndRadius(slotRect.inflate(1), const Radius.circular(10.5)),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..color = const Color(0x12FFFFFF),
    );

    // 银垫圈（照片里银色扇面的回收位置）。
    final Rect washer = Rect.fromCenter(
      center: const Offset(119, 86.3),
      width: 38.1,
      height: 13.1,
    );
    canvas.drawOval(
      washer,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.bottomLeft,
          end: Alignment.topRight,
          colors: <Color>[
            Color(0xFFDFE3E6),
            Color(0xFF8D9296),
            Color(0xFFE8EBED),
          ],
          stops: <double>[0, 0.46, 1],
        ).createShader(washer),
    );
    // 从帽底插进槽里的短轴。
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(113.05, 78.55, 11.9, 15.5),
        const Radius.circular(3.6),
      ),
      Paint()
        ..shader = const LinearGradient(
          colors: <Color>[
            Color(0xFF1E252C),
            Color(0xFF7D8791),
            Color(0xFF46505A),
            Color(0xFF141A20),
          ],
          stops: <double>[0, 0.38, 0.62, 1],
        ).createShader(const Rect.fromLTWH(113.05, 78.55, 11.9, 15.5)),
    );
    // 接触阴影：帽把槽里的光挡住。
    final Rect contact = Rect.fromCenter(
      center: const Offset(119, 85.65),
      width: 42.8,
      height: 16.7,
    );
    canvas.drawOval(
      contact,
      Paint()
        ..shader = const RadialGradient(
          center: Alignment(0, 0.1),
          radius: 0.5,
          colors: <Color>[
            Color(0xD1000000),
            Color(0x73000000),
            Color(0x00000000),
          ],
          stops: <double>[0, 0.42, 0.72],
        ).createShader(contact),
    );
  }

  /// 四向刻度：上下两排量左右位移，左右两列量滚筒滚转；正中一根加长加粗。
  void _ticks(Canvas canvas) {
    final Paint tick = Paint()..color = const Color(0xE6DEE6ED);
    for (double x = 39.26; x <= 198.7; x += 10.7) {
      canvas.drawRect(Rect.fromLTWH(x, 67.75, 1.4, 8.3), tick);
      canvas.drawRect(Rect.fromLTWH(x, 161.85, 1.4, 8.3), tick);
    }
    for (double y = 82.41; y <= 155.49; y += 10.7) {
      canvas.drawRect(Rect.fromLTWH(30.78, y, 8.3, 1.4), tick);
      canvas.drawRect(Rect.fromLTWH(198.58, y, 8.3, 1.4), tick);
    }
    final Paint glow =
        Paint()
          ..color = const Color(0x73F6F9FB)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2.4);
    final Paint core = Paint()..color = const Color(0xFFF6F9FB);
    const List<Rect> mains = <Rect>[
      Rect.fromLTWH(117.7, 61.85, 2.6, 17.8), // 上
      Rect.fromLTWH(117.7, 158.25, 2.6, 17.8), // 下
      Rect.fromLTWH(24.88, 117.65, 17.8, 2.6), // 左
      Rect.fromLTWH(195.18, 117.65, 17.8, 2.6), // 右
    ];
    for (final Rect r in mains) {
      final RRect rr = RRect.fromRectAndRadius(r, const Radius.circular(1.2));
      canvas.drawRRect(rr, glow);
      canvas.drawRRect(rr, core);
    }
  }

  /// 摇杆帽：左 = 高筒滚花帽，右 = 矮碟辐射齿。
  void _cap(Canvas canvas, Offset c) {
    const double r = 26.2;
    canvas.drawCircle(
      c + const Offset(0, 5.9),
      r,
      Paint()
        ..color = const Color(0xA6000000)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5.9),
    );

    final List<Color> cols;
    final List<double> degs;
    final double from;
    if (left) {
      cols = const <Color>[
        Color(0xFFF3F6F8),
        Color(0xFF566068),
        Color(0xFFE8EDF0),
        Color(0xFF8A949C),
        Color(0xFFD3DAE0),
        Color(0xFF69737B),
        Color(0xFFEEF2F4),
        Color(0xFF58626A),
        Color(0xFFF3F6F8),
      ];
      degs = const <double>[0, 46, 68, 118, 150, 200, 238, 298, 326, 360];
      from = -25;
    } else {
      cols = const <Color>[
        Color(0xFFEEF2F5),
        Color(0xFF5D666E),
        Color(0xFFE2E8EC),
        Color(0xFF7F8991),
        Color(0xFFF1F4F6),
        Color(0xFF636D75),
        Color(0xFFE9EEF1),
        Color(0xFF808A92),
      ];
      degs = const <double>[0, 45, 90, 135, 180, 225, 270, 315, 360];
      from = 10;
    }
    // 硬边扇面：每段起点、终点各放一个同色 stop。
    final List<Color> colors = <Color>[];
    final List<double> stops = <double>[];
    for (int i = 0; i < cols.length; i++) {
      colors
        ..add(cols[i])
        ..add(cols[i]);
      stops
        ..add(degs[i] / 360)
        ..add(degs[i + 1] / 360);
    }

    canvas.save();
    canvas.clipPath(Path()..addOval(Rect.fromCircle(center: c, radius: r)));
    canvas.drawCircle(
      c,
      r,
      Paint()
        ..shader = SweepGradient(
          colors: colors,
          stops: stops,
          // SweepGradient 从正右方顺时针起算；CSS 圆锥渐变从正上方起算。
          transform: GradientRotation(-math.pi / 2 + from * math.pi / 180),
        ).createShader(Rect.fromCircle(center: c, radius: r)),
    );
    if (left) {
      // 滚花：同心细环。
      final Paint ring =
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.2
            ..color = const Color(0x38000000);
      for (double rr = 4.8; rr < r; rr += 4.8) {
        canvas.drawCircle(c, rr, ring);
      }
    } else {
      // 辐射齿：每 9° 一道细暗线。
      final Paint tooth =
          Paint()
            ..strokeWidth = 0.9
            ..color = const Color(0x29000000);
      for (int a = 0; a < 40; a++) {
        final double rad = a * 9 * math.pi / 180;
        canvas.drawLine(
          c + Offset(math.cos(rad), math.sin(rad)) * 6,
          c + Offset(math.cos(rad), math.sin(rad)) * r,
          tooth,
        );
      }
    }
    // 帽底部的内阴影。
    canvas.drawCircle(
      c + const Offset(0, -3.6),
      r,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 7.2
        ..color = const Color(0x66000000)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2.4),
    );
    canvas.restore();
    canvas.drawCircle(
      c,
      r,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..color = const Color(0x8CFFFFFF),
    );
    canvas.drawCircle(c, 5.76, Paint()..color = const Color(0xFF1A2127));
  }

  /// 法兰上的刻字与底部红色静态回中线。
  void _etchings(Canvas canvas) {
    final RRect mark = RRect.fromRectAndRadius(
      const Rect.fromLTWH(117.8, 204.7, 2.4, 9.5),
      const Radius.circular(1.2),
    );
    canvas.drawRRect(
      mark,
      Paint()
        ..color = const Color(0x80CC2222)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 1.8),
    );
    canvas.drawRRect(mark, Paint()..color = const Color(0xFFCC2222));
    _label(canvas, 'T5', 35.7);
    _label(canvas, 'T3', 50);
  }

  void _label(Canvas canvas, String text, double top) {
    final TextPainter tp = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          color: const Color(0xD1AAB4BE),
          fontSize: 9.5,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.95,
          fontFamily: 'monospace',
          shadows: const <Shadow>[
            Shadow(offset: Offset(0, 1.2), color: Color(0xD9000000)),
          ],
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, Offset(238 - 29.8 - tp.width, top));
  }

  @override
  bool shouldRepaint(_GimbalPainter oldDelegate) =>
      oldDelegate.model != model ||
      oldDelegate.k != k ||
      oldDelegate.left != left;
}

/// 左右握把区的虚线：提醒这两条带里不放控件（系统手势保留区）。
class _GripPainter extends CustomPainter {
  _GripPainter({required this.k, required this.color});

  final double k;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final Paint p =
        Paint()
          ..color = color
          ..strokeWidth = 1;
    for (final double x in <double>[52 * k, size.width - 52 * k]) {
      for (double y = 0; y < size.height; y += 8 * k) {
        canvas.drawLine(
          Offset(x, y),
          Offset(x, math.min(y + 4 * k, size.height)),
          p,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_GripPainter oldDelegate) =>
      oldDelegate.k != k || oldDelegate.color != color;
}

/// ARM 开关滑块上的竖向滚花。
class _KnurlPainter extends CustomPainter {
  _KnurlPainter({required this.k});

  final double k;

  @override
  void paint(Canvas canvas, Size size) {
    final Paint p =
        Paint()
          ..color = const Color(0x4D000000)
          ..strokeWidth = 1;
    for (double x = 0; x <= size.width; x += 3 * k) {
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), p);
    }
  }

  @override
  bool shouldRepaint(_KnurlPainter oldDelegate) => oldDelegate.k != k;
}

/// 镜头俯仰滚轮：竖椭圆滚花轮，中间一道琥珀色指示线。
class _CamWheelPainter extends CustomPainter {
  _CamWheelPainter({
    required this.k,
    required this.ridge,
    required this.accent,
  });

  final double k;

  /// 滚花位移（0..8，单位 = 设计稿像素）。
  final double ridge;

  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(k, k);
    const Rect box = Rect.fromLTWH(0, 0, 38, 86);
    final Path oval = Path()..addOval(box);
    canvas.save();
    canvas.clipPath(oval);
    canvas.drawRect(
      box,
      Paint()
        ..shader = const LinearGradient(
          colors: <Color>[
            Color(0xFF0D1319),
            Color(0xFF3C4955),
            Color(0xFF71808C),
            Color(0xFF3C4955),
            Color(0xFF0D1319),
          ],
          stops: <double>[0, 0.3, 0.5, 0.7, 1],
        ).createShader(box),
    );
    // 滚花：亮脊 + 暗沟，周期 7。
    final Paint ridgeLit = Paint()..color = const Color(0x3DFFFFFF);
    final Paint ridgeDark = Paint()..color = const Color(0x6B000000);
    for (double y = ridge - 49; y < 93; y += 7) {
      canvas.drawRect(Rect.fromLTWH(2, y, 34, 2.5), ridgeLit);
      canvas.drawRect(Rect.fromLTWH(2, y + 2.5, 34, 2.5), ridgeDark);
    }
    // 两端明暗，做出轮子侧视的鼓形。
    final Rect vig = Rect.fromCenter(
      center: box.center,
      width: 47.1,
      height: 86,
    );
    canvas.drawRect(
      vig,
      Paint()
        ..shader = const RadialGradient(
          colors: <Color>[Color(0x00000000), Color(0x9E000000)],
          stops: <double>[0.55, 1],
        ).createShader(vig),
    );
    // 琥珀色指示线。
    final RRect line = RRect.fromRectAndRadius(
      const Rect.fromLTWH(2, 40.5, 34, 5),
      const Radius.circular(1),
    );
    canvas.drawRRect(
      line,
      Paint()
        ..color = accent.withValues(alpha: 0.8)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2.5),
    );
    canvas.drawRRect(
      line,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: <Color>[
            Color.lerp(accent, Colors.white, 0.28)!,
            Color.lerp(accent, Colors.black, 0.22)!,
          ],
        ).createShader(line.outerRect),
    );
    canvas.restore();
    canvas.drawPath(
      oval,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = const Color(0xD9000000),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_CamWheelPainter oldDelegate) =>
      oldDelegate.ridge != ridge ||
      oldDelegate.k != k ||
      oldDelegate.accent != accent;
}
