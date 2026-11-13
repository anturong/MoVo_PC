import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'bt_keyboard_screen.dart';

/// 软件 B 的唯一入口契约。
///
/// 主界面右上角蓝牙图标调用：
///     onPressed: () => openBtKeyboard(context)
/// 默认直接展开弹出式触控板（用户要求的「用来弹出触碰板」）。
/// 除这一个图标，现有 MoVo 界面没有任何改动。
///
/// 进入时强制横屏，退出后恢复竖屏并注销 HID 注册（两个软件互不占用）。
Future<void> openBtKeyboard(BuildContext context,
    {bool openTouchpad = true}) async {
  final NavigatorState navigator = Navigator.of(context);
  await SystemChrome.setPreferredOrientations(<DeviceOrientation>[
    DeviceOrientation.landscapeLeft,
    DeviceOrientation.landscapeRight,
  ]);
  await navigator.push<void>(
    MaterialPageRoute<void>(
      builder: (_) => BtKeyboardScreen(initialPadOpen: openTouchpad),
    ),
  );
  await SystemChrome.setPreferredOrientations(<DeviceOrientation>[
    DeviceOrientation.portraitUp,
    DeviceOrientation.portraitDown,
  ]);
}
