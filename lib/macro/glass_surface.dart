import 'package:flutter/material.dart';

/// 参照图「玻璃透底色」的外壳装饰（画在键帽外层 BoxDecoration 上）。
///
/// 规格来自 screenshots/reference_glass_alpha_spec.png（标题写明）：
///   玻璃体 alpha 38% / 高光 92% / 内屏 55%。
/// 玻璃体是【白色半透明 38%】——叠白底几乎隐形、叠深底呈灰蓝，
/// 8 行底色对照图证明底色确实透过来了。**绝不叠加键帽深色**，
/// 否则底色被盖死（上一版失败的根因）。
BoxDecoration glassShellDecoration({
  required Color glowColor,
  required bool active,
  required bool pressed,
}) {
  return BoxDecoration(
    // 白色半透明 38%（按下略降到 30%）；底色从这里透出。
    color: Colors.white.withValues(alpha: pressed ? 0.30 : 0.38),
    borderRadius: BorderRadius.circular(16),
    // 高光 92%：顶/左白亮；底/右暗边塑厚度。
    border: Border(
      top: BorderSide(color: Colors.white.withValues(alpha: 0.92), width: 1.8),
      left: BorderSide(color: Colors.white.withValues(alpha: 0.72), width: 1.6),
      right: BorderSide(color: Colors.black.withValues(alpha: 0.18), width: 1.4),
      bottom: BorderSide(color: Colors.black.withValues(alpha: 0.24), width: 1.8),
    ),
    boxShadow: <BoxShadow>[
      BoxShadow(
        color: glowColor.withValues(alpha: pressed ? 0.10 : 0.22),
        blurRadius: pressed ? 6 : 14,
        offset: Offset(0, pressed ? 2 : 5),
      ),
      BoxShadow(
        color: Colors.black.withValues(alpha: 0.18),
        blurRadius: 9,
        offset: const Offset(0, 3),
      ),
    ],
  );
}

/// 玻璃内屏 + 四角青色 L 角标（CustomPainter，单层、可透底色）。
///
/// 内屏是一个内缩的圆角方块，填充从 glowColor 提亮的淡彩、半透明
/// （[innerAlpha] 默认 0.42），底色会从内屏透出来；四角各一条青色 L
/// 形发光角标（参照图 3×3 玻璃按钮的标志性细节）。
class GlassInnerPainter extends CustomPainter {
  final Color accent;
  final double innerAlpha;
  final bool active;

  const GlassInnerPainter({
    required this.accent,
    this.innerAlpha = 0.55, // 规格：内屏 55%
    this.active = false,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;
    final Rect rect = Offset.zero & size;
    final double r = size.shortestSide * 0.22;

    // 1) 淡彩半透明内屏：accent 提亮后降 alpha，底色可透出。
    final Color lightAccent = Color.lerp(accent, Colors.white, 0.55)!;
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, Radius.circular(r)),
      Paint()..color = lightAccent.withValues(alpha: active ? innerAlpha + 0.14 : innerAlpha),
    );

    // 2) 内屏边缘一圈细亮线（玻璃内折射）。
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect.deflate(0.6), Radius.circular(r)),
      Paint()
        ..color = Colors.white.withValues(alpha: active ? 0.55 : 0.38)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2,
    );

    // 3) 四角青色 L 形角标：每角两条短线，颜色取 accent 提亮的青色系。
    final Color corner = Color.lerp(accent, const Color(0xFF7FE8FF), 0.5)!;
    final Paint cp = Paint()
      ..color = corner.withValues(alpha: active ? 1.0 : 0.85)
      ..strokeWidth = 2.0
      ..strokeCap = StrokeCap.round;
    final double len = size.shortestSide * 0.22;
    final double inset = size.shortestSide * 0.06;
    // 左上 ┌
    canvas.drawLine(Offset(inset, inset + len), Offset(inset, inset), cp);
    canvas.drawLine(Offset(inset, inset), Offset(inset + len, inset), cp);
    // 右上 ┐
    canvas.drawLine(Offset(size.width - inset - len, inset), Offset(size.width - inset, inset), cp);
    canvas.drawLine(Offset(size.width - inset, inset), Offset(size.width - inset, inset + len), cp);
    // 左下 └
    canvas.drawLine(Offset(inset, size.height - inset - len), Offset(inset, size.height - inset), cp);
    canvas.drawLine(Offset(inset, size.height - inset), Offset(inset + len, size.height - inset), cp);
    // 右下 ┘
    canvas.drawLine(Offset(size.width - inset - len, size.height - inset), Offset(size.width - inset, size.height - inset), cp);
    canvas.drawLine(Offset(size.width - inset, size.height - inset), Offset(size.width - inset, size.height - inset - len), cp);
  }

  @override
  bool shouldRepaint(covariant GlassInnerPainter old) =>
      old.accent != accent || old.innerAlpha != innerAlpha || old.active != active;
}
