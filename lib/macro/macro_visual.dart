import 'dart:math' as math;

import 'package:flutter/material.dart';

/// 软件 C 显示层：浮起风格三态。
///
/// 每页独立存 `LibraryEntry.pageFloatStyles`，面板默认存 `floatStyle`。
/// 兼容旧字段：index.json 里 `shadow == true` 映射为 glass，false 映射为 off。
enum FloatStyle {
  off,
  glass,
  soft;

  static FloatStyle fromString(String? v) {
    switch (v) {
      case 'glass':
        return FloatStyle.glass;
      case 'soft':
        return FloatStyle.soft;
      default:
        return FloatStyle.off;
    }
  }

  /// 兼容 09:14 版作废的布尔字段 shadow。
  static FloatStyle fromLegacyShadow(bool? shadow) =>
      shadow == true ? FloatStyle.glass : FloatStyle.off;

  String get wire => name;

  String get label {
    switch (this) {
      case FloatStyle.off:
        return '关闭';
      case FloatStyle.glass:
        return '玻璃透底';
      case FloatStyle.soft:
        return '软拟态';
    }
  }
}

/// 相对亮度（0..1），用于软拟态亮影自适应。
double relativeLuminance(Color c) {
  final double r = c.r, g = c.g, b = c.b;
  return 0.2126 * r + 0.7152 * g + 0.0722 * b;
}

Color _lighten(Color c, double amount) => Color.lerp(c, Colors.white, amount)!;

/// 软拟态两条外阴影：亮影 offset(-d,-d) + 暗影 offset(d,d)。
///
/// 深底（相对亮度 ≤ 0.5）用「底色提亮 12–18%」而非纯白，避免突兀；
/// 浅底用白亮影。列表顺序「亮影先、暗影后」，与文档一致。
List<BoxShadow> neumorphicShadows(Color bg, {double d = 4, double blur = 10}) {
  // 亮影必须「比底色明显更亮」才读得出凸起。莫兰迪底色本来就偏浅，
  // 之前用暗底分支（底色提亮 15%、62% 不透明）落在同色系里几乎看不见，
  // 真机上就成了「平贴的色块」。这里按底色明度分三档给亮度与浓度。
  final double bl = relativeLuminance(bg);
  final double lift = bl < 0.15 ? 0.30 : (bl < 0.45 ? 0.58 : 0.85);
  final double lightAlpha = bl < 0.15 ? 0.50 : 0.92;
  final Color light =
      Color.lerp(bg, Colors.white, lift)!.withValues(alpha: lightAlpha);
  final Color shadow = Colors.black.withValues(
    alpha: bl < 0.15 ? 0.45 : 0.30,
  );
  return <BoxShadow>[
    BoxShadow(color: light, offset: Offset(-d, -d), blurRadius: blur),
    BoxShadow(color: shadow, offset: Offset(d, d), blurRadius: blur),
  ];
}

/// glass 风格内屏填充：用户显式给了半透明值就尊重；
/// 完全不透明时按文档钳制到 0.62 并保留色相。
Color glassFill(Color key) {
  // Color.a 在新版 Flutter 是 0..1 的 double；1.0 表示完全不透明。
  if (key.a < 1.0) return key;
  return key.withValues(alpha: 0.62);
}

/// soft 风格：把键帽色压成「与底色同族、但明确亮一档」的颜色（保留色相）。
///
/// 旧实现是把键帽亮度**夹取**进 `底色 ±0.08`——莫兰迪浅色皮肤下，
/// `skin.key` 本来就在这个区间里，等于什么都没改，真机上看到的就是
/// 「选了软拟态但没有任何色彩和效果」。软拟态的成立条件是
/// **键帽比底色亮一档 + 左上亮影/右下暗影**，所以这里改成有方向的偏移。
Color softKeyColor(Color bg, Color key) {
  final double bl = relativeLuminance(bg);
  final double target = (bl + 0.10).clamp(0.06, 0.96);
  final double kl = relativeLuminance(key);
  if (kl <= 0.001) return _lighten(bg, 0.30);
  final double ratio = target / kl;
  int ch(double v) => (v * 255).round().clamp(0, 255);
  return Color.fromARGB(
    (key.a * 255).round().clamp(0, 255),
    ch((key.r * ratio).clamp(0.0, 1.0)),
    ch((key.g * ratio).clamp(0.0, 1.0)),
    ch((key.b * ratio).clamp(0.0, 1.0)),
  );
}

/// 软拟态键帽的统一装饰：**面板实际键位与设置页共用同一套算法**，
/// 保证「设置里看到的就是面板上的样子」。
///
/// 凸起 = 同族底色 + 45° 微渐变（左上提亮、右下压暗）+ 亮/暗双外阴影；
/// 按下 = 内凹：反向渐变 + 一点内阴影。半径与真实键帽一致（14）。
BoxDecoration softKeyDecoration(
  Color bg,
  Color keyBase, {
  bool inset = false,
  double radius = 14,
}) {
  final Color key = softKeyColor(bg, keyBase);
  final BorderRadius br = BorderRadius.circular(radius);
  if (inset) {
    return BoxDecoration(
      borderRadius: br,
      gradient: LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: <Color>[
          Color.lerp(key, Colors.black, 0.22)!,
          Color.lerp(key, Colors.white, 0.05)!,
        ],
      ),
    );
  }
  return BoxDecoration(
    borderRadius: br,
    gradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: <Color>[
        Color.lerp(key, Colors.white, 0.34)!,
        key,
        Color.lerp(key, Colors.black, 0.15)!,
      ],
      stops: const <double>[0.0, 0.50, 1.0],
    ),
    // 一圈极淡亮边把键帽「棱」勾出来：只靠外阴影时，1080p 的大键帽上
    // 光晕会糊成一片，看起来仍是平贴色块（用户两次反馈「没有起伏」）。
    border: Border.all(
      color: Colors.white.withValues(alpha: 0.26),
      width: 1.2,
    ),
    boxShadow: neumorphicShadows(bg, d: 7, blur: 18),
  );
}

/// 键位底部「文字带」高度（逻辑像素）。
///
/// 同页键帽必须一样大：带文字的键要给下方文字让位，纯图标键若不一起让位，
/// 图标就能吃满整格高度、画得比邻居大一圈（用户 2026-11-19 截图指出）。
/// 所以只要本页存在任一带文字的键，全页统一预留同一份带高。
double keyLabelBand({
  required bool hasLabel,
  required bool pageReserve,
  required double labelSize,
}) => (hasLabel || pageReserve) ? labelSize + 2 : 0;

/// 图标统一放缩的上限（百分比，100 = 按格子适配后的原始尺寸）。
///
/// 限制来自屏幕：格子就那么大，图标放大到一定程度就会压到隔壁键或盖住文字。
/// 实测图标素材普遍自带透明边（可见内容约占画布 60%），因此在几何上限之上
/// 再留 [fringe] 的安全余量，最高不超过 [hardMax]。超出部分由格子裁掉，
/// 不会溢出到相邻键。
double iconScaleCapPct({
  required double cellW,
  required double cellH,
  required double sidePad,
  required double labelBand,
  double fringe = 1.35,
  double hardMax = 150,
}) {
  final double availW = cellW - sidePad * 2;
  final double availH = cellH - sidePad * 2 - labelBand;
  final double base = availW < availH ? availW : availH;
  if (base <= 0 || cellW <= 0 || cellH <= 0) return 100;
  final double roomW = cellW - 2;
  final double roomH = cellH - labelBand - 2;
  final double room = roomW < roomH ? roomW : roomH;
  final double cap = room / base * fringe * 100;
  return cap.clamp(100, hardMax);
}

/// 阴影浮空参数（PS 投影语义）：面板设置与绘制层共用同一套解析。
///
/// 编码为 `on,dist,blur,opacity[,angle]`。角度是 2026-11-19 新增的第五段，
/// 旧数据只有四段，按 PS 默认 90°（正下方）补齐，因此老面板外观不变。
class ShadowSpec {
  /// 是否开启投影。
  final bool on;

  /// 投影距离（px）。
  final double dist;

  /// 模糊大小（px，绘制时 sigma = blur / 2）。
  final double blur;

  /// 浓度（0..1）。
  final double opacity;

  /// 角度（0..359 度）。与 PS 一致：0°＝右、90°＝正下方、180°＝左、270°＝正上方。
  final int angle;

  const ShadowSpec({
    this.on = true,
    this.dist = 3,
    this.blur = 7,
    this.opacity = 0.35,
    this.angle = 90,
  });

  /// 关闭态（供对比测试与兜底使用）。
  static const ShadowSpec off =
      ShadowSpec(on: false, dist: 0, blur: 0, opacity: 0, angle: 90);

  /// PS 投影角度是否落在「正下方」这一档（90°，旧版硬编码值）。
  bool get isStraightDown => angle == 90;

  @override
  bool operator ==(Object other) =>
      other is ShadowSpec &&
      other.on == on &&
      other.dist == dist &&
      other.blur == blur &&
      other.opacity == opacity &&
      other.angle == angle;

  @override
  int get hashCode => Object.hash(on, dist, blur, opacity, angle);

  @override
  String toString() => 'ShadowSpec(on: $on, dist: $dist, blur: $blur, '
      'opacity: $opacity, angle: $angle)';
}

/// 角度归一化到 0..359（负数与超 360 都折回同一圈）。
int normalizeAngle(int deg) {
  final int m = deg % 360;
  return m < 0 ? m + 360 : m;
}

/// 解析 `on,dist,blur,opacity[,angle]`。四段旧数据角度按 90° 补齐。
///
/// 越界值一律钳制而不拒收：单帧坏数据不该让整页投影消失。
ShadowSpec parseShadowSpec(String raw, {ShadowSpec fallback = const ShadowSpec()}) {
  final List<String> p = raw.split(',');
  if (p.length < 4) return fallback;
  final bool on = p[0].trim() == 'true';
  final double dist = (double.tryParse(p[1].trim()) ?? fallback.dist).clamp(0.0, 10.0);
  final double blur = (double.tryParse(p[2].trim()) ?? fallback.blur).clamp(0.0, 20.0);
  final double rawOpacity =
      (double.tryParse(p[3].trim()) ?? (fallback.opacity * 100)) / 100;
  final double opacity = rawOpacity.clamp(0.0, 1.0);
  final int angle = p.length >= 5 && p[4].trim().isNotEmpty
      ? normalizeAngle((double.tryParse(p[4].trim()) ?? fallback.angle).round())
      : fallback.angle;
  return ShadowSpec(on: on, dist: dist, blur: blur, opacity: opacity, angle: angle);
}

/// 角度 + 距离 → 屏幕位移（y 轴向下为正，与 PS 投影一致）。
///
/// 90° 得到 (0, dist) 正下方；0° 得到 (dist, 0) 正右方。
/// 结果保留三位小数：避免 90° 因浮点误差留下 6e-17 的横向抖动。
Offset shadowOffsetForAngle(int angleDeg, double dist) {
  if (dist == 0) return Offset.zero;
  final double rad = normalizeAngle(angleDeg) * math.pi / 180;
  double snap(double v) => (v * 1000).roundToDouble() / 1000;
  return Offset(snap(math.cos(rad) * dist), snap(math.sin(rad) * dist));
}

