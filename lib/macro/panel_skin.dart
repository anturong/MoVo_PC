import 'package:flutter/material.dart';

/// MacroDeck 面板「皮肤」：只对当前面板生效的视觉配置——底色 + 按下交互。
///
/// 纯数据 + JSON 序列化，随面板库 index.json 一起持久化，切换面板各自保留。
/// 预设常量在 [kPanelSkins]；自定义皮肤 id 为 `custom-<uuid>`，全字段存库顶层
/// `customSkins[]`（2026-11-18 用户要求「皮肤能自定义色彩」）。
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
    // 自定义皮肤：id 以 custom- 开头且字段齐全时按全字段还原。
    // 历史缺陷：只按 id 找预设、找不到回退 kPanelSkins.first，导致自定义
    // 皮肤存进 index 重载后被静默丢弃——这里先处理 custom- 分支。
    if (id.startsWith('custom-')) {
      final int? bg = _asArgb(j['bgColor']);
      final int? key = _asArgb(j['keyColor']);
      final int? glow = _asArgb(j['glowColor']);
      if (bg != null && key != null && glow != null) {
        final Object? ps = j['pressedScale'];
        final double scale =
            ps is num ? ps.toDouble().clamp(0.8, 1.0) : 0.92;
        final Object? g = j['glow'];
        return PanelSkin(
          id: id,
          name: (j['name'] ?? '我的皮肤').toString(),
          bgColor: bg,
          keyColor: key,
          glowColor: glow,
          pressedScale: scale,
          glow: g is bool ? g : true,
        );
      }
      // 自定义字段损坏：保持回退，不写坏数据进界面。
      return kPanelSkins.first;
    }
    // 预设：按 id 找回（版本升级时新增字段自动补齐）。
    for (final PanelSkin s in kPanelSkins) {
      if (s.id == id) return s;
    }
    return kPanelSkins.first;
  }

  static int? _asArgb(Object? v) {
    if (v is int) return v;
    if (v is num) return v.toInt();
    return null;
  }

  Color get background => Color(bgColor);
  Color get key => Color(keyColor);
  Color get glowC => Color(glowColor);
}

/// 现成预设（2026-11-18 用户定稿：莫兰迪灰调替换原深色系）。
/// 6 组色相 × 浅/中/深三档 = 18 套；弹层按「每行一组」轮播展示。
/// 辉光色取同族提亮；keyColor 为底色加深 12%（软拟态/无图标键用）。
const List<PanelSkin> kPanelSkins = <PanelSkin>[
  // ── 青灰绿 ──
  PanelSkin(id: 'green-light', name: '青灰绿 · 浅', bgColor: 0xFFC3D6CC, keyColor: 0xFFA9BFB4, glowColor: 0xFF3FB489, pressedScale: 0.92, glow: true),
  PanelSkin(id: 'default', name: '青灰绿 · 中', bgColor: 0xFF9FB8AC, keyColor: 0xFF88A296, glowColor: 0xFF3FB489, pressedScale: 0.92, glow: true),
  PanelSkin(id: 'green-deep', name: '青灰绿 · 深', bgColor: 0xFF7A9B8E, keyColor: 0xFF668579, glowColor: 0xFF3FB489, pressedScale: 0.92, glow: true),
  // ── 灰蓝 ──
  PanelSkin(id: 'blue-light', name: '灰蓝 · 浅', bgColor: 0xFFA9BCCB, keyColor: 0xFF92A6B6, glowColor: 0xFF5FA8DC, pressedScale: 0.92, glow: true),
  PanelSkin(id: 'blue-mid', name: '灰蓝 · 中', bgColor: 0xFF7C8FA0, keyColor: 0xFF697B8B, glowColor: 0xFF5FA8DC, pressedScale: 0.92, glow: true),
  PanelSkin(id: 'blue-deep', name: '灰蓝 · 深', bgColor: 0xFF5F7588, keyColor: 0xFF4E6173, glowColor: 0xFF5FA8DC, pressedScale: 0.92, glow: true),
  // ── 暖灰 ──
  PanelSkin(id: 'warm-light', name: '暖灰 · 浅', bgColor: 0xFFC4BCB2, keyColor: 0xFFAEA69C, glowColor: 0xFFD9A85C, pressedScale: 0.92, glow: true),
  PanelSkin(id: 'warm-mid', name: '暖灰 · 中', bgColor: 0xFFA89F96, keyColor: 0xFF928A81, glowColor: 0xFFD9A85C, pressedScale: 0.92, glow: true),
  PanelSkin(id: 'warm-deep', name: '暖灰 · 深', bgColor: 0xFF877E75, keyColor: 0xFF6F6760, glowColor: 0xFFD9A85C, pressedScale: 0.92, glow: true),
  // ── 蓝灰紫 ──
  PanelSkin(id: 'purple-light', name: '蓝灰紫 · 浅', bgColor: 0xFFAAB2C6, keyColor: 0xFF939DB3, glowColor: 0xFF9F8FE8, pressedScale: 0.92, glow: true),
  PanelSkin(id: 'purple-mid', name: '蓝灰紫 · 中', bgColor: 0xFF8891A8, keyColor: 0xFF737C98, glowColor: 0xFF9F8FE8, pressedScale: 0.92, glow: true),
  PanelSkin(id: 'purple-deep', name: '蓝灰紫 · 深', bgColor: 0xFF69728C, keyColor: 0xFF555D77, glowColor: 0xFF9F8FE8, pressedScale: 0.92, glow: true),
  // ── 干玫瑰 ──
  PanelSkin(id: 'rose-light', name: '干玫瑰 · 浅', bgColor: 0xFFC7ADB0, keyColor: 0xFFB19699, glowColor: 0xFFE08A94, pressedScale: 0.92, glow: true),
  PanelSkin(id: 'rose-mid', name: '干玫瑰 · 中', bgColor: 0xFFAC8F92, keyColor: 0xFF95797C, glowColor: 0xFFE08A94, pressedScale: 0.92, glow: true),
  PanelSkin(id: 'rose-deep', name: '干玫瑰 · 深', bgColor: 0xFF8C7174, keyColor: 0xFF745B5E, glowColor: 0xFFE08A94, pressedScale: 0.92, glow: true),
  // ── 橄榄灰绿 ──
  PanelSkin(id: 'olive-light', name: '橄榄灰绿 · 浅', bgColor: 0xFFBCC0A3, keyColor: 0xFFA4A88C, glowColor: 0xFFA8C060, pressedScale: 0.92, glow: true),
  PanelSkin(id: 'olive-mid', name: '橄榄灰绿 · 中', bgColor: 0xFF9DA27E, keyColor: 0xFF858B6A, glowColor: 0xFFA8C060, pressedScale: 0.92, glow: true),
  PanelSkin(id: 'olive-deep', name: '橄榄灰绿 · 深', bgColor: 0xFF7E8263, keyColor: 0xFF666A50, glowColor: 0xFFA8C060, pressedScale: 0.92, glow: true),
];

PanelSkin skinById(String id) {
  for (final PanelSkin s in kPanelSkins) {
    if (s.id == id) return s;
  }
  return kPanelSkins.first;
}

/// 含自定义皮肤的查找：先在自定义列表里找，再回退预设查找。
PanelSkin skinByIdWithCustom(String id, List<PanelSkin> customs) {
  for (final PanelSkin s in customs) {
    if (s.id == id) return s;
  }
  return skinById(id);
}
