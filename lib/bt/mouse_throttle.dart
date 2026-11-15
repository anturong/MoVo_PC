import 'dart:async';

/// 触控板位移的「节流 + 分段发送」器（Report 3 / 鼠标）。
///
/// 为什么要它：触控板的每个 PointerMove 都直接 `await sendReport(...)` 会走
/// MethodChannel 往返 + 蓝牙协议栈，120Hz 移动时排队累积，PC 上的指针就明显
/// 滞后于手指。这里照 `gamepad_panel.dart` 的 `_sendStickThrottled()` 的做法：
///
/// 1. **节流**：[schedule] 距上次发送不足 [minInterval] 时只累积、不发；
/// 2. **尾部补发**：被跳过的帧挂**一个** Timer（不重复挂），回调把累积量发出去，
///    所以最后一帧的位移一定不会丢；
/// 3. **抬手段**：[flush] 立刻把累积量发完 —— 抬手上报之前必须先落地终态，
///    否则光标会在点击之后才被拖走一格。
///
/// 分段：[flush] 把累积量按单字节上限拆成多帧（[kMaxAxisDelta] / [kMaxWheel]），
/// 一次超量移动（或滚轮攒了很多格）不会被 `mouseReport` 的 clamp 悄悄截断。
///
/// 纯逻辑、不碰 widget 树，[clock] 可注入，便于单测。
class MouseMoveThrottle {
  MouseMoveThrottle({
    required this.emit,
    this.minInterval = const Duration(milliseconds: 16),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  /// 单帧位移 / 滚轮的上限：dx/dy 是单字节有符号（±127），
  /// wheel 沿用原实现的每帧最多 4 格。
  static const int kMaxAxisDelta = 127;
  static const int kMaxWheel = 4;

  /// 真正把一帧交出去的出口（调用方在这里组装 Report 3，按钮位由它自己带）。
  final void Function(int dx, int dy, int wheel) emit;

  /// 最小发送间隔（约一帧），默认 16ms。
  final Duration minInterval;

  final DateTime Function() _clock;

  double _accX = 0;
  double _accY = 0;
  double _accWheel = 0;
  DateTime _lastEmitAt = DateTime.fromMillisecondsSinceEpoch(0);
  Timer? _tail;

  /// 是否已经挂了尾部补发（诊断 / 单测用）。
  bool get hasPendingTail => _tail != null;

  /// 累积一段位移。[dx]/[dy] 单位是像素，[wheel] 单位是滚轮格（可为小数）。
  void add(double dx, double dy, {double wheel = 0}) {
    _accX += dx;
    _accY += dy;
    _accWheel += wheel;
  }

  /// 按 [minInterval] 节流发送：到点立即发，没到点只挂一个尾部补发。
  void schedule() {
    final DateTime now = _clock();
    final int elapsed = now.difference(_lastEmitAt).inMilliseconds;
    if (elapsed >= minInterval.inMilliseconds) {
      _tail?.cancel();
      _tail = null;
      _lastEmitAt = now;
      flush();
      return;
    }
    // 已经排了尾部补发就不重复挂；回调读的是最新的累积量。
    if (_tail != null) return;
    _tail = Timer(
      Duration(milliseconds: minInterval.inMilliseconds - elapsed),
      () {
        _tail = null;
        _lastEmitAt = _clock();
        flush();
      },
    );
  }

  /// 立刻把累积量分段发完；不足 1 像素 / 1 格的零头留到下一帧（不发 0 报文）。
  void flush() {
    int dx = _accX.truncate();
    int dy = _accY.truncate();
    int wheel = _accWheel.truncate();
    if (dx == 0 && dy == 0 && wheel == 0) return;
    _accX -= dx;
    _accY -= dy;
    _accWheel -= wheel;
    do {
      final int sx = dx.clamp(-kMaxAxisDelta, kMaxAxisDelta);
      final int sy = dy.clamp(-kMaxAxisDelta, kMaxAxisDelta);
      final int sw = wheel.clamp(-kMaxWheel, kMaxWheel);
      dx -= sx;
      dy -= sy;
      wheel -= sw;
      emit(sx, sy, sw);
    } while (dx != 0 || dy != 0 || wheel != 0);
  }

  /// 掐掉尾部补发（抬手上报之前用，避免它在上报之后才把光标拖走）。
  void cancel() {
    _tail?.cancel();
    _tail = null;
  }

  void dispose() => cancel();
}
