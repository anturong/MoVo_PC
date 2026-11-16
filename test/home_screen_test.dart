// 首页顶栏回归：三颗图标固定 40dp、中心严格等距 48dp、最右一颗不贴屏幕边。
// （用户反馈：扫码 / 机器 / 蓝牙三颗间距不均、蓝牙几乎贴住右边缘。）
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:movo_input/screens/home_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  testWidgets('首页进入时锁竖屏（SystemChrome 只收到 portraitUp）',
      (WidgetTester tester) async {
    final List<Object?> orientationCalls = <Object?>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (MethodCall call) async {
        if (call.method == 'SystemChrome.setPreferredOrientations') {
          orientationCalls.add(call.arguments);
        }
        return null;
      },
    );
    addTearDown(() {
      tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });

    await tester.pumpWidget(const MaterialApp(home: HomeScreen()));
    await tester.pump();

    expect(orientationCalls, isNotEmpty,
        reason: '首页 initState 必须调用 setPreferredOrientations');
    expect(orientationCalls.last, <String>['DeviceOrientation.portraitUp'],
        reason: '首页固定竖屏，不能允许横屏');
  });

  testWidgets('首页顶栏：三颗图标 40dp、中心等距 48dp、右侧留 17dp',
      (WidgetTester tester) async {
    await tester.pumpWidget(const MaterialApp(home: HomeScreen()));
    await tester.pump(); // 让 initState 里的异步加载跑一帧
    expect(tester.takeException(), isNull);

    final Finder qr = find.byIcon(Icons.qr_code_scanner);
    final Finder devices = find.byIcon(Icons.devices);
    final Finder bt = find.byIcon(Icons.cast_connected);
    expect(qr, findsOneWidget);
    expect(devices, findsOneWidget);
    expect(bt, findsOneWidget);

    // 图标中心严格等距：40dp 命中框 + 8dp 间隔 = 48dp。
    final Offset c1 = tester.getCenter(qr);
    final Offset c2 = tester.getCenter(devices);
    final Offset c3 = tester.getCenter(bt);
    expect(c2.dx - c1.dx, closeTo(48, 1e-6), reason: '扫码 → 机器 间距');
    expect(c3.dx - c2.dx, closeTo(48, 1e-6), reason: '机器 → 蓝牙 间距');

    // 最右那颗（蓝牙）距屏幕右缘 = 8dp 尾部留白 + (40-22)/2 = 17dp，不再贴边。
    final double screenW = tester.getSize(find.byType(Scaffold)).width;
    expect(screenW - tester.getRect(bt).right, closeTo(17, 1e-6),
        reason: '蓝牙图标不能贴住右边缘');

    // 同一行、同一高度。
    expect(c1.dy, closeTo(c2.dy, 1e-6));
    expect(c2.dy, closeTo(c3.dy, 1e-6));
  });
}
