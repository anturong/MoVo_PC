import 'package:flutter/material.dart';

import '../services/orientation.dart';
import 'bt_connect_screen.dart';
import 'input_mode.dart';

/// 软件 B 的唯一入口契约。
///
/// 主界面右上角「连接主机」图标调用：
///     onPressed: () => openBtKeyboard(context, initialMode: InputMode.tvKeyboard)
/// 先出「连接主机」页挑已配对的电视，连上之后再进键盘（以前是先注册 HID
/// 进键盘、再去顶栏小 chip 里翻设备，顺序反了，列表还被弹窗压成一行）。
///
/// [initialMode]：入口类别卡片（2026-11-16 1.30.0-①）选定的模式，
/// 一路穿过选主机页落到键盘页的初始模式；null = 沿用默认 TV 键盘。
///
/// 方向：选主机页是竖屏——那是一张要上下滚的列表，横过来只剩两三条可见；
/// 横屏只在真正按键盘的 BtKeyboardScreen 里切换，它自己在 initState/dispose 里管。
Future<void> openBtKeyboard(
  BuildContext context, {
  InputMode? initialMode,
}) async {
  final NavigatorState navigator = Navigator.of(context);
  // 进「选主机」页之前先锁竖屏；pop 回来再锁一次，保证回主页立刻是竖屏，
  // 不会残留键盘页的横屏（横屏只属于 BtKeyboardScreen 自己）。
  await lockPortraitOnly();
  await navigator.push<void>(
    MaterialPageRoute<void>(
      builder: (_) => BtConnectScreen(initialMode: initialMode),
    ),
  );
  await lockPortraitOnly();
}
