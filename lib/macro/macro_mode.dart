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

/// 启动程序发送器：(路径, 参数, 管理员)。面板页只透传，真正发 WS 的是主页。
typedef MacroLaunchSender =
    Future<void> Function(String path, String args, bool admin);

Future<void> openMacroPanel(
  BuildContext context, {
  MacroKeySender? onKey,
  MacroLaunchSender? onLaunch,
}) async {
  final NavigatorState navigator = Navigator.of(context);
  // 先把横屏请求发出去再 push：面板页 initState 里那次是「进页面后」才发，
  // 若首帧已按竖屏完成布局，页面会先以竖屏网格渲染一帧（键位被拉成长条）。
  await lockLandscapeKeyboard();
  await navigator.push<void>(
    MaterialPageRoute<void>(
      builder: (_) => MacroPanelScreen(onKey: onKey, onLaunch: onLaunch),
    ),
  );
  await lockPortraitOnly();
}
