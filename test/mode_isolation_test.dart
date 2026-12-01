// 四模式状态隔离：切模式必须清掉按键/修饰键/Fn/触控板/摇杆余量。
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:movo_input/bt/bt_keyboard_screen.dart';
import 'package:movo_input/bt/hid_codes.dart';
import 'package:movo_input/bt/input_mode.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final TestDefaultBinaryMessenger messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    messenger.setMockMethodCallHandler(const MethodChannel('movo/bt_hid'),
        (MethodCall call) async {
      switch (call.method) {
        case 'getOverrides':
          return '{}';
        case 'lastHost':
          return '';
        case 'hostHistory':
          return <String>[];
        case 'pairedDevices':
          return <Map<String, String>>[];
        default:
          return null;
      }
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

  Future<dynamic> pump(WidgetTester tester, InputMode mode) async {
    tester.view.physicalSize = const Size(1600, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: BtKeyboardScreen(
        initialPadOpen: false,
        alreadyStarted: true,
        initialMode: mode,
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));
    return tester.state(find.byType(BtKeyboardScreen));
  }

  testWidgets('PC 锁 Shift + 开 Fn → 切 TV：修饰键 / Fn / 指针全部清零',
      (WidgetTester tester) async {
    final dynamic st = await pump(tester, InputMode.pcKeyboard);
    await tester.tap(find.text('Shift').first);
    await tester.pump();
    expect(st.debugModifier & kModLShift, isNonZero);
    await tester.tap(find.text('Fn'));
    await tester.pump();
    expect(st.debugFnLatch, isTrue);
    expect(st.debugPadPointer, isTrue);

    await tester.tap(find.text('PC')); // PC → TV
    await tester.pumpAndSettle();
    expect(st.debugModifier, 0, reason: 'Shift 不能跨模式继承');
    expect(st.debugFnLatch, isFalse, reason: 'Fn 不能跨模式继承');
    expect(st.debugPadPointer, isFalse, reason: 'TV 默认非指针');
    expect(st.debugPadButtons, 0);
    expect(st.debugPadOpen, isFalse);
    expect(st.debugDx, 0);
    expect(st.debugDy, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('TV 开 Fn → 切到飞行：Fn 不继承且飞行不套键盘布局',
      (WidgetTester tester) async {
    final dynamic st = await pump(tester, InputMode.tvKeyboard);
    await tester.tap(find.text('Fn'));
    await tester.pump();
    expect(st.debugFnLatch, isTrue);

    await tester.tap(find.text('TV')); // TV → PAD
    await tester.pumpAndSettle();
    await tester.tap(find.text('PAD')); // PAD → STK（飞行）
    await tester.pumpAndSettle();
    expect(find.text('STK'), findsOneWidget);
    expect(st.debugFnLatch, isFalse, reason: 'Fn 不能跨模式继承');
    expect(st.debugModifier, 0);
    expect(st.debugPadButtons, 0);
    expect(tester.takeException(), isNull);
  });
}
