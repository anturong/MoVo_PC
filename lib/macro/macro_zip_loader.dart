import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';

import 'macro_manifest.dart';

/// MacroDeck 便携包加载器：选中的 zip → 安全校验 → 解压到应用私有目录 → 解析成面板。
///
/// 安全边界（对应「manifest 只存 UI 描述 / 事件标记 / 资源路径」的定位）：
///  * 只解压白名单后缀（.json/.webp/.png/.jpg/.jpeg/.txt），不落地任何 .exe/.so/.dart/.sh。
///  * 拒绝路径穿越（..、绝对路径、反斜杠、盘符），一律按 zip 内的相对路径拼接。
///  * 压缩前/解压后总量与条目数上限，防 zip bomb。
///  * 只解析 profile json 与 pack json，不执行任何脚本、不解释 eventId 为命令。
class MacroZipLoader {
  const MacroZipLoader();

  // 上限按用户实际包体放大（2026-11-18：iTab 毛毡全量 94 页 74.7MB 被旧 40MB 拒）。
  static const int maxZipBytes = 200 * 1024 * 1024; // 200 MB 压缩后
  static const int maxUncompressedBytes = 600 * 1024 * 1024; // 600 MB 解压后
  static const int maxEntries = 8000; // 94 页包图标多尺寸展开后条目数上千
  static const int maxSingleFileBytes = 20 * 1024 * 1024; // 单文件 20 MB

  static const Set<String> _allowedExt = <String>{
    '.json',
    '.webp',
    '.png',
    '.jpg',
    '.jpeg',
    '.txt',
  };

  /// 导入：校验 zip → 解压到 [baseDir] 下以 panelId 命名的目录 → 解析。
  ///
  /// [panelId] 指定时用它作稳定目录名（面板库用，重装后仍能对上）；
  /// 不指定则用时间戳（临时导入场景）。
  MacroLoadedPanel load(String zipPath, String baseDir, {String? panelId}) {
    final File f = File(zipPath);
    if (!f.existsSync()) {
      throw const MacroManifestException('zip 文件不存在');
    }
    final int size = f.lengthSync();
    if (size > maxZipBytes) {
      throw MacroManifestException(
        'zip 过大（${(size / 1048576).toStringAsFixed(1)} MB > 200 MB）',
      );
    }

    final List<int> bytes = f.readAsBytesSync();
    final Archive archive;
    try {
      archive = ZipDecoder().decodeBytes(bytes, verify: false);
    } catch (_) {
      throw const MacroManifestException('zip 损坏或不是有效压缩包');
    }
    if (archive.files.length > maxEntries) {
      throw MacroManifestException('zip 条目过多（>$maxEntries）');
    }

    // 第一遍：校验全部条目路径与尺寸，累计解压总量。
    int total = 0;
    for (final ArchiveFile af in archive.files) {
      if (af.isFile) {
        _safeRelativePath(af.name); // 不安全直接抛
        total += af.size;
      }
    }
    if (total > maxUncompressedBytes) {
      throw const MacroManifestException('解压后总量超过 600 MB，疑似压缩包炸弹');
    }

    final String id =
        panelId ?? DateTime.now().microsecondsSinceEpoch.toString();
    final Directory out = Directory('$baseDir/$id');
    out.createSync(recursive: true);

    for (final ArchiveFile af in archive.files) {
      if (!af.isFile) continue;
      final String rel = _safeRelativePath(af.name);
      final String ext = _ext(rel);
      if (!_allowedExt.contains(ext)) continue; // 静默跳过非白名单文件
      if (af.size > maxSingleFileBytes) {
        throw MacroManifestException('单个文件过大：$rel');
      }
      final File target = File('${out.path}/$rel');
      target.parent.createSync(recursive: true);
      target.writeAsBytesSync(af.content as List<int>);
    }

    if (!_hasProfile(out.path)) {
      throw const MacroManifestException(
        '包内没有 data/profiles/*.json（可能不是 MacroDeck 便携包）',
      );
    }
    // 图标路径是按 pack.json 里的 id 拼的，但手工制作的包里目录名可能与 id 不一致
    // （例如目录叫 pack_b、id 是 GUID），此处把目录名规范成 id，否则图标全部找不到。
    _normalizePackDirs(out.path);
    final List<MacroPanel> pages = _parseDir(out.path);
    return MacroLoadedPanel(
      panel: pages.first,
      pages: pages,
      rootDir: out.path,
    );
  }

  /// 把 `data/icons/packs/<目录>` 里 pack.json 的 `id` 与目录名对齐（目录改名为 id）。
  ///
  /// MacroDeck 自己导出的包两者本来就一致，这里是兜底：用户手工改包/换图标时常把
  /// 目录名写成 pack_b 之类，而解析层是纯函数、只能按 id 拼路径。已有同 id 目录时跳过
  /// （不覆盖），失败也不影响后续解析（最多图标缺失，不会崩）。
  void _normalizePackDirs(String rootPath) {
    final Directory packs = Directory('$rootPath/data/icons/packs');
    if (!packs.existsSync()) return;
    final List<File> packFiles = packs
        .listSync(recursive: true)
        .whereType<File>()
        .where(
          (File f) =>
              f.path.toLowerCase().replaceAll(r'\', '/').endsWith('/pack.json'),
        )
        .toList();
    for (final File f in packFiles) {
      final Object? decoded = _tryJsonText(f.readAsStringSync());
      if (decoded is! Map<String, dynamic>) continue;
      final String id = (decoded['id'] ?? '').toString().trim();
      if (id.isEmpty || id.contains('/') || id.contains(r'\')) continue;
      final Directory dir = f.parent;
      final String dirName = dir.path.split(RegExp(r'[/\\]')).last;
      if (dirName == id) continue;
      final Directory target = Directory('${packs.path}/$id');
      if (target.existsSync()) continue;
      try {
        dir.renameSync(target.path);
      } catch (_) {
        // 改名失败保持原样，图标会缺，但不影响面板其余部分可用。
      }
    }
  }

  Object? _tryJsonText(String raw) {
    try {
      return jsonDecode(raw);
    } catch (_) {
      return null;
    }
  }

  /// 从已解压目录读回面板（面板库启动时/管理页缩略图用，不重复解压）。
  MacroLoadedPanel loadFromDir(String dirPath) {
    final Directory dir = Directory(dirPath);
    if (!dir.existsSync()) {
      throw const MacroManifestException('面板目录不存在');
    }
    if (!_hasProfile(dirPath)) {
      throw const MacroManifestException('面板目录缺少 data/profiles/*.json');
    }
    final List<MacroPanel> pages = _parseDir(dirPath);
    return MacroLoadedPanel(
      panel: pages.first,
      pages: pages,
      rootDir: dirPath,
    );
  }

  bool _hasProfile(String dirPath) {
    final Directory d = Directory('$dirPath/data/profiles');
    if (!d.existsSync()) return false;
    return d.listSync().whereType<File>().any(
      (File f) => f.path.toLowerCase().endsWith('.json'),
    );
  }

  List<MacroPanel> _parseDir(String dirPath) {
    final List<String> profileRaws = <String>[];
    final Directory pd = Directory('$dirPath/data/profiles');
    for (final File f in pd.listSync().whereType<File>()) {
      if (f.path.toLowerCase().endsWith('.json')) {
        profileRaws.add(f.readAsStringSync());
      }
    }

    final List<String> packRaws = <String>[];
    final Directory packsRoot = Directory('$dirPath/data/icons/packs');
    if (packsRoot.existsSync()) {
      for (final File f
          in packsRoot.listSync(recursive: true).whereType<File>()) {
        final String lower = f.path.toLowerCase().replaceAll(r'\', '/');
        if (lower.endsWith('/pack.json')) packRaws.add(f.readAsStringSync());
      }
    }

    const MacroManifestParser parser = MacroManifestParser();
    List<MacroPanel>? pages;
    Object? firstError;
    for (final String raw in profileRaws) {
      try {
        pages = parser.parsePages(raw, packRaws);
        break;
      } catch (e) {
        firstError ??= e;
      }
    }
    if (pages == null || pages.isEmpty) {
      throw firstError is Exception
          ? firstError
          : const MacroManifestException('所有 profile 解析失败');
    }
    return pages;
  }

  /// 校验并返回安全的 zip 内相对路径（用正斜杠）。不安全就抛。
  String _safeRelativePath(String raw) {
    if (raw.trim().isEmpty) throw const MacroManifestException('zip 含空路径条目');
    final String p = raw.replaceAll(r'\', '/');
    if (p.startsWith('/') || RegExp(r'^[A-Za-z]:').hasMatch(p)) {
      throw MacroManifestException('zip 含绝对路径：$raw');
    }
    final List<String> segs = p.split('/');
    if (segs.any((String s) => s == '..' || s == '.')) {
      throw MacroManifestException('zip 含路径穿越：$raw');
    }
    return segs.join('/');
  }

  String _ext(String path) {
    final int i = path.lastIndexOf('.');
    return i < 0 ? '' : path.substring(i).toLowerCase();
  }
}

/// 加载结果。
class MacroLoadedPanel {
  /// 默认页（兼容旧调用方：渲染、缩略图都以此为入口）。
  final MacroPanel panel;

  /// 全部页（默认页在最前）。单页包时长度为 1，与 [panel] 同一对象。
  final List<MacroPanel> pages;
  final String rootDir;

  const MacroLoadedPanel({
    required this.panel,
    required this.rootDir,
    this.pages = const <MacroPanel>[],
  });

  /// 全部页；旧构造（未传 pages）时退化为单页。
  List<MacroPanel> get allPages =>
      pages.isEmpty ? <MacroPanel>[panel] : pages;

  int get pageCount => allPages.length;

  /// 把面板里的图标相对路径拼成绝对路径。
  String? iconAbsolutePath(String? guid) {
    final String? rel = panel.iconPath(guid);
    return rel == null ? null : '$rootDir/$rel';
  }
}
