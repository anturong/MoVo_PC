// 方向锁回归：键盘页锁横屏、离开键盘页必须锁回竖屏（否则回主页会残留横屏）。
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:movo_input/bt/bt_keyboard_screen.dart';
import 'package:movo_input/screens/settings_screen.dart';
import 'package:movo_input/services/orientation.dart';
import 'package:movo_input/services/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 捕获所有 `SystemChrome.setPreferredOrientations` 的参数。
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    // 「键盘页接管方向」是进程级状态位，跨用例会残留，每条前重置。
    resetOrientationStateForTest();
  });

  tearDown(resetOrientationStateForTest);

  testWidgets('键盘页接管期间，被替换页的竖屏锁必须被忽略', (WidgetTester tester) async {
    final List<Object?> calls = _captureOrientations(tester);

    // 键盘页 initState 的第一跳：置位 + 横屏。
    await lockLandscapeKeyboard();
    expect(isKeyboardLandscapeActive, isTrue);
    expect(calls.last, <String>[
      'DeviceOrientation.landscapeLeft',
      'DeviceOrientation.landscapeRight',
    ]);

    // 模拟真机回归的时序：`pushReplacement` 之后被替换页 `BtConnectScreen.dispose()`
    // 里的 lockPortraitOnly() 排在键盘页 initState 后面。接管位必须把它吞掉，
    // 否则 requestedOrientation 会变回 SCREEN_ORIENTATION_PORTRAIT（真机实测过）。
    calls.clear();
    await lockPortraitOnly();
    expect(calls, isEmpty, reason: '键盘页接管期间竖屏锁必须被忽略，不能抢走横屏');
    expect(isKeyboardLandscapeActive, isTrue);

    // 退出键盘页：清位并把方向交还成竖屏。
    await unlockKeyboardOrientation();
    expect(isKeyboardLandscapeActive, isFalse);
    expect(calls.last, <String>['DeviceOrientation.portraitUp'],
        reason: '离开键盘页必须锁回竖屏');

    // 交还之后，普通页面的竖屏锁恢复正常生效。
    calls.clear();
    await lockPortraitOnly();
    expect(calls.last, <String>['DeviceOrientation.portraitUp']);
  });

  testWidgets('键盘页锁横屏；退出后锁回竖屏', (WidgetTester tester) async {
    // 用超宽画布：flutter_test 的测试字体把每个字符画成 1em 方块，
    // 顶栏那排 chip 的文本宽度会比真机大很多，窄画布会报 RenderFlex 溢出
    // （纯测试字体伪影，与真机无关）。本用例只验方向锁，所以给足宽度避开它。
    tester.view.physicalSize = const Size(2400, 1080);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final List<Object?> calls = _captureOrientations(tester);

    await tester.pumpWidget(const MaterialApp(home: BtKeyboardScreen()));
    await tester.pump();
    expect(calls, isNotEmpty);
    expect(
      calls.last,
      <String>[
        'DeviceOrientation.landscapeLeft',
        'DeviceOrientation.landscapeRight',
      ],
      reason: '键盘页必须横屏',
    );
    expect(isKeyboardLandscapeActive, isTrue);
    // 双保险：initState 同步一次 + 首帧 addPostFrameCallback 再补一次，
    // 保证「被替换页 dispose 晚到」时也会被纠正回横屏。
    expect(
      calls
          .whereType<List<Object?>>()
          .where((List<Object?> a) =>
              a.length == 2 &&
              a.first == 'DeviceOrientation.landscapeLeft')
          .length,
      greaterThanOrEqualTo(2),
      reason: '横屏请求必须在首帧后再补发一次',
    );

    // 关掉键盘页（模拟返回）→ dispose 里应把方向交还成竖屏。
    calls.clear();
    await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
    await tester.pump();
    expect(calls, isNotEmpty, reason: 'dispose 必须锁回竖屏');
    expect(calls.last, <String>['DeviceOrientation.portraitUp'],
        reason: '离开键盘页后回主页必须是竖屏');
    expect(isKeyboardLandscapeActive, isFalse, reason: '退出后必须解除接管位');
  });

  testWidgets('设置页锁竖屏', (WidgetTester tester) async {
    final List<Object?> calls = _captureOrientations(tester);
    await tester.pumpWidget(const MaterialApp(
      home: SettingsScreen(initial: LcdSettings()),
    ));
    await tester.pump();
    expect(calls, isNotEmpty);
    expect(calls.last, <String>['DeviceOrientation.portraitUp']);
  });
}
