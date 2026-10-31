import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'wave_scope.dart';

/// 液晶点阵风格显示面板。
///
/// 黑底绿字 + 点阵网格纹理 + 像素字体，模拟老式点阵液晶屏。
/// 整个面板可点击（用于开启键盘）；第一行为当前状态/最新内容（高亮），
/// 下方按时间倒序显示历史记录（暗色）。
class LcdPanel extends StatelessWidget {
  /// 当前状态文字（最近一次识别/发送结果或提示）。
  final String statusText;

  /// 历史记录，新的在前。
  final List<String> history;

  /// 点击面板回调。
  final VoidCallback onTap;

  /// 点击某条历史记录回调（传入该条原文），用于复制。
  final ValueChanged<String>? onHistoryTap;

  /// 点阵圆点大小（逻辑像素）。
  final double dotRadius;

  /// 点阵间距（每个点的格子边长，逻辑像素）。
  final double dotSpacing;

  /// 文字整体放缩比。
  final double textScale;

  /// 第一行是否为错误信息（琥珀色显示）。
  final bool error;

  /// 音频示波数据；非空时在状态文字下方显示点阵波形（麦克风模式）。
  final ValueListenable<WaveFrame>? wave;

  const LcdPanel({
    super.key,
    required this.statusText,
    required this.history,
    required this.onTap,
    this.onHistoryTap,
    this.dotRadius = 0.78,
    this.dotSpacing = 2.0,
    this.textScale = 1.0,
    this.error = false,
    this.wave,
  });

  static const _glow = Color(0xFF5CFF8F);
  static const _dim = Color(0xFF2E7C4F);
  static const _amber = Color(0xFFFFB642);

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: double.infinity,
        margin: const EdgeInsets.fromLTRB(20, 10, 20, 6),
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
        decoration: BoxDecoration(
          color: const Color(0xFF06180D),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: const Color(0xFF1E5C3A), width: 1.5),
          boxShadow: [
            BoxShadow(
              color: _glow.withValues(alpha: 0.10),
              blurRadius: 14,
              spreadRadius: 1,
            ),
          ],
        ),
        child: Stack(
          children: [
            Positioned.fill(
              child: IgnorePointer(
                child: CustomPaint(
                  painter: _DotGridPainter(lattice: DotMask.latticeOf(dotSpacing)),
                ),
              ),
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                DotMask.apply(
                  color: error ? _amber : _glow,
                  dotRadius: dotRadius,
                  dotSpacing: dotSpacing,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(top: 3),
                        child: Icon(
                          Icons.keyboard_outlined,
                          size: 22 * textScale,
                          color: Colors.white,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          statusText,
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontFamily: 'JiangChengYuanTi',
                            fontSize: 24 * textScale,
                            height: 1.3,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                if (wave != null) ...[
                  const SizedBox(height: 8),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      DotMask.apply(
                        color: _dim,
                        dotRadius: dotRadius,
                        dotSpacing: dotSpacing,
                        child: Text(
                          'WAVE',
                          style: TextStyle(
                            fontFamily: 'JiangChengYuanTi',
                            fontSize: 11 * textScale,
                            height: 1.1,
                            color: Colors.white,
                            letterSpacing: 1.5,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: WaveScope(
                          wave: wave!,
                          dotRadius: dotRadius,
                          dotSpacing: dotSpacing,
                          height: (76 * textScale).clamp(56, 120).toDouble(),
                        ),
                      ),
                    ],
                  ),
                ],
                if (history.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Container(height: 1, color: const Color(0xFF143826)),
                  const SizedBox(height: 6),
                  for (final h in history)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: GestureDetector(
                        onTap: onHistoryTap == null
                            ? null
                            : () => onHistoryTap!(h),
                        child: DotMask.apply(
                          color: _dim,
                          dotRadius: dotRadius,
                          dotSpacing: dotSpacing,
                          child: Text(
                            h,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontFamily: 'JiangChengYuanTi',
                              fontSize: 15 * textScale,
                              height: 1.3,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// 点阵蒙版：把文字/图标"镂"成由一粒粒圆点组成的点阵字形。
///
/// 原理：生成一张 cell×cell 逻辑像素的小圆点贴图，
/// 用 ShaderMask 以重复平铺方式替换文字像素——只有落在圆点上的
/// 文字像素可见，字形即由高密度圆点构成。
class DotMask {
  static final _tiles = <String, ui.Image>{};

  /// 点阵格距（逻辑像素，取整后全局统一，蒙版与背景共用）。
  static int latticeOf(double dotSpacing) => dotSpacing.round().clamp(1, 8);

  static ui.Image _tileFor(Color color, double dotSpacing, double dotRadius) {
    final key =
        '${color.toARGB32()}_${dotSpacing.toStringAsFixed(1)}_${dotRadius.toStringAsFixed(2)}';
    return _tiles.putIfAbsent(key, () {
      final cell = latticeOf(dotSpacing);
      final r = (cell * dotRadius / 2).clamp(0.3, cell / 2.0).toDouble();
      final rec = ui.PictureRecorder();
      final c =
          ui.Canvas(rec, Rect.fromLTWH(0, 0, cell.toDouble(), cell.toDouble()));
      c.drawCircle(
        Offset(cell / 2.0, cell / 2.0),
        r,
        ui.Paint()..color = color,
      );
      return rec.endRecording().toImageSync(cell, cell);
    });
  }

  static Widget apply({
    required Color color,
    required Widget child,
    double dotRadius = 0.78,
    double dotSpacing = 2.0,
  }) {
    final img = _tileFor(color, dotSpacing, dotRadius);
    final matrix = Float64List.fromList(
        [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]);
    return ShaderMask(
      shaderCallback: (_) => ui.ImageShader(
          img, ui.TileMode.repeated, ui.TileMode.repeated, matrix),
      child: child,
    );
  }
}

/// 点阵网格：在面板上叠一层细密的暗绿圆点，营造像素矩阵质感。
///
/// 与文字点阵蒙版严格同格对齐：取与 DotMask 相同的格距 lattice，
/// 圆心落在蒙版圆点完全一致的格点上（起点偏移 lattice/2，步进为
/// lattice 的整数倍），只是每 2 格放一个点、颜色更暗。
class _DotGridPainter extends CustomPainter {
  final int lattice;

  _DotGridPainter({required this.lattice});

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = const Color(0xFF0D2C1B);
    final step = lattice * 2.0;
    final start = lattice / 2.0;
    final r = (step * 0.2).clamp(0.2, step / 2);
    for (double y = start; y < size.height; y += step) {
      for (double x = start; x < size.width; x += step) {
        canvas.drawCircle(Offset(x, y), r, paint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _DotGridPainter old) =>
      old.lattice != lattice;
}
