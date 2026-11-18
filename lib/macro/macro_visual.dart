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
  final bool dark = relativeLuminance(bg) <= 0.5;
  final Color light = dark
      ? _lighten(bg, 0.15).withValues(alpha: 0.62)
      : Colors.white.withValues(alpha: 0.82);
  final Color shadow = Colors.black.withValues(
    alpha: dark ? 0.42 : 0.16,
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

/// soft 风格：把键帽色约束到背景色亮度 ±8%（保留色相），
/// 否则同色系双阴影不成立。
Color softKeyColor(Color bg, Color key) {
  final double bl = relativeLuminance(bg);
  final double kl = relativeLuminance(key);
  final double target = kl.clamp((bl - 0.08).clamp(0.0, 1.0), (bl + 0.08).clamp(0.0, 1.0));
  if ((kl - target).abs() < 0.001) return key;
  final double ratio = target / (kl == 0 ? 0.001 : kl);
  int ch(double v) => (v * 255).round().clamp(0, 255);
  return Color.fromARGB(
    (key.a * 255).round().clamp(0, 255),
    ch((key.r * ratio).clamp(0.0, 1.0)),
    ch((key.g * ratio).clamp(0.0, 1.0)),
    ch((key.b * ratio).clamp(0.0, 1.0)),
  );
}
