import 'dart:convert';
import 'dart:io';

import 'macro_manifest.dart';
import 'macro_zip_loader.dart';
import 'macro_visual.dart';
import 'panel_skin.dart';

/// 面板库条目：一个已导入的 MacroDeck 面板的元数据。
class LibraryEntry {
  final String id;
  final String name;
  final int keyCount;
  final String importedAt; // ISO8601 字符串
  String skinId;

  /// 本机隐藏的页（folderId 列表）。用户删掉某页后记在这里：zip 不动、
  /// 其它页保留，下次进面板这一页就不再出现。
  List<String> hiddenPages;

  /// 每页各自一套皮肤：folderId -> skinId。没记过的页回退到 [skinId]（面板默认）。
  final Map<String, String> pageSkins;

  /// 本机移除的键位：folderId -> 该页被长按 2 秒移除的 widgetId 列表。
  /// 与隐藏页同 philosophy：zip 原样不动，只是加载时不再出现（2026-11-19）。
  final Map<String, List<String>> removedKeys;

  /// 动态壁纸自动切换的记忆（2026-11-19 用户：「如果有软拟态这种自动切换！
  /// 移除动态壁纸后可恢复」）：设壁纸时若浮起风格是软拟态（会压掉视频），
  /// 自动切到玻璃透底并在这里记下原风格与作用范围（folderId，''=面板级）；
  /// 移除壁纸时恢复。手动改过浮起风格即清空（用户接管，不再自动恢复）。
  String autoFloatPrev;
  String autoFloatScope;

  /// 浮起风格（面板默认）与每页覆盖：folderId -> style 的 wire 值。
  FloatStyle floatStyle;
  final Map<String, String> pageFloatStyles;

  /// 按钮外框开关：glass 风格下是否绘制「白色玻璃壳 + 淡彩内屏」这层外框。
  /// 默认 false——图标自身往往已带玻璃边框，再套一层会显杂。每页独立。
  bool glassFrame;
  final Map<String, String> pageGlassFrames;

  /// 动态壁纸视频：每页独立。值是 App 私有目录里的相对文件名，
  /// 空串表示该页不用视频壁纸。视频文件存 macro_library/wallpapers/。
  String bgVideo;
  final Map<String, String> pageBgVideos;

  /// 阴影浮空参数（面板默认）与每页覆盖：folderId -> 'on,dist,blur,opacity,angle'。
  /// 角度与 PS 投影一致（0°＝右、90°＝正下方、180°＝左、270°＝正上方），
  /// 扩展恒 0。旧数据是四段（无角度），读取时按 90° 补齐。
  bool shadowOn;
  int shadowDist;
  int shadowBlur;
  int shadowOpacity;
  int shadowAngle;
  final Map<String, String> pageShadowStyles;

  /// 图标统一放缩百分比（100 = 按格子适配的原始尺寸）。上限由屏幕格子算出
  /// （见 macro_visual.iconScaleCapPct），不是随便填的。
  int iconScale;

  /// 统一字号（0 = 自动跟随键帽尺寸；9..20）。
  int labelSize;

  /// 统一文字颜色（'' = 保留各键原包配色），#RRGGBB。
  String labelColor;

  /// 每页覆盖：folderId -> 'scale,size,color'。
  final Map<String, String> pageLookStyles;

  /// 导入时记录的 zip 原始文件名（不含 .zip 扩展名）。
  /// 管理卡标题用它——manifest 里的面板名无区分度时，一眼可知导的是哪个包。
  final String zipName;

  LibraryEntry({
    required this.id,
    required this.name,
    required this.keyCount,
    required this.importedAt,
    this.skinId = 'default',
    List<String> hiddenPages = const <String>[],
    Map<String, String> pageSkins = const <String, String>{},
    Map<String, List<String>> removedKeys = const <String, List<String>>{},
    this.autoFloatPrev = '',
    this.autoFloatScope = '',
    this.floatStyle = FloatStyle.off,
    Map<String, String> pageFloatStyles = const <String, String>{},
    this.glassFrame = false,
    Map<String, String> pageGlassFrames = const <String, String>{},
    this.bgVideo = '',
    Map<String, String> pageBgVideos = const <String, String>{},
    this.shadowOn = true,
    this.shadowDist = 3,
    this.shadowBlur = 7,
    this.shadowOpacity = 35,
    this.shadowAngle = 90,
    Map<String, String> pageShadowStyles = const <String, String>{},
    this.iconScale = 100,
    this.labelSize = 0,
    this.labelColor = '',
    Map<String, String> pageLookStyles = const <String, String>{},
    this.zipName = '',
  }) : hiddenPages = List<String>.of(hiddenPages),
       pageSkins = Map<String, String>.of(pageSkins),
       removedKeys = <String, List<String>>{
         for (final MapEntry<String, List<String>> e in removedKeys.entries)
           e.key: List<String>.of(e.value),
       },
       pageFloatStyles = Map<String, String>.of(pageFloatStyles),
       pageGlassFrames = Map<String, String>.of(pageGlassFrames),
       pageBgVideos = Map<String, String>.of(pageBgVideos),
       pageShadowStyles = Map<String, String>.of(pageShadowStyles),
       pageLookStyles = Map<String, String>.of(pageLookStyles);

  /// 某页的图标/文字规格：'scale,size,color'。本页没设过回退面板默认。
  String lookForPage(String? folderId) {
    final String own = (folderId == null || folderId.isEmpty)
        ? ''
        : (pageLookStyles[folderId] ?? '');
    if (own.isEmpty) return '$iconScale,$labelSize,$labelColor';
    return own;
  }

  /// 某页阴影参数：'on,dist,blur,opacity,angle'。本页没设过回退面板默认。
  String shadowForPage(String? folderId) {
    final String own = (folderId == null || folderId.isEmpty)
        ? ''
        : (pageShadowStyles[folderId] ?? '');
    if (own.isEmpty) {
      return '$shadowOn,$shadowDist,$shadowBlur,$shadowOpacity,$shadowAngle';
    }
    // 旧的四段页面数据（无角度）补上 90°，与面板默认同义。
    final List<String> parts = own.split(',');
    if (parts.length < 5) return '${own.trim()},90';
    return own;
  }

  /// UI 展示标题：优先 zip 文件名，回退 manifest 面板名。
  String get displayTitle => zipName.isNotEmpty ? zipName : name;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'name': name,
    'keyCount': keyCount,
    'importedAt': importedAt,
    'skinId': skinId,
    if (hiddenPages.isNotEmpty) 'hiddenPages': hiddenPages,
    if (pageSkins.isNotEmpty) 'pageSkins': pageSkins,
    if (removedKeys.isNotEmpty) 'removedKeys': removedKeys,
    if (autoFloatPrev.isNotEmpty) ...<String, dynamic>{
      'autoFloatPrev': autoFloatPrev,
      'autoFloatScope': autoFloatScope,
    },
    'floatStyle': floatStyle.wire,
    if (pageFloatStyles.isNotEmpty) 'pageFloatStyles': pageFloatStyles,
    'glassFrame': glassFrame,
    if (pageGlassFrames.isNotEmpty) 'pageGlassFrames': pageGlassFrames,
    if (bgVideo.isNotEmpty) 'bgVideo': bgVideo,
    if (pageBgVideos.isNotEmpty) 'pageBgVideos': pageBgVideos,
    'shadowOn': shadowOn,
    'shadowDist': shadowDist,
    'shadowBlur': shadowBlur,
    'shadowOpacity': shadowOpacity,
    'shadowAngle': shadowAngle,
    if (pageShadowStyles.isNotEmpty) 'pageShadowStyles': pageShadowStyles,
    'iconScale': iconScale,
    'labelSize': labelSize,
    if (labelColor.isNotEmpty) 'labelColor': labelColor,
    if (pageLookStyles.isNotEmpty) 'pageLookStyles': pageLookStyles,
    if (zipName.isNotEmpty) 'zipName': zipName,
  };

  factory LibraryEntry.fromJson(Map<String, dynamic> j) {
    final String id = (j['id'] ?? '').toString();
    final List<dynamic> hidden =
        j['hiddenPages'] is List
            ? j['hiddenPages'] as List<dynamic>
            : const <dynamic>[];
    final Map<String, String> perPage = <String, String>{};
    if (j['pageSkins'] is Map) {
      (j['pageSkins'] as Map<dynamic, dynamic>).forEach((
        dynamic k,
        dynamic v,
      ) {
        final String key = k.toString();
        final String val = v.toString();
        if (key.isNotEmpty && val.isNotEmpty) perPage[key] = val;
      });
    }
    final Map<String, String> perFloat = <String, String>{};
    if (j['pageFloatStyles'] is Map) {
      (j['pageFloatStyles'] as Map<dynamic, dynamic>).forEach((
        dynamic k,
        dynamic v,
      ) {
        if (k.toString().isNotEmpty) perFloat[k.toString()] = v.toString();
      });
    }
    // 浮起风格：优先新字段，其次兼容 09:14 版作废的 shadow 布尔字段。
    FloatStyle floatStyle;
    if (j['floatStyle'] is String) {
      floatStyle = FloatStyle.fromString(j['floatStyle'] as String);
    } else if (j.containsKey('shadow')) {
      floatStyle = FloatStyle.fromLegacyShadow(j['shadow'] is bool
          ? j['shadow'] as bool
          : false);
    } else {
      floatStyle = FloatStyle.off;
    }
    final Map<String, String> perFrame = <String, String>{};
    if (j['pageGlassFrames'] is Map) {
      (j['pageGlassFrames'] as Map<dynamic, dynamic>).forEach((
        dynamic k,
        dynamic v,
      ) {
        if (k.toString().isNotEmpty) perFrame[k.toString()] = v.toString();
      });
    }
    final Map<String, String> perVideo = <String, String>{};
    if (j['pageBgVideos'] is Map) {
      (j['pageBgVideos'] as Map<dynamic, dynamic>).forEach((
        dynamic k,
        dynamic v,
      ) {
        if (k.toString().isNotEmpty) perVideo[k.toString()] = v.toString();
      });
    }
    final Map<String, String> perShadow = <String, String>{};
    if (j['pageShadowStyles'] is Map) {
      (j['pageShadowStyles'] as Map<dynamic, dynamic>).forEach((
        dynamic k,
        dynamic v,
      ) {
        if (k.toString().isNotEmpty) perShadow[k.toString()] = v.toString();
      });
    }
    final Map<String, String> perLook = <String, String>{};
    if (j['pageLookStyles'] is Map) {
      (j['pageLookStyles'] as Map<dynamic, dynamic>).forEach((
        dynamic k,
        dynamic v,
      ) {
        if (k.toString().isNotEmpty) perLook[k.toString()] = v.toString();
      });
    }
    final Map<String, List<String>> perRemoved = <String, List<String>>{};
    if (j['removedKeys'] is Map) {
      (j['removedKeys'] as Map<dynamic, dynamic>).forEach((
        dynamic k,
        dynamic v,
      ) {
        if (k.toString().isEmpty || v is! List) return;
        perRemoved[k.toString()] =
            v.map((dynamic e) => e.toString()).toList(growable: false);
      });
    }
    return LibraryEntry(
      id: id.isEmpty ? DateTime.now().microsecondsSinceEpoch.toString() : id,
      name: (j['name'] ?? '未命名面板').toString(),
      keyCount: j['keyCount'] is int ? j['keyCount'] as int : 0,
      importedAt: (j['importedAt'] ?? '').toString(),
      skinId: (j['skinId'] ?? 'default').toString(),
      hiddenPages:
          hidden.map((dynamic e) => e.toString()).toList(growable: false),
      pageSkins: perPage,
      removedKeys: perRemoved,
      autoFloatPrev: (j['autoFloatPrev'] ?? '').toString(),
      autoFloatScope: (j['autoFloatScope'] ?? '').toString(),
      floatStyle: floatStyle,
      pageFloatStyles: perFloat,
      glassFrame: j['glassFrame'] is bool ? j['glassFrame'] as bool : false,
      pageGlassFrames: perFrame,
      bgVideo: (j['bgVideo'] ?? '').toString(),
      pageBgVideos: perVideo,
      shadowOn: j['shadowOn'] is bool ? j['shadowOn'] as bool : true,
      shadowDist: j['shadowDist'] is int ? j['shadowDist'] as int : 3,
      shadowBlur: j['shadowBlur'] is int ? j['shadowBlur'] as int : 7,
      shadowOpacity: j['shadowOpacity'] is int ? j['shadowOpacity'] as int : 35,
      shadowAngle: j['shadowAngle'] is int
          ? normalizeAngle(j['shadowAngle'] as int)
          : 90,
      pageShadowStyles: perShadow,
      iconScale: j['iconScale'] is int ? j['iconScale'] as int : 100,
      labelSize: j['labelSize'] is int ? j['labelSize'] as int : 0,
      labelColor: (j['labelColor'] ?? '').toString(),
      pageLookStyles: perLook,
      zipName: (j['zipName'] ?? '').toString(),
    );
  }

  /// 某一页该用哪套皮肤：本页单独设过就用本页的，否则用面板默认。
  String skinIdForPage(String? folderId) {
    if (folderId == null || folderId.isEmpty) return skinId;
    final String? own = pageSkins[folderId];
    return (own == null || own.isEmpty) ? skinId : own;
  }

  PanelSkin skinForPage(String? folderId) =>
      skinById(skinIdForPage(folderId));

  /// 含自定义皮肤的按页查找（调用方传入库里的 customSkins）。
  PanelSkin skinForPageWithCustom(String? folderId, List<PanelSkin> customs) =>
      skinByIdWithCustom(skinIdForPage(folderId), customs);

  FloatStyle floatStyleForPage(String? folderId) {
    if (folderId == null || folderId.isEmpty) return floatStyle;
    final String? own = pageFloatStyles[folderId];
    return own == null ? floatStyle : FloatStyle.fromString(own);
  }

  bool glassFrameForPage(String? folderId) {
    if (folderId == null || folderId.isEmpty) return glassFrame;
    final String? own = pageGlassFrames[folderId];
    return own == null ? glassFrame : own == '1';
  }

  /// 某页的视频壁纸文件名（相对 wallpapers 目录），空串表示不用。
  String bgVideoForPage(String? folderId) {
    if (folderId == null || folderId.isEmpty) return bgVideo;
    final String? own = pageBgVideos[folderId];
    return own ?? bgVideo;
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
    _wallpapers = Directory('${_dir.path}/wallpapers');
    _indexFile = File('${_dir.path}/index.json');
  }

  final String root;
  late final Directory _dir;
  late final Directory _panels;
  late final Directory _wallpapers;
  late final File _indexFile;

  /// 壁纸目录（供 UI 写入视频文件）。
  Directory get wallpapersDir => _wallpapers;

  static const String _kCurrent = 'currentId';
  static const String _kEntries = 'entries';
  static const String _kPageNav = 'pageNav';
  static const String _kCustomSkins = 'customSkins';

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

  /// 自定义皮肤列表（库顶层 customSkins[]，与 entries 正交）。
  List<PanelSkin> customSkins() {
    final Object? v = _readIndexRaw()[_kCustomSkins];
    final List<PanelSkin> result = <PanelSkin>[];
    if (v is List) {
      for (final dynamic e in v) {
        if (e is Map<String, dynamic>) {
          final PanelSkin s = PanelSkin.fromJson(e);
          if (s.id.startsWith('custom-')) result.add(s);
        }
      }
    }
    return result;
  }

  /// 新增或更新一套自定义皮肤（按 id 覆盖），写顶层字段保持 entries/pageNav 不变。
  void saveCustomSkin(PanelSkin skin) {
    if (!skin.id.startsWith('custom-')) return;
    final Map<String, dynamic> raw = _readIndexRaw();
    final List<dynamic> list =
        raw[_kCustomSkins] is List
            ? (raw[_kCustomSkins] as List<dynamic>)
            : <dynamic>[];
    final List<dynamic> next = <dynamic>[];
    bool replaced = false;
    for (final dynamic e in list) {
      if (e is Map<String, dynamic> && e['id'] == skin.id) {
        next.add(skin.toJson());
        replaced = true;
      } else {
        next.add(e);
      }
    }
    if (!replaced) next.add(skin.toJson());
    raw[_kCustomSkins] = next;
    _writeIndexRaw(raw);
  }

  /// 删除自定义皮肤。引用它的页/面板回退默认预设（skinById 已处理未知 id）。
  void deleteCustomSkin(String id) {
    final Map<String, dynamic> raw = _readIndexRaw();
    final Object? v = raw[_kCustomSkins];
    if (v is List) {
      raw[_kCustomSkins] =
          v
              .where(
                (dynamic e) => !(e is Map && e['id'] == id),
              )
              .toList();
    }
    _writeIndexRaw(raw);
  }

  /// 设浮起风格：folderId 为空设面板默认，否则只设这一页。
  void setFloatStyle(String id, String? folderId, FloatStyle style) {
    final List<LibraryEntry> list = entries();
    for (final LibraryEntry e in list) {
      if (e.id != id) continue;
      if (folderId == null || folderId.isEmpty) {
        e.floatStyle = style;
      } else {
        e.pageFloatStyles[folderId] = style.wire;
      }
      _save(list, currentId());
      return;
    }
  }

  /// 设动态背景：folderId 为空设面板默认，否则只设这一页。
  /// 设按钮外框开关：folderId 为空设面板默认，否则只设这一页。
  void setGlassFrame(String id, String? folderId, bool on) {
    final List<LibraryEntry> list = entries();
    for (final LibraryEntry e in list) {
      if (e.id != id) continue;
      if (folderId == null || folderId.isEmpty) {
        e.glassFrame = on;
      } else {
        e.pageGlassFrames[folderId] = on ? '1' : '0';
      }
      _save(list, currentId());
      return;
    }
  }

  /// 设视频壁纸：folderId 为空设面板默认，否则只设这一页。
  /// [fileName] 是 wallpapers 目录下的相对文件名，空串表示移除。
  /// 清掉该面板所有页级视频壁纸覆盖，让面板级 [bgVideo] 全局生效
  /// （2026-11-19 用户：「动态壁纸可用在全局」）。
  void clearPageBgVideos(String id) {
    final List<LibraryEntry> list = entries();
    for (final LibraryEntry e in list) {
      if (e.id != id) continue;
      if (e.pageBgVideos.isNotEmpty) {
        e.pageBgVideos.clear();
        _save(list, currentId());
      }
      return;
    }
  }

  /// 记录「软拟态自动切换」的原风格（wire）与范围（folderId，''=面板级）。
  void setAutoFloatPrev(String id, String prevWire, String scopeFolderId) {
    final List<LibraryEntry> list = entries();
    for (final LibraryEntry e in list) {
      if (e.id != id) continue;
      e.autoFloatPrev = prevWire;
      e.autoFloatScope = scopeFolderId;
      _save(list, currentId());
      return;
    }
  }

  /// 取出并清空自动切换记忆。返回 [原风格 wire, 范围 folderId]；
  /// 原风格为空串 = 没有待恢复的切换。
  List<String> takeAutoFloatPrev(String id) {
    final List<LibraryEntry> list = entries();
    for (final LibraryEntry e in list) {
      if (e.id != id) continue;
      final String prev = e.autoFloatPrev;
      final String scope = e.autoFloatScope;
      if (prev.isNotEmpty || scope.isNotEmpty) {
        e.autoFloatPrev = '';
        e.autoFloatScope = '';
        _save(list, currentId());
      }
      return <String>[prev, scope];
    }
    return const <String>['', ''];
  }

  /// 用户手动改浮起风格：清掉待恢复记忆（接管后不再自动恢复）。
  void clearAutoFloat(String id) {
    final List<LibraryEntry> list = entries();
    for (final LibraryEntry e in list) {
      if (e.id != id) continue;
      if (e.autoFloatPrev.isNotEmpty || e.autoFloatScope.isNotEmpty) {
        e.autoFloatPrev = '';
        e.autoFloatScope = '';
        _save(list, currentId());
      }
      return;
    }
  }

  void setBgVideo(String id, String? folderId, String fileName) {
    final List<LibraryEntry> list = entries();
    for (final LibraryEntry e in list) {
      if (e.id != id) continue;
      if (folderId == null || folderId.isEmpty) {
        e.bgVideo = fileName;
      } else {
        if (fileName.isEmpty) {
          e.pageBgVideos.remove(folderId);
        } else {
          e.pageBgVideos[folderId] = fileName;
        }
      }
      _save(list, currentId());
      return;
    }
  }

  /// 壁纸文件绝对路径；fileName 为空或文件不存在返回 null。
  File? wallpaperFile(String fileName) {
    if (fileName.isEmpty) return null;
    final File f = File('${_wallpapers.path}/$fileName');
    return f.existsSync() ? f : null;
  }

  void _save(List<LibraryEntry> list, String? current) {
    // 合并写：保留 index 里的其它字段（pageNav 等），否则设过翻页方式后
    // 任何一次 setCurrent/setSkin 都会把它冲掉。
    final Map<String, dynamic> raw = _readIndexRaw();
    raw[_kCurrent] = current;
    raw[_kEntries] = list.map((LibraryEntry e) => e.toJson()).toList();
    _writeIndexRaw(raw);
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

  /// 设置阴影浮空参数（面板级或页面级）。
  void setShadow(
    String id,
    String? folderId,
    bool on,
    int dist,
    int blur,
    int opacity, {
    int angle = 90,
  }) {
    final List<LibraryEntry> list = entries();
    for (final LibraryEntry e in list) {
      if (e.id != id) continue;
      final int a = normalizeAngle(angle.clamp(0, 359));
      final String val = '$on,$dist,$blur,$opacity,$a';
      if (folderId == null || folderId.isEmpty) {
        e.shadowOn = on;
        e.shadowDist = dist;
        e.shadowBlur = blur;
        e.shadowOpacity = opacity;
        e.shadowAngle = a;
        e.pageShadowStyles.removeWhere((String _, String __) => true);
      } else {
        e.pageShadowStyles[folderId] = val;
      }
      _save(list, currentId());
      return;
    }
  }

  /// 设置图标放缩 / 字号 / 文字颜色（面板级或页面级）。
  void setLook(
    String id,
    String? folderId,
    int scale,
    int size,
    String color,
  ) {
    final List<LibraryEntry> list = entries();
    for (final LibraryEntry e in list) {
      if (e.id != id) continue;
      final int s = scale.clamp(40, 150);
      final int sz = size.clamp(0, 20);
      if (folderId == null || folderId.isEmpty) {
        e.iconScale = s;
        e.labelSize = sz;
        e.labelColor = color;
        e.pageLookStyles.removeWhere((String _, String __) => true);
      } else {
        e.pageLookStyles[folderId] = '$s,$sz,$color';
      }
      _save(list, currentId());
      return;
    }
  }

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
      // 记录 zip 原始文件名（去扩展名）：管理卡标题用它，导了什么一眼可辨。
      zipName: zipPath
          .split(Platform.pathSeparator)
          .last
          .replaceAll(RegExp(r'\.zip$', caseSensitive: false), ''),
    );
    final List<LibraryEntry> list = entries();
    list.add(entry);
    final String cur = currentId() ?? id;
    _save(list, cur);
    return entry;
  }

  /// 从库里加载某面板（不重复解压）。目录缺失返回 null。
  ///
  /// 已删（隐藏）的页在这里过滤掉：zip 原样保留，只是加载时不出现。
  /// 页内的「长按移除键位」（[removedKeys]）也在这里剥离，同样不动 zip。
  MacroLoadedPanel? load(String id) {
    final Directory d = Directory('${_panels.path}/$id');
    if (!d.existsSync()) return null;
    try {
      final MacroLoadedPanel loaded = const MacroZipLoader().loadFromDir(d.path);
      final Set<String> hidden = hiddenPagesOf(id);
      final List<MacroPanel> visible =
          loaded.allPages
              .where((MacroPanel p) => !hidden.contains(p.folderId))
              .toList(growable: false);
      // 键级移除：长按 2 秒删掉的键从各页剥离。
      final List<MacroPanel> stripped = visible.map((MacroPanel p) {
        final Set<String> rm = removedKeysOf(id, p.folderId);
        if (rm.isEmpty) return p;
        final List<MacroWidget> keep =
            p.widgets.where((MacroWidget w) => !rm.contains(w.id)).toList();
        if (keep.length == p.widgets.length) return p;
        return MacroPanel(
          id: p.id,
          name: p.name,
          rows: p.rows,
          columns: p.columns,
          widgets: List<MacroWidget>.unmodifiable(keep),
          iconPaths: p.iconPaths,
          folderId: p.folderId,
          animatedIcons: p.animatedIcons,
        );
      }).toList(growable: false);
      // 兜底：万一全被隐藏（异常数据），别让面板整块消失。
      if (stripped.isEmpty) return loaded;
      return MacroLoadedPanel(
        panel: stripped.first,
        rootDir: loaded.rootDir,
        pages: stripped,
      );
    } catch (_) {
      return null;
    }
  }

  /// 某面板被隐藏的页（folderId 集合）。
  Set<String> hiddenPagesOf(String id) {
    for (final LibraryEntry e in entries()) {
      if (e.id == id) return e.hiddenPages.toSet();
    }
    return const <String>{};
  }

  /// 某页被本机移除的键位（widgetId 集合）。
  Set<String> removedKeysOf(String id, String folderId) {
    for (final LibraryEntry e in entries()) {
      if (e.id == id) return (e.removedKeys[folderId] ?? const <String>[]).toSet();
    }
    return const <String>{};
  }

  /// 移除一个键位（长按 2 秒自动删除的落盘动作）。zip 不动，本地记名单。
  void removeKey(String id, String folderId, String widgetId) {
    if (folderId.isEmpty || widgetId.isEmpty) return;
    final List<LibraryEntry> list = entries();
    for (final LibraryEntry e in list) {
      if (e.id != id) continue;
      final List<String> list4page =
          e.removedKeys.putIfAbsent(folderId, () => <String>[]);
      if (!list4page.contains(widgetId)) list4page.add(widgetId);
      _save(list, currentId());
      break;
    }
  }

  /// 隐藏一页（本地行为，不改 zip）。返回隐藏后剩下的页数。
  int hidePage(String id, String folderId) {
    int remain = 0;
    final List<LibraryEntry> list = entries();
    for (final LibraryEntry e in list) {
      if (e.id != id) continue;
      if (folderId.isNotEmpty && !e.hiddenPages.contains(folderId)) {
        e.hiddenPages.add(folderId);
      }
      _save(list, currentId());
      remain = load(id)?.pageCount ?? 0;
      break;
    }
    return remain;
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

  /// 设「某面板的某一页」皮肤（folderId 为空时退化成整面板默认）。
  void setPageSkin(String id, String? folderId, String skinId) {
    final List<LibraryEntry> list = entries();
    bool changed = false;
    for (final LibraryEntry e in list) {
      if (e.id != id) continue;
      if (folderId == null || folderId.isEmpty) {
        e.skinId = skinId;
      } else {
        e.pageSkins[folderId] = skinId;
      }
      changed = true;
      break;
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
