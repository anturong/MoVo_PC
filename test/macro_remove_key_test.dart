// 长按移除键位（2131）：LibraryEntry.removedKeys 持久化往返 + 移除语义。
// zip 不动、本地记名单 —— 与隐藏页（hiddenPages）同一套机制。
import 'package:flutter_test/flutter_test.dart';
import 'package:movo_input/macro/macro_library.dart';
import 'package:movo_input/macro/macro_visual.dart';

void main() {
  test('removedKeys JSON 往返：folderId -> widgetId 列表', () {
    final LibraryEntry e = LibraryEntry(
      id: 'p1',
      name: 'n',
      keyCount: 4,
      importedAt: '2026-11-19',
      removedKeys: const <String, List<String>>{
        'folder-cg': <String>['w-return', 'w-bad'],
        'folder-api': <String>['w-x'],
      },
    );
    final LibraryEntry e2 = LibraryEntry.fromJson(e.toJson());
    expect(e2.removedKeys['folder-cg'], containsAll(<String>['w-return', 'w-bad']));
    expect(e2.removedKeys['folder-cg'], hasLength(2));
    expect(e2.removedKeys['folder-api'], <String>['w-x']);
    expect(e2.removedKeys.containsKey('folder-none'), isFalse);
  });

  test('未设置 removedKeys 时序列化不含该字段，读取为空表', () {
    final LibraryEntry e = LibraryEntry(
      id: 'p2',
      name: 'n',
      keyCount: 1,
      importedAt: '2026-11-19',
    );
    expect(e.toJson().containsKey('removedKeys'), isFalse);
    final LibraryEntry e2 = LibraryEntry.fromJson(e.toJson());
    expect(e2.removedKeys, isEmpty);
  });

  test('autoFloatPrev 记忆往返：软拟态自动切玻璃 → 移除壁纸恢复', () {
    final LibraryEntry e = LibraryEntry(
      id: 'p3',
      name: 'n',
      keyCount: 1,
      importedAt: '2026-11-19',
      autoFloatPrev: 'soft',
      autoFloatScope: 'folder-cg',
    );
    final LibraryEntry e2 = LibraryEntry.fromJson(e.toJson());
    expect(e2.autoFloatPrev, 'soft');
    expect(e2.autoFloatScope, 'folder-cg');
    // FloatStyle.fromString(soft.wire) 可还原（恢复链路依赖）。
    expect(
      FloatStyle.fromString('soft'),
      FloatStyle.soft,
    );
  });

  test('未设置 autoFloat 时序列化不含字段，读取为空（无待恢复）', () {
    final LibraryEntry e = LibraryEntry(
      id: 'p4',
      name: 'n',
      keyCount: 1,
      importedAt: '2026-11-19',
    );
    expect(e.toJson().containsKey('autoFloatPrev'), isFalse);
    final LibraryEntry e2 = LibraryEntry.fromJson(e.toJson());
    expect(e2.autoFloatPrev, isEmpty);
  });
}

// 动态壁纸自动切换记忆（2133）：设壁纸时软拟态→玻璃并记原风格，移除后恢复。