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

    lib.setSkin(b.id, 'blue-mid');
    final LibraryEntry found = lib
        .entries()
        .firstWhere((LibraryEntry e) => e.id == b.id);
    expect(found.skinId, 'blue-mid');
    expect(found.skin.id, 'blue-mid');
    // 重新构造实例，模拟重启 app 后从磁盘读回。
    final MacroLibrary reopened = MacroLibrary(tmp.path);
    expect(reopened.currentId(), b.id);
    expect(
      reopened.entries().firstWhere((LibraryEntry e) => e.id == b.id).skinId,
      'blue-mid',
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

  test('皮肤预设：18 套（6 组×3 档）、按 id 查、未知 id 回退默认', () {
    expect(kPanelSkins.length, 18);
    expect(skinById('blue-deep').name, '灰蓝 · 深');
    expect(skinById('nope').id, kPanelSkins.first.id);
  });

  test('展示名：去日期/时间戳与 MacroDeck 前缀', () {
    expect(
      MacroLibrary.panelNameFromZip('/sdcard/Download/MacroDeck-桌面重绘启动-20261117.zip'),
      '桌面重绘启动',
    );
    expect(
      MacroLibrary.panelNameFromZip(
        r'C:\Users\x\Desktop\MacroDeck-欧卡面板-动效版-20261117-1339.zip',
      ),
      '欧卡面板-动效版',
    );
    expect(MacroLibrary.panelNameFromZip('MacroDeck.zip'), '');
  });

  test('展示名：profile 名是「默认配置文件」时用 zip 名，有意义时保留 profile 名', () {
    expect(
      MacroLibrary.displayName('MacroDeck-桌面原图启动-20261117.zip', '默认配置文件'),
      '桌面原图启动',
    );
    expect(MacroLibrary.displayName('MacroDeck-a-20260101.zip', '我的卡车面板'), '我的卡车面板');
    expect(MacroLibrary.displayName('MacroDeck.zip', '默认配置文件'), '默认配置文件');
  });

  test('图标目录名与 pack id 不一致时，导入后仍能解析到图标文件', () {
    const String packId = 'GUID-1';
    const String iconGuid = 'icon-a';
    final String profile = jsonEncode(<String, dynamic>{
      'id': 'p-mismatch',
      'name': '默认配置文件',
      'layoutType': 'Grid',
      'defaultRows': 1,
      'defaultColumns': 1,
      'folders': <dynamic>[
        <String, dynamic>{
          'id': 'f',
          'isDefault': true,
          'widgets': <dynamic>[
            <String, dynamic>{
              'id': 'w-0',
              'type': 'ActionButton',
              'positionX': 0,
              'positionY': 0,
              'data': jsonEncode(<String, dynamic>{
                'label': 'A',
                'icon': <String, dynamic>{
                  'type': 'icon-pack',
                  'reference': iconGuid,
                },
              }),
            },
          ],
        },
      ],
    });
    final String pack = jsonEncode(<String, dynamic>{
      'id': packId,
      'name': 'Imported Icons',
      'icons': <dynamic>[
        <String, dynamic>{
          'id': iconGuid,
          'availableSizes': <int>[256],
          'isAnimated': false,
        },
      ],
    });
    // 关键：目录名故意叫 pack_b，与 pack.json 里的 id 不一致。
    final Archive archive = Archive();
    archive.addFile(ArchiveFile.string('data/profiles/p.json', profile));
    archive.addFile(
      ArchiveFile.string('data/icons/packs/pack_b/pack.json', pack),
    );
    archive.addFile(
      ArchiveFile.bytes(
        'data/icons/packs/pack_b/icons/$iconGuid/256.webp',
        <int>[1, 2, 3, 4],
      ),
    );
    final String zipPath = '${tmp.path}/MacroDeck-错目录名-20260101.zip';
    File(zipPath).writeAsBytesSync(ZipEncoder().encode(archive));

    final LibraryEntry e = lib.importZip(zipPath);
    // 展示名取 zip 名（profile 名是「默认配置文件」）
    expect(e.name, '错目录名');
    final MacroLoadedPanel loaded = lib.load(e.id)!;
    final String? abs = loaded.iconAbsolutePath(iconGuid);
    expect(abs, isNotNull);
    expect(File(abs!).existsSync(), isTrue, reason: '目录应已规范成 pack id');
    expect(abs, contains('/$packId/icons/$iconGuid/'));
  });

  test('删页：隐藏后加载变少、其余页保留；pageNav 不会被冲掉', () {
    // 造一个 3 页（3 个 folder）的包。
    Map<String, dynamic> folder(String id, String name) => <String, dynamic>{
      'id': id,
      'name': name,
      'isDefault': id == 'f0',
      'widgets': <dynamic>[
        <String, dynamic>{
          'id': 'w-$id',
          'type': 'ActionButton',
          'positionX': 0,
          'positionY': 0,
          'data': jsonEncode(<String, dynamic>{'label': name}),
        },
      ],
    };
    final String profile = jsonEncode(<String, dynamic>{
      'id': 'p-multi',
      'name': '多页包',
      'layoutType': 'Grid',
      'defaultRows': 1,
      'defaultColumns': 1,
      'folders': <dynamic>[
        folder('f1', '第二页'),
        folder('f0', '默认页'),
        folder('f2', '第三页'),
      ],
    });
    final Archive archive = Archive();
    archive.addFile(ArchiveFile.string('data/profiles/p.json', profile));
    final String zipPath = '${tmp.path}/macrodeck-多页-20260101.zip';
    File(zipPath).writeAsBytesSync(ZipEncoder().encode(archive));
    final LibraryEntry e = lib.importZip(zipPath);

    expect(lib.load(e.id)!.pageCount, 3);
    // 默认页排第一（f0），其余保持原顺序。
    expect(lib.load(e.id)!.allPages.map((dynamic p) => p.folderId).toList(),
        <String>['f0', 'f1', 'f2']);

    // 设过翻页方式后，任何 _save 都不能把它冲掉。
    lib.setPageNav('edge');
    lib.setCurrent(e.id);
    expect(lib.pageNav(), 'edge');

    final int remain = lib.hidePage(e.id, 'f1');
    expect(remain, 2);
    final MacroLoadedPanel after = lib.load(e.id)!;
    expect(after.pageCount, 2);
    expect(after.allPages.map((dynamic p) => p.folderId).toList(),
        <String>['f0', 'f2']);
    expect(after.allPages.map((dynamic p) => p.name).toList(),
        <String>['默认页', '第三页']);
    // 隐藏记录持久化到 index，重开库仍在。
    final MacroLibrary reopened = MacroLibrary(tmp.path);
    expect(reopened.load(e.id)!.pageCount, 2);
    expect(reopened.hiddenPagesOf(e.id), <String>{'f1'});
    expect(reopened.pageNav(), 'edge');
  });

  test('每页各自的皮肤：设置一页不影响其它页，且持久化', () {
    final Directory tmp = Directory.systemTemp.createTempSync('macro_skin_');
    final MacroLibrary lib = MacroLibrary(tmp.path);
    final String zip = makeZip(tmp, 'skin-pack');
    final LibraryEntry e = lib.importZip(zip);

    // 默认：没单独设过的页回退面板默认（default）。
    expect(lib.currentEntry()!.skinIdForPage('f'), 'default');

    lib.setPageSkin(e.id, 'f', 'blue-deep');
    expect(lib.currentEntry()!.skinIdForPage('f'), 'blue-deep');
    // 其它页仍是默认，互不影响。
    expect(lib.currentEntry()!.skinIdForPage('f-ai'), 'default');

    // 面板默认皮肤改动不覆盖已单独设过的那页。
    lib.setSkin(e.id, 'blue-mid');
    expect(lib.currentEntry()!.skinIdForPage('f'), 'blue-deep');
    expect(lib.currentEntry()!.skinIdForPage('f-ai'), 'blue-mid');

    // 重开库仍保留每页皮肤。
    final MacroLibrary reopened = MacroLibrary(tmp.path);
    expect(reopened.currentEntry()!.skinIdForPage('f'), 'blue-deep');
    expect(reopened.currentEntry()!.skinIdForPage('f-ai'), 'blue-mid');
  });
}
