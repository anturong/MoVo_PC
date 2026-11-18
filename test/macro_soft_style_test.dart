// 软拟态回归：改前 softKeyColor 把键帽亮度「夹取」进底色 ±0.08，
// 莫兰迪浅色皮肤下键帽≈底色，真机看到的就是「选了软拟态但没有色彩和效果」。
// 这里用纯函数把「必须比底色亮一档」钉死，防止再退回夹取实现。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:movo_input/macro/macro_visual.dart';

void main() {
  group('softKeyColor：键帽必须比底色亮一档', () {
    // 莫兰迪几组真实皮肤底色（浅/中/深），键帽取同组 skin.key。
    const Map<String, List<int>> pairs = <String, List<int>>{
      '青灰绿-浅': <int>[0xFFC3CBC6, 0xFFD8DEDA],
      '灰蓝-中': <int>[0xFF6F7A86, 0xFF8E99A4],
      '干玫瑰-深': <int>[0xFF4B3F41, 0xFF6B5C5E],
      '暖灰-浅': <int>[0xFFC9C3BC, 0xFFDED8D1],
      '深底近黑': <int>[0xFF16202C, 0xFF2A3644],
    };

    for (final MapEntry<String, List<int>> e in pairs.entries) {
      test(e.key, () {
        final Color bg = Color(e.value[0]);
        final Color key = Color(e.value[1]);
        final Color out = softKeyColor(bg, key);
        final double lb = relativeLuminance(bg);
        final double lo = relativeLuminance(out);
        expect(lo, greaterThan(lb + 0.06),
            reason: '${e.key}：键帽亮度 ${lo.toStringAsFixed(3)} 必须明显高于底色 '
                '${lb.toStringAsFixed(3)}，否则软拟态没有起伏感');
        expect(lo, lessThanOrEqualTo(0.97));
        // 色相/明度关系保持：输出不能再等于输入（改前的夹取实现会原样返回）。
        expect(out.toARGB32(), isNot(key.toARGB32()));
      });
    }

    test('纯黑键帽不除零，回退成提亮底色', () {
      final Color out = softKeyColor(const Color(0xFF16202C), const Color(0xFF000000));
      expect(relativeLuminance(out), greaterThan(relativeLuminance(const Color(0xFF16202C))));
    });
  });

  group('softKeyDecoration：凸起与内凹是两套不同装饰', () {
    const Color bg = Color(0xFF6F7A86);
    const Color key = Color(0xFF8E99A4);

    test('凸起＝渐变 + 亮暗双阴影，且没有同时设 color（BoxDecoration 互斥）', () {
      final BoxDecoration d = softKeyDecoration(bg, key);
      expect(d.gradient, isNotNull);
      expect(d.color, isNull, reason: 'color 与 gradient 同时给会断言失败');
      expect(d.boxShadow, hasLength(2));
      expect(d.boxShadow!.first.offset, const Offset(-7, -7));
      expect(d.boxShadow!.last.offset, const Offset(7, 7));
    });

    test('内凹＝反向渐变且不带外阴影', () {
      final BoxDecoration d = softKeyDecoration(bg, key, inset: true);
      expect(d.gradient, isNotNull);
      expect(d.boxShadow, isNull);
      final LinearGradient g = d.gradient! as LinearGradient;
      // 内凹：左上更暗、右下更亮。
      expect(relativeLuminance(g.colors.first),
          lessThan(relativeLuminance(g.colors.last)));
    });
  });
}
