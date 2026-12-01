// 2146 回归：未连主机时点普通键发报文失败，提示必须走 floating SnackBar
// （overlay 浮层），不能写 _message——_message 是 build 里夹在顶栏与键区之间的
// 占位 widget，从空变非空会挤压键区、整页布局跳动。
// 高频路径（连按）同一句 1.2s 内只浮一次，避免 hide/show 抖动。
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:movo_input/bt/bt_keyboard_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final TestDefaultBinaryMessenger messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    // HID 一律回 false：模拟「还没连上主机」。
    messenger.setMockMethodCallHandler(const MethodChannel('movo/bt_hid'),
        (MethodCall call) async {
      if (call.method == 'sendReport') return false;
      return null;
    });
    messenger.setMockMethodCallHandler(
        const MethodChannel('movo/bt_hid_state'), (MethodCall call) async => null);
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(const MethodChannel('movo/bt_hid'), null);
    messenger.setMockMethodCallHandler(
        const MethodChannel('movo/bt_hid_state'), null);
  });

  testWidgets('未连主机点普通键：失败提示是 SnackBar 浮层，1.2s 内连按不重复',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1600, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      const MaterialApp(
        home: BtKeyboardScreen(initialPadOpen: false, alreadyStarted: true),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));

    // Esc 是普通键（navRole: back），失败时不静默，必须提示。
    await tester.tap(find.text('Esc'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));

    const String tip = '报文未送出：还没连上主机';
    expect(find.text(tip), findsOneWidget);
    expect(
      find.ancestor(
        of: find.text(tip),
        matching: find.byType(SnackBar),
      ),
      findsOneWidget,
      reason: '提示必须是 overlay 里的 SnackBar，不能是键区里的占位 widget',
    );

    // 连按：同一句 1.2s 内节流，SnackBar 不反复 hide/show。
    await tester.tap(find.text('Esc'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));
    expect(find.text(tip), findsOneWidget);

    expect(tester.takeException(), isNull);
  });
}
