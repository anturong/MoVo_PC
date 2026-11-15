// 触控板「指针」模式的回归：滑动必须跟手（报文节流 + 局部刷新），
// 抬手 / 轻点的报文字节序列不能变。
//
// 真机现象（PHW110 横屏，已连 PC）：单指滑动时 PC 上的鼠标指针明显滞后于手指。
// 两个原因：
//   1. `_padMove` 每帧 setState 整屏重建（触控板 + 顶栏十几个 chip），120Hz 下
//      UI 线程被占满；
//   2. 每个 move 事件都 await sendReport（MethodChannel 往返 + 蓝牙栈），高频
//      时排队累积。
// 修完这组用例锁死三件事：报文数量远少于事件数（节流生效）、最后一截位移一定
// 被补发（终态不丢）、抬手回中报文仍是 `00 00 00 00`。
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:movo_input/bt/bt_keyboard_screen.dart';
import 'package:movo_input/bt/hid_codes.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 原生通道被拦下来的报文：id + 字节。
class _Sent {
  _Sent(this.id, this.bytes);
  final int id;
  final List<int> bytes;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final List<_Sent> sent = <_Sent>[];
  final TestDefaultBinaryMessenger messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    sent.clear();
    // 原生 HID 通道：sendReport 记一条并回 true，其余方法回 null。
    messenger.setMockMethodCallHandler(const MethodChannel('movo/bt_hid'),
        (MethodCall call) async {
      if (call.method == 'sendReport') {
        final Map<Object?, Object?> args = call.arguments as Map<Object?, Object?>;
        sent.add(
          _Sent(
            args['id']! as int,
            List<int>.from(args['bytes']! as List<Object?>),
          ),
        );
        return true;
      }
      return null;
    });
    // 状态 EventChannel 的 listen：回 null 即可（不会有事件进来）。
    messenger.setMockMethodCallHandler(
        const MethodChannel('movo/bt_hid_state'), (MethodCall call) async => null);
    // 系统 UI / 方向锁。
    messenger.setMockMethodCallHandler(
        SystemChannels.platform, (MethodCall call) async => null);
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(const MethodChannel('movo/bt_hid'), null);
    messenger.setMockMethodCallHandler(
        const MethodChannel('movo/bt_hid_state'), null);
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
  });

  /// 触控板表面矩形：提示文案的最近一层 ClipRRect 就是板面。
  Future<Rect> pumpScreen(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1000, 360);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      const MaterialApp(
        home: BtKeyboardScreen(initialPadOpen: true, alreadyStarted: true),
      ),
    );
    // 首帧 + initState 里的异步加载（start / pairedDevices / 档案 / 主题）。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));
    expect(tester.takeException(), isNull);

    // N2 之后未知设备保守默认是方向键降级（不假设宿主有鼠标集合），
    // 本 suite 测指针路径：手动把「指针 / 方向键」Switch 切到指针模式。
    await tester.tap(find.byType(Switch));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));

    final Finder hint = find.text('滑动移动指针');
    expect(hint, findsOneWidget, reason: '切到指针模式后提示应为指针文案');
    return tester.getRect(
      find.ancestor(of: hint, matching: find.byType(ClipRRect)).first,
    );
  }

  List<_Sent> mouseReports() =>
      sent.where((_Sent r) => r.id == kReportMouse).toList();

  /// 指针模式那颗常驻荧光晕（唯一的 0x884DFFC2 径向渐变 Container）。
  /// 用它验证「荧光点仍跟手」——局部刷新后位置照样要动。
  Finder cursorHalo() => find.byWidgetPredicate((Widget w) {
        if (w is! Container) return false;
        final Decoration? deco = w.decoration;
        if (deco is! BoxDecoration) return false;
        final Gradient? g = deco.gradient;
        return g is RadialGradient &&
            g.colors.isNotEmpty &&
            g.colors.first == const Color(0x884DFFC2);
      }, description: '指针模式荧光晕');

  testWidgets('单指连续滑动：报文数远少于事件数，且最后一截位移被补发',
      (WidgetTester tester) async {
    final Rect surface = await pumpScreen(tester);
    final Offset dotBefore = tester.getCenter(cursorHalo());

    // 20 次 PointerMove（每次 3px，共 60px），中间不 pump —— 模拟真机上
    // 一帧内就涌进来的一串高频 move。
    final TestGesture gesture = await tester.startGesture(surface.center);
    for (int i = 0; i < 20; i++) {
      await gesture.moveBy(const Offset(3, 0));
    }
    // 让尾部补发 Timer 落地。
    await tester.pump(const Duration(milliseconds: 40));

    final List<_Sent> moves = mouseReports()
        .where((_Sent r) => r.bytes[1] != 0 || r.bytes[2] != 0)
        .toList();
    expect(moves, isNotEmpty, reason: '滑动必须发出 Report 3 位移报文');
    expect(moves.length, lessThan(10),
        reason: '20 次 move 不能发 20 条报文（节流），实际 ${moves.length} 条');
    expect(moves.every((_Sent r) => r.bytes[0] == 0), isTrue,
        reason: '滑动过程中不能带按键位');
    // 终态不丢：20*3 = 60px 必须一像素不少地送到。
    expect(moves.fold<int>(0, (int s, _Sent r) => s + r.bytes[1]), 60,
        reason: '最后一截位移必须被尾部补发出去');

    // 视觉上荧光点必须真的跟着走（不 setState 也要动）。
    final Offset dotAfter = tester.getCenter(cursorHalo());
    expect(dotAfter.dx - dotBefore.dx, closeTo(60, 6),
        reason: '荧光点要跟手移动 60px（局部刷新不能把跟手性改坏）');
    expect(dotAfter.dy, closeTo(dotBefore.dy, 1e-6));

    await gesture.up();
    await tester.pump(const Duration(milliseconds: 250));
    expect(tester.takeException(), isNull);
  });

  testWidgets('轻点仍是左键单击，抬手补一条 00 00 00 00 回中报文',
      (WidgetTester tester) async {
    final Rect surface = await pumpScreen(tester);
    sent.clear();

    await tester.tapAt(surface.center);
    await tester.pump(const Duration(milliseconds: 250));
    expect(tester.takeException(), isNull);

    final List<_Sent> reports = mouseReports();
    expect(reports.length, greaterThanOrEqualTo(2),
        reason: '轻点 = 按下左键 + 抬起回中');
    final int clickAt =
        reports.indexWhere((_Sent r) => r.bytes[0] == kMouseLeft);
    expect(clickAt, isNot(-1), reason: '轻点必须发 leftButton 按下报文');
    expect(reports.last.bytes, <int>[0, 0, 0, 0],
        reason: '抬手最后一条必须是回中报文 00 00 00 00');
    expect(clickAt, reports.length - 2, reason: '回中报文紧跟在左键按下之后');
  });

  testWidgets('方向键模式：滑动走四向 tapNav，不发鼠标位移报文',
      (WidgetTester tester) async {
    final Rect surface = await pumpScreen(tester);
    // pumpScreen 已切到指针模式；这颗「指针 / 方向键」Switch 关掉 = 方向键降级。
    await tester.tap(find.byType(Switch));
    await tester.pump();
    expect(tester.takeException(), isNull);
    sent.clear();

    final TestGesture gesture = await tester.startGesture(surface.center);
    for (int i = 0; i < 10; i++) {
      await gesture.moveBy(const Offset(4, 0)); // 累计 40px > 22 阈值
    }
    await tester.pump(const Duration(milliseconds: 120));
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 250));

    expect(
      mouseReports().where((_Sent r) => r.bytes[1] != 0 || r.bytes[2] != 0),
      isEmpty,
      reason: '方向键模式不能发鼠标位移（那条路径不碰节流器）',
    );
    expect(
      sent.any((_Sent r) =>
          r.id == kReportKeyboard || r.id == kReportConsumer),
      isTrue,
      reason: '方向键模式要靠键盘 / consumer 报文走四向',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('长按 380ms 不动 = 按住左键拖动，抬手回中',
      (WidgetTester tester) async {
    final Rect surface = await pumpScreen(tester);
    sent.clear();

    final TestGesture gesture = await tester.startGesture(surface.center);
    await tester.pump(const Duration(milliseconds: 400));
    expect(
      mouseReports().any((_Sent r) => r.bytes[0] == kMouseLeft),
      isTrue,
      reason: '长按不动必须转成按住左键',
    );
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 250));
    expect(mouseReports().last.bytes, <int>[0, 0, 0, 0],
        reason: '抬手必须把左键松开（回中报文）');
    expect(tester.takeException(), isNull);
  });

  testWidgets('轻点前的最后一截位移必须先发出，再发左键（顺序不能反）',
      (WidgetTester tester) async {
    final Rect surface = await pumpScreen(tester);
    sent.clear();

    // 拖 8px（< 9px 阈值 → 仍是「轻点」），全程在 16ms 窗口内 → 除首帧外都压在
    // 节流器里。抬手时必须先 flush 再发点击，否则光标会在点击之后才被拖走一格。
    final TestGesture gesture = await tester.startGesture(surface.center);
    for (int i = 0; i < 8; i++) {
      await gesture.moveBy(const Offset(1, 0));
    }
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 250));

    final List<_Sent> reports = mouseReports();
    expect(reports, isNotEmpty);
    expect(reports.last.bytes, <int>[0, 0, 0, 0],
        reason: '最后一条必须是回中报文');

    final int clickAt =
        reports.indexWhere((_Sent r) => r.bytes[0] == kMouseLeft);
    final int lastMoveAt = reports.lastIndexWhere(
        (_Sent r) => r.bytes[1] != 0 || r.bytes[2] != 0);
    expect(clickAt, isNot(-1), reason: '8px / <340ms 仍应判定为轻点左键');
    expect(lastMoveAt, isNot(-1), reason: '抬手的 flush 必须把压在节流里的位移发出');
    expect(lastMoveAt, lessThan(clickAt),
        reason: '位移帧必须在左键帧之前（抬手先 flush 再点击）');
    // 8px 一像素不少。
    expect(
      reports.fold<int>(0, (int s, _Sent r) => s + r.bytes[1]),
      8,
      reason: '压在节流器里的最后 7px 必须在点击前补发出去',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('_padMove 不再 setState：拖动时面板其余元素零重建',
      (WidgetTester tester) async {
    final Rect surface = await pumpScreen(tester);
    // 探针：触控板提示文案（荧光点之外、随面板层重建的叶子）。
    final Element probe = tester.element(find.text('滑动移动指针'));

    // 按下本身带一次 setState（_glowOn，低频、允许），先让它落地再开始计数。
    final TestGesture gesture = await tester.startGesture(surface.center);
    await tester.pump();

    int probeRebuilds = 0;
    debugOnRebuildDirtyWidget = (Element e, bool _) {
      if (identical(e, probe)) probeRebuilds++;
    };
    addTearDown(() => debugOnRebuildDirtyWidget = null);

    final Offset dotBefore = tester.getCenter(cursorHalo());
    for (int i = 0; i < 20; i++) {
      await gesture.moveBy(const Offset(3, 0));
    }
    await tester.pump();
    // 只统计「拖动过程中」的重建；抬手后的显隐 setState 是低频、允许的。
    debugOnRebuildDirtyWidget = null;

    expect(probeRebuilds, 0,
        reason: 'PointerMove 不能重建面板层（原来每帧 setState 会把整屏刷一遍）');
    // 荧光点仍然跟手 = 位置确实是走 ValueNotifier 局部刷新的。
    final Offset dotAfter = tester.getCenter(cursorHalo());
    expect(dotAfter.dx - dotBefore.dx, closeTo(60, 6),
        reason: '局部刷新路径必须让荧光点跟手移动');

    await gesture.up();
    await tester.pump(const Duration(milliseconds: 250));
    expect(tester.takeException(), isNull);
  });
}
