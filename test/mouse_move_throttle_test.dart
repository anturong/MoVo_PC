// 触控板位移节流器（MouseMoveThrottle）单测。
//
// 背景：触控板每个 PointerMove 都直接 await sendReport 会让 MethodChannel +
// 蓝牙协议栈排队累积，PC 上指针明显滞后于手指。节流器负责「16ms 一帧 + 尾帧
// 补发 + 抬手段 flush」，这里用可注入的假时钟 + 假 Timer 把行为钉死。
import 'package:flutter_test/flutter_test.dart';
import 'package:movo_input/bt/mouse_throttle.dart';

/// 一帧记录：dx / dy / wheel。
class _Frame {
  _Frame(this.dx, this.dy, this.wheel);
  final int dx;
  final int dy;
  final int wheel;
}

void main() {
  testWidgets('节流：20 次高频位移只发 3 条报文，尾帧补发把最后一段位移送出',
      (WidgetTester tester) async {
    final List<_Frame> frames = <_Frame>[];
    DateTime now = DateTime(2026, 1, 1, 12);
    final MouseMoveThrottle t = MouseMoveThrottle(
      emit: (int dx, int dy, int wheel) => frames.add(_Frame(dx, dy, wheel)),
      clock: () => now,
    );

    // 20 次 move，每次间隔 2ms（比 16ms 的节流窗口密得多，模拟 240Hz 级输入）。
    for (int i = 0; i < 20; i++) {
      now = now.add(const Duration(milliseconds: 2));
      t.add(3, 4);
      t.schedule();
      // 不 pump：尾部 timer 一律等到循环结束再落地，保证计数确定。
    }
    final int immediate = frames.length;
    expect(immediate, lessThan(20 ~/ 2),
        reason: '20 次 move 的报文必须明显少于 20 条（节流生效），实际 $immediate');
    expect(t.hasPendingTail, isTrue, reason: '最后一截位移必须挂在尾部补发上');
    expect(frames.fold<int>(0, (int s, _Frame f) => s + f.dx), lessThan(60),
        reason: '循环结束时最后一段（9,12）还没发出去');

    // 让尾部补发落地。
    await tester.pump(const Duration(milliseconds: 40));

    expect(t.hasPendingTail, isFalse);
    expect(frames.length, lessThanOrEqualTo(4),
        reason: '20 次 move 最多 4 条报文，实际 ${frames.length}');
    // 终态不丢：所有帧的位移总量 = 输入总量。
    expect(frames.fold<int>(0, (int s, _Frame f) => s + f.dx), 60,
        reason: '最后一截位移必须被补发（终态不能丢）');
    expect(frames.fold<int>(0, (int s, _Frame f) => s + f.dy), 80);
    expect(frames.every((_Frame f) => f.dx.abs() <= 127 && f.dy.abs() <= 127),
        isTrue);
  });

  testWidgets('cancel() 之后尾部补发不再触发（抬手上报不能被旧位移拖走光标）',
      (WidgetTester tester) async {
    final List<_Frame> frames = <_Frame>[];
    DateTime now = DateTime(2026, 1, 1, 12);
    final MouseMoveThrottle t = MouseMoveThrottle(
      emit: (int dx, int dy, int wheel) => frames.add(_Frame(dx, dy, wheel)),
      clock: () => now,
    );
    t.add(5, 0);
    t.schedule(); // 首帧立即发
    expect(frames.length, 1);

    now = now.add(const Duration(milliseconds: 2));
    t.add(5, 0);
    t.schedule(); // 未到 16ms → 只挂尾部补发
    expect(t.hasPendingTail, isTrue);

    t.cancel();
    expect(t.hasPendingTail, isFalse);
    await tester.pump(const Duration(milliseconds: 40));
    expect(frames.length, 1, reason: 'cancel 之后不能再冒出补发帧');
  });

  test('分段：一次超量位移按 ±127 拆帧发出，总量不丢也不越界', () {
    final List<_Frame> frames = <_Frame>[];
    final MouseMoveThrottle t = MouseMoveThrottle(
      emit: (int dx, int dy, int wheel) => frames.add(_Frame(dx, dy, wheel)),
    );
    t.add(300, -200);
    t.flush();

    expect(frames.length, 3, reason: '300/127 → 3 段');
    expect(frames.fold<int>(0, (int s, _Frame f) => s + f.dx), 300);
    expect(frames.fold<int>(0, (int s, _Frame f) => s + f.dy), -200);
    expect(frames.every((_Frame f) => f.dx.abs() <= 127 && f.dy.abs() <= 127),
        isTrue,
        reason: '单帧 dx/dy 是单字节有符号，不能越界');
    expect(frames.first.dx, 127);
    expect(frames.first.dy, -127);
  });

  test('滚轮：累积多格按 ±4 格/帧分段发出，格数一格不丢', () {
    final List<_Frame> frames = <_Frame>[];
    final MouseMoveThrottle t = MouseMoveThrottle(
      emit: (int dx, int dy, int wheel) => frames.add(_Frame(dx, dy, wheel)),
    );
    t.add(0, 0, wheel: 26);
    t.flush();

    expect(frames.length, 7, reason: '26 格 → 4*6 + 2');
    expect(frames.fold<int>(0, (int s, _Frame f) => s + f.wheel), 26);
    expect(frames.every((_Frame f) => f.wheel.abs() <= 4), isTrue);
    expect(frames.last.wheel, 2);
  });

  test('不足 1 像素 / 1 格的零头不发空报文', () {
    final List<_Frame> frames = <_Frame>[];
    final MouseMoveThrottle t = MouseMoveThrottle(
      emit: (int dx, int dy, int wheel) => frames.add(_Frame(dx, dy, wheel)),
    );
    t.add(0.4, -0.6);
    t.flush();
    expect(frames, isEmpty);
    // 零头继续累积，凑够 1px 再发。
    t.add(0.7, 0);
    t.flush();
    expect(frames.length, 1);
    expect(frames.single.dx, 1);
  });
}
