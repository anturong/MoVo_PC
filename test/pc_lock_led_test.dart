// 2148 真机缺陷回归：PC(WSS) 模式点 CAPS 后，原生状态推送（caps=false，
// 约每 3s 一次）不能把本地锁灯抹掉。PC/飞行只认本地锁灯值。
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:movo_input/bt/bt_keyboard_screen.dart';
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

  Future<void> pumpPcScreen(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1600, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      const MaterialApp(
        home: BtKeyboardScreen(
          initialPadOpen: false,
          alreadyStarted: true,
          initialMode: InputMode.pcKeyboard,
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));
    expect(tester.takeException(), isNull);
  }

  /// 推一条原生状态（EventChannel → `_hid.states`）。
  Future<void> pushHostState(
    WidgetTester tester, {
    required bool caps,
    required bool num,
    required bool scroll,
  }) async {
    messenger.handlePlatformMessage(
      'movo/bt_hid_state',
      const StandardMethodCodec().encodeSuccessEnvelope(<String, dynamic>{
        'state': 'idle',
        'device': '',
        'address': '',
        'caps': caps,
        'num': num,
        'scroll': scroll,
        'legacy': false,
        'legacySource': 'auto',
        'message': '',
      }),
      (ByteData? _) {},
    );
    await tester.pump();
    await tester.pump();
  }

  Color capLabelColor(WidgetTester tester) =>
      tester.widget<Text>(find.text('CAPS')).style!.color!;

  testWidgets('PC 模式点 CAPS → 宿主推 caps:false 后灯仍然亮',
      (WidgetTester tester) async {
    await pumpPcScreen(tester);

    final Color dark = capLabelColor(tester);
    await tester.tap(find.text('CAPS'));
    await tester.pump();
    final Color lit = capLabelColor(tester);
    expect(lit, isNot(dark), reason: '点一下必须立刻变亮');

    // 模拟原生约 3s 一次的推送：caps/num/scroll 恒 false。
    await pushHostState(tester, caps: false, num: false, scroll: false);
    expect(capLabelColor(tester), lit,
        reason: 'PC/飞行锁灯只认本地值，宿主推送不能把灯抹掉');

    // 再点一次：灭。
    await tester.tap(find.text('CAPS'));
    await tester.pump();
    expect(capLabelColor(tester), dark);
    expect(tester.takeException(), isNull);
  });

  testWidgets('PC 模式点 NUM / SCR：宿主推送后同样保持本地状态',
      (WidgetTester tester) async {
    await pumpPcScreen(tester);

    Color colorOf(String label) =>
        tester.widget<Text>(find.text(label)).style!.color!;

    final Color numDark = colorOf('NUM');
    final Color scrDark = colorOf('SCR');
    await tester.tap(find.text('NUM'));
    await tester.tap(find.text('SCR'));
    await tester.pump();
    final Color numLit = colorOf('NUM');
    final Color scrLit = colorOf('SCR');
    expect(numLit, isNot(numDark));
    expect(scrLit, isNot(scrDark));

    await pushHostState(tester, caps: false, num: false, scroll: false);
    expect(colorOf('NUM'), numLit);
    expect(colorOf('SCR'), scrLit);
    expect(tester.takeException(), isNull);
  });
}
