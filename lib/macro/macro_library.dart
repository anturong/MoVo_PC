import 'dart:convert';
import 'dart:io';

import 'macro_zip_loader.dart';
import 'panel_skin.dart';

/// 面板库条目：一个已导入的 MacroDeck 面板的元数据。
class LibraryEntry {
  final String id;
  final String name;
  final int keyCount;
  final String importedAt; // ISO8601 字符串
  String skinId;

  LibraryEntry({
    required this.id,
    required this.name,
    required this.keyCount,
    required this.importedAt,
    this.skinId = 'default',
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'name': name,
    'keyCount': keyCount,
    'importedAt': importedAt,
    'skinId': skinId,
  };

  factory LibraryEntry.fromJson(Map<String, dynamic> j) {
    final String id = (j['id'] ?? '').toString();
    return LibraryEntry(
      id: id.isEmpty ? DateTime.now().microsecondsSinceEpoch.toString() : id,
      name: (j['name'] ?? '未命名面板').toString(),
      keyCount: j['keyCount'] is int ? j['keyCount'] as int : 0,
      importedAt: (j['importedAt'] ?? '').toString(),
      skinId: (j['skinId'] ?? 'default').toString(),
    );
  }

  /// 展示用的导入日期（yyyy-MM-dd），解析失败回退原串。
  String get dateLabel {
    final DateTime? d = DateTime.tryParse(importedAt);
    if (d == null) return importedAt;
    return '${d.year.toString().padLeft(4, '0')}-'
        '${d.month.toString().padLeft(2, '0')}-'
        '${d.day.toString().padLeft(2, '0')}';
  }

  PanelSkin get skin => skinById(skinId);
}

/// MacroDeck 面板库（软件 C 的持久化层）。
///
/// 目录布局（全部在应用私有根目录 [root] 下，覆盖安装不清、原 zip 可删）：
///   root/macro_library/index.json          —— 索引：currentId + entries[]
///   root/macro_library/panels/`id`/...     —— 每个面板解压后的内容（含图标）
///
/// 设计要点：
///  * 导入时把 zip 解压到**稳定 id 目录**（不是时间戳），index 记 id，重装后仍对得上。
///  * 原 zip 不需要保留——解压内容已落私有目录，`Download` 里的原文件可安全删除。
///  * 皮肤（底色/按下特效）按面板存 index，切面板各自保留。
///  * 纯同步 IO，便于单测；UI 层负责用 path_provider 取 [root] 后传入。
class MacroLibrary {
  MacroLibrary(this.root) {
    _dir = Directory('$root/macro_library');
    _panels = Directory('${_dir.path}/panels');
    _indexFile = File('${_dir.path}/index.json');
  }

  final String root;
  late final Directory _dir;
  late final Directory _panels;
  late final File _indexFile;

  static const String _kCurrent = 'currentId';
  static const String _kEntries = 'entries';
  static const String _kPageNav = 'pageNav';

  void _ensure() {
    if (!_panels.existsSync()) _panels.createSync(recursive: true);
  }

  Map<String, dynamic> _readIndexRaw() {
    _ensure();
    if (!_indexFile.existsSync()) return <String, dynamic>{};
    try {
      final Object? decoded = jsonDecode(_indexFile.readAsStringSync());
      return decoded is Map<String, dynamic> ? decoded : <String, dynamic>{};
    } catch (_) {
      return <String, dynamic>{};
    }
  }

  void _writeIndexRaw(Map<String, dynamic> raw) {
    _ensure();
    // 先写临时文件再 rename，避免写一半崩溃损坏索引。
    final File tmp = File('${_indexFile.path}.tmp');
    tmp.writeAsStringSync(jsonEncode(raw));
    tmp.renameSync(_indexFile.path);
  }

  /// 所有面板条目（按导入顺序）。
  List<LibraryEntry> entries() {
    final Map<String, dynamic> raw = _readIndexRaw();
    final List<dynamic> list =
        raw[_kEntries] is List
            ? raw[_kEntries] as List<dynamic>
            : const <dynamic>[];
    final List<LibraryEntry> result = <LibraryEntry>[];
    for (final dynamic e in list) {
      if (e is Map<String, dynamic>) result.add(LibraryEntry.fromJson(e));
    }
    return result;
  }

  /// 当前面板 id；没有则 null。
  String? currentId() {
    final Object? id = _readIndexRaw()[_kCurrent];
    if (id == null || id.toString().isEmpty) return null;
    return id.toString();
  }

  /// 翻页方式（用户在面板页设，跨面板共用）：`swipe` / `edge` / `both`。
  /// 未设置过返回空串，调用方自行给默认值。
  String pageNav() {
    final Object? v = _readIndexRaw()[_kPageNav];
    return v is String ? v : '';
  }

  /// 记住翻页方式（写顶层字段，不影响 entries）。
  void setPageNav(String mode) {
    final Map<String, dynamic> raw = _readIndexRaw();
    raw[_kPageNav] = mode;
    _writeIndexRaw(raw);
  }

  void _save(List<LibraryEntry> list, String? current) {
    _writeIndexRaw(<String, dynamic>{
      _kCurrent: current,
      _kEntries: list.map((LibraryEntry e) => e.toJson()).toList(),
    });
  }

  /// 从 zip 文件名推展示名：去扩展名 → 去尾部日期/时间戳 → 去 `MacroDeck` 前缀。
  ///
  /// `MacroDeck-桌面重绘启动-20261117.zip` → `桌面重绘启动`
  /// `MacroDeck-欧卡面板-动效版-20261117-1339.zip` → `欧卡面板-动效版`
  static String panelNameFromZip(String zipPath) {
    String base = zipPath.split(RegExp(r'[/\\]')).last;
    base = base.replaceAll(RegExp(r'\.zip$', caseSensitive: false), '');
    base = base.replaceAll(RegExp(r'[-_ ]?\d{8}([-_ ]?\d{4,6})?$'), '');
    base = base.replaceAll(
      RegExp(r'^MacroDeck[-_ ]?', caseSensitive: false),
      '',
    );
    return base.trim();
  }

  /// MacroDeck 导出时 profile 名恒为「默认配置文件」，这类无区分度的名字一律换成
  /// zip 文件名；profile 名本身有意义时以 profile 为准。
  static String displayName(String zipPath, String profileName) {
    final String fromZip = panelNameFromZip(zipPath);
    if (fromZip.isEmpty) return profileName;
    if (_genericNames.contains(profileName.trim())) return fromZip;
    return profileName;
  }

  static const Set<String> _genericNames = <String>{
    '',
    '默认',
    '默认配置文件',
    '面板',
    '未命名面板',
  };

  /// 导入 zip：解压进库、登记索引；第一个面板自动设为当前。返回新条目。
  ///
  /// 原 zip 不复制——解压内容已落私有目录，调用方可删原文件。
  LibraryEntry importZip(String zipPath) {
    _ensure();
    final String id = DateTime.now().microsecondsSinceEpoch.toString();
    // 先解压到稳定 id 目录；任何异常都不写 index（避免登记半成品）。
    final MacroLoadedPanel loaded = const MacroZipLoader().load(
      zipPath,
      _panels.path,
      panelId: id,
    );
    final LibraryEntry entry = LibraryEntry(
      id: id,
      name: displayName(zipPath, loaded.panel.name),
      keyCount: loaded.panel.widgets.length,
      importedAt: DateTime.now().toIso8601String(),
    );
    final List<LibraryEntry> list = entries();
    list.add(entry);
    final String cur = currentId() ?? id;
    _save(list, cur);
    return entry;
  }

  /// 从库里加载某面板（不重复解压）。目录缺失返回 null。
  MacroLoadedPanel? load(String id) {
    final Directory d = Directory('${_panels.path}/$id');
    if (!d.existsSync()) return null;
    try {
      return const MacroZipLoader().loadFromDir(d.path);
    } catch (_) {
      return null;
    }
  }

  /// 加载当前面板；没有或失效返回 null。
  MacroLoadedPanel? loadCurrent() {
    final String? id = currentId();
    if (id == null) return null;
    return load(id);
  }

  /// 当前面板条目；没有则 null。
  LibraryEntry? currentEntry() {
    final String? id = currentId();
    if (id == null) return null;
    for (final LibraryEntry e in entries()) {
      if (e.id == id) return e;
    }
    return null;
  }

  void setCurrent(String id) {
    _save(entries(), id);
  }

  /// 设某面板皮肤；id 不存在时忽略。
  void setSkin(String id, String skinId) {
    final List<LibraryEntry> list = entries();
    bool changed = false;
    for (final LibraryEntry e in list) {
      if (e.id == id) {
        e.skinId = skinId;
        changed = true;
        break;
      }
    }
    if (changed) _save(list, currentId());
  }

  /// 移除面板：删解压目录 + 从索引摘除；若删的是当前面板，改指向剩下第一个。
  void remove(String id) {
    final Directory d = Directory('${_panels.path}/$id');
    if (d.existsSync()) {
      try {
        d.deleteSync(recursive: true);
      } catch (_) {
        // 删除失败也继续摘索引，避免 UI 卡死在坏条目上。
      }
    }
    final List<LibraryEntry> list =
        entries().where((LibraryEntry e) => e.id != id).toList();
    String? cur = currentId();
    if (cur == id) cur = list.isEmpty ? null : list.first.id;
    _save(list, cur);
  }
}
