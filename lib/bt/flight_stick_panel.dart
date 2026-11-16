import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'keyboard_theme.dart';

/// 穿越机 / 飞行手柄界面（产品的第 ③ 种模式）。
///
/// **这一版只做界面与状态聚合**：Report 5（Joystick，ABS 轴 + HAT）还没进描述符，
/// 所以 [onChannels] 目前没有调用方。通道值按 1000–2000 的 PWM 计算好，
/// 以后接 HID 时直接映射到 X/Y/Z/Rz + 10 个按键即可。
///
/// 版面重排的由来：原型 `飞行手柄-穿越机.html` 用固定 2.1:1 的手柄外形 + 绝对定位，
/// 换到手机实际可用的横屏区域里，右侧 MODE 拨杆被挤成一小块、中间四根滑轨两侧留大片空白。
/// 这里改成**三列 Flex 自适应**：左（微调 / 旋钮 / 油门杆）· 中（遥测 + 四滑轨）·
/// 右（模式 / 云台轮 / 右杆），每一列内部都用 Expanded 撑满，任何屏幕比例下都没有空档。
class FlightStickPanel extends StatefulWidget {
  const FlightStickPanel({
    super.key,
    required this.scale,
    required this.theme,
    this.deviceName = '',
    this.onChannels,
    this.onEditLayout,
  });

  final double scale;
  final String deviceName;

  /// 当前键盘皮肤（2026-11-16 用户要求：飞行面板也要能换皮）。
  /// 底色 / 仪表盘 / 字色 / 强调色全部跟皮肤走，换肤立刻生效。
  final KeyboardTheme theme;

  /// 通道输出：{'CH1': 1500, ...}。当前版本不接发送端（描述符里没有 Joystick 集合）。
  final ValueChanged<Map<String, int>>? onChannels;

  final VoidCallback? onEditLayout;

  @override
  State<FlightStickPanel> createState() => _FlightStickPanelState();
}

class _FlightStickPanelState extends State<FlightStickPanel> {
  // 色板全部从当前皮肤派生（换皮实时生效）。
  KeyboardTheme get _t => widget.theme;
  Color get _bg => _t.page;
  Color get _plateTop => _t.plateTop;
  Color get _ink => _t.capInk;
  Color get _dim => _t.capSub;
  Color get _cy => _t.accent;
  Color get _am => _t.warn;
  Color get _rd => _t.warn;
  Color get _ol => _t.accent;

  /// 深一档面板色（滑轨槽、按钮底），由 plateBottom 派生。
  Color get _plateDeep => _t.plateBottom;

  // ---- 状态 ----
  bool _armed = false;
  int _modeStep = 1; // 0 ANGLE / 1 ACRO / 2 MANUAL
  bool _thrHold = false; // 油门保持（false = 松手回中）
  double _thr = 0; // 0..1
  final double _yaw = 0; // -1..1（偏航暂由微调通道表达，摇杆留给油门列）
  double _pitch = 0;
  double _roll = 0;
  double _gimbal = 0; // -45..45
  double _gimbalR = 0; // -120..120
  double _rate = 60;
  double _expo = 50;
  int _trimThr = 0;
  int _trimYaw = 0;

  /// 面板内提示（替代 SnackBar 白条），1.6s 自动清空。
  String _msg = '';
  Timer? _msgTimer;

  @override
  void dispose() {
    _msgTimer?.cancel();
    super.dispose();
  }

  static const List<String> _modeNames = <String>['ANGLE', 'ACRO', 'MANUAL'];
  static const List<String> _modeCn = <String>['自稳', '特技', '手动'];

  int _pwm(double v) => (1500 + v.clamp(-1.0, 1.0) * 500).round();
  int _pwm01(double v) => (1000 + v.clamp(0.0, 1.0) * 1000).round();

  Map<String, int> get _channels => <String, int>{
        'CH1': _pwm(_roll),
        'CH2': _pwm(_pitch),
        'CH3': _pwm01(_thr),
        'CH4': _pwm(_yaw + _trimYaw * 0.04),
        'CH5': _armed ? 2000 : 1000,
        'CH6': <int>[1250, 1500, 1750][_modeStep],
        'CH7': (1000 + (_gimbal + 45) / 90 * 1000).round(),
        'CH8': (1500 + _gimbalR / 120 * 500).round(),
        'CH9': (1000 + _rate / 100 * 1000).round(),
        'CH10': (1000 + _expo / 100 * 1000).round(),
      };

  void _emit() => widget.onChannels?.call(_channels);

  /// 操作反馈不再用 SnackBar：那条白底横条会横跨整个面板底部，
  /// 在飞行面板上既挡滑轨又跳眼。改成面板内的一行小胶囊，1.6s 自己消失。
  void _snack(String text) {
    _msgTimer?.cancel();
    setState(() => _msg = text);
    _msgTimer = Timer(const Duration(milliseconds: 1600), () {
      if (mounted) setState(() => _msg = '');
    });
  }

  void _toggleArm() {
    if (_armed) {
      setState(() => _armed = false);
      _emit();
      _snack('上锁 · 电机停转');
      return;
    }
    if (_thr > 0.30) {
      _snack('油门 ${(_thr * 100).round()}%，先收到底再解锁');
      return;
    }
    setState(() => _armed = true);
    _emit();
    _snack('已解锁 · 桨叶怠速');
  }

  @override
  Widget build(BuildContext context) {
    final double s = widget.scale;
    return Column(
      children: <Widget>[
        Expanded(
          child: Stack(
            children: <Widget>[
              Positioned.fill(
                child: Container(
                  // 底部特意留厚一点：油门杆、四滑轨的「0 位」都在最下方，
                  // 手感上是「从屏幕下缘往上推」，得让起手点远离系统手势区。
                  padding: EdgeInsets.fromLTRB(8 * s, 8 * s, 8 * s, 18 * s),
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: <Color>[_plateTop, _bg],
                    ),
                    borderRadius: BorderRadius.circular(14 * s),
                    border: Border.all(color: const Color(0x1FFFFFFF)),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      Expanded(flex: 3, child: _leftColumn(s)),
                      SizedBox(width: 8 * s),
                      Expanded(flex: 4, child: _centerColumn(s)),
                      SizedBox(width: 8 * s),
                      Expanded(flex: 3, child: _rightColumn(s)),
                    ],
                  ),
                ),
              ),
              if (_msg.isNotEmpty)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 8 * s,
                  child: Center(child: _msgPill(s)),
                ),
            ],
          ),
        ),
      ],
    );
  }

  /// 面板内提示胶囊：深底 + 青字，压在三列之上的一行，不挡滑轨也不挡摇杆。
  Widget _msgPill(double s) => Container(
        padding: EdgeInsets.symmetric(horizontal: 12 * s, vertical: 5 * s),
        decoration: BoxDecoration(
          color: const Color(0xE60B1014),
          borderRadius: BorderRadius.circular(20 * s),
          border: Border.all(color: _cy.withValues(alpha: 0.45)),
        ),
        child: Text(
          _msg,
          style: TextStyle(
            color: _cy,
            fontSize: 10.5 * s,
            fontWeight: FontWeight.w600,
            letterSpacing: 0.3,
          ),
        ),
      );

  // ---------------- 顶部三键 ----------------

  /// 解锁 / 起飞 / 降落：不再单占一整行，收成中列遥测屏下方的一条等分按键。
  /// 三个键都是低频操作，占掉整行宽度不划算，留给滑轨和摇杆更值。
  Widget _trio(double s) => SizedBox(
        height: 28 * s,
        child: Row(
          children: <Widget>[
            Expanded(
              child: _tbtn(s, _armed ? '已解锁' : '解锁', _armed, _toggleArm,
                  armed: true),
            ),
            SizedBox(width: 5 * s),
            Expanded(child: _tbtn(s, '起飞', false, _takeOff)),
            SizedBox(width: 5 * s),
            Expanded(child: _tbtn(s, '降落', false, _land)),
          ],
        ),
      );

  Widget _tbtn(double s, String label, bool on, VoidCallback onTap,
      {bool armed = false}) {
    final Color tint = on ? _cy : (armed ? const Color(0xFFFFD9D3) : _ink);
    return GestureDetector(
      onTap: onTap,
      child: Container(
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: on ? _cy.withValues(alpha: 0.18) : _plateTop,
          borderRadius: BorderRadius.circular(7 * s),
          border: Border.all(
            color: on ? _cy : const Color(0x22FFFFFF),
            width: 1,
          ),
        ),
        child: Text(
          label,
          maxLines: 1,
          style: TextStyle(
              color: tint, fontSize: 11 * s, fontWeight: FontWeight.w600),
        ),
      ),
    );
  }

  void _takeOff() {
    if (!_armed) {
      _snack('先解锁再起飞');
      return;
    }
    setState(() => _thr = 0.56);
    _emit();
    _snack('起飞 · 油门 56% 悬停');
  }

  void _land() {
    if (!_armed) {
      _snack('电机没转，不用降落');
      return;
    }
    setState(() => _thr = 0);
    _emit();
    _snack('降落 · 落地断油门');
  }

  // ---------------- 左列：微调 / 旋钮 / 油门杆 ----------------

  Widget _leftColumn(double s) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Text('微调 T${_trimThr >= 0 ? '+' : ''}$_trimThr',
                  style: TextStyle(color: _dim, fontSize: 10 * s)),
              const Spacer(),
              Text('Y${_trimYaw >= 0 ? '+' : ''}$_trimYaw',
                  style: TextStyle(color: _dim, fontSize: 10 * s)),
            ],
          ),
          SizedBox(height: 4 * s),
          SizedBox(height: 92 * s, child: Center(child: _trimPad(s))),
          SizedBox(height: 6 * s),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: <Widget>[
              _dial(s),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text('油门保持',
                      style: TextStyle(color: _dim, fontSize: 10 * s)),
                  SizedBox(height: 4 * s),
                  GestureDetector(
                    onTap: () {
                      setState(() => _thrHold = !_thrHold);
                      _snack(_thrHold ? '油门保持：松手停在原位' : '油门回中：松手自动归零');
                    },
                    child: Container(
                      width: 52 * s,
                      height: 26 * s,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: _thrHold
                            ? _cy.withValues(alpha: 0.18)
                            : _plateDeep,
                        borderRadius: BorderRadius.circular(13 * s),
                        border: Border.all(
                            color: _thrHold ? _cy : const Color(0x22FFFFFF)),
                      ),
                      child: Text(_thrHold ? 'ON' : 'OFF',
                          style: TextStyle(
                              color: _thrHold ? _cy : _dim,
                              fontSize: 10 * s,
                              fontWeight: FontWeight.w700)),
                    ),
                  ),
                ],
              ),
            ],
          ),
          SizedBox(height: 6 * s),
          Expanded(child: _throttle(s)),
        ],
      );

  /// 四向微调：上/下改油门微调，左/右改偏航微调，中间归零。
  Widget _trimPad(double s) {
    Widget b(IconData icon, VoidCallback onTap) => GestureDetector(
          onTap: onTap,
          child: Container(
            decoration: const BoxDecoration(
              shape: BoxShape.circle,
              gradient: RadialGradient(
                  colors: <Color>[Color(0xFF333B42), Color(0xFF14181C)]),
            ),
            child: Icon(icon, size: 15 * s, color: _ink),
          ),
        );
    return AspectRatio(
      aspectRatio: 1,
      child: LayoutBuilder(
        builder: (BuildContext ctx, BoxConstraints c) {
          final double a = math.min(c.maxWidth, c.maxHeight);
          final double d = a * 0.30;
          return SizedBox(
            width: a,
            height: a,
            child: Stack(
              children: <Widget>[
                Positioned(
                  left: (a - d) / 2,
                  top: 0,
                  width: d,
                  height: d,
                  child: b(Icons.keyboard_arrow_up, () {
                    setState(() => _trimThr = math.min(5, _trimThr + 1));
                    _snack('油门微调 +$_trimThr');
                  }),
                ),
                Positioned(
                  left: (a - d) / 2,
                  bottom: 0,
                  width: d,
                  height: d,
                  child: b(Icons.keyboard_arrow_down, () {
                    setState(() => _trimThr = math.max(-5, _trimThr - 1));
                    _snack('油门微调 $_trimThr');
                  }),
                ),
                Positioned(
                  left: 0,
                  top: (a - d) / 2,
                  width: d,
                  height: d,
                  child: b(Icons.keyboard_arrow_left, () {
                    setState(() => _trimYaw = math.max(-6, _trimYaw - 1));
                    _snack('偏航微调 $_trimYaw');
                  }),
                ),
                Positioned(
                  right: 0,
                  top: (a - d) / 2,
                  width: d,
                  height: d,
                  child: b(Icons.keyboard_arrow_right, () {
                    setState(() => _trimYaw = math.min(6, _trimYaw + 1));
                    _snack('偏航微调 +$_trimYaw');
                  }),
                ),
                Positioned(
                  left: a * 0.34,
                  top: a * 0.34,
                  width: a * 0.32,
                  height: a * 0.32,
                  child: GestureDetector(
                    onTap: () => setState(() {
                      _trimThr = 0;
                      _trimYaw = 0;
                    }),
                    child: Container(
                      decoration: const BoxDecoration(
                        shape: BoxShape.circle,
                        gradient: RadialGradient(colors: <Color>[
                          Color(0xFF343C43),
                          Color(0xFF161B1F),
                        ]),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _dial(double s) => GestureDetector(
        onTap: () {
          setState(() => _thrHold = !_thrHold);
          _snack(_thrHold ? '油门保持' : '油门回中');
        },
        child: Container(
          width: 46 * s,
          height: 46 * s,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            gradient: const RadialGradient(
                colors: <Color>[Color(0xFF2F363C), Color(0xFF0A0D0F)]),
            border: Border.all(
                color: _thrHold ? _cy : const Color(0x22FFFFFF), width: 1.2),
          ),
          child: Align(
            alignment: Alignment.topCenter,
            child: Container(
              margin: EdgeInsets.only(top: 4 * s),
              width: 3 * s,
              height: 9 * s,
              decoration: BoxDecoration(
                color: _rd,
                borderRadius: BorderRadius.circular(2 * s),
                boxShadow: <BoxShadow>[
                  BoxShadow(color: _rd.withValues(alpha: 0.5), blurRadius: 6)
                ],
              ),
            ),
          ),
        ),
      );

  /// 油门杆：竖向行程，松手按「保持 / 回中」决定停在原位还是回零。
  Widget _throttle(double s) {
    return LayoutBuilder(
      builder: (BuildContext ctx, BoxConstraints c) {
        void update(Offset p) {
          final double v = 1 - (p.dy / c.maxHeight).clamp(0.0, 1.0).toDouble();
          setState(() => _thr = v.clamp(0.0, 1.0).toDouble());
          _emit();
        }

        return GestureDetector(
          onPanStart: (DragStartDetails d) =>
              update(d.localPosition),
          onPanUpdate: (DragUpdateDetails d) => update(d.localPosition),
          onPanEnd: (_) {
            if (!_thrHold) {
              setState(() => _thr = _trimThr * 0.05);
              _emit();
            }
          },
          onPanCancel: () {
            if (!_thrHold) {
              setState(() => _thr = _trimThr * 0.05);
              _emit();
            }
          },
          child: Container(
            decoration: BoxDecoration(
              color: const Color(0xFF0E1317),
              borderRadius: BorderRadius.circular(10 * s),
              border: Border.all(color: const Color(0x1FFFFFFF)),
            ),
            child: Stack(
              children: <Widget>[
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  height: c.maxHeight * _thr,
                  child: Container(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(9 * s),
                      gradient: LinearGradient(
                        begin: Alignment.bottomCenter,
                        end: Alignment.topCenter,
                        colors: <Color>[
                          _cy.withValues(alpha: 0.28),
                          _cy.withValues(alpha: 0.04),
                        ],
                      ),
                    ),
                  ),
                ),
                Center(
                  child: Text(
                    '油门 ${(_thr * 100).round()}%',
                    style: TextStyle(
                      color: _cy,
                      fontSize: 12 * s,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.4,
                    ),
                  ),
                ),
                Positioned(
                  left: 6 * s,
                  right: 6 * s,
                  bottom: c.maxHeight * _thr - 8 * s,
                  child: Container(
                    height: 16 * s,
                    decoration: BoxDecoration(
                      color: _plateTop,
                      borderRadius: BorderRadius.circular(4 * s),
                      border: Border.all(color: const Color(0x33FFFFFF)),
                      boxShadow: const <BoxShadow>[
                        BoxShadow(color: Color(0xAA000000), blurRadius: 6)
                      ],
                    ),
                    child: Center(
                      child: Container(
                        height: 2 * s,
                        margin: EdgeInsets.symmetric(horizontal: 8 * s),
                        color: _rd,
                      ),
                    ),
                  ),
                ),
                Positioned(
                  left: 6 * s,
                  top: 6 * s,
                  child: Text('100', style: TextStyle(color: _dim, fontSize: 9 * s)),
                ),
                Positioned(
                  left: 6 * s,
                  bottom: 6 * s,
                  child: Text('0', style: TextStyle(color: _dim, fontSize: 9 * s)),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  // ---------------- 中列：遥测 + 四滑轨 ----------------

  Widget _centerColumn(double s) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          _oled(s),
          SizedBox(height: 5 * s),
          _trio(s),
          SizedBox(height: 6 * s),
          Expanded(child: _rails(s)),
        ],
      );

  Widget _oled(double s) => Container(
        padding: EdgeInsets.symmetric(horizontal: 10 * s, vertical: 6 * s),
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: <Color>[Color(0xFF06110D), Color(0xFF010303)],
          ),
          borderRadius: BorderRadius.circular(7 * s),
          border: Border.all(color: const Color(0x1FFFFFFF)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Row(
              children: <Widget>[
                Text(_armed ? 'ARMED' : 'SAFE',
                    style: TextStyle(
                        color: _armed ? _ol : _am,
                        fontSize: 10 * s,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 1)),
                const Spacer(),
                Text(_modeNames[_modeStep],
                    style: TextStyle(color: _ol, fontSize: 10 * s)),
                const Spacer(),
                Text('00:00', style: TextStyle(color: _ol, fontSize: 10 * s)),
              ],
            ),
            SizedBox(height: 3 * s),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: <Widget>[
                _metric(s, '0.0', 'M'),
                _metric(s, '0', 'KM/H'),
                _metric(s, '16.8', 'V'),
              ],
            ),
          ],
        ),
      );

  Widget _metric(double s, String value, String unit) => Row(
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: <Widget>[
          Text(value,
              style: TextStyle(
                  color: _ol,
                  fontSize: 15 * s,
                  fontWeight: FontWeight.w700,
                  fontFeatures: const <FontFeature>[
                    FontFeature.tabularFigures()
                  ])),
          SizedBox(width: 3 * s),
          Text(unit, style: TextStyle(color: const Color(0xFF4E8F80), fontSize: 8 * s)),
        ],
      );

  Widget _rails(double s) => Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Expanded(
              child: _rail(s, 'P', _gimbal, -45, 45, (double v) {
            setState(() => _gimbal = v);
            _emit();
          }, unit: '°')),
          Expanded(
              child: _rail(s, 'R', _gimbalR, -120, 120, (double v) {
            setState(() => _gimbalR = v);
            _emit();
          }, unit: '°')),
          Expanded(
              child: _rail(s, 'RATE', _rate, 20, 100, (double v) {
            setState(() => _rate = v);
            _emit();
          }, unit: '%', accentRed: true)),
          Expanded(
              child: _rail(s, 'EXPO', _expo, 0, 100, (double v) {
            setState(() => _expo = v);
            _emit();
          }, unit: '%')),
        ],
      );

  Widget _rail(
    double s,
    String label,
    double value,
    double lo,
    double hi,
    ValueChanged<double> onChanged, {
    String unit = '',
    bool accentRed = false,
  }) {
    return Column(
      children: <Widget>[
        Text(label,
            style: TextStyle(
                color: accentRed ? _rd : _dim,
                fontSize: 9.5 * s,
                fontWeight: FontWeight.w600)),
        SizedBox(height: 4 * s),
        Expanded(
          child: LayoutBuilder(
            builder: (BuildContext ctx, BoxConstraints c) {
              final double h = c.maxHeight;
              final double knob = 14 * s;
              final double t = ((hi - value) / (hi - lo)).clamp(0.0, 1.0).toDouble();

              void update(Offset p) {
                final double raw = (p.dy / h).clamp(0.0, 1.0).toDouble();
                onChanged(hi - (hi - lo) * raw);
              }

              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                onPanStart: (DragStartDetails d) => update(d.localPosition),
                onPanUpdate: (DragUpdateDetails d) => update(d.localPosition),
                onTapDown: (TapDownDetails d) => update(d.localPosition),
                child: Stack(
                  children: <Widget>[
                    Positioned(
                      left: 0,
                      right: 0,
                      top: 0,
                      bottom: 0,
                      child: Container(
                        margin: EdgeInsets.symmetric(horizontal: 7 * s),
                        decoration: BoxDecoration(
                          gradient: const LinearGradient(
                            colors: <Color>[
                              Color(0xFF06090B),
                              Color(0xFF181D22),
                              Color(0xFF06090B)
                            ],
                          ),
                          borderRadius: BorderRadius.circular(4 * s),
                          border: Border.all(color: const Color(0x33000000)),
                        ),
                      ),
                    ),
                    Positioned(
                      left: 4 * s,
                      right: 4 * s,
                      top: (h - knob) * t,
                      child: Container(
                        height: knob,
                        decoration: BoxDecoration(
                          gradient: const LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: <Color>[Color(0xFF3A424A), Color(0xFF14181C)],
                          ),
                          borderRadius: BorderRadius.circular(3 * s),
                          border: Border.all(color: const Color(0x33FFFFFF)),
                          boxShadow: const <BoxShadow>[
                            BoxShadow(color: Color(0xCC000000), blurRadius: 6)
                          ],
                        ),
                        child: Center(
                          child: Container(
                            height: 1.5 * s,
                            color: accentRed ? _rd : const Color(0x99FFFFFF),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
        SizedBox(height: 3 * s),
        Text(
          '${value.round()}$unit',
          style: TextStyle(
              color: _ink,
              fontSize: 9 * s,
              fontFeatures: const <FontFeature>[FontFeature.tabularFigures()]),
        ),
      ],
    );
  }

  // ---------------- 右列：模式 / 云台轮 / 右杆 ----------------

  Widget _rightColumn(double s) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Text('MODE', style: TextStyle(color: _dim, fontSize: 9 * s)),
              SizedBox(width: 6 * s),
              Text(_modeCn[_modeStep],
                  style: TextStyle(color: _cy, fontSize: 10 * s)),
            ],
          ),
          SizedBox(height: 4 * s),
          _modeSwitch(s),
          SizedBox(height: 8 * s),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              SizedBox(
                width: 30 * s,
                height: 92 * s,
                child: _gimbalWheel(s),
              ),
              SizedBox(width: 8 * s),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text('云台',
                        style: TextStyle(color: _dim, fontSize: 9.5 * s)),
                    SizedBox(height: 2 * s),
                    Text('${_gimbal.round()}°',
                        style: TextStyle(
                            color: _ink,
                            fontSize: 13 * s,
                            fontFeatures: const <FontFeature>[
                              FontFeature.tabularFigures()
                            ])),
                    SizedBox(height: 6 * s),
                    Text('竖滑改俯仰',
                        style: TextStyle(color: _dim, fontSize: 8.5 * s)),
                  ],
                ),
              ),
            ],
          ),
          SizedBox(height: 8 * s),
          Expanded(
            child: Center(
              child: FittedBox(
                fit: BoxFit.contain,
                child: SizedBox(
                  width: 200 * s,
                  height: 200 * s,
                  child: _rightStick(s),
                ),
              ),
            ),
          ),
        ],
      );

  Widget _modeSwitch(double s) => LayoutBuilder(
        builder: (BuildContext ctx, BoxConstraints c) {
          final double w = c.maxWidth;
          void pick(Offset p) {
            final int step =
                ((p.dx / w) * 2.001).round().clamp(0, 2).toInt();
            setState(() => _modeStep = step);
            _emit();
            _snack('模式 · ${_modeCn[step]}');
          }

          return GestureDetector(
            onTapDown: (TapDownDetails d) => pick(d.localPosition),
            child: Container(
              height: 30 * s,
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: <Color>[
                    Color(0xFF05070A),
                    Color(0xFF181D22),
                    Color(0xFF05070A)
                  ],
                ),
                borderRadius: BorderRadius.circular(15 * s),
                border: Border.all(color: const Color(0x33000000)),
              ),
              child: Stack(
                children: <Widget>[
                  for (int i = 1; i < 3; i++)
                    Positioned(
                      left: w * i / 3,
                      top: 5 * s,
                      bottom: 5 * s,
                      child: Container(width: 1, color: const Color(0x33FFFFFF)),
                    ),
                  AnimatedPositioned(
                    duration: const Duration(milliseconds: 150),
                    left: w * (<double>[0.08, 0.42, 0.76][_modeStep]),
                    top: 3 * s,
                    width: w * 0.16,
                    height: 24 * s,
                    child: Container(
                      decoration: BoxDecoration(
                        gradient: const LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: <Color>[Color(0xFF3D454C), Color(0xFF151A1E)],
                        ),
                        borderRadius: BorderRadius.circular(12 * s),
                        border: Border.all(color: const Color(0x44FFFFFF)),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      );

  Widget _gimbalWheel(double s) {
    return LayoutBuilder(
      builder: (BuildContext ctx, BoxConstraints c) {
        void update(Offset p) {
          final double t = (p.dy / c.maxHeight).clamp(0.0, 1.0).toDouble();
          setState(() => _gimbal = 45 - 90 * t);
          _emit();
        }

        final double t = ((45 - _gimbal) / 90).clamp(0.0, 1.0).toDouble();
        return GestureDetector(
          onPanStart: (DragStartDetails d) => update(d.localPosition),
          onPanUpdate: (DragUpdateDetails d) => update(d.localPosition),
          onTapDown: (TapDownDetails d) => update(d.localPosition),
          child: Container(
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                colors: <Color>[Color(0xFF07090B), Color(0xFF181D21), Color(0xFF07090B)],
              ),
              borderRadius: BorderRadius.circular(999),
              border: Border.all(color: const Color(0x33000000)),
            ),
            child: Stack(
              children: <Widget>[
                Positioned(
                  left: 2,
                  right: 2,
                  top: (c.maxHeight - 18 * s) * t,
                  child: Container(
                    height: 18 * s,
                    decoration: BoxDecoration(
                      color: const Color(0xFF2A3238),
                      borderRadius: BorderRadius.circular(3 * s),
                      border: Border.all(color: const Color(0x44FFFFFF)),
                    ),
                    child: Center(
                      child: Container(
                        height: 1.5 * s,
                        margin: EdgeInsets.symmetric(horizontal: 4 * s),
                        color: const Color(0x66FFFFFF),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _rightStick(double s) {
    return LayoutBuilder(
      builder: (BuildContext ctx, BoxConstraints c) {
        final double a = math.min(c.maxWidth, c.maxHeight);
        void update(Offset p) {
          final double cx = a / 2;
          final double cy = a / 2;
          final double r = a * 0.37;
          double dx = (p.dx - cx) / r;
          double dy = (p.dy - cy) / r;
          final double len = math.sqrt(dx * dx + dy * dy);
          if (len > 1) {
            dx /= len;
            dy /= len;
          }
          setState(() {
            _roll = dx.clamp(-1.0, 1.0).toDouble();
            _pitch = (-dy).clamp(-1.0, 1.0).toDouble();
          });
          _emit();
        }

        void release() {
          setState(() {
            _roll = 0;
            _pitch = 0;
          });
          _emit();
        }

        return GestureDetector(
          onPanStart: (DragStartDetails d) => update(d.localPosition),
          onPanUpdate: (DragUpdateDetails d) => update(d.localPosition),
          onPanEnd: (_) => release(),
          onPanCancel: release,
          child: SizedBox(
            width: a,
            height: a,
            child: Stack(
              alignment: Alignment.center,
              children: <Widget>[
                Container(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: const RadialGradient(
                      colors: <Color>[Color(0xFF242B31), Color(0xFF0A0D0F)],
                    ),
                    border: Border.all(color: const Color(0x22FFFFFF)),
                  ),
                ),
                Container(
                  width: a * 0.74,
                  height: a * 0.74,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(
                        color: const Color(0x1AFFFFFF), style: BorderStyle.solid),
                  ),
                ),
                Align(
                  alignment: Alignment(_roll, -_pitch),
                  child: Container(
                    width: a * 0.46,
                    height: a * 0.46,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: const RadialGradient(
                        colors: <Color>[Color(0xFF3D454C), Color(0xFF0C1013)],
                      ),
                      border: Border.all(color: const Color(0x33FFFFFF)),
                      boxShadow: const <BoxShadow>[
                        BoxShadow(color: Color(0xCC000000), blurRadius: 10)
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
