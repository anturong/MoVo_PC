import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'bt_keyboard_screen.dart';

/// 软件 B 的唯一入口契约。
///
/// 用户自己的「蓝牙切换模式」按钮只需要调用：
///     onPressed: () => openBtKeyboard(context)
/// 现有 MoVo 界面文件一行都不用改。
///
/// 进入时强制横屏，退出后恢复竖屏并注销 HID 注册（两个软件互不占用）。
Future<void> openBtKeyboard(BuildContext context) async {
  final NavigatorState navigator = Navigator.of(context);
  await SystemChrome.setPreferredOrientations(<DeviceOrientation>[
    DeviceOrientation.landscapeLeft,
    DeviceOrientation.landscapeRight,
  ]);
  await navigator.push<void>(
    MaterialPageRoute<void>(builder: (_) => const BtKeyboardScreen()),
  );
  await SystemChrome.setPreferredOrientations(<DeviceOrientation>[
    DeviceOrientation.portraitUp,
    DeviceOrientation.portraitDown,
  ]);
}
