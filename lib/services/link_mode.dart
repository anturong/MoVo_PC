import '../bt/input_mode.dart';
import 'pad_bridge.dart';

/// 连接链路（2026-12 用户定稿）：**手柄不再有蓝牙档，四模式固定**。
///
///   * TV 键盘 —— 蓝牙 HID 直连（遥控语义只在 HID 上）。
///   * PC 键盘 —— WSS 桥接。
///   * 手柄 —— WSS 桥接（虚拟 X360），蓝牙档已砍掉。
///   * 飞行手柄 —— WSS 桥接（Report 4 轴/油门）。
///
/// 桥接开关恒开：走 WSS 的面板（PC/手柄/飞行）必须 enabled=true。
enum LinkKind {
  bt('蓝牙'),
  wss('WSS');

  const LinkKind(this.label);

  final String label;

  LinkKind get next => this == LinkKind.bt ? LinkKind.wss : LinkKind.bt;
}

/// 链路查询（不再持久化手柄档位——手柄已固定 WSS）。
class LinkModeStore {
  LinkModeStore._();

  static bool _loaded = false;

  /// 面板对应的链路：TV 固定蓝牙，其余（PC/手柄/飞行）固定 WSS。
  static LinkKind forMode(InputMode m) {
    switch (m) {
      case InputMode.tvKeyboard:
        return LinkKind.bt;
      case InputMode.pcKeyboard:
      case InputMode.gamepad:
      case InputMode.flightStick:
        return LinkKind.wss;
    }
  }

  /// App 启动时调用一次：只把桥接开关推导到位（手柄已无蓝牙档）。
  static Future<void> ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    _applyBridge();
  }

  static void _applyBridge() {
    // 全模式走 WSS：桥接恒开（TV 键盘不发 pad/key 报文，不受影响）。
    PadBridge.I.enabled = true;
  }
}
