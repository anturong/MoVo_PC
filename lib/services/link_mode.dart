import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../bt/input_mode.dart';
import 'pad_bridge.dart';

/// 连接链路两档（2026-11-16 用户定稿：**没有「自动」档**）。
///
///   * 蓝牙 —— 直连 HID（电视键盘走这条）。
///   * WSS  —— PC 桥接（虚拟 X360 / 数据走 WSS 通道）。
///
/// 档位**按面板各存一份**（2026-11-25 用户定稿「tv键盘只有蓝牙模式，pc只有WSS模式」）：
///   * TV 键盘 = 固定蓝牙（单链路面板不摆档位）
///   * PC 键盘 = 固定 WSS（单链路面板不摆档位）
///   * 飞行手柄 = 固定 WSS（单链路面板不摆档位）
///   * 手柄 = 双链路，记住自己的选择，默认 WSS
///
/// 桥接开关由「手柄档位」推导：手柄 WSS = PadBridge.enabled true。
enum LinkKind {
  bt('蓝牙'),
  wss('WSS');

  const LinkKind(this.label);

  final String label;

  LinkKind get next => this == LinkKind.bt ? LinkKind.wss : LinkKind.bt;
}

/// 链路档位的持久化与全局广播（仅手柄需要记住档位；其它面板固定单链路）。
class LinkModeStore {
  LinkModeStore._();

  /// 手柄面板的链路（默认 WSS）。
  static final ValueNotifier<LinkKind> padLink =
      ValueNotifier<LinkKind>(LinkKind.wss);

  static const String _kPad = 'link_pad';

  static bool _loaded = false;

  /// 面板对应的链路：TV 固定蓝牙，PC / 飞行固定 WSS，手柄读自己的记录。
  static LinkKind forMode(InputMode m) {
    switch (m) {
      case InputMode.tvKeyboard:
        return LinkKind.bt;
      case InputMode.pcKeyboard:
      case InputMode.flightStick:
        return LinkKind.wss;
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
      if (sp.getString(_kPad) == LinkKind.bt.name) padLink.value = LinkKind.bt;
    } catch (_) {}
    _applyBridge();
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
