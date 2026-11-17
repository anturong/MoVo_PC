import 'package:flutter/material.dart';

/// MacroDeck 面板「皮肤」：只对当前面板生效的视觉配置——底色 + 按下交互。
///
/// 纯数据 + JSON 序列化，随面板库 index.json 一起持久化，切换面板各自保留。
/// 预设常量在 [kPanelSkins]，用户不需要自定义颜色（用户明确「做几套现成的」）。
class PanelSkin {
  final String id;
  final String name;

  /// 页面底色（ARGB int，0xAARRGGBB）。
  final int bgColor;

  /// 按键常态底色。
  final int keyColor;

  /// 按下/余辉的发光色。
  final int glowColor;

  /// 按下缩放目标（1.0 = 不缩放）。
  final double pressedScale;

  /// 是否发光（阴影）与余辉。
  final bool glow;

  const PanelSkin({
    required this.id,
    required this.name,
    required this.bgColor,
    required this.keyColor,
    required this.glowColor,
    required this.pressedScale,
    required this.glow,
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'name': name,
    'bgColor': bgColor,
    'keyColor': keyColor,
    'glowColor': glowColor,
    'pressedScale': pressedScale,
    'glow': glow,
  };

  factory PanelSkin.fromJson(Map<String, dynamic> j) {
    final String id = (j['id'] ?? '').toString();
    // 优先按 id 找回预设，版本升级时新增字段自动补齐。
    for (final PanelSkin s in kPanelSkins) {
      if (s.id == id) return s;
    }
    return kPanelSkins.first;
  }

  Color get background => Color(bgColor);
  Color get key => Color(keyColor);
  Color get glowC => Color(glowColor);
}

/// 现成预设（用户选「我做几套现成的」）：6 套底色 × 发光色组合。
const List<PanelSkin> kPanelSkins = <PanelSkin>[
  PanelSkin(
    id: 'default',
    name: '默认墨绿',
    bgColor: 0xFF0B1017,
    keyColor: 0xFF16202C,
    glowColor: 0xFF4ECCA3,
    pressedScale: 0.92,
    glow: true,
  ),
  PanelSkin(
    id: 'ice',
    name: '冰川蓝',
    bgColor: 0xFF08131C,
    keyColor: 0xFF122434,
    glowColor: 0xFF55B8F0,
    pressedScale: 0.92,
    glow: true,
  ),
  PanelSkin(
    id: 'lava',
    name: '熔岩橙',
    bgColor: 0xFF170E0A,
    keyColor: 0xFF2C1B12,
    glowColor: 0xFFFF8A3D,
    pressedScale: 0.9,
    glow: true,
  ),
  PanelSkin(
    id: 'magenta',
    name: '霓虹紫',
    bgColor: 0xFF120B18,
    keyColor: 0xFF241632,
    glowColor: 0xFFC77DFF,
    pressedScale: 0.92,
    glow: true,
  ),
  PanelSkin(
    id: 'slate',
    name: '商务灰',
    bgColor: 0xFF14181C,
    keyColor: 0xFF242B31,
    glowColor: 0xFFB8C4CC,
    pressedScale: 0.96,
    glow: true,
  ),
  PanelSkin(
    id: 'flat',
    name: '极简无光',
    bgColor: 0xFF0B1017,
    keyColor: 0xFF1A222B,
    glowColor: 0xFF4ECCA3,
    pressedScale: 0.97,
    glow: false,
  ),
];

PanelSkin skinById(String id) {
  for (final PanelSkin s in kPanelSkins) {
    if (s.id == id) return s;
  }
  return kPanelSkins.first;
}
