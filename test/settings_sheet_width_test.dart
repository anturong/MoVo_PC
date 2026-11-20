import 'package:flutter_test/flutter_test.dart';
import 'package:movo_input/macro/macro_panel_screen.dart';

/// 设置抽屉宽度分档（2026-11-20 用户：「大小屏体验不一样，小屏太大、大屏不适配」）。
/// 旧版固定屏宽 55% 在手机横屏占去大半、平板横屏又太宽；改成按逻辑屏高分档，
/// 每档同时设上下限，保证小屏不挤爆三列色编区、大屏不无限拉伸。
void main() {
  group('settingsSheetWidthFor 按逻辑屏高分档', () {
    test('小屏（手机横屏 804x360）：约 44%，下限 380', () {
      // 804*0.44=354 → clamp 到下限 380
      expect(settingsSheetWidthFor(804, 360), 380.0);
    });

    test('小屏较宽设备（1000x400）：44% 生效，上限 450', () {
      expect(settingsSheetWidthFor(1000, 400), 440.0);
      expect(settingsSheetWidthFor(1200, 400), 450.0); // 528 被上限压到 450
    });

    test('中屏（平板横屏 1238x826）：约 46%，比旧 55% 收窄', () {
      // 1238*0.46=569.48，在 [460,600] 内
      expect(settingsSheetWidthFor(1238, 826), closeTo(569.48, 0.01));
      // 旧版 55% 是 680.9，新值明显收窄
      expect(settingsSheetWidthFor(1238, 826), lessThan(1238 * 0.55));
    });

    test('中屏上限 600 / 下限 460', () {
      expect(settingsSheetWidthFor(1600, 700), 600.0); // 736 被压到 600
      expect(settingsSheetWidthFor(900, 700), 460.0); // 414 被抬到 460
    });

    test('大屏（逻辑高 > 900）：40% + 上限 680', () {
      expect(settingsSheetWidthFor(1600, 1000), 640.0);
      expect(settingsSheetWidthFor(2000, 1200), 680.0); // 800 被压到 680
    });

    test('分档边界 500 / 900 连续无跳变到极端', () {
      // 500 归小屏、501 归中屏；两档在边界附近宽度接近，不会突然翻倍
      final double at500 = settingsSheetWidthFor(1000, 500);
      final double at501 = settingsSheetWidthFor(1000, 501);
      expect((at501 - at500).abs(), lessThan(40));
      // 900 归中屏、901 归大屏
      final double at900 = settingsSheetWidthFor(1200, 900);
      final double at901 = settingsSheetWidthFor(1200, 901);
      expect((at901 - at900).abs(), lessThan(80));
    });

    test('任何尺寸下宽度都落在全局合理区间 [380, 680]', () {
      for (final double w in <double>[320, 400, 800, 1238, 1600, 2400, 4000]) {
        for (final double h in <double>[300, 360, 500, 501, 826, 900, 901, 2000]) {
          final double got = settingsSheetWidthFor(w, h);
          expect(got, greaterThanOrEqualTo(380.0));
          expect(got, lessThanOrEqualTo(680.0));
        }
      }
    });
  });
}
