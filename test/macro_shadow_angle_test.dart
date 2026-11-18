import 'package:flutter_test/flutter_test.dart';
import 'package:movo_input/macro/macro_library.dart';
import 'package:movo_input/macro/macro_visual.dart';

/// 回归：阴影浮空角度可调（用户 2026-11-19「扭键投影界面无角度调置」）。
///
/// 三条硬约束：
/// ① 角度语义与 PS 投影一致：0°=右、90°=正下方、180°=左、270°=正上方；
/// ② 旧数据（四段，无角度）必须读成 90°，老面板外观不能变；
/// ③ 角度能按页存取、能过 JSON 往返，重启后不丢。
void main() {
  group('shadowOffsetForAngle', () {
    const double d = 4;

    test('90° 落在正下方（旧版硬编码的位置）', () {
      final Offset o = shadowOffsetForAngle(90, d);
      expect(o.dx, closeTo(0, 0.001));
      expect(o.dy, closeTo(d, 0.001));
    });

    test('0° 落在正右方', () {
      final Offset o = shadowOffsetForAngle(0, d);
      expect(o.dx, closeTo(d, 0.001));
      expect(o.dy, closeTo(0, 0.001));
    });

    test('180° 落在正左方', () {
      final Offset o = shadowOffsetForAngle(180, d);
      expect(o.dx, closeTo(-d, 0.001));
      expect(o.dy, closeTo(0, 0.001));
    });

    test('270° 落在正上方', () {
      final Offset o = shadowOffsetForAngle(270, d);
      expect(o.dx, closeTo(0, 0.001));
      expect(o.dy, closeTo(-d, 0.001));
    });

    test('45° 两个轴等量偏移（右下半对角）', () {
      final Offset o = shadowOffsetForAngle(45, d);
      expect(o.dx, closeTo(o.dy, 0.001));
      expect(o.dx, greaterThan(0));
    });

    test('距离为 0 时不产生偏移', () {
      expect(shadowOffsetForAngle(137, 0), Offset.zero);
    });

    test('距离线性：角度不变，位移长度随距离等比', () {
      final Offset a = shadowOffsetForAngle(30, 2);
      final Offset b = shadowOffsetForAngle(30, 6);
      expect(b.dx, closeTo(a.dx * 3, 0.01));
      expect(b.dy, closeTo(a.dy * 3, 0.01));
    });

    test('负角度与超一圈的角度折回同一位移', () {
      final Offset base = shadowOffsetForAngle(90, d);
      expect(shadowOffsetForAngle(-270, d).dx, closeTo(base.dx, 0.001));
      expect(shadowOffsetForAngle(-270, d).dy, closeTo(base.dy, 0.001));
      expect(shadowOffsetForAngle(450, d).dy, closeTo(base.dy, 0.001));
    });
  });

  group('normalizeAngle', () {
    test('规范到 0..359', () {
      expect(normalizeAngle(0), 0);
      expect(normalizeAngle(359), 359);
      expect(normalizeAngle(360), 0);
      expect(normalizeAngle(450), 90);
      expect(normalizeAngle(-90), 270);
      expect(normalizeAngle(-360), 0);
    });
  });

  group('parseShadowSpec', () {
    test('旧四段数据按 90° 补齐（老面板外观不变）', () {
      final ShadowSpec s = parseShadowSpec('true,3,7,35');
      expect(s.on, isTrue);
      expect(s.dist, 3);
      expect(s.blur, 7);
      expect(s.opacity, closeTo(0.35, 0.001));
      expect(s.angle, 90);
      expect(s.isStraightDown, isTrue);
    });

    test('五段数据读出角度', () {
      final ShadowSpec s = parseShadowSpec('true,5,9,60,215');
      expect(s.dist, 5);
      expect(s.blur, 9);
      expect(s.opacity, closeTo(0.6, 0.001));
      expect(s.angle, 215);
      expect(s.isStraightDown, isFalse);
    });

    test('关闭态也保留角度（重新打开不丢）', () {
      expect(parseShadowSpec('false,3,7,35,300').angle, 300);
    });

    test('越界值钳制而不拒收（坏数据不该让整页投影消失）', () {
      final ShadowSpec s = parseShadowSpec('true,99,99,999,720');
      expect(s.dist, 10);
      expect(s.blur, 20);
      expect(s.opacity, 1.0);
      expect(s.angle, 0); // 720 折回 0
    });

    test('段数不足回退默认值', () {
      expect(parseShadowSpec(''), const ShadowSpec());
      expect(parseShadowSpec('true,3'), const ShadowSpec());
    });

    test('角度非数字时退回 90（旧版行为）', () {
      expect(parseShadowSpec('true,3,7,35,abc').angle, 90);
      expect(parseShadowSpec('true,3,7,35,').angle, 90);
    });
  });

  group('LibraryEntry 存取', () {
    LibraryEntry entry() => LibraryEntry(
      id: 'p1',
      name: '测试面板',
      keyCount: 4,
      importedAt: '2026-11-19T00:00:00Z',
    );

    test('面板级默认角度 90，pageShadowStyles 走面板默认时输出五段', () {
      final LibraryEntry e = entry();
      expect(e.shadowAngle, 90);
      expect(e.shadowForPage(null), 'true,3,7,35,90');
    });

    test('面板级改角度后 shadowForPage 跟着变', () {
      final LibraryEntry e = entry()..shadowAngle = 135;
      expect(e.shadowForPage('any-page'), 'true,3,7,35,135');
    });

    test('页级旧四段数据被补成五段（90°）', () {
      final LibraryEntry e =
          entry()..pageShadowStyles['page-a'] = 'false,2,4,20';
      expect(e.shadowForPage('page-a'), 'false,2,4,20,90');
    });

    test('页级五段数据原样返回', () {
      final LibraryEntry e =
          entry()..pageShadowStyles['page-b'] = 'true,6,11,70,45';
      expect(e.shadowForPage('page-b'), 'true,6,11,70,45');
    });

    test('JSON 往返保留角度', () {
      final LibraryEntry e = entry()
        ..shadowAngle = 210
        ..pageShadowStyles['page-c'] = 'true,4,8,55,315';
      final LibraryEntry back = LibraryEntry.fromJson(e.toJson());
      expect(back.shadowAngle, 210);
      expect(back.pageShadowStyles['page-c'], 'true,4,8,55,315');
    });

    test('老 JSON（无 shadowAngle 字段）读成 90', () {
      final Map<String, dynamic> old = <String, dynamic>{
        'id': 'p2',
        'name': '老面板',
        'keyCount': 1,
        'importedAt': '2026-11-18T00:00:00Z',
      };
      expect(LibraryEntry.fromJson(old).shadowAngle, 90);
    });

    test('JSON 里的越界角度读入时归一化', () {
      final Map<String, dynamic> j = <String, dynamic>{
        'id': 'p3',
        'name': 'x',
        'keyCount': 1,
        'importedAt': '2026-11-18T00:00:00Z',
        'shadowAngle': -90,
      };
      expect(LibraryEntry.fromJson(j).shadowAngle, 270);
    });
  });
}
