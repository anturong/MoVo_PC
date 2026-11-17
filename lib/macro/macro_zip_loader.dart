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

  static const int maxZipBytes = 40 * 1024 * 1024; // 40 MB 压缩后
  static const int maxUncompressedBytes = 200 * 1024 * 1024; // 200 MB 解压后
  static const int maxEntries = 2000;
  static const int maxSingleFileBytes = 20 * 1024 * 1024; // 单文件 20 MB

  static const Set<String> _allowedExt = <String>{
    '.json', '.webp', '.png', '.jpg', '.jpeg', '.txt',
  };

  /// 加载结果：面板 + 解压根目录（UI 层据此拼图标绝对路径）。
  ///
  /// [baseDir] 由调用方用 path_provider 取应用私有目录后传入（如
  /// `getApplicationSupportDirectory()`），loader 本身保持同步纯函数便于测试。
  MacroLoadedPanel load(String zipPath, String baseDir) {
    final File f = File(zipPath);
    if (!f.existsSync()) {
      throw const MacroManifestException('zip 文件不存在');
    }
    final int size = f.lengthSync();
    if (size > maxZipBytes) {
      throw MacroManifestException('zip 过大（${(size / 1048576).toStringAsFixed(1)} MB > 40 MB）');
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
      throw const MacroManifestException('解压后总量超过 200 MB，疑似压缩包炸弹');
    }

    // 落到应用私有目录 macro_panels/<时间戳>/，每次导入独立目录，便于切换/回滚。
    final Directory base = Directory('$baseDir/macro_panels');
    if (!base.existsSync()) base.createSync(recursive: true);
    final String panelId = DateTime.now().microsecondsSinceEpoch.toString();
    final Directory out = Directory('${base.path}/$panelId');
    out.createSync(recursive: true);

    final List<String> profileRaws = <String>[];
    final List<String> packRaws = <String>[];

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

      final String lower = rel.toLowerCase();
      if (ext == '.json' && lower.startsWith('data/profiles/')) {
        profileRaws.add(target.readAsStringSync());
      } else if (ext == '.json' && lower.startsWith('data/icons/packs/') &&
          lower.endsWith('/pack.json')) {
        packRaws.add(target.readAsStringSync());
      }
    }

    if (profileRaws.isEmpty) {
      throw const MacroManifestException('包内没有 data/profiles/*.json（可能不是 MacroDeck 便携包）');
    }

    const MacroManifestParser parser = MacroManifestParser();
    // 多 profile 取第一个能解析的（真实包只有 1 个）。
    MacroPanel? panel;
    Object? firstError;
    for (final String raw in profileRaws) {
      try {
        panel = parser.parse(raw, packRaws);
        break;
      } catch (e) {
        firstError ??= e;
      }
    }
    if (panel == null) {
      throw firstError is Exception
          ? firstError
          : const MacroManifestException('所有 profile 解析失败');
    }
    return MacroLoadedPanel(panel: panel, rootDir: out.path);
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
  final MacroPanel panel;
  final String rootDir;

  const MacroLoadedPanel({required this.panel, required this.rootDir});

  /// 把面板里的图标相对路径拼成绝对路径。
  String? iconAbsolutePath(String? guid) {
    final String? rel = panel.iconPath(guid);
    return rel == null ? null : '$rootDir/$rel';
  }
}
