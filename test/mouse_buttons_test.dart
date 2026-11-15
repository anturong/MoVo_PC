// 触控板上方三颗按键（左 / 中 / 右）的报文语义回归。
//
// 真机 bug（PC 上实测）：点「右键」不弹上下文菜单，而是触发「返回上一页」。
// 根因不是布局，是语义错位——三个按钮一律走 `_tapNav`，发的是导航键：
//   左键 → 'ok'   （确认 / Enter）
//   中键 → 'home' （Home，在桌面/浏览器里直接跳走，比右键更危险）
//   右键 → 'back' （返回）
// 而 `kMouseLeft/kMouseMiddle/kMouseRight` 这套位掩码只有「轻点触控板」用过。
//
// 修完这组用例锁死两件事：
//   1. 指针模式：三颗按钮各发自己的鼠标按键位（0x01 / 0x04 / 0x02），
//      并且**一个导航报文都不许夹带**；
//   2. 方向键模式（老电视无鼠标集合）仍保留导航退化，不能把那条路弄坏。
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:movo_input/bt/bt_keyboard_screen.dart';
import 'package:movo_input/bt/hid_codes.dart';
import 'package:shared_preferences/shared_preferences.dart';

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
      if (call.method == 'pairedDevices') return <Object>[];
      return null;
    });
    messenger.setMockMethodCallHandler(
        const MethodChannel('movo/bt_hid_state'), (MethodCall call) async => null);
    messenger.setMockMethodCallHandler(
        SystemChannels.platform, (MethodCall call) async => null);
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(const MethodChannel('movo/bt_hid'), null);
    messenger.setMockMethodCallHandler(
        const MethodChannel('movo/bt_hid_state'), null);
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
  });

  Future<void> pumpScreen(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1000, 360);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      const MaterialApp(
        home: BtKeyboardScreen(initialPadOpen: true, alreadyStarted: true),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));
    expect(tester.takeException(), isNull);

    // N2 之后未知设备保守默认是方向键降级（不假设宿主有鼠标集合），
    // 本 suite 测指针模式的三键报文：手动把 Switch 切到指针模式。
    await tester.tap(find.byType(Switch));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));

    expect(find.text('滑动移动指针'), findsOneWidget, reason: '切到指针模式后提示应为指针文案');
  }

  /// 点一颗按键并让「按下 → 45ms → 抬起」两步都落地。
  Future<void> tapPadButton(WidgetTester tester, String label) async {
    sent.clear();
    await tester.tap(find.text(label));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
  }

  List<_Sent> mouseReports() =>
      sent.where((_Sent r) => r.id == kReportMouse).toList();

  /// 带按键位的鼠标报文（位移/滚轮帧的 buttons 字节为 0，不算）。
  List<_Sent> mouseButtonReports() =>
      mouseReports().where((_Sent r) => r.bytes[0] != 0).toList();

  testWidgets('指针模式 · 左键：发 0x01 且不夹带导航报文', (WidgetTester tester) async {
    await pumpScreen(tester);
    await tapPadButton(tester, '左键');

    final List<_Sent> presses = mouseButtonReports();
    expect(presses, isNotEmpty, reason: '左键必须发 Report 3 按键报文');
    expect(presses.first.bytes[0], kMouseLeft);
    expect(mouseReports().last.bytes[0], 0, reason: '每次点击都要有抬起帧');
    expect(sent.where((_Sent r) => r.id != kReportMouse), isEmpty,
        reason: '指针模式下不许发导航 / 键盘报文');
  });

  testWidgets('指针模式 · 中键：发 0x04', (WidgetTester tester) async {
    await pumpScreen(tester);
    await tapPadButton(tester, '中键');

    expect(mouseButtonReports().first.bytes[0], kMouseMiddle);
    expect(sent.where((_Sent r) => r.id != kReportMouse), isEmpty);
  });

  testWidgets('指针模式 · 右键：发 0x02，不能退化成本地导航「返回」',
      (WidgetTester tester) async {
    await pumpScreen(tester);
    await tapPadButton(tester, '右键');

    final List<_Sent> presses = mouseButtonReports();
    expect(presses, isNotEmpty, reason: '右键必须发 Report 3 按键报文');
    expect(presses.first.bytes[0], kMouseRight,
        reason: '右键位是 0x02（kMouseRight）');
    expect(mouseReports().last.bytes[0], 0);
    expect(sent.where((_Sent r) => r.id != kReportMouse), isEmpty,
        reason: '右键绝不能发 back / 返回报文');
  });

  testWidgets('方向键模式：三颗按键退化为导航键，不发鼠标按键位',
      (WidgetTester tester) async {
    await pumpScreen(tester);

    // 顶栏那颗「指针 / 方向键」Switch，关掉即进入方向键降级模式。
    await tester.tap(find.byType(Switch));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));

    await tapPadButton(tester, '右键');
    expect(mouseButtonReports(), isEmpty,
        reason: '方向键模式不该发鼠标按键位（老电视没有鼠标集合）');
  });
}
