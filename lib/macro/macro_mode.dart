import 'package:flutter/material.dart';

import '../services/orientation.dart';
import 'macro_panel_screen.dart';

/// 软件 C（MacroDeck 面板）的唯一入口契约。
///
/// 主页「连接主机」里的 MacroDeck 卡片只需要：
///   onTap: () => openMacroPanel(context, onKey: _sendKey)
/// 其中 [_sendKey] 是主页现有的 WS `key` 消息发送函数——面板页不自开 WS 连接，
/// 因为 PC 端 server.py 只保留一个 _ws，第二个连接会挤掉主页那条。
///
/// 进页面全屏横屏（复用键盘页的方向接管位），退出锁回竖屏。
typedef MacroKeySender = Future<void> Function(String key, List<String> mods);

Future<void> openMacroPanel(
  BuildContext context, {
  MacroKeySender? onKey,
}) async {
  final NavigatorState navigator = Navigator.of(context);
  await navigator.push<void>(
    MaterialPageRoute<void>(
      builder: (_) => MacroPanelScreen(onKey: onKey),
    ),
  );
  await lockPortraitOnly();
}
