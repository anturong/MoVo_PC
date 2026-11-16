import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../bt/input_mode.dart';
import 'pad_bridge.dart';

/// 连接链路两档（2026-11-16 用户定稿：**没有「自动」档**）。
///
///   * 蓝牙 —— 直连 HID（电视 / PC 键盘走这条）。
///   * WSS  —— PC 桥接（虚拟 X360 / 数据走 WSS 通道）。
///
/// 档位**按面板各存一份**（用户定稿：PC 键盘默认蓝牙、手柄默认 WSS）：
///   * TV 键盘 = 固定蓝牙，飞行 = 固定 WSS（单链路面板不摆档位）
///   * PC 键盘 / 手柄 = 双链路，各自记住自己的选择
///
/// 桥接开关由「手柄档位」推导：手柄 WSS = PadBridge.enabled true。
enum LinkKind {
  bt('蓝牙'),
  wss('WSS');

  const LinkKind(this.label);

  final String label;

  LinkKind get next => this == LinkKind.bt ? LinkKind.wss : LinkKind.bt;
}

/// 链路档位的持久化与全局广播（PC 键盘 / 手柄各一份）。
class LinkModeStore {
  LinkModeStore._();

  /// PC 键盘面板的链路（默认蓝牙）。
  static final ValueNotifier<LinkKind> pcLink =
      ValueNotifier<LinkKind>(LinkKind.bt);

  /// 手柄面板的链路（默认 WSS）。
  static final ValueNotifier<LinkKind> padLink =
      ValueNotifier<LinkKind>(LinkKind.wss);

  static const String _kPc = 'link_pc';
  static const String _kPad = 'link_pad';

  static bool _loaded = false;

  /// 面板对应的链路：TV/飞行是固定单链路，PC/手柄读各自记录。
  static LinkKind forMode(InputMode m) {
    switch (m) {
      case InputMode.tvKeyboard:
        return LinkKind.bt;
      case InputMode.flightStick:
        return LinkKind.wss;
      case InputMode.pcKeyboard:
        return pcLink.value;
      case InputMode.gamepad:
        return padLink.value;
    }
  }

  /// App 启动时调用一次：读盘 + 把桥接开关推导到位。
  static Future<void> ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final SharedPreferences sp = await SharedPreferences.getInstance();
      if (sp.getString(_kPc) == LinkKind.wss.name) pcLink.value = LinkKind.wss;
      if (sp.getString(_kPad) == LinkKind.bt.name) padLink.value = LinkKind.bt;
    } catch (_) {}
    _applyBridge();
  }

  static Future<void> setPc(LinkKind k) async {
    pcLink.value = k;
    try {
      final SharedPreferences sp = await SharedPreferences.getInstance();
      await sp.setString(_kPc, k.name);
    } catch (_) {}
  }

  static Future<void> setPad(LinkKind k) async {
    padLink.value = k;
    try {
      final SharedPreferences sp = await SharedPreferences.getInstance();
      await sp.setString(_kPad, k.name);
    } catch (_) {}
    _applyBridge();
  }

  static void _applyBridge() {
    // 手柄走 WSS = 桥接开；手柄走蓝牙 = 桥接关（1.30.0 计划 ④）。
    PadBridge.I.enabled = padLink.value == LinkKind.wss;
  }
}
