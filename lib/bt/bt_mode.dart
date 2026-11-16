import 'package:flutter/material.dart';

import '../services/link_mode.dart';
import '../services/orientation.dart';
import 'bt_connect_screen.dart';
import 'bt_keyboard_screen.dart';
import 'input_mode.dart';

/// 软件 B 的唯一入口契约。
///
/// **2026-11-16 用户定稿（1.30.0 计划）**：点入口卡片后**直接全屏进对应模式的
/// 键盘/手柄页**，不再先经过「选主机」列表页——连接在后台自动做
/// （自动档零点击直连；连不上时页面提示，点主机位弹小卡换设备）。
///
/// 老的「连接主机」整页列表仍保留（[openBtConnect]），只给抽屉里的
/// 「配对 / 连接主机」入口用（手动填 MAC、查看全量配对等重活）。
///
/// [initialMode]：入口类别卡片选定的模式，落到键盘页初始模式。
Future<void> openBtKeyboard(
  BuildContext context, {
  InputMode? initialMode,
}) async {
  final NavigatorState navigator = Navigator.of(context);
  await LinkModeStore.ensureLoaded();
  // 直接进键盘页：横屏由 BtKeyboardScreen 自己在 initState 锁，
  // 这里不再先锁竖屏（那是选主机页的语义）。
  await navigator.push<void>(
    MaterialPageRoute<void>(
      builder: (_) => BtKeyboardScreen(initialMode: initialMode),
    ),
  );
  // 回来锁回竖屏，主页不会残留横屏。
  await lockPortraitOnly();
}

/// 完整「连接主机」页（配对列表 / 手动 MAC / 刷新）——抽屉里的入口用。
Future<void> openBtConnect(BuildContext context) async {
  final NavigatorState navigator = Navigator.of(context);
  await lockPortraitOnly();
  await navigator.push<void>(
    MaterialPageRoute<void>(builder: (_) => const BtConnectScreen()),
  );
  await lockPortraitOnly();
}
