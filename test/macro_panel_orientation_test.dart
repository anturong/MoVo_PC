// 方向锁回归（面板页）：MacroDeck 面板是全屏横屏页，必须和键盘页一样
// 「同步发一次 + 首帧后再补一次」，否则晚到的竖屏请求会把横屏抢走——
// 真机表现就是视口停在 1080×2412（竖屏）却渲染横屏网格，键位被拉成长条。
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:movo_input/macro/macro_panel_screen.dart';
import 'package:movo_input/services/orientation.dart';

List<Object?> _captureOrientations(WidgetTester tester) {
  final List<Object?> calls = <Object?>[];
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    SystemChannels.platform,
    (MethodCall call) async {
      if (call.method == 'SystemChrome.setPreferredOrientations') {
        calls.add(call.arguments);
      }
      return null;
    },
  );
  addTearDown(() {
    tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });
  return calls;
}

int _landscapeCount(List<Object?> calls) => calls
    .whereType<List<Object?>>()
    .where((List<Object?> a) =>
        a.length == 2 && a.first == 'DeviceOrientation.landscapeLeft')
    .length;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(resetOrientationStateForTest);
  tearDown(resetOrientationStateForTest);

  testWidgets('面板页进页面锁横屏，且首帧后补发一次', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(2400, 1080);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final List<Object?> calls = _captureOrientations(tester);
    await tester.pumpWidget(const MaterialApp(home: MacroPanelScreen()));
    await tester.pump(); // 让 addPostFrameCallback 跑完

    expect(isKeyboardLandscapeActive, isTrue, reason: '面板页必须接管方向');
    expect(_landscapeCount(calls), greaterThanOrEqualTo(2),
        reason: '横屏请求必须在首帧后再补发一次，防止被晚到的竖屏锁抢走');

    // 接管期间任何竖屏请求都必须被吞掉。
    calls.clear();
    await lockPortraitOnly();
    expect(calls, isEmpty, reason: '面板页接管期间不能回竖屏');
  });

  testWidgets('离开面板页锁回竖屏并解除接管位', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(2400, 1080);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final List<Object?> calls = _captureOrientations(tester);
    await tester.pumpWidget(const MaterialApp(home: MacroPanelScreen()));
    await tester.pump();

    calls.clear();
    await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
    await tester.pump();

    expect(calls.last, <String>['DeviceOrientation.portraitUp'],
        reason: '离开面板页必须锁回竖屏');
    expect(isKeyboardLandscapeActive, isFalse, reason: '退出后必须解除接管位');
  });
}
