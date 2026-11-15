// 键盘主题系统回归：预设 / 默认 / JSON 往返 / 非法 id 回落 / 色层完整性 /
// 键帽文字对比度 / 持久化增删选。

import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:movo_input/bt/keyboard_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// sRGB 相对亮度（WCAG）。
double _luminance(Color c) {
  double channel(double v) => v <= 0.03928
      ? v / 12.92
      : math.pow((v + 0.055) / 1.055, 2.4).toDouble();
  return 0.2126 * channel(c.r) +
      0.7152 * channel(c.g) +
      0.0722 * channel(c.b);
}

/// WCAG 对比度：1..21，键帽正文要求 >= 3.0。
double _contrast(Color a, Color b) {
  final double l1 = _luminance(a);
  final double l2 = _luminance(b);
  final double hi = math.max(l1, l2);
  final double lo = math.min(l1, l2);
  return (hi + 0.05) / (lo + 0.05);
}

KeyboardTheme _custom(String id, String name, {Color? capTop}) => KeyboardTheme(
      id: id,
      name: name,
      colors: <String, Color>{
        ...KeyboardThemeCatalog.defaultTheme.colorMap,
        if (capTop != null) 'capTop': capTop,
      },
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('内置预设', () {
    test('至少 6 个内置主题，id 唯一且全部标记为内置', () {
      final List<KeyboardTheme> all = KeyboardThemeCatalog.builtIns;
      expect(all.length, greaterThanOrEqualTo(6));
      expect(all.map((KeyboardTheme t) => t.id).toSet().length, all.length);
      for (final KeyboardTheme t in all) {
        expect(t.id, startsWith(kBuiltinThemePrefix));
        expect(t.builtIn, isTrue, reason: t.name);
        expect(t.name, isNotEmpty);
      }
    });

    test('默认主题 = 胡桃木，色值与旧版硬编码逐值一致', () {
      final KeyboardTheme d = KeyboardThemeCatalog.defaultTheme;
      expect(d.id, kDefaultThemeId);
      expect(d.name, '胡桃木');
      expect(KeyboardThemeCatalog.byId(kDefaultThemeId), d);
      // 抽样核对原来 bt_keyboard_screen.dart 里的 static const Color。
      expect(d.page, const Color(0xFF0B1015));
      expect(d.plateTop, const Color(0xFF4F3B2B));
      expect(d.capTop, const Color(0xFFF6EEE1));
      expect(d.capInk, const Color(0xFF3A2D21));
      expect(d.fnInk, const Color(0xFFF1E6D6));
      expect(d.acTop, const Color(0xFFE8B173));
      expect(d.accent, const Color(0xFFE0A463));
      expect(d.ok, const Color(0xFF3FD07C));
    });

    test('每个色层都非空：31 层齐全、alpha 不为 0、未知 key 安全回落', () {
      // 先证明「色层目录」本身完备：isComplete 靠构造时自动补默认色，
      // 单独断言恒真，必须连同目录与默认调色板一起核对才有意义。
      expect(kThemeColorSlots.length, 31);
      expect(
        kThemeColorSlots.map((ThemeColorSlot s) => s.key).toSet().length,
        31,
        reason: '色层 key 不能重复',
      );
      for (final ThemeColorSlot s in kThemeColorSlots) {
        expect(kDefaultThemeColors.containsKey(s.key), isTrue,
            reason: '默认调色板缺少 ${s.key}');
      }
      expect(kDefaultThemeColors.length, kThemeColorSlots.length);

      for (final KeyboardTheme t in KeyboardThemeCatalog.builtIns) {
        expect(t.isComplete, isTrue, reason: t.name);
        expect(t.colorMap.length, kThemeColorSlots.length, reason: t.name);
        for (final ThemeColorSlot s in kThemeColorSlots) {
          final Color c = t.colorOf(s.key);
          expect((c.toARGB32() >> 24) & 0xFF, greaterThan(0),
              reason: '${t.name} / ${s.key} 全透明');
        }
        // 未知 key 不抛异常、不返回空。
        expect(t.colorOf('__not_a_slot__'), isA<Color>());
      }
    });

    test('三类键帽的文字对比度都 >= 3.0', () {
      for (final KeyboardTheme t in KeyboardThemeCatalog.builtIns) {
        expect(_contrast(t.capInk, t.capTop), greaterThanOrEqualTo(3.0),
            reason: '${t.name} 字母键');
        expect(_contrast(t.fnInk, t.fnTop), greaterThanOrEqualTo(3.0),
            reason: '${t.name} Fn 键');
        expect(_contrast(t.acInk, t.acTop), greaterThanOrEqualTo(3.0),
            reason: '${t.name} 强调键');
      }
    });

    test('横幅预览：4 段主色 + 第 5 段高亮色（选中态描边）', () {
      for (final KeyboardTheme t in KeyboardThemeCatalog.builtIns) {
        // 卡片横幅只取 4 段主色，不能把高亮色也算进色带。
        expect(t.bannerColors.length, 4, reason: t.name);
        expect(t.bannerColors, <Color>[
          t.caseColor,
          t.plateTop,
          t.capTop,
          t.acTop,
        ], reason: t.name);
        // 设置页紧凑预览条仍是 5 段，末尾是高亮色。
        expect(t.previewColors.length, 5, reason: t.name);
        expect(t.previewColors.sublist(0, 4), t.bannerColors);
        expect(t.previewColors.last, t.accent);
        expect(t.selectionColor, t.accent);
      }
    });
  });

  group('数据类', () {
    test('自定义主题 JSON 往返：id / 名称 / 全部色层不丢', () {
      final KeyboardTheme custom = _custom(
        'custom:roundtrip',
        '我的配色',
        capTop: const Color(0xFF112233),
      ).withColor('accent', const Color(0xFFDDEEFF));
      final String raw = jsonEncode(custom.toJson());
      final KeyboardTheme back = KeyboardTheme.fromJson(
        Map<String, dynamic>.from(jsonDecode(raw) as Map),
      );
      expect(back.id, custom.id);
      expect(back.name, custom.name);
      expect(back.builtIn, isFalse);
      expect(back.colorMap, custom.colorMap);
      expect(back == custom, isTrue);
      expect(back.hashCode, custom.hashCode);
    });

    test('fromJson：缺字段 / 未知字段 / 坏类型都安全回落默认值', () {
      final KeyboardTheme sparse =
          KeyboardTheme.fromJson(<String, dynamic>{
        'id': 'custom:sparse',
        'name': '  ',
        'colors': <String, dynamic>{
          'capTop': 0xFFABCDEF,
          'unknown_slot': 0xFF000000,
          'capInk': 'not-a-color',
        },
      });
      expect(sparse.id, 'custom:sparse');
      expect(sparse.name, '自定义主题');
      expect(sparse.capTop, const Color(0xFFABCDEF));
      expect(sparse.capInk, kDefaultThemeColors['capInk']);
      expect(sparse.isComplete, isTrue);
      final KeyboardTheme broken =
          KeyboardTheme.fromJson(<String, dynamic>{'colors': 'oops'});
      expect(broken.colorMap, kDefaultThemeColors);
    });

    test('withColor / rebrand 不改原对象，改色后 == 变 false', () {
      final KeyboardTheme base = KeyboardThemeCatalog.defaultTheme;
      final KeyboardTheme tinted =
          base.withColor('capTop', const Color(0xFF123456));
      expect(base.capTop, const Color(0xFFF6EEE1));
      expect(tinted.capTop, const Color(0xFF123456));
      expect(tinted == base, isFalse);
      final KeyboardTheme custom = tinted.rebrand(
        id: 'custom:tinted',
        name: '改过的',
        builtIn: false,
      );
      expect(custom.id, 'custom:tinted');
      expect(custom.builtIn, isFalse);
      expect(custom.capTop, tinted.capTop);
      expect(() => base.withColor('nope', Colors.red),
          throwsA(isA<ArgumentError>()));
    });
  });

  group('持久化与回落', () {
    setUp(() {
      SharedPreferences.setMockInitialValues(<String, Object>{});
    });

    test('非法 id 一律回落默认主题（byId / load / select / catalog）', () async {
      final KeyboardThemeStore store = KeyboardThemeStore();
      expect(KeyboardThemeCatalog.byId('builtin:nope'), isNull);
      expect(KeyboardThemeCatalog.byId(''), isNull);
      expect(await store.byId('custom:missing'), isNull);
      expect(await store.load(), KeyboardThemeCatalog.defaultTheme);

      SharedPreferences.setMockInitialValues(<String, Object>{
        KeyboardThemeStore.selectedIdKey: 'garbage-id',
      });
      expect(await store.load(), KeyboardThemeCatalog.defaultTheme);
      await store.select('garbage-id');
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(KeyboardThemeStore.selectedIdKey), kDefaultThemeId);
      expect(await store.load(), KeyboardThemeCatalog.defaultTheme);
    });

    test('保存 / 选中 / 删除自定义主题，删除当前项后回落默认', () async {
      final KeyboardThemeStore store = KeyboardThemeStore();
      final KeyboardTheme custom = _custom(
        'custom:mine',
        '测试皮肤',
        capTop: const Color(0xFF224466),
      );
      await store.save(custom);
      final List<KeyboardTheme> all = await store.allThemes();
      expect(all.length, KeyboardThemeCatalog.builtIns.length + 1);
      expect(all.last.name, '测试皮肤');
      expect((await store.byId('custom:mine'))!.capTop,
          const Color(0xFF224466));

      // 内置主题不允许写，也不能删。
      expect(() => store.save(KeyboardThemeCatalog.defaultTheme),
          throwsA(isA<ArgumentError>()));
      await store.delete(kDefaultThemeId);
      expect(await store.byId(kDefaultThemeId), isNotNull);

      await store.select('custom:mine');
      expect(await store.load(), custom);
      await store.delete('custom:mine');
      expect(await store.byId('custom:mine'), isNull);
      expect(await store.load(), KeyboardThemeCatalog.defaultTheme);
    });

    test('同 id 覆盖保存（编辑自定义主题不产生副本）', () async {
      final KeyboardThemeStore store = KeyboardThemeStore();
      await store.save(_custom('custom:overwrite', 'v1'));
      await store.save(_custom('custom:overwrite', 'v2'));
      final List<KeyboardTheme> customs = await store.customThemes();
      expect(customs.length, 1);
      expect(customs.single.name, 'v2');
    });

    test('损坏的自定义主题 JSON 不崩，allThemes 仍返回内置预设', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        KeyboardThemeStore.customThemesKey: '{not json',
      });
      final KeyboardThemeStore store = KeyboardThemeStore();
      expect(await store.customThemes(), isEmpty);
      expect(await store.allThemes(), KeyboardThemeCatalog.builtIns);
    });

    test('controller：选中 / 编辑 / 删除都会广播并落盘', () async {
      final KeyboardThemeController ctl = KeyboardThemeController.instance;
      await ctl.load();
      expect(ctl.value, KeyboardThemeCatalog.defaultTheme);

      final KeyboardTheme custom = _custom(
        'custom:ctl',
        '控制器皮肤',
        capTop: const Color(0xFF336699),
      );
      await ctl.saveCustom(custom);
      expect(ctl.value, custom);
      expect(await KeyboardThemeStore().load(), custom);

      await ctl.select('builtin:dracula');
      expect(ctl.value.id, 'builtin:dracula');

      await ctl.delete('custom:ctl');
      expect(ctl.value.id, 'builtin:dracula');
      expect(await KeyboardThemeStore().byId('custom:ctl'), isNull);
    });
  });
}
