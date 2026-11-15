import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 屏幕方向策略：全 App 只有 `BtKeyboardScreen` 是横屏，其余页面一律竖屏。
///
/// ## 为什么需要「键盘页接管」这个状态位
///
/// 真机（PHW110 / Android 15 / 1080×2412）实测过这个回归：进入键盘页后
/// 屏幕仍停在竖屏，而键盘页按横屏布局渲染 → 顶栏 chip 被截断、板子缩成一小块。
/// `adb shell dumpsys activity activities` 显示当前实例的
/// `requestedOrientation=SCREEN_ORIENTATION_PORTRAIT`，而历史任务是
/// `SCREEN_ORIENTATION_USER_LANDSCAPE`（Flutter 对 landscapeLeft/Right 的映射），
/// 说明**横屏请求确实发出去过，但被之后某个竖屏请求覆盖了**。
///
/// 覆盖来源是路由时序：`BtConnectScreen` 用 `Navigator.pushReplacement` 进键盘页，
/// 旧路由 `dispose()` 与键盘页 `initState()` 的先后顺序不由我们控制；只要
/// dispose 里的竖屏锁排在后面，就会把横屏抢走。单靠 `await` 或调换顺序都不可靠。
///
/// 所以这里用一个状态位：键盘页 `initState` 调 [lockLandscapeKeyboard] 置位，
/// **置位期间所有 [lockPortraitOnly] 一律忽略**，无论谁先谁后都不会抢回竖屏；
/// 键盘页 `dispose` 调 [unlockKeyboardOrientation] 清位并锁回竖屏，
/// 把方向交还给调用页（首页/选主机页）。
bool _keyboardLandscapeActive = false;

/// 当前是否由键盘页接管屏幕方向（排障/测试用）。
bool get isKeyboardLandscapeActive => _keyboardLandscapeActive;

/// 非键盘页锁竖屏。键盘页接管期间直接忽略（见 [_keyboardLandscapeActive]）。
Future<void> lockPortraitOnly() {
  if (_keyboardLandscapeActive) return Future<void>.value();
  return SystemChrome.setPreferredOrientations(
    <DeviceOrientation>[DeviceOrientation.portraitUp],
  );
}

/// 键盘页锁横屏，并置「键盘页接管方向」标记（同步置位，先于任何异步调用生效）。
Future<void> lockLandscapeKeyboard() {
  _keyboardLandscapeActive = true;
  return SystemChrome.setPreferredOrientations(<DeviceOrientation>[
    DeviceOrientation.landscapeLeft,
    DeviceOrientation.landscapeRight,
  ]);
}

/// 键盘页退出：清接管标记并锁回竖屏，方向交还调用页。
Future<void> unlockKeyboardOrientation() {
  _keyboardLandscapeActive = false;
  return SystemChrome.setPreferredOrientations(
    <DeviceOrientation>[DeviceOrientation.portraitUp],
  );
}

/// 仅供测试：重置接管标记（单例状态会跨用例残留）。
@visibleForTesting
void resetOrientationStateForTest() {
  _keyboardLandscapeActive = false;
}
