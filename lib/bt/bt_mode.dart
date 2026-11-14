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
/// 方向：选主机页是竖屏——那是一张要上下滚的列表，横过来只剩两三条可见；
/// 横屏只在真正按键盘的 BtKeyboardScreen 里切换，它自己在 initState/dispose 里管。
Future<void> openBtKeyboard(BuildContext context) async {
  final NavigatorState navigator = Navigator.of(context);
  await SystemChrome.setPreferredOrientations(<DeviceOrientation>[
    DeviceOrientation.portraitUp,
    DeviceOrientation.portraitDown,
  ]);
  await navigator.push<void>(
    MaterialPageRoute<void>(builder: (_) => const BtConnectScreen()),
  );
  await SystemChrome.setPreferredOrientations(<DeviceOrientation>[
    DeviceOrientation.portraitUp,
    DeviceOrientation.portraitDown,
  ]);
}
