import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:movo_input/macro/icon_alpha.dart';
import 'package:movo_input/macro/macro_library.dart';
import 'package:movo_input/macro/macro_visual.dart';
import 'package:movo_input/macro/panel_skin.dart';

Uint8List _rgba(int w, int h, int Function(int x, int y) alphaAt) {
  final Uint8List b = Uint8List(w * h * 4);
  for (int y = 0; y < h; y++) {
    for (int x = 0; x < w; x++) {
      final int i = (y * w + x) * 4;
      b[i] = 20; b[i + 1] = 30; b[i + 2] = 46; b[i + 3] = alphaAt(x, y);
    }
  }
  return b;
}

void main() {
  group('① 图标透明通道判定 hasUsableAlpha', () {
    test('全不透明 → false', () {
      final b = _rgba(16, 16, (_, __) => 255);
      expect(hasUsableAlpha(b, 16, 16), isFalse);
    });

    test('四角透明、内部不透明 → true（目标场景）', () {
      final b = _rgba(16, 16, (x, y) {
        // 四角 8x8 块全透明，中间十字不透明。
        final inCornerBlock = (x < 8 && y < 8) || (x >= 8 && y < 8) ||
            (x < 8 && y >= 8) || (x >= 8 && y >= 8);
        return inCornerBlock ? 0 : 255;
      });
      expect(hasUsableAlpha(b, 16, 16), isTrue);
    });

    test('只有内部半透明、四角实心 → false（仍有方块需蒙板）', () {
      final b = _rgba(16, 16, (x, y) =>
          (x > 6 && x < 10 && y > 6 && y < 10) ? 100 : 255);
      expect(hasUsableAlpha(b, 16, 16), isFalse);
    });

    test('轻微抗锯齿（alpha 252）不算透明', () {
      final b = _rgba(16, 16, (_, __) => 252);
      expect(hasUsableAlpha(b, 16, 16), isFalse);
    });

    test('空数据 → false', () {
      expect(hasUsableAlpha(Uint8List(0), 0, 0), isFalse);
    });
  });

  group('② 浮起风格光影纯函数', () {
    test('FloatStyle 解析与兼容旧 shadow', () {
      expect(FloatStyle.fromString('glass'), FloatStyle.glass);
      expect(FloatStyle.fromString('soft'), FloatStyle.soft);
      expect(FloatStyle.fromString(null), FloatStyle.off);
      expect(FloatStyle.fromLegacyShadow(true), FloatStyle.glass);
      expect(FloatStyle.fromLegacyShadow(false), FloatStyle.off);
    });

    test('深色底亮影取提亮色而非纯白', () {
      final shadows = neumorphicShadows(const Color(0xFF0B1017));
      expect(shadows.length, 2);
      expect(shadows[0].offset.dx, lessThan(0));
      expect(shadows[1].offset.dx, greaterThan(0));
    });

    test('glass 填充钳制透明度', () {
      final c = glassFill(const Color(0xFF16202C));
      expect(c.a, lessThan(1.0));
      final already = glassFill(const Color(0x8016202C));
      expect(already.a, closeTo(0x80 / 255, 0.01));
    });
  });

  group('③④ 数据层序列化', () {
    test('自定义皮肤 fromJson 不再被回退丢弃', () {
      final Map<String, dynamic> j = <String, dynamic>{
        'id': 'custom-abc', 'name': '测试', 'bgColor': 0xFF112233,
        'keyColor': 0xFF445566, 'glowColor': 0xFF778899,
        'pressedScale': 0.9, 'glow': false,
      };
      final PanelSkin s = PanelSkin.fromJson(j);
      expect(s.id, 'custom-abc');
      expect(s.bgColor, 0xFF112233);
      expect(s.glow, isFalse);
    });

    test('预设皮肤仍按 id 找回', () {
      expect(PanelSkin.fromJson(<String, dynamic>{'id': 'blue-mid'}).id, 'blue-mid');
    });

    test('LibraryEntry 浮起/zip名 字段读写 + 每页覆盖', () {
      final LibraryEntry e = LibraryEntry(
        id: 'x', name: 'x', keyCount: 1, importedAt: '2026-11-18',
        floatStyle: FloatStyle.glass,
        pageFloatStyles: const <String, String>{'f2': 'soft'},
        zipName: 'MacroDeck-便携包-桌面软件玻璃-9个-20261118-1343',
      );
      final Map<String, dynamic> j = e.toJson();
      final LibraryEntry e2 = LibraryEntry.fromJson(j);
      expect(e2.floatStyle, FloatStyle.glass);
      expect(e2.floatStyleForPage('f2'), FloatStyle.soft);
      expect(e2.floatStyleForPage('f1'), FloatStyle.glass);
      expect(e2.zipName, 'MacroDeck-便携包-桌面软件玻璃-9个-20261118-1343');
      // UI 标题：zip 名优先；旧条目没有 zipName 时回退 manifest 名。
      expect(e2.displayTitle, 'MacroDeck-便携包-桌面软件玻璃-9个-20261118-1343');
      expect(
        LibraryEntry.fromJson(<String, dynamic>{
          'id': 'y', 'name': '旧条目', 'keyCount': 0, 'importedAt': '',
        }).displayTitle,
        '旧条目',
      );
    });

    test('旧 shadow 字段兼容', () {
      final LibraryEntry e = LibraryEntry.fromJson(<String, dynamic>{
        'id': 'x', 'name': 'x', 'keyCount': 0, 'importedAt': '',
        'shadow': true,
      });
      expect(e.floatStyle, FloatStyle.glass);
    });

    test('自定义皮肤 CRUD 持久化', () {
      final Directory tmp = Directory.systemTemp.createTempSync('skin_test');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final MacroLibrary lib = MacroLibrary(tmp.path);
      final PanelSkin s = PanelSkin(
        id: 'custom-test', name: '我的', bgColor: 0xFF112233,
        keyColor: 0xFF445566, glowColor: 0xFF778899,
        pressedScale: 0.92, glow: true,
      );
      lib.saveCustomSkin(s);
      expect(lib.customSkins().length, 1);
      expect(lib.customSkins().first.id, 'custom-test');
      expect(skinByIdWithCustom('custom-test', lib.customSkins()).name, '我的');
      lib.deleteCustomSkin('custom-test');
      expect(lib.customSkins(), isEmpty);
      expect(skinByIdWithCustom('custom-test', lib.customSkins()).id, kPanelSkins.first.id);
    });
  });
}
