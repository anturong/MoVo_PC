import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'lcd_panel.dart' show DotMask;

/// 一帧示波数据。
///
/// [cols] 为每列一个带符号峰值（-1..1），用于画波形轨迹；
/// [rms] 为整段数据的有效值（0..1），用于电平指示。
class WaveFrame {
  final Float32List cols;
  final double rms;
  final bool active;

  const WaveFrame({
    required this.cols,
    required this.rms,
    this.active = true,
  });

  static final WaveFrame silent =
      WaveFrame(cols: Float32List(72), rms: 0, active: false);
}

/// 点阵风格的音频示波器。
///
/// 与 [DotMask] 共用格距，圆点落在同一批格点上，视觉与液晶面板一致。
/// 中间一条暗色基线，波形本身用亮绿色圆点逐列绘制。
class WaveScope extends StatelessWidget {
  final ValueListenable<WaveFrame> wave;
  final double dotRadius;
  final double dotSpacing;
  final double height;

  const WaveScope({
    super.key,
    required this.wave,
    this.dotRadius = 0.78,
    this.dotSpacing = 2.0,
    this.height = 96,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: height,
      width: double.infinity,
      child: ValueListenableBuilder<WaveFrame>(
        valueListenable: wave,
        builder: (_, frame, __) => CustomPaint(
          painter: _WavePainter(
            frame: frame,
            lattice: DotMask.latticeOf(dotSpacing),
            dotRadius: dotRadius,
          ),
        ),
      ),
    );
  }
}

class _WavePainter extends CustomPainter {
  final WaveFrame frame;
  final int lattice;
  final double dotRadius;

  _WavePainter({
    required this.frame,
    required this.lattice,
    required this.dotRadius,
  });

  static const _glow = Color(0xFF5CFF8F);
  static const _dim = Color(0xFF1B4F32);

  @override
  void paint(Canvas canvas, Size size) {
    final step = lattice.toDouble();
    if (step <= 0 || size.height < step * 2) return;

    final mid = size.height / 2;
    final r = (step * dotRadius / 2).clamp(0.35, step / 2).toDouble();
    final dimPaint = Paint()..color = _dim;
    final glowPaint = Paint()..color = _glow;

    // 基线：暗色点，每两格一个（与网格同频，不抢波形视觉）
    for (double x = step / 2; x < size.width; x += step * 2) {
      canvas.drawCircle(Offset(x, mid), r * 0.8, dimPaint);
    }

    final cols = frame.cols;
    if (cols.isEmpty) return;

    final count = (size.width / step).floor();
    if (count <= 0) return;
    final halfH = mid - step;
    if (halfH <= 0) return;

    final active = frame.active;
    for (var i = 0; i < count; i++) {
      final idx = (i * cols.length / count).floor();
      final v = cols[idx.clamp(0, cols.length - 1)].clamp(-1.0, 1.0);
      final x = step / 2 + i * step;
      final y = mid - v * halfH;
      canvas.drawCircle(Offset(x, y), r, active ? glowPaint : dimPaint);
    }
  }

  @override
  bool shouldRepaint(covariant _WavePainter old) =>
      old.frame != frame ||
      old.lattice != lattice ||
      old.dotRadius != dotRadius;
}
