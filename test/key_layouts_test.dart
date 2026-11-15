// 键盘布局数学回归：行间隔（kRowGap）编进 y 之后，
// 包围盒必须与 cols/rows 自洽，否则渲染会裁掉右列/底行。
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:movo_input/bt/key_layouts.dart';

void main() {
  group('KeyLayout 行间隔数学', () {
    test('rows 语义：n 行 = n*(1+kRowGap)-kRowGap（带 F 行 7.25u / 无 F 行 6u）', () {
      expect(kLayoutFull.rows, 6 * (1 + kRowGap) - kRowGap); // 7.25
      expect(kLayoutSlim.rows, 5 * (1 + kRowGap) - kRowGap); // 6.0
      expect(kLayoutFull.rows, closeTo(7.25, 1e-9));
      expect(kLayoutSlim.rows, closeTo(6.0, 1e-9));
    });

    test('每个键都在整板内：0 ≤ x, 0 ≤ y，y+h ≤ rows，x+w ≤ cols，无负值/NaN', () {
      for (final KeyLayout l in kKeyLayouts) {
        double spanX = 0;
        double spanY = 0;
        for (final KeyDef k in l.keys) {
          expect(k.x.isNaN, isFalse, reason: '${l.id} 键 ${k.label} x 为 NaN');
          expect(k.y.isNaN, isFalse, reason: '${l.id} 键 ${k.label} y 为 NaN');
          expect(k.x, greaterThanOrEqualTo(0), reason: '${l.id} 键 ${k.label}');
          expect(k.y, greaterThanOrEqualTo(0), reason: '${l.id} 键 ${k.label}');
          expect(k.y + k.h, lessThanOrEqualTo(l.rows + 1e-9),
              reason: '${l.id} 键 ${k.label} 底边 ${k.y + k.h} 超过总高 ${l.rows}');
          spanX = spanX > k.x + k.w ? spanX : k.x + k.w;
          spanY = spanY > k.y + k.h ? spanY : k.y + k.h;
        }
        // 包围盒必须正好等于 cols/rows（右列/底行不能漏算也不能虚标）。
        expect(spanX, closeTo(l.cols, 1e-9), reason: '${l.id} 包围盒宽');
        expect(spanY, closeTo(l.rows, 1e-9), reason: '${l.id} 包围盒高');
      }
    });

    test('列数保持 16，两种版式行数不变（6 行 / 5 行）', () {
      expect(kLayoutFull.cols, 16);
      expect(kLayoutSlim.cols, 16);
      // 行数 = (rows + kRowGap) / (1 + kRowGap)
      expect((kLayoutFull.rows + kRowGap) / (1 + kRowGap), 6);
      expect((kLayoutSlim.rows + kRowGap) / (1 + kRowGap), 5);
    });

    test('行间隔存在：相邻行首键 y 差 = 1.25（不是 1）', () {
      // 数字行与字母行首键（digit 行 y=0，第二行 y=1.25）。
      final KeyDef digitRowFirst =
          kLayoutFull.keys.firstWhere((KeyDef k) => k.y == 0);
      final KeyDef secondRowFirst = kLayoutFull.keys
          .firstWhere((KeyDef k) => k.y > 0 && k.y < 1.5);
      expect(secondRowFirst.y - digitRowFirst.y, closeTo(1 + kRowGap, 1e-9));
    });
  });

  group('板内虚拟边距（防「少边」回归）', () {
    // 真机实测布局日志：box=707.6x304.6，platePad=9，cols=16，rows=7.25。
    // 旧版右列/底行距 Stack 边界只剩 1.07px，描边+圆角+阴影被 Clip.hardEdge
    // 裁掉；加 kBoardEdgeUnits 后必须留出足够余量且所有键仍在板内。
    test('四周各留 0.08u：右列/底行余量 > 3px，键不越出板边界', () {
      const double boxW = 707.6;
      const double boxH = 304.6;
      const double platePad = 9.0;
      const double edgeUnits = kBoardEdgeUnits;
      final double usableW = boxW - platePad * 2;
      final double usableH = boxH - platePad * 2;

      for (final KeyLayout l in kKeyLayouts) {
        final double cols = l.cols;
        final double rows = l.rows;
        final double u = math.min(
              usableW / (cols + edgeUnits),
              usableH / (rows + edgeUnits),
            ) *
            0.985;
        final double gap = math.max(2.0, u * 0.055);
        final double margin = edgeUnits / 2 * u + gap / 2;
        expect(margin, greaterThan(3.0),
            reason: '${l.id} 余量 $margin 不足以容纳描边/圆角/阴影');
        expect(edgeUnits / 2, 0.08);

        final double stackW = u * (cols + edgeUnits);
        final double stackH = u * (rows + edgeUnits);
        for (final KeyDef k in l.keys) {
          final double left = (k.x + edgeUnits / 2) * u + gap / 2;
          final double top = (k.y + edgeUnits / 2) * u + gap / 2;
          final double right = left + k.w * u - gap;
          final double bottom = top + k.h * u - gap;
          expect(left, greaterThanOrEqualTo(0), reason: '${l.id} ${k.label}');
          expect(top, greaterThanOrEqualTo(0), reason: '${l.id} ${k.label}');
          expect(right, lessThanOrEqualTo(stackW + 1e-9),
              reason: '${l.id} ${k.label} 右边越界');
          expect(bottom, lessThanOrEqualTo(stackH + 1e-9),
              reason: '${l.id} ${k.label} 底边越界');
          // 只有最右列（x+w == cols）余量恰好等于 margin，其余键更大。
          expect(stackW - right, greaterThanOrEqualTo(margin - 1e-9),
              reason: '${l.id} ${k.label} 右余量');
        }
      }
    });
  });
}
