import 'package:flutter_test/flutter_test.dart';
import 'package:movo_input/macro/macro_library.dart';
import 'package:movo_input/macro/macro_visual.dart';

/// 回归：图标统一放缩 / 字号 / 文字颜色（用户 2026-11-19）。
///
/// 两个约束必须钉住：
/// ① 放缩上限由格子尺寸算出，不能越出屏幕（不能压到隔壁键、不能盖住文字）；
/// ② 三个值要能按页存取，重新读配置后不丢。
void main() {
  group('iconScaleCapPct', () {
    test('常规横屏格子：上限大于 100 但不超过硬上限', () {
      final double cap = iconScaleCapPct(
        cellW: 455,
        cellH: 315,
        sidePad: 8,
        labelBand: 16,
      );
      expect(cap, greaterThan(100));
      expect(cap, lessThanOrEqualTo(150));
    });

    test('不同格子算出不同上限（证明是按屏幕格子算的，不是写死）', () {
      final double big = iconScaleCapPct(
        cellW: 455,
        cellH: 315,
        sidePad: 8,
        labelBand: 16,
      );
      final double small = iconScaleCapPct(
        cellW: 300,
        cellH: 210,
        sidePad: 8,
        labelBand: 16,
      );
      expect(small, isNot(equals(big)));
      expect(small, inInclusiveRange(100, 150));
    });

    test('硬上限生效：给多小的 hardMax 都不越过', () {
      final double cap = iconScaleCapPct(
        cellW: 455,
        cellH: 315,
        sidePad: 8,
        labelBand: 16,
        hardMax: 110,
      );
      expect(cap, lessThanOrEqualTo(110));
    });

    test('非法尺寸不返回 0 或 NaN，回落到 100', () {
      expect(
        iconScaleCapPct(cellW: 0, cellH: 0, sidePad: 8, labelBand: 16),
        100,
      );
    });
  });

  group('LibraryEntry 图标/文字规格', () {
    LibraryEntry make() => LibraryEntry(
      id: 'p1',
      name: '面板',
      keyCount: 15,
      importedAt: '2026-11-19T00:00:00',
      zipName: '车标-科技',
    );

    test('默认：100%、自动字号、原包配色', () {
      expect(make().lookForPage(null), '100,0,');
    });

    test('设了页面值就按页取，其它页回退面板默认', () {
      final LibraryEntry e = make();
      e.pageLookStyles['folderA'] = '120,16,#FFFFFF';
      expect(e.lookForPage('folderA'), '120,16,#FFFFFF');
      expect(e.lookForPage('folderB'), '100,0,');
    });

    test('JSON 往返不丢字段', () {
      final LibraryEntry e = make();
      e.iconScale = 90;
      e.labelSize = 18;
      e.labelColor = '#1B2226';
      e.pageLookStyles['folderA'] = '120,16,#FFFFFF';
      final LibraryEntry back = LibraryEntry.fromJson(e.toJson());
      expect(back.iconScale, 90);
      expect(back.labelSize, 18);
      expect(back.labelColor, '#1B2226');
      expect(back.lookForPage('folderA'), '120,16,#FFFFFF');
    });
  });
}
