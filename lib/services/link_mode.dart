import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'pad_bridge.dart';

/// 连接链路三档（1.30.0 计划 ③）：蓝牙 · 自动 · WSS。
///
/// 全局单一事实来源（设置页与各面板主机位弹卡共用同一份）：
///   * 蓝牙 —— 只走蓝牙 HID 直连；桥接关闭。
///   * 自动 —— WSS 在线优先 PC 桥接，否则蓝牙自动连上次主机；
///     连不上才兜底弹混列卡。桥接开启（自动档依赖 WSS 通道）。
///   * WSS —— 只走 PC 桥接（虚拟 X360 / 触控板·键盘经 PC）。
///
/// 「手柄桥接」旧开关由档位推导取代（2026-11-16 用户拍板）：
/// PadBridge.enabled = 档位 != 蓝牙。
enum LinkMode {
  bt('蓝牙'),
  auto('自动'),
  wss('WSS');

  const LinkMode(this.label);

  final String label;

  LinkMode get next =>
      this == LinkMode.bt ? LinkMode.auto : (this == LinkMode.auto ? LinkMode.wss : LinkMode.bt);
}

/// 链路档位的持久化与全局广播。
class LinkModeStore {
  LinkModeStore._();

  /// 全局通知器：设置页、各面板弹卡、chip 图标都听它。
  static final ValueNotifier<LinkMode> I =
      ValueNotifier<LinkMode>(LinkMode.auto);

  static const String _kKey = 'link_mode';

  static bool _loaded = false;

  /// App 启动时调用一次：读盘 + 把桥接开关推导到位。
  static Future<void> ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final SharedPreferences sp = await SharedPreferences.getInstance();
      final String v = sp.getString(_kKey) ?? '';
      if (v == 'bt') {
        I.value = LinkMode.bt;
      } else if (v == 'wss') {
        I.value = LinkMode.wss;
      }
    } catch (_) {}
    _applyBridge();
  }

  /// 切档：持久化 + 通知所有监听者 + 推导桥接开关。
  static Future<void> setMode(LinkMode m) async {
    I.value = m;
    try {
      final SharedPreferences sp = await SharedPreferences.getInstance();
      await sp.setString(_kKey, m.name);
    } catch (_) {}
    _applyBridge();
  }

  static void _applyBridge() {
    PadBridge.I.enabled = I.value != LinkMode.bt;
  }
}
