import 'package:shared_preferences/shared_preferences.dart';

/// 宿主类型（1.30.0-② 连接主机列表合并 + 自动路由）。
///
/// 同一台蓝牙设备，手机对它的玩法不一样：
///   * TV / 投影 / 模拟器：纯蓝牙直连（HID 报文直发）
///   * PC：蓝牙照连（键盘/触控板仍走 HID），手柄可走 WSS 桥接（虚拟 X360）
///
/// 判定顺序：**手动记忆 > 名字启发式 > 默认 TV**。
/// 手动记忆存在 SharedPreferences（键 `host_type:<大写地址>`）——
/// 启发式认不出的（比如笔记本叫「DESKTOP-AB12」，认得出；叫「小新」，认不出）
/// 用户长按列表行切一下，之后永久记住。
enum HostType {
  /// 电视 / 投影 / 盒子 / 模拟器：蓝牙直连。
  tv('电视', '📺'),

  /// PC / 笔记本：蓝牙 + WSS 桥接（在线时）。
  pc('PC', '🖥');

  const HostType(this.label, this.badge);

  final String label;

  /// 列表条目上的类型徽标 emoji。
  final String badge;
}

/// 宿主类型判定与手动记忆。
abstract final class HostTypeStore {
  /// 名字启发式：典型 PC 命名（DESKTOP-xxx / LAPTOP / 笔记本 / MacBook /
  /// *Book / PC / WIN）判 PC，其余默认 TV。宁可漏判 PC（长按能改），
  /// 不误判 TV 成 PC——大部分宿主还是电视。
  static HostType guess(String name) {
    final String n = name.toUpperCase();
    const List<String> pcHints = <String>[
      'DESKTOP-',
      'LAPTOP',
      'MACBOOK',
      ' NOTEBOOK',
      'BOOK',
      '-PC',
      'PC-',
      'WIN10',
      'WIN11',
      'WINDOWS',
      '笔记本',
      '电脑',
    ];
    for (final String h in pcHints) {
      if (n.contains(h)) return HostType.pc;
    }
    return HostType.tv;
  }

  static String _key(String address) => 'host_type:${address.toUpperCase()}';

  /// 读手动记忆；null = 没有手动改过（UI 上徽标显示「自动」）。
  static Future<HostType?> loadManual(String address) async {
    if (address.isEmpty) return null;
    try {
      final SharedPreferences sp = await SharedPreferences.getInstance();
      final String v = sp.getString(_key(address)) ?? '';
      return v == 'pc'
          ? HostType.pc
          : v == 'tv'
              ? HostType.tv
              : null;
    } catch (_) {
      return null;
    }
  }

  /// 写手动记忆（长按列表行切换时调用）。null = 清除手动记忆回自动。
  static Future<void> saveManual(String address, HostType? type) async {
    if (address.isEmpty) return;
    try {
      final SharedPreferences sp = await SharedPreferences.getInstance();
      if (type == null) {
        await sp.remove(_key(address));
      } else {
        await sp.setString(_key(address), type == HostType.pc ? 'pc' : 'tv');
      }
    } catch (_) {}
  }
}
