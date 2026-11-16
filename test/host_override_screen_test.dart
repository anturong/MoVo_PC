// 顶栏 Compat chip 的界面级回归（B3 / B4 / B6）—— QA 独立编写。
//
// 覆盖「原生把状态推上来 → 顶栏怎么显示 / 长按面板怎么清除 / 档案会不会把手动
// 记忆盖掉」这条真实链路，用 mock MethodChannel + mock EventChannel 驱动，
// 不依赖真机：
//
//   B3  chip 文案必须是 `Std·自动` / `Compat·手动` 这种「值·来源」两段式；
//   B4  长按 chip 弹面板，能把**当前地址**的手动设置清掉，清完回落自动；
//   B6  手动设过 Compat 之后，套用一份 legacy_host=false 的档案**不能**被覆盖
//       （对照组：没有手动记忆时档案必须下发，证明守卫不是「永远不下发」）。
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:movo_input/bt/bt_keyboard_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final TestDefaultBinaryMessenger messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  const MethodChannel kMethod = MethodChannel('movo/bt_hid');
  const String kAddr = 'AA:BB:CC:DD:EE:FF';
  const String kOtherAddr = '11:22:33:44:55:66';
  const String kDevice = 'TV-QA-9000';

  /// 原生通道收到的全部调用（用来断言「有没有下发 / 下发给了哪台」）。
  final List<MethodCall> calls = <MethodCall>[];

  /// getOverrides 的返回值（模拟原生 device_overrides 表）。
  String overridesJson = '{}';

  /// 预置一份 legacy_host=false 的机型档案（bt_name 命中 [kDevice]）。
  String profilesJson({bool legacyHost = false}) => jsonEncode(<Map<String, dynamic>>[
        <String, dynamic>{
          'brand': '测试',
          'model': 'QA-9000',
          'os': 'Android 5.1',
          'bt_name': <String>[kDevice],
          'tested_by': 'qa',
          'date': '2026-11-15',
          'quirks': <String, dynamic>{
            'keyboard': <String, dynamic>{
              'legacy_host': legacyHost,
              'nav_scheme': 'remote',
              'consumer_keys': true,
            },
            'touchpad': <String, dynamic>{
              'pointer': true,
              'scroll_wheel': true,
              'sensitivity': 1.0,
            },
            'gamepad': <String, dynamic>{
              'dpad_mode': 'native',
              'axes_supported': true,
            },
          },
          'evidence': '',
        },
      ]);

  setUp(() {
    calls.clear();
    overridesJson = '{}';
    SharedPreferences.setMockInitialValues(<String, Object>{});
    messenger.setMockMethodCallHandler(kMethod, (MethodCall call) async {
      calls.add(call);
      switch (call.method) {
        case 'getOverrides':
          return overridesJson;
        case 'setLegacy':
          return call.arguments['on'];
        case 'clearOverride':
          return true;
        case 'setOverrideField':
          return true;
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
    messenger.setMockMethodCallHandler(kMethod, null);
    messenger.setMockMethodCallHandler(
        const MethodChannel('movo/bt_hid_state'), null);
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
  });

  /// 推一条原生状态进 App（EventChannel → `_hid.states`）。
  Future<void> pushState(WidgetTester tester, Map<String, dynamic> event) async {
    messenger.handlePlatformMessage(
      'movo/bt_hid_state',
      const StandardMethodCodec().encodeSuccessEnvelope(event),
      (ByteData? _) {},
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
  }

  Map<String, dynamic> stateEvent({
    String state = 'connected',
    String device = kDevice,
    String address = kAddr,
    bool legacy = false,
    String legacySource = 'auto',
  }) =>
      <String, dynamic>{
        'state': state,
        'device': device,
        'address': address,
        'caps': false,
        'num': false,
        'scroll': false,
        'legacy': legacy,
        'legacySource': legacySource,
        'message': '',
      };

  Future<void> pumpScreen(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1200, 420);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      const MaterialApp(
        home: BtKeyboardScreen(initialPadOpen: false, alreadyStarted: true),
      ),
    );
    await tester.pump();
    // Compat chip 已从顶栏搬进 ⚙ 键盘设置抽屉（2026-11-16 收纳改版）。
    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 20));
    expect(tester.takeException(), isNull);
  }

  testWidgets('B3：未连主机时 chip 是 Std·自动（默认安全值）',
      (WidgetTester tester) async {
    await pumpScreen(tester);
    expect(find.text('Std·自动'), findsOneWidget);
  });

  testWidgets('B3：原生报 legacy=false/auto → Std·自动', (WidgetTester tester) async {
    await pumpScreen(tester);
    await pushState(tester, stateEvent());
    expect(find.text('Std·自动'), findsOneWidget);
    expect(find.text('Compat·自动'), findsNothing);
    expect(find.text('Compat·手动'), findsNothing);
  });

  testWidgets('B3：原生报 legacy=true/manual → Compat·手动（来源可区分）',
      (WidgetTester tester) async {
    overridesJson = '{"$kAddr":{"legacy":true,"source":"manual"}}';
    await pumpScreen(tester);
    await pushState(
      tester,
      stateEvent(legacy: true, legacySource: 'manual'),
    );
    expect(find.text('Compat·手动'), findsOneWidget);
    expect(find.text('Std·自动'), findsNothing);
  });

  testWidgets('B3：档案自动套用的 Compat 显示 Compat·自动（不冒充手动）',
      (WidgetTester tester) async {
    overridesJson = '{"$kAddr":{"legacy":true,"source":"auto"}}';
    await pumpScreen(tester);
    await pushState(tester, stateEvent(legacy: true, legacySource: 'auto'));
    expect(find.text('Compat·自动'), findsOneWidget);
  });

  testWidgets('B4：长按 chip 弹面板，显示当前地址与来源',
      (WidgetTester tester) async {
    overridesJson = '{"$kAddr":{"legacy":true,"source":"manual"}}';
    await pumpScreen(tester);
    await pushState(tester, stateEvent(legacy: true, legacySource: 'manual'));

    await tester.longPress(find.text('Compat·手动'));
    await tester.pumpAndSettle();

    expect(find.text('清除本机手动设置'), findsOneWidget);
    // 面板副标题带地址，用户能确认「清的是哪台」。
    expect(find.textContaining(kAddr), findsOneWidget);
    expect(find.textContaining('Compat'), findsWidgets);
  });

  testWidgets('B4：清除当前设备 → 调 clearOverride(当前地址)，chip 回落 Std·自动',
      (WidgetTester tester) async {
    overridesJson = '{"$kAddr":{"legacy":true,"source":"manual"}}';
    await pumpScreen(tester);
    await pushState(tester, stateEvent(legacy: true, legacySource: 'manual'));
    calls.clear();

    await tester.longPress(find.text('Compat·手动'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('清除本机手动设置'));
    await tester.pumpAndSettle();

    final List<MethodCall> clears =
        calls.where((MethodCall c) => c.method == 'clearOverride').toList();
    expect(clears, hasLength(1), reason: '必须真的通知原生删条目');
    expect((clears.single.arguments as Map<Object?, Object?>)['address'], kAddr);
    expect(find.text('Std·自动'), findsOneWidget,
        reason: '清除后没有档案命中时要回落到 Std（安全默认）');
  });

  testWidgets('B4：未连主机时长按 → 面板提示没有地址，清除项不可点',
      (WidgetTester tester) async {
    await pumpScreen(tester);
    await pushState(
      tester,
      stateEvent(state: 'registered', device: '', address: ''),
    );
    calls.clear();

    await tester.longPress(find.text('Std·自动'));
    await tester.pumpAndSettle();

    expect(find.text('清除本机手动设置'), findsOneWidget);
    final ListTile tile = tester.widget<ListTile>(
      find.ancestor(
        of: find.text('清除本机手动设置'),
        matching: find.byType(ListTile),
      ).first,
    );
    expect(tile.enabled, isFalse, reason: '没有地址就没有可清除的记忆');
    expect(find.textContaining('先连一台主机'), findsOneWidget);
  });

  testWidgets('B4：未连主机时点 chip → setLegacy 仍下发（仅本次生效）但不带地址',
      (WidgetTester tester) async {
    await pumpScreen(tester);
    await pushState(
      tester,
      stateEvent(state: 'registered', device: '', address: ''),
    );
    calls.clear();

    await tester.tap(find.text('Std·自动'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    final List<MethodCall> sets =
        calls.where((MethodCall c) => c.method == 'setLegacy').toList();
    expect(sets, hasLength(1));
    expect((sets.single.arguments as Map<Object?, Object?>)['on'], isTrue);
    expect((sets.single.arguments as Map<Object?, Object?>)['source'], 'manual');
    // 是否落表由原生按「当前主机地址是否为空」判定；Dart 这一侧不许自己造地址，
    // 所以这里只断言「没有额外用 setOverrideField 去写一个地址」。
    expect(calls.where((MethodCall c) => c.method == 'setOverrideField'), isEmpty);
    expect(find.textContaining('未连接主机'), findsOneWidget,
        reason: '要如实告诉用户只对本次生效');
  });

  testWidgets('B6：手动 Compat 不被 legacy_host=false 的档案覆盖',
      (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'movo_device_profiles': profilesJson(legacyHost: false),
    });
    overridesJson = '{"$kAddr":{"legacy":true,"source":"manual"}}';

    await pumpScreen(tester);
    calls.clear();
    await pushState(tester, stateEvent(legacy: true, legacySource: 'manual'));
    await tester.pumpAndSettle();

    expect(
      calls.where((MethodCall c) => c.method == 'setLegacy'),
      isEmpty,
      reason: 'B6：这台设备手动设过 Compat，档案的 legacy_host=false 不许盖掉它',
    );
    expect(find.text('Compat·手动'), findsOneWidget);
  });

  testWidgets('B6 对照：没有手动记忆时，档案的 legacy_host=false 必须下发',
      (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'movo_device_profiles': profilesJson(legacyHost: false),
    });
    overridesJson = '{}'; // 这台设备没记忆

    await pumpScreen(tester);
    calls.clear();
    // 原生当前是 Compat·自动（例如上一版遗留），档案要求 Std → 必须纠回来。
    await pushState(tester, stateEvent(legacy: true, legacySource: 'auto'));
    await tester.pumpAndSettle();

    final List<MethodCall> sets =
        calls.where((MethodCall c) => c.method == 'setLegacy').toList();
    expect(sets, hasLength(1), reason: '对照组：守卫不能变成「永远不下发」');
    expect((sets.single.arguments as Map<Object?, Object?>)['on'], isFalse);
    expect((sets.single.arguments as Map<Object?, Object?>)['source'], 'auto',
        reason: '档案下发必须记 auto，否则清除手动设置后回不到档案值');
  });

  // P3-4 回归（原「来源标签串粒度」缺陷）：表里的 `source` 是**条目级**单值
  // （legacy / nav / dpad 共用一份），而 chip 的「·手动 / ·自动」描述的是
  // legacy 这一个值。`_loadOverrideFor` 现在只在 `entry.legacy != null` 时才用
  // entry.source 覆盖原生上报的 `legacySource` —— 原生才是 legacy 的权威来源。
  // 所以「只手动改过 dpad」的设备不会被标成 ·手动（那会让用户以为自己动过 Compat）。
  testWidgets('只手动改过 dpad 不冒充 legacy 手动：仍显示 Std·自动（P3-4 回归）',
      (WidgetTester tester) async {
    // 表里只有 dpad 的手动痕迹，legacy 本身没有记忆。
    overridesJson = '{"$kAddr":{"dpad":"web","source":"manual"}}';
    await pumpScreen(tester);
    await pushState(tester, stateEvent(legacy: false, legacySource: 'auto'));

    expect(find.textContaining('Std'), findsOneWidget);
    expect(find.text('Std·自动'), findsOneWidget,
        reason: 'legacy 的来历取自原生 legacySource，不是条目级 source');
    expect(find.text('Std·手动'), findsNothing);
  });

  testWidgets('legacy 显式 false + manual 的条目，重连后仍显示 Std·手动',
      (WidgetTester tester) async {
    overridesJson = '{"$kOtherAddr":{"legacy":false,"source":"manual"}}';
    await pumpScreen(tester);
    await pushState(
      tester,
      stateEvent(address: kOtherAddr, legacy: false, legacySource: 'manual'),
    );
    expect(find.text('Std·手动'), findsOneWidget,
        reason: '显式 Std 是用户选的，必须保住「手动」标签');
  });

  testWidgets('B2：切到另一台设备后 chip 显示那台自己的记忆，不继承上一台',
      (WidgetTester tester) async {
    // A = Compat·手动，B = Std·手动：两台各自一条，互不覆盖。
    overridesJson = '{"$kAddr":{"legacy":true,"source":"manual"},'
        '"$kOtherAddr":{"legacy":false,"source":"manual"}}';
    await pumpScreen(tester);

    await pushState(tester, stateEvent(legacy: true, legacySource: 'manual'));
    expect(find.text('Compat·手动'), findsOneWidget, reason: 'A 的 Compat 只属于 A');

    calls.clear();
    await pushState(
      tester,
      stateEvent(
        address: kOtherAddr,
        legacy: false,
        legacySource: 'manual',
      ),
    );
    expect(find.text('Std·手动'), findsOneWidget,
        reason: 'B 没继承 A 的 Compat —— 这就是串味 bug 的回归点');
    expect(find.text('Compat·手动'), findsNothing);
  });
}
