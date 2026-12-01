// 2147 回归：PC(WSS) 模式主机卡点选刷新连接。
//
// 背景（用户原话）：「未连接设备键盘中的点完选中卡片没有连上 pc」。
// 2146 起 PC 键盘固定 WSS、没有蓝牙地址，主机卡原来混调蓝牙 `_reconnect()`
// 会误跳完整配对页，且离线时写 _message 撑布局。本测试锁住新语义：
//   * PC/飞行主机卡只触发 PadBridge 重连，不碰蓝牙 reconnect；
//   * 立即给「正在重连」toast，1.5s 后按实际在线态给结果 toast；
//   * 全程不写 _message（键区布局不跳）。
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:movo_input/bt/bt_keyboard_screen.dart';
import 'package:movo_input/bt/input_mode.dart';
import 'package:movo_input/services/pad_bridge.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final TestDefaultBinaryMessenger messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  /// 原生通道收到的全部调用：用来断言「没有误调蓝牙 reconnect」。
  final List<MethodCall> calls = <MethodCall>[];
  int reconnectRequests = 0;

  setUp(() {
    calls.clear();
    reconnectRequests = 0;
    SharedPreferences.setMockInitialValues(<String, Object>{});
    PadBridge.I.attach(null);
    PadBridge.I.onReconnectRequest = () => reconnectRequests += 1;
    messenger.setMockMethodCallHandler(const MethodChannel('movo/bt_hid'),
        (MethodCall call) async {
      calls.add(call);
      switch (call.method) {
        case 'lastHost':
          return '';
        case 'hostHistory':
          return <String>[];
        case 'pairedDevices':
          return <Map<String, String>>[];
        case 'getOverrides':
          return '{}';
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
    PadBridge.I.onReconnectRequest = null;
    PadBridge.I.attach(null);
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
    // 让 initState 的 _boot（异步 start + 自动重连）先跑完，避免它的
    // onReconnectRequest 落在用例 calls.clear() 之后造成计数竞态。
    await tester.pump(const Duration(milliseconds: 1000));
    expect(tester.takeException(), isNull);
  }

  testWidgets('PC 模式顶栏用 WSS 在线态：离线显示「未连接设备」',
      (WidgetTester tester) async {
    await pumpPcScreen(tester);
    expect(find.text('未连接设备'), findsOneWidget,
        reason: 'PC 固定 WSS：蓝牙状态永远 idle，不能拿它判在线');
  });

  testWidgets('点主机位 → MoVo PC 卡只刷桥接、不跳配对页，给即时+结果 toast',
      (WidgetTester tester) async {
    await pumpPcScreen(tester);

    await tester.tap(find.text('未连接设备'));
    await tester.pumpAndSettle();
    expect(find.text('连接主机 · WSS'), findsOneWidget);
    expect(find.text('未在线 · 点按重连'), findsOneWidget);

    calls.clear();
    reconnectRequests = 0;
    await tester.tap(find.text('MoVo PC'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));

    // 立即反馈：正在重连（floating SnackBar）。
    expect(find.text('正在重连 MoVo PC…'), findsOneWidget);
    expect(reconnectRequests, 1, reason: '必须真的触发主页的 WSS 重连入口');
    expect(
      calls.where((MethodCall c) => c.method == 'reconnect'),
      isEmpty,
      reason: 'PC 模式没有蓝牙地址，绝不能误调蓝牙 reconnect 跳配对页',
    );

    // 1.5s 后按实际在线态给结果；测试里桥接始终离线。
    await tester.pump(const Duration(milliseconds: 1600));
    // 第一条 SnackBar 的退场动画要先走完，第二条才会入场。
    await tester.pumpAndSettle();
    expect(find.text('MoVo PC 未在线：先在电脑上启动 MoVo PC'), findsOneWidget);
    // 不再出现旧的错误文案与配页入口。
    expect(find.textContaining('已切回蓝牙连接'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
