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

  Future<void> pumpScreen(WidgetTester tester,
      {InputMode mode = InputMode.pcKeyboard}) async {
    tester.view.physicalSize = const Size(1600, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: BtKeyboardScreen(
          initialPadOpen: false,
          alreadyStarted: true,
          initialMode: mode,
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
    await pumpScreen(tester);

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
    await pumpScreen(tester);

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

  testWidgets('TV 模式按 Caps Lock：先 pending 半亮，主机回 caps:true 转实心',
      (WidgetTester tester) async {
    await pumpScreen(tester, mode: InputMode.tvKeyboard);
    expect(find.text('Caps Lock'), findsOneWidget,
        reason: 'TV 布局的 Caps 键帽标签是 Caps Lock（不是 Caps）');

    final Color dark = capLabelColor(tester);
    await tester.tap(find.text('Caps Lock'));
    await tester.pump();
    final Color pending = capLabelColor(tester);
    expect(pending.a, closeTo(0.8, 0.02),
        reason: 'TV 按下锁键先呈 pending 半亮，不能直接谎报已生效');
    expect(pending, isNot(dark));

    // 主机回传 caps=true → pending 清掉，按主机值转实心。
    await pushHostState(tester, caps: true, num: false, scroll: false);
    final Color confirmed = capLabelColor(tester);
    expect(confirmed.a, closeTo(1.0, 0.02),
        reason: '主机确认后转实心亮');
    expect(tester.takeException(), isNull);
  });

  testWidgets('TV 模式按 Caps Lock 后主机不回：500ms 超时回落灭（不写本地灯）',
      (WidgetTester tester) async {
    await pumpScreen(tester, mode: InputMode.tvKeyboard);
    final Color dark = capLabelColor(tester);

    await tester.tap(find.text('Caps Lock'));
    await tester.pump();
    expect(capLabelColor(tester).a, closeTo(0.8, 0.02));

    await tester.pump(const Duration(milliseconds: 600));
    expect(capLabelColor(tester), dark,
        reason: 'TV 以主机为准：超时未回必须回落，不能用本地值假装亮着');
    expect(tester.takeException(), isNull);
  });

  testWidgets('PC 点 CAPS 亮 → 切到 TV：TV 不继承 PC 的本地亮态',
      (WidgetTester tester) async {
    await pumpScreen(tester);
    final Color dark = capLabelColor(tester);
    await tester.tap(find.text('CAPS'));
    await tester.pump();
    expect(capLabelColor(tester), isNot(dark));

    // PC → TV（_cycleMode 顺序：PC 的下一个是 TV）。
    await tester.tap(find.text('PC'));
    await tester.pumpAndSettle();
    expect(find.text('Caps Lock'), findsOneWidget, reason: '已切到 TV 布局');
    expect(capLabelColor(tester), dark,
        reason: '切模式必须重置 _localCaps，TV 不能继承 PC 的亮态');
    expect(tester.takeException(), isNull);
  });

  testWidgets('TV 按 Caps Lock（pending）→ 切到 PC：PC 不继承 TV 的半亮/pending',
      (WidgetTester tester) async {
    await pumpScreen(tester, mode: InputMode.tvKeyboard);
    final Color dark = capLabelColor(tester);
    await tester.tap(find.text('Caps Lock'));
    await tester.pump();
    expect(capLabelColor(tester).a, closeTo(0.8, 0.02));

    // TV → PAD → STK → PC（_cycleMode 顺序）。
    await tester.tap(find.text('TV'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('PAD'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('STK'));
    await tester.pumpAndSettle();
    expect(find.text('PC'), findsOneWidget, reason: '已切到 PC 模式');
    expect(capLabelColor(tester), dark,
        reason: '切模式必须清 pending 与本地灯，PC 不能继承 TV 的半亮');
    expect(tester.takeException(), isNull);
  });
}
