// 顶栏三灯（CAPS / NUM / SCR）三态回归。
//
// 灯统一「本机先翻、主机回传变化才纠正」：点击锁键立刻半透明亮（pending），
// 主机确认后转实心；500ms 没等到回传就撤 pending 转实心，**保持本地灯**，
// 不回退宿主旧值（TV 主机大多不回 LED）。未连接时点灯不许弹「报文未送出」。
//
// 真机背景：断连后三灯曾停在主机的旧状态（假状态，见 D1）；未连接点灯会走
// `_send` 的失败分支弹提示（体验差，见 D2）。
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
    // 原生 HID 通道：全都「未连接」（sendReport 回 false）——正是真机上
    // 「点了灯、报文发不出去」的场景。
    messenger.setMockMethodCallHandler(const MethodChannel('movo/bt_hid'),
        (MethodCall call) async {
      if (call.method == 'sendReport') return false;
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

  /// 把一条原生状态事件推进 App（EventChannel → `_hid.states`）。
  ///
  /// 注意：不能 `await` handlePlatformMessage —— EventChannel 的入站 handler 是
  /// async 的，在 testWidgets 的 FakeAsync 区里 await 它会死等（官方注释也这么写）。
  /// 事件本身走的是 broadcast controller，需要一个微任务 + 一帧才落到 build 上，
  /// 所以这里 pump 两次。
  Future<void> pushHostState(
    WidgetTester tester,
    Map<String, dynamic> event,
  ) async {
    messenger.handlePlatformMessage(
      'movo/bt_hid_state',
      const StandardMethodCodec().encodeSuccessEnvelope(event),
      (ByteData? _) {},
    );
    await tester.pump();
    await tester.pump();
  }

  Future<void> pumpScreen(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1000, 360);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      const MaterialApp(
        home: BtKeyboardScreen(initialPadOpen: false, alreadyStarted: true),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));
    expect(tester.takeException(), isNull);
  }

  /// 取 CAPS 那盏灯圆点的颜色（Row = [圆点, SizedBox, Text]）。
  Color capsDot(WidgetTester tester) {
    final Row row = tester.widget<Row>(
      find.ancestor(of: find.text('CAPS'), matching: find.byType(Row)).first,
    );
    final Container dot = row.children.first as Container;
    return (dot.decoration! as BoxDecoration).color!;
  }

  testWidgets('未连接点 CAPS：先半透明亮（pending），500ms 后保持实心亮，不回落',
      (WidgetTester tester) async {
    await pumpScreen(tester);
    // 初始：灭（20% 白）。
    expect(capsDot(tester), const Color(0x33FFFFFF));

    await tester.tap(find.text('CAPS'));
    await tester.pump();

    // 乐观翻转：45% 透明度的亮色（三态的中间档）。
    expect(capsDot(tester).a, closeTo(0.45, 0.01),
        reason: '点了但主机还没确认 → 半透明亮');
    expect(find.textContaining('报文未送出'), findsNothing,
        reason: '锁键发送失败必须静默，不能弹「还没连上主机」');

    // 500ms 内主机没回（未连接永远不回）→ pending 撤掉，但本地灯保持亮。
    await tester.pump(const Duration(milliseconds: 600));
    expect(capsDot(tester).a, closeTo(1.0, 0.01),
        reason: 'pending 清除后以本地灯为准，不能回退宿主旧值（灭）');
    expect(find.textContaining('报文未送出'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('主机 LED 回传后以主机为准：pending 转实心亮',
      (WidgetTester tester) async {
    await pumpScreen(tester);
    await tester.tap(find.text('CAPS'));
    await tester.pump();
    expect(capsDot(tester).a, closeTo(0.45, 0.01));

    // 主机回传 caps=true → pending 清掉，灯变实心（alpha 1.0）。
    await pushHostState(tester, <String, dynamic>{
      'state': 'connected',
      'device': 'DESKTOP-RECSLPS',
      'caps': true,
      'num': false,
      'scroll': false,
      'legacy': false,
      'message': '',
    });
    expect(capsDot(tester).a, closeTo(1.0, 0.01),
        reason: '主机确认后必须转实心亮，不能还停在半透明');
    // 把 _tapLock 的 40ms 延时与 500ms 兜底 Timer 排空，别留给下一个用例/收尾检查。
    await tester.pump(const Duration(milliseconds: 700));
    expect(capsDot(tester).a, closeTo(1.0, 0.01),
        reason: '超时兜底不能把主机已确认的灯改回灰');
    expect(tester.takeException(), isNull);
  });

  testWidgets('主机断连事件把三灯清零（D1 的 Dart 侧兜底）',
      (WidgetTester tester) async {
    await pumpScreen(tester);
    // 先让主机报 caps/num/scroll 全亮。
    await pushHostState(tester, <String, dynamic>{
      'state': 'connected',
      'device': 'DESKTOP-RECSLPS',
      'caps': true,
      'num': true,
      'scroll': true,
      'legacy': false,
      'message': '',
    });
    for (final String name in <String>['CAPS', 'NUM', 'SCR']) {
      final Row row = tester.widget<Row>(
        find.ancestor(of: find.text(name), matching: find.byType(Row)).first,
      );
      final Container dot = row.children.first as Container;
      expect((dot.decoration! as BoxDecoration).color!.a, closeTo(1.0, 0.01),
          reason: '$name 应为主机确认的实心亮');
    }

    // 原生断连后会把三灯复位再 emit（BluetoothHidController.resetLeds）。
    await pushHostState(tester, <String, dynamic>{
      'state': 'registered',
      'device': 'DESKTOP-RECSLPS',
      'caps': false,
      'num': false,
      'scroll': false,
      'legacy': false,
      'message': '连接已断开',
    });
    for (final String name in <String>['CAPS', 'NUM', 'SCR']) {
      final Row row = tester.widget<Row>(
        find.ancestor(of: find.text(name), matching: find.byType(Row)).first,
      );
      final Container dot = row.children.first as Container;
      expect((dot.decoration! as BoxDecoration).color!.a, closeTo(0.2, 0.05),
          reason: '$name 断连后必须熄灭（不能停在假状态）');
    }
    expect(tester.takeException(), isNull);
  });
}
