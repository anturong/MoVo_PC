import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:archive/archive_io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:movo_input/macro/macro_library.dart';
import 'package:movo_input/macro/macro_zip_loader.dart';
import 'package:movo_input/macro/panel_skin.dart';

/// 造一个最小合法 MacroDeck 便携包 zip，返回路径。
String makeZip(Directory dir, String name, {int keyCount = 3}) {
  final List<Map<String, dynamic>> ws = <Map<String, dynamic>>[];
  for (int i = 0; i < keyCount; i++) {
    ws.add(<String, dynamic>{
      'id': 'w-$i',
      'type': 'ActionButton',
      'positionX': i,
      'positionY': 0,
      'data': jsonEncode(<String, dynamic>{
        'label': 'K$i',
        'flows': jsonEncode(<dynamic>[
          <String, dynamic>{
            'triggerId': 'onShortPress',
            'children': <dynamic>[
              <String, dynamic>{
                'blockType': 'app.macro-deck.keyboard.press-key',
                'parameters': <dynamic>[
                  <String, dynamic>{
                    'name': 'combo',
                    'value': <String, dynamic>{
                      'modifiers': <dynamic>[],
                      'key': '${i + 1}',
                    },
                  },
                ],
              },
            ],
          },
        ]),
      }),
    });
  }
  final String profile = jsonEncode(<String, dynamic>{
    'id': 'p-$name',
    'name': name,
    'layoutType': 'Grid',
    'defaultRows': 1,
    'defaultColumns': keyCount,
    'folders': <dynamic>[
      <String, dynamic>{'id': 'f', 'isDefault': true, 'widgets': ws},
    ],
  });

  final Archive archive = Archive();
  archive.addFile(
    ArchiveFile.string('data/profiles/p-$name.json', profile),
  );
  final List<int> bytes = ZipEncoder().encode(archive);
  final String path = '${dir.path}/${name.replaceAll(RegExp(r'\s'), '_')}.zip';
  File(path).writeAsBytesSync(bytes);
  return path;
}

void main() {
  late Directory tmp;
  late MacroLibrary lib;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('macrolib_test_');
    lib = MacroLibrary(tmp.path);
  });

  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  test('空库：无条目、无当前', () {
    expect(lib.entries(), isEmpty);
    expect(lib.currentId(), isNull);
    expect(lib.loadCurrent(), isNull);
  });

  test('导入一个 zip：登记条目 + 自动设为当前 + 可加载', () {
    final String zip = makeZip(tmp, 'PanelA', keyCount: 4);
    final LibraryEntry e = lib.importZip(zip);

    expect(e.name, 'PanelA');
    expect(e.keyCount, 4);
    expect(lib.entries(), hasLength(1));
    expect(lib.currentId(), e.id);

    final MacroLoadedPanel? loaded = lib.loadCurrent();
    expect(loaded, isNotNull);
    expect(loaded!.panel.name, 'PanelA');
    expect(loaded.panel.widgets, hasLength(4));
  });

  test('原 zip 删除后，面板仍可从库加载（原文件可删）', () {
    final String zip = makeZip(tmp, 'PanelB');
    final LibraryEntry e = lib.importZip(zip);
    File(zip).deleteSync(); // 删原文件

    final MacroLoadedPanel? loaded = lib.load(e.id);
    expect(loaded, isNotNull);
    expect(loaded!.panel.name, 'PanelB');
  });

  test('导入多个 + 设当前 + 换肤持久化', () {
    final LibraryEntry a = lib.importZip(makeZip(tmp, 'Alpha'));
    final LibraryEntry b = lib.importZip(makeZip(tmp, 'Beta'));
    expect(lib.entries(), hasLength(2));
    expect(lib.currentId(), a.id); // 第一个自动当前

    lib.setCurrent(b.id);
    expect(lib.currentId(), b.id);

    lib.setSkin(b.id, 'lava');
    final LibraryEntry found = lib
        .entries()
        .firstWhere((LibraryEntry e) => e.id == b.id);
    expect(found.skinId, 'lava');
    expect(found.skin.id, 'lava');
    // 重新构造实例，模拟重启 app 后从磁盘读回。
    final MacroLibrary reopened = MacroLibrary(tmp.path);
    expect(reopened.currentId(), b.id);
    expect(
      reopened.entries().firstWhere((LibraryEntry e) => e.id == b.id).skinId,
      'lava',
    );
  });

  test('移除当前面板：current 改指向剩下第一个', () {
    final LibraryEntry a = lib.importZip(makeZip(tmp, 'One'));
    final LibraryEntry b = lib.importZip(makeZip(tmp, 'Two'));
    lib.setCurrent(b.id);
    lib.remove(b.id);

    expect(lib.entries(), hasLength(1));
    expect(lib.currentId(), a.id);
    expect(lib.load(b.id), isNull); // 目录已删
  });

  test('移除最后一个：current 归 null', () {
    final LibraryEntry a = lib.importZip(makeZip(tmp, 'Solo'));
    lib.remove(a.id);
    expect(lib.entries(), isEmpty);
    expect(lib.currentId(), isNull);
  });

  test('皮肤预设：6 套、按 id 查、未知 id 回退默认', () {
    expect(kPanelSkins.length, 6);
    expect(skinById('ice').name, '冰川蓝');
    expect(skinById('nope').id, kPanelSkins.first.id);
  });
}
