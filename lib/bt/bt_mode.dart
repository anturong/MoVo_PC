import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'bt_connect_screen.dart';

/// 软件 B 的唯一入口契约。
///
/// 主界面右上角蓝牙图标调用：
///     onPressed: () => openBtKeyboard(context)
/// 先出「连接主机」页挑已配对的电视，连上之后再进键盘（以前是先注册 HID
/// 进键盘、再去顶栏小 chip 里翻设备，顺序反了，列表还被弹窗压成一行）。
///
/// 进入时强制横屏，退出后恢复竖屏并注销 HID 注册（两个软件互不占用）。
Future<void> openBtKeyboard(BuildContext context) async {
  final NavigatorState navigator = Navigator.of(context);
  await SystemChrome.setPreferredOrientations(<DeviceOrientation>[
    DeviceOrientation.landscapeLeft,
    DeviceOrientation.landscapeRight,
  ]);
  await navigator.push<void>(
    MaterialPageRoute<void>(builder: (_) => const BtConnectScreen()),
  );
  await SystemChrome.setPreferredOrientations(<DeviceOrientation>[
    DeviceOrientation.portraitUp,
    DeviceOrientation.portraitDown,
  ]);
}
