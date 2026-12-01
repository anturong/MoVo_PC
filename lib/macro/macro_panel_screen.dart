import 'dart:async';
import 'dart:io';
import 'dart:ui' show ImageFilter;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import '../bt/key_sound.dart';
import '../services/app_log.dart';
import '../services/orientation.dart';
import '../screens/home_screen.dart' show hostCategorySheetOpener, hostConnectOpener;
import '../services/pad_bridge.dart';
import '../services/screen_awake.dart';
import 'animated_webp.dart';
import 'glass_surface.dart';
import 'icon_alpha.dart';
import 'macro_library.dart';
import 'macro_manifest.dart';
import 'macro_page_nav.dart';
import 'macro_visual.dart';
import 'panel_skin.dart';
import 'macro_zip_loader.dart';
import 'video_wallpaper.dart';

/// MacroDeck 面板的按键震动开关（与 KeySound 同款静态单例，跨页面重建保持）。
/// 标头震动 chip 切这里；_onTap 发键后据此决定是否强震。
class MacroHaptics {
  static bool vibration = true;

  static const MethodChannel _channel = MethodChannel('movo/haptics');

  /// 强震：直接驱动原生 Vibrator（满幅度、默认 80ms），比系统 mediumImpact 明显得多。
  /// fire-and-forget，不阻塞发键；插件缺失时回退到系统 heavyImpact。
  static void strong() {
    _channel
        .invokeMethod<void>('strong', <String, Object>{'ms': 80})
        .catchError((Object _) {
      HapticFeedback.heavyImpact();
    });
  }
}

/// 软件 C：MacroDeck 便携包面板页。
///
/// 与软件 A（语音到 PC）/ 软件 B（电视蓝牙键盘）并列，独立页面、独立生命周期。
/// 不占蓝牙 HID 注册、不碰 WS 单例连接——发键通过 [onKey] 回调交给主页现有通道。
///
/// 职责边界：解析出的 flows 只做两种翻译——
///  `press-key` → WS `key` 消息；`launch-application` → WS `launch` 消息。
/// 不执行 MacroDeck 插件、不解释其它 blockType（降级为提示）。
class MacroPanelScreen extends StatefulWidget {
  /// 发键回调：(键名, 修饰键列表)。由主页注入，接到现有 WS 的 `key` 消息。
  final Future<void> Function(String key, List<String> mods)? onKey;

  /// 启动程序回调：(路径, 参数, 是否管理员)。由主页注入，发 WS `launch` 消息。
  final Future<void> Function(String path, String args, bool admin)? onLaunch;

  const MacroPanelScreen({super.key, this.onKey, this.onLaunch});

  @override
  State<MacroPanelScreen> createState() => _MacroPanelScreenState();
}

class _MacroPanelScreenState extends State<MacroPanelScreen>
    with WidgetsBindingObserver {
  MacroLoadedPanel? _loaded;
  LibraryEntry? _entry;
  MacroLibrary? _library;
  String? _error;
  bool _loading = false;
  final Map<String, int> _stateIndex = <String, int>{}; // widgetId -> 当前态序号
  int _pageIndex = 0; // 多页面板（profile 多个 folders）当前页，0 起
  final PageController _pageCtrl = PageController();
  // 图标蒙板开关（每页独立，folderId -> bool）；默认开启。切包时清空。
  final Map<String, bool> _iconMask = <String, bool>{};

  bool _maskForPage(String? folderId) {
    if (folderId == null || folderId.isEmpty) return _iconMask[''] ?? true;
    return _iconMask[folderId] ?? true;
  }

  static const Color _bg = Color(0xFF0B1017);
  static const Color _accent = Color(0xFF4ECCA3);
  static const Color _ink = Color(0xFFE6EBF0);
  static const Color _ok = Color(0xFF4CAF50);
  static const Color _warn = Color(0xFFFFB74D);

  /// 顶栏 chip 底色：跟着当前皮肤走（同族压深一档），不再写死 #222C36。
  /// 压深是为了白字可读；色相仍与皮肤一致，不会出现「深藏青胶囊压在
  /// 莫兰迪灰蓝顶栏上」的撞色（用户 2026-11-19：上排开关没有色彩）。
  Color get _chipBgColor =>
      Color.lerp(_skin.background, Colors.black, 0.58)!;

  /// 顶栏 chip 装饰：**不管键区是哪种浮起风格都做软拟态凸起**。
  ///
  /// 用户 2026-11-19 两次指出「上排黑色开关没有加入软拟态效果及色彩」，
  /// 这里指的是 MacroDeck 面板自己的顶栏（外边的界面不动）。顶栏是不透明
  /// 静态层、不属于键区动效，所以给它独立的一套：皮肤同族底色（压深档，
  /// 保白字可读）+ 左上提亮 / 右下压暗的 45° 渐变 + 亮影暗影 + 亮边。
  /// 圆形 chip（声音/震动）用径向渐变，凸起感一致。
  BoxDecoration _chipDecoration(
    double s, {
    bool active = false,
    bool circle = false,
    double radius = 8,
  }) {
    final Color bg = _chipBgColor;
    final BorderRadius br = BorderRadius.circular(radius * s);
    final Color hi = Color.lerp(bg, Colors.white, 0.18)!;
    final Color lo = Color.lerp(bg, Colors.black, 0.24)!;
    return BoxDecoration(
      gradient: circle
          ? RadialGradient(
              center: const Alignment(-0.45, -0.45),
              colors: <Color>[Color.lerp(bg, Colors.white, 0.24)!, bg, lo],
              stops: const <double>[0.0, 0.55, 1.0],
            )
          : LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: <Color>[hi, bg, lo],
              stops: const <double>[0.0, 0.52, 1.0],
            ),
      shape: circle ? BoxShape.circle : BoxShape.rectangle,
      borderRadius: circle ? null : br,
      border: circle
          ? null
          : Border.all(
              color: active
                  ? _accent
                  : Colors.white.withValues(alpha: 0.18),
              width: (active ? 1.0 : 0.9) * s,
            ),
      boxShadow: <BoxShadow>[
        BoxShadow(
          color: Color.lerp(bg, Colors.white, 0.36)!
              .withValues(alpha: 0.50),
          offset: Offset(-2 * s, -2 * s),
          blurRadius: 6 * s,
        ),
        BoxShadow(
          color: Colors.black.withValues(alpha: 0.42),
          offset: Offset(2 * s, 2 * s),
          blurRadius: 7 * s,
        ),
      ],
    );
  }

  /// 当前生效皮肤（默认墨绿）。底色/按下特效从 [PanelSkin] 取。
  /// 当前页的 folderId（多页按页码取；未加载为 null）。
  String? get _currentFolderId {
    final MacroLoadedPanel? l = _loaded;
    if (l == null || l.allPages.isEmpty) return null;
    final int i = _pageIndex.clamp(0, l.allPages.length - 1);
    return l.allPages[i].folderId;
  }

  /// 皮肤编辑草稿：抽屉打开期间编辑器实时回传的皮肤（未保存）。
  /// 存在时面板整体（顶栏/侧栏/键帽配色）即时换装，关抽屉即还原。
  PanelSkin? _draftSkin;

  /// 皮肤按「当前这一页」取：本页单独设过用它，否则回退面板默认。
  /// 含自定义皮肤（库顶层 customSkins）；编辑草稿优先于一切。
  PanelSkin get _skin {
    if (_draftSkin != null) return _draftSkin!;
    final LibraryEntry? e = _entry;
    if (e == null) return kPanelSkins.first;
    final List<PanelSkin> customs = _library?.customSkins() ?? const <PanelSkin>[];
    return e.skinForPageWithCustom(_currentFolderId, customs);
  }

  /// 当前页浮起风格（每页独立，回退面板默认）。
  FloatStyle get _floatStyle =>
      _entry?.floatStyleForPage(_currentFolderId) ?? FloatStyle.off;

  /// 当前页按钮外框开关（默认关：只让图标自身的边框显示）。
  bool get _glassFrame =>
      _entry?.glassFrameForPage(_currentFolderId) ?? false;

  /// 当前页阴影参数 [on, dist, blur, opacity, angle]。
  /// 解析交给 macro_visual.parseShadowSpec（纯函数，单测覆盖旧四段兼容）。
  List<double> _shadowForPage(String? folderId) {
    final ShadowSpec s =
        parseShadowSpec(_entry?.shadowForPage(folderId) ?? 'true,3,7,35,90');
    return <double>[s.on ? 1 : 0, s.dist, s.blur, s.opacity, s.angle.toDouble()];
  }

  /// 当前页的图标放缩 / 字号 / 文字颜色（每页独立，未设过回退面板默认）。
  _Look get _look => _Look.parse(_entry?.lookForPage(_currentFolderId) ?? '');

  /// 当前页图标放缩上限（%，按格子尺寸算出，见 iconScaleCapPct）。
  /// 在网格 build 里刷新，设置抽屉打开时读它给滑杆封顶。
  int _iconCapPct = 150;

  /// 当前页视频壁纸文件（每页独立）。
  File? get _wallpaperFile {
    final MacroLibrary? lib = _library;
    final LibraryEntry? e = _entry;
    if (lib == null || e == null) return null;
    return lib.wallpaperFile(e.bgVideoForPage(_currentFolderId));
  }

  /// WS/PC 连接状态（主页把通道 attach 到 PadBridge，这里只读）。
  bool get _connected => PadBridge.I.connected;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // 复用键盘页的方向接管位：面板页同样全屏横屏，防止主页竖屏请求抢方向。
    // 必须和键盘页一样「同步一次 + 首帧后再补一次」：只发一次时，晚到的竖屏
    // 请求会把横屏抢走，视口停在 1080×2412（竖屏）却渲染横屏网格——键位被
    // 拉成长条、图标挤到左下，正是 2026-11-18 反馈的「屏幕转动了」。
    _lockLandscape();
    // 沉浸式全屏：隐藏状态栏/手势条，让矮标头顶到屏幕最上（和蓝牙键盘页一致）。
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    // 面板当前台遥控器用，不能熄屏：熄屏会把 WSS 连接挂起（用户实测断连）。
    ScreenAwake.keepOn(true);
    _initLibrary();
  }

  /// 横屏双层兜底（照 bt_keyboard_screen._lockLandscape）：
  /// 1. 同步置「键盘页接管方向」位，置位期间所有 [lockPortraitOnly] 被忽略；
  /// 2. 首帧后（此时被 push 覆盖页的 dispose 一定已跑完）再补发一次横屏请求，
  ///    把可能已经按竖屏完成的第一次 relayout 硬掰回来。
  void _lockLandscape() {
    lockLandscapeKeyboard();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      lockLandscapeKeyboard();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 从后台/最近任务回来时，系统可能已把方向交还成竖屏；回前台补一次横屏。
    if (state == AppLifecycleState.resumed && mounted) _lockLandscape();
  }

  /// 建库并自动加载当前面板——解决"每次重装/重进都要重新选 zip"。
  Future<void> _initLibrary() async {
    try {
      final Directory support = await getApplicationSupportDirectory();
      final MacroLibrary lib = MacroLibrary(support.path);
      final LibraryEntry? cur = lib.currentEntry();
      final MacroLoadedPanel? loaded = lib.loadCurrent();
      final String nav = lib.pageNav();
      if (nav.isNotEmpty) MacroPageNav.mode = MacroPageNav.normalize(nav);
      if (!mounted) return;
      setState(() {
        _library = lib;
        _entry = cur;
        _loaded = loaded;
        _pageIndex = 0;
      });
      _resetPageView();
    } catch (_) {
      // 库初始化失败不阻塞页面，仍可手动导入。
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    // 退出面板即放开持屏，别影响其它页面/耗电。
    ScreenAwake.keepOn(false);
    _pageCtrl.dispose();
    // 退出恢复系统栏，别影响主页/其它页。
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    unlockKeyboardOrientation();
    super.dispose();
  }

  /// 从文件选择器导入 zip → 进库 → 自动设为当前。
  Future<void> _pickAndImport() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final FilePickerResult? result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: <String>['zip'],
        withData: false,
      );
      final String? path = result?.files.single.path;
      if (path == null) {
        if (mounted) setState(() => _loading = false);
        return;
      }
      final MacroLibrary lib =
          _library ??
          MacroLibrary((await getApplicationSupportDirectory()).path);
      final LibraryEntry entry = lib.importZip(path);
      lib.setCurrent(entry.id);
      final MacroLoadedPanel? loaded = lib.load(entry.id);
      if (!mounted) return;
      setState(() {
        _library = lib;
        _entry = entry;
        _loaded = loaded;
        _stateIndex.clear();
        _pageIndex = 0;
        _loading = false;
      });
      _resetPageView();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString().replaceFirst('MacroManifestException: ', '');
        _loading = false;
      });
    }
  }

  /// 顶栏「设置」：合并弹层（2026-11-18 用户指令：设置与切换合并）——
  /// ① 切换面板 ② 面板皮肤 ③ 显示效果，全宽、上下滚动。
  /// 结果：LibraryEntry = 切换了面板；PanelSkin = 新建/编辑的自定义皮肤需应用。
  Future<void> _openSettingsSheet() async {
    final MacroLibrary? lib = _library;
    final LibraryEntry? entry = _entry;
    if (lib == null) return;
    if (entry == null || _loading) {
      _toast('先导入一个面板再调显示');
      return;
    }
    final List<LibraryEntry> all = lib.entries();
    final String? folderId = _currentFolderId;
    final bool perPage = (_loaded?.pageCount ?? 1) > 1 && folderId != null;
    final dynamic result = await showGeneralDialog<dynamic>(
      context: context,
      barrierDismissible: true,
      barrierLabel: '设置',
      barrierColor: Colors.black54,
      // 左侧滑出抽屉（用户指定「左边，侧边弹出」）：垂直全高，右侧圆角。
      // 必须包一层 Material：showGeneralDialog 的 pageBuilder 不会自动给 Material，
      // 缺少它时 Text 会落到 MaterialApp 的兜底样式 _errorTextStyle
      // （红字 + 双下划线 + 纯黄 decorationColor），InkWell 也没有水波宿主。
      pageBuilder: (BuildContext ctx, _, __) => Align(
        alignment: Alignment.centerLeft,
        child: Material(
          type: MaterialType.transparency,
          child: _SettingsSheet(
        entries: all,
        currentPanelId: entry.id,
        currentSkinId: entry.skinIdForPage(folderId),
        library: lib,
        floatStyle: _floatStyle,
        iconMasked: _maskForPage(folderId),
        glassFrame: _glassFrame,
        hasWallpaper: _wallpaperFile != null,
        perPage: perPage,
        onSkin: (PanelSkin skin) {
          lib.setPageSkin(entry.id, perPage ? folderId : null, skin.id);
          setState(() => _entry = lib.currentEntry());
          _toast('已换肤：${skin.name}');
        },
        onFloat: (FloatStyle st) {
          lib.setFloatStyle(entry.id, perPage ? folderId : null, st);
          // 手动接管浮起风格：清掉壁纸自动切换的待恢复记忆。
          lib.clearAutoFloat(entry.id);
          setState(() => _entry = lib.currentEntry());
          _toast('浮起：${st.label}');
        },
        onMask: (bool on) {
          setState(() => _iconMask[folderId ?? ''] = on);
        },
        onGlassFrame: (bool on) {
          lib.setGlassFrame(entry.id, perPage ? folderId : null, on);
          setState(() => _entry = lib.currentEntry());
        },
        onPickWallpaper: _pickWallpaper,
        onClearWallpaper: _clearWallpaper,
        onPreviewSkin: (PanelSkin? d) => setState(() => _draftSkin = d),
        shadow: _shadowForPage(folderId),
        onShadow: (bool on, int dist, int blur, int opacity, int angle) {
          lib.setShadow(
            entry.id,
            perPage ? folderId : null,
            on,
            dist,
            blur,
            opacity,
            angle: angle,
          );
          setState(() => _entry = lib.currentEntry());
        },
        iconScale: _look.scale,
        labelSizePx: _look.size,
        labelColor: _look.color,
        iconScaleMax: _iconCapPct,
        onLook: (int scale, int size, String color) {
          lib.setLook(entry.id, perPage ? folderId : null, scale, size, color);
          setState(() => _entry = lib.currentEntry());
        },
        onSwitchPanel: (LibraryEntry e) {
          lib.setCurrent(e.id);
          final MacroLoadedPanel? loaded = lib.load(e.id);
          setState(() {
            _entry = lib.currentEntry();
            _loaded = loaded;
            _stateIndex.clear();
            _pageIndex = 0;
          });
          _resetPageView();
          _toast('已切换：${e.displayTitle}');
        },
        onDeletePanel: (LibraryEntry e) {
          _toast('已移除：${e.displayTitle}');
        },
        onImportZip: () => _importZipFlow(),
          onPageNav: (String m) {
            lib.setPageNav(m);
            setState(() {}); // _withPageNav 读 MacroPageNav.mode，随本页重建生效
            _toast('页面导航：${MacroPageNav.labelOf(m)}');
          },
        ),
        ),
      ),
      transitionBuilder: (_, Animation<double> anim, __, Widget child) =>
          SlideTransition(
        position: Tween<Offset>(begin: const Offset(-1, 0), end: Offset.zero)
            .animate(CurvedAnimation(parent: anim, curve: Curves.easeOutCubic)),
        child: child,
      ),
    );
    // 关抽屉：丢弃未保存的编辑草稿，回到已保存的皮肤（草稿只在编辑时可见）。
    if (mounted) setState(() => _draftSkin = null);
    if (!mounted) return;
    if (result is LibraryEntry && result.id != entry.id) {
      lib.setCurrent(result.id);
      final MacroLoadedPanel? loaded = lib.load(result.id);
      setState(() {
        _entry = lib.currentEntry();
        _loaded = loaded;
        _stateIndex.clear();
        _pageIndex = 0;
      });
      _resetPageView();
      _toast('已切换：${result.name}');
    } else if (result is PanelSkin) {
      lib.setPageSkin(entry.id, perPage ? folderId : null, result.id);
      setState(() => _entry = lib.currentEntry());
      _toast('已换肤：${result.name}');
    }
  }

  /// 选择视频壁纸：从系统文件选择器挑 MP4/WebM，复制到 App 私有 wallpapers/
  /// 目录，设为当前页（或整面板）壁纸。原文件不移动。
  Future<void> _pickWallpaper() async {
    final MacroLibrary? lib = _library;
    final LibraryEntry? entry = _entry;
    if (lib == null || entry == null) return;
    try {
      // 内置选择面板（2026-11-19 用户：「选择时应当自动过滤出支持的格式。
      // 现在进入选择没有返回？」）：查系统媒体库只列视频文件，自带 ✕ 返回。
      // 媒体库拿不到（权限拒/查询失败）时回退系统选择器。
      String? picked;
      final List<Map<String, dynamic>> videos = await _listDeviceVideos();
      if (!mounted) return;
      if (videos.isNotEmpty) {
        picked = await showGeneralDialog<String>(
          context: context,
          barrierDismissible: true,
          barrierLabel: '选择视频',
          pageBuilder: (BuildContext ctx, _, __) => Center(
            child: Material(
              type: MaterialType.transparency,
              child: _VideoChooser(videos: videos),
            ),
          ),
        );
      } else {
        // 回退：系统原生「视频」类型（MIME video/*）。
        final FilePickerResult? res = await FilePicker.platform.pickFiles(
          type: FileType.video,
        );
        picked = (res == null || res.files.isEmpty) ? null : res.files.first.path;
      }
      if (!mounted || picked == null || picked.isEmpty) return;
      final String src = picked;
      final String ext0 = src.split('.').last.toLowerCase();
      final String ext = <String>['mp4', 'webm', 'mov', 'mkv'].contains(ext0)
          ? ext0
          : 'mp4';
      final String name = 'wp_${DateTime.now().microsecondsSinceEpoch}.$ext';
      if (!lib.wallpapersDir.existsSync()) {
        lib.wallpapersDir.createSync(recursive: true);
      }
      final String dest = '${lib.wallpapersDir.path}/$name';
      await File(src).copy(dest);
      // 全局应用（2026-11-19 用户：「动态壁纸可用在全局」）：写面板级并清
      // 各页覆盖，所有页统一用这一张。
      lib.setBgVideo(entry.id, null, name);
      lib.clearPageBgVideos(entry.id);
      // 软拟态自动切换：软拟态会压掉视频（互斥），自动切到玻璃透底并记下
      // 原风格；移除壁纸时由 _clearWallpaper 恢复。优先页级覆盖，其次面板级。
      if (_floatStyle == FloatStyle.soft) {
        final String? folderId = _currentFolderId;
        final bool pageOwn =
            folderId != null &&
            lib.currentEntry()?.pageFloatStyles[folderId] != null;
        lib.setAutoFloatPrev(
          entry.id,
          FloatStyle.soft.wire,
          pageOwn ? folderId : '',
        );
        lib.setFloatStyle(entry.id, pageOwn ? folderId : null, FloatStyle.glass);
      }
      setState(() => _entry = lib.currentEntry());
      _toast('壁纸已设置（全局）：${src.split('/').last}');
    } catch (e) {
      _toast('壁纸设置失败：$e');
    }
  }

  /// movo/media 原生通道：申请媒体读取权限并列出系统媒体库全部视频。
  /// 失败/被拒返回空列表（调用方回退系统选择器）。
  Future<List<Map<String, dynamic>>> _listDeviceVideos() async {
    try {
      const MethodChannel ch = MethodChannel('movo/media');
      final bool ok =
          await ch.invokeMethod<bool>('requestVideoPerm') ?? false;
      if (!ok) return const <Map<String, dynamic>>[];
      final List<dynamic> raw =
          await ch.invokeMethod<List<dynamic>>('listVideos') ??
              const <dynamic>[];
      return raw
          .whereType<Map>()
          .map((Map m) => Map<String, dynamic>.from(m))
          .toList();
    } catch (_) {
      return const <Map<String, dynamic>>[];
    }
  }

  /// 列出设备上的 zip 文件（导入 zip 的内置选择数据源）。
  /// zip 是非媒体文件：A13+ 需要「所有文件访问」——首次空列表时跳授权页，
  /// 用户回来后自动重查一次；仍空则由调用方回退系统选择器。
  Future<List<Map<String, dynamic>>> _listDeviceZips() async {
    try {
      const MethodChannel ch = MethodChannel('movo/media');
      List<dynamic> raw = <dynamic>[];
      final bool mediaOk =
          await ch.invokeMethod<bool>('requestVideoPerm') ?? false;
      AppLog.log('D', 'Media', 'listDeviceZips requestVideoPerm=$mediaOk');
      if (mediaOk) {
        raw = await ch.invokeMethod<List<dynamic>>('listZips') ?? <dynamic>[];
      }
      AppLog.log('D', 'Media', 'listDeviceZips 首轮 listZips=${raw.length}');
      if (raw.isEmpty) {
        final bool granted =
            await ch.invokeMethod<bool>('requestAllFiles') ?? false;
        AppLog.log('D', 'Media', 'listDeviceZips requestAllFiles=$granted');
        // 2142：不再因权限 API 返回 false 就放弃重查——原生侧 listZips 已不依赖
        // 权限门，这里无条件再查一次，避免 ROM 误报把功能自断。
        raw = await ch.invokeMethod<List<dynamic>>('listZips') ?? <dynamic>[];
        AppLog.log('D', 'Media', 'listDeviceZips 重查 listZips=${raw.length}');
      }
      return raw
          .whereType<Map>()
          .map((Map m) => Map<String, dynamic>.from(m))
          .toList();
    } catch (e) {
      AppLog.error('Media', e);
      return const <Map<String, dynamic>>[];
    }
  }

  /// 清除当前页视频壁纸。
  void _clearWallpaper() {
    final MacroLibrary? lib = _library;
    final LibraryEntry? entry = _entry;
    if (lib == null || entry == null) return;
    lib.setBgVideo(entry.id, null, '');
    lib.clearPageBgVideos(entry.id);
    // 恢复设壁纸时的自动切换：原风格 + 原范围（页级或面板级）。
    final List<String> prev = lib.takeAutoFloatPrev(entry.id);
    if (prev[0].isNotEmpty) {
      final String? scope = prev[1].isEmpty ? null : prev[1];
      lib.setFloatStyle(entry.id, scope, FloatStyle.fromString(prev[0]));
    }
    setState(() => _entry = lib.currentEntry());
    _toast(prev[0].isNotEmpty
        ? '已清除壁纸，浮起风格恢复为${FloatStyle.fromString(prev[0]).label}'
        : '已清除壁纸');
  }

  /// 抽屉「导入 zip」：系统选择器挑 zip → 入库 → 重载当前。
  Future<void> _importZipFlow() async {
    final MacroLibrary? lib = _library;
    if (lib == null || !mounted) return;
    try {
      // 内置 zip 选择（2026-11-19 用户：「导入 zip 也是同理，原来的太差了」）：
      // 媒体库列 zip 文件 + 原生搬运（分区存储下 Dart 直接读会被拒）。
      // 拿不到列表或搬运失败时回退系统选择器。
      String? picked;
      final List<Map<String, dynamic>> zips = await _listDeviceZips();
      AppLog.log('I', 'Import', '导入 zip：内置列表返回 ${zips.length} 个');
      if (!mounted) return;
      if (zips.isNotEmpty) {
        final String? chosen = await showGeneralDialog<String>(
          context: context,
          barrierDismissible: true,
          barrierLabel: '选择 zip',
          pageBuilder: (BuildContext ctx, _, __) => Center(
            child: Material(
              type: MaterialType.transparency,
              child: _ZipChooser(zips: zips),
            ),
          ),
        );
        if (!mounted) return;
        if (chosen == null) {
          // 用户主动点 ✕ / 点背景取消 ≠ 内置列表不可用。直接结束本次导入，
          // 绝不能回退系统选择器（2026-11-20 真机报「取消后出了系统面板」）。
          AppLog.log('I', 'Import', '用户在内置 zip 面板取消，结束导入，不回退系统选择器');
          return;
        }
        picked = chosen;
        final String? staged = await const MethodChannel('movo/media')
            .invokeMethod<String>('stageZip', <String, dynamic>{'path': picked});
        if (!mounted) return;
        if (staged == null) {
          AppLog.log('W', 'Import', 'stageZip 失败，回退系统选择器 picked=$picked');
          _toast('该文件受系统保护，请改用系统选择器导入');
          picked = null;
        } else {
          AppLog.log('I', 'Import', 'stageZip 成功 -> $staged');
          picked = staged; // cache 里保留原文件名，zipName 展示不受影响
        }
      }
      if (picked == null || picked.isEmpty) {
        AppLog.log('I', 'Import', '走系统文件选择器');
        final FilePickerResult? res = await FilePicker.platform.pickFiles(
          type: FileType.custom,
          allowedExtensions: <String>['zip'],
        );
        if (res == null || res.files.isEmpty || !mounted) return;
        picked = res.files.single.path;
        if (picked == null || picked.isEmpty) return;
      }
      final LibraryEntry entry = lib.importZip(picked);
      // 导入即设为当前（否则 importZip 只登记、current 仍是旧包：抽屉里点完
      // 面板变了，一重启又退回上一个包——2026-11-18 真机实测）。
      lib.setCurrent(entry.id);
      final MacroLoadedPanel? loaded = lib.load(entry.id);
      if (!mounted) return;
      setState(() {
        _entry = lib.currentEntry();
        _loaded = loaded;
        _stateIndex.clear();
        _pageIndex = 0;
      });
      _resetPageView();
      _toast('已导入：${entry.displayTitle}');
      // 抽屉里的卡片列表是打开时拍的快照，导入后不会自己长出新卡；
      // 关掉抽屉让用户直接看到刚导入的面板（本方法仅由抽屉的导入按钮调用）。
      if (mounted) Navigator.of(context).maybePop();
    } catch (e) {
      _toast('导入失败：$e');
    }
  }

  /// 换面板/重新导入后把 PageView 拉回第 0 页，别停在上一份包的页码上。
  void _resetPageView() {
    if (!_pageCtrl.hasClients) return;
    _pageCtrl.jumpToPage(0);
  }

  /// 删页（二次确认）：只删当前这一页，其余页保留；单页面板整个移除。
  Future<void> _confirmDeletePage() async {
    final MacroLoadedPanel? l = _loaded;
    final LibraryEntry? entry = _entry;
    final MacroLibrary? lib = _library;
    if (l == null || entry == null || lib == null) return;
    final List<MacroPanel> pages = l.allPages;
    if (pages.isEmpty) return;
    final int idx = _pageIndex.clamp(0, pages.length - 1);
    final MacroPanel page = pages[idx];
    final bool only = pages.length <= 1;

    final bool? ok = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (BuildContext ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1A232C),
        title: Text(
          only ? '删除这个面板？' : '删除这一页？',
          style: const TextStyle(color: Colors.white, fontSize: 17),
        ),
        content: Text(
          only
              ? '「${page.name}」是这个面板唯一的一页（${page.widgets.length} 键）。\n'
                    '删除后整个面板会从面板库移除，需要重新导入 zip 才能恢复。'
              : '将删除第 ${idx + 1} 页「${page.name}」（${page.widgets.length} 键）。\n'
                    '其余 ${pages.length - 1} 页保留；只在本机隐藏，原 zip 不会被改动。',
          style: const TextStyle(color: Colors.white70, fontSize: 13.5, height: 1.5),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消', style: TextStyle(color: Colors.white60)),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFFB3261E),
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(only ? '删除面板' : '删除本页'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;

    if (only) {
      // 唯一一页：整个面板出库，然后加载剩下的面板（没有就回空态）。
      lib.remove(entry.id);
      final MacroLoadedPanel? next = lib.loadCurrent();
      setState(() {
        _entry = lib.currentEntry();
        _loaded = next;
        _stateIndex.clear();
        _pageIndex = 0;
      });
      _resetPageView();
      _toast('已删除面板：${entry.displayTitle}');
    } else {
      final int remain = lib.hidePage(entry.id, page.folderId);
      final MacroLoadedPanel? next = lib.loadCurrent();
      setState(() {
        _loaded = next;
        _stateIndex.clear();
        _pageIndex = idx.clamp(0, remain <= 0 ? 0 : remain - 1);
      });
      if (_pageCtrl.hasClients && remain > 1) {
        _pageCtrl.jumpToPage(_pageIndex);
      }
      _toast('已删除第 ${idx + 1} 页「${page.name}」');
    }
    KeySound.tap();
    if (MacroHaptics.vibration) MacroHaptics.strong();
  }

  /// 跳到指定页（划动 / 边缘菜单 / 页面弹层共用）。
  /// 不弹提示条——页码在标头已经看得到，提示条会压住最下一行键。
  void _goPage(int index) {
    final MacroLoadedPanel? l = _loaded;
    if (l == null || l.pageCount < 2) return;
    final int target = index.clamp(0, l.pageCount - 1);
    if (target == _pageIndex) return;
    setState(() {
      _pageIndex = target;
      _stateIndex.clear(); // 换页后多态键状态按新页重建
    });
    if (_pageCtrl.hasClients) {
      _pageCtrl.animateToPage(
        target,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOut,
      );
    }
    KeySound.tap();
  }

  /// 顶栏喇叭：按键音开关（与蓝牙页共用 KeySound 单例）。
  void _toggleSound() {
    setState(() => KeySound.enabled = !KeySound.enabled);
    if (KeySound.enabled) KeySound.tap();
    _toast('按键音：${KeySound.packLabel}${KeySound.enabled ? '' : ' · 关'}');
  }

  /// 顶栏震动：按键震动开关（MacroHaptics 单例，跨重建保持）。
  void _toggleVibration() {
    setState(() => MacroHaptics.vibration = !MacroHaptics.vibration);
    if (MacroHaptics.vibration) MacroHaptics.strong();
    _toast('按键震动：${MacroHaptics.vibration ? '开' : '关'}');
  }

  /// 长按 2 秒移除键位：本地记名单（zip 不动），本页立即少这一键。
  /// 无效键（如目标页被隐藏的「返回」跳页键）就用这个手势清掉。
  void _removeKey(String? folderId, MacroWidget w) {
    final MacroLibrary? lib = _library;
    final LibraryEntry? entry = _entry;
    if (lib == null || entry == null) return;
    lib.removeKey(entry.id, folderId ?? '', w.id);
    setState(() {
      _entry = lib.currentEntry();
      _loaded = lib.load(entry.id);
    });
    if (MacroHaptics.vibration) MacroHaptics.strong();
    _toast('已移除：${w.label.isEmpty ? '该键位' : w.label}');
  }

  /// 按钮点击：短按动作 → key 消息；多态按钮同时推进状态。
  Future<void> _onTap(MacroWidget w) async {
    final MacroAction? a = w.shortPressAction;
    if (a != null) {
      if (a.isPressKey && a.key.isNotEmpty) {
        final int times =
            a.repeat < 1
                ? 1
                : a.repeat > 20
                ? 20
                : a.repeat;
        for (int i = 0; i < times; i++) {
          await widget.onKey?.call(a.pcKey, a.pcMods);
        }
        // 按键音：复用蓝牙页 KeySound（与蓝牙页共用开关/音色）。
        KeySound.tap();
        // 按键震动：受标头震动 chip 控制，开则原生强震一下（80ms 满幅）。
        if (MacroHaptics.vibration) MacroHaptics.strong();
      } else if (a.isLaunch) {
        // 桌面快捷启动：把 MacroDeck 里存的本机路径发给 PC，由 PC 端 Popen 拉起。
        await widget.onLaunch?.call(a.launchPath, a.launchArgs, a.launchAdmin);
        KeySound.tap();
        if (MacroHaptics.vibration) MacroHaptics.strong();
        _toast('叫 PC 启动：${_exeName(a.launchPath)}');
      } else if (a.isFolderJump) {
        // 「切换文件夹」：分组包的第 1 页就是这种菜单键，只在面板内跳页，不发给 PC。
        final List<MacroPanel> pages = _loaded?.allPages ?? const <MacroPanel>[];
        final int idx = pages.indexWhere(
          (MacroPanel p) => p.folderId == a.folderId,
        );
        if (idx >= 0) {
          KeySound.tap();
          if (MacroHaptics.vibration) MacroHaptics.strong();
          _goPage(idx);
        } else {
          _toast('这一页不在当前面板里');
        }
      } else if (a.isUnknown) {
        _toast('该按钮动作暂不支持：${a.blockType}');
      }
    }
    // 多态按钮：每次短按推进一个状态（关→慢→中→快→关）。
    if (w.stateMode && w.states.length > 1) {
      setState(() {
        final int cur = _stateIndex[w.id] ?? 0;
        _stateIndex[w.id] = (cur + 1) % w.states.length;
      });
    }
  }

  /// 取路径里最后一段当显示名（`...\chrome.exe` → `chrome.exe`；URI 直接回原串）。
  String _exeName(String path) {
    final String p = path.trim();
    if (p.contains('://')) return p;
    final int i = p.lastIndexOf(RegExp(r'[\\/]'));
    return i >= 0 && i < p.length - 1 ? p.substring(i + 1) : p;
  }

  /// 顶栏连接 chip 的点击行为：直接连默认选中的主机（不弹类别卡、不进机器管理）。
  /// WS 通道由主页持有，这里走全局钩子调主页 `_connect()`——
  /// 面板自己再开一条会挤掉主页那条（PC 端 server 只保留一个 _ws）。
  Future<void> _connectFromPanel() async {
    if (_connected) {
      _toast('已连接，键位直发 PC');
      return;
    }
    final Future<void> Function()? hook = hostConnectOpener;
    if (hook == null) {
      _toast('请回主页选择主机');
      return;
    }
    _toast('正在连接默认主机…');
    await hook();
    if (!mounted) return;
    setState(() {}); // 连接状态变了，刷新 chip 图标/文字/配色
    _toast(_connected ? '已连接' : '连接失败：PC 端服务没开或 IP 不对');
  }

  /// 提示条：深色浮起、贴底但不压满屏、1.4s 自动收。
  /// 面板页每行键都排到屏幕边缘，提示条铺满底部会挡住最下一行。
  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(msg, style: const TextStyle(fontSize: 12.5)),
          behavior: SnackBarBehavior.floating,
          backgroundColor: const Color(0xF0202A33),
          elevation: 6,
          margin: const EdgeInsets.fromLTRB(16, 0, 16, 14),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
          duration: const Duration(milliseconds: 1400),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final double s =
        (MediaQuery.of(context).size.width / 900).clamp(0.82, 1.3).toDouble();
    final PanelSkin skin = _skin;
    final FloatStyle float = _floatStyle;
    // 视频壁纸优先；软拟态与视频壁纸互斥（soft 优先，动效自动关闭）。
    // 编辑皮肤草稿期间暂停视频壁纸：页面底色/键帽色的改动要直接可见，
    // 否则视频把皮肤配色整个盖住（2026-11-19 用户「预览直接在主界面」）。
    final File? wallpaper =
        _draftSkin != null || float == FloatStyle.soft
            ? null
            : _wallpaperFile;
    final bool hasDynamic = wallpaper != null;
    // 玻璃 + 视频叠加时加一层轻压暗 scrim，保文字可读。
    final bool needScrim = hasDynamic && float == FloatStyle.glass;
    // 图层模型（用户按 Photoshop 思路指定 2026-11-18）：
    // 动态壁纸是最下层、整页铺；顶栏（1 区）与左侧导航栏（2 区）是
    // 上层的不透明实底，盖在动态层上面；键区无遮盖，透出最下层动态。
    return Scaffold(
      backgroundColor: _bg,
      body: SafeArea(
        top: false, // 沉浸式全屏，标头顶到屏幕最上（左右下安全区仍保留）。
        child: Stack(
          children: <Widget>[
            // 1) 最底层兜底纯色（未设动态时整页就是它）。
            Positioned.fill(child: Container(color: skin.background)),
            // 2) 动态层：整页铺在最下面（视频壁纸）。
            if (hasDynamic)
              Positioned.fill(
                child: IgnorePointer(
                  child: Stack(
                    children: <Widget>[
                      VideoWallpaper(
                        file: wallpaper,
                        fallback: skin.background,
                        active: true,
                      ),
                      // 玻璃 + 视频时整页轻压暗，保文字可读；
                      // 顶栏/侧栏是不透明实底，不受这层影响。
                      if (needScrim)
                        Container(color: Colors.black.withValues(alpha: 0.18)),
                    ],
                  ),
                ),
              ),
            // 3) 上层前景：顶栏实底（自然高度，chip 完整显示）+ 键区透出动态。
            Positioned.fill(
              child: Column(
                children: <Widget>[
                  // 顶栏实底、按 chip 自然高度撑开，不再用固定高度裁切内容。
                  Container(color: skin.background, child: _buildTopBar(s)),
                  Expanded(child: _withPageNav(_buildBody(), s)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 顶栏：单行 chip，内容与蓝牙页同构（关闭 / 切换 / 皮肤 / 连接 / 声音 / 设置）。
  Widget _buildTopBar(double s) {
    final bool conn = _connected;
    final Color connTint = conn ? _ok : _warn;
    final Widget left = Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        _chip(
          s,
          icon: Icons.close,
          label: 'Close',
          onTap: () => Navigator.of(context).maybePop(),
        ),
        // 页码 chip：多页面板才出现，只是指示（选页走左侧常驻栏）。
        if ((_loaded?.pageCount ?? 1) > 1)
          _chip(
            s,
            icon: Icons.layers_outlined,
            label: '${_pageIndex + 1}/${_loaded!.pageCount} 页',
          ),
        // 连接 chip = 直接连「默认选中的主机」（用户 2026-11-18 两次纠正：
        // 「连接主机不是连的机器管理，默认选中的吗」——点它就该连上那台，
        // 不是弹类别卡、也不是进机器管理）。WS 通道归主页所有，这里只通过
        // 全局钩子调主页的 _connect()，不自己建第二条连接。
        // 长按才进「连接主机」类别卡（TV/PC/手柄/飞行），留一条换模式的通道。
        _chip(
          s,
          icon: conn ? Icons.cloud_done : Icons.cloud_off,
          label: conn ? '已连接' : '未连接',
          tintOverride: connTint,
          onTap: _connectFromPanel,
          onLongPress: () => hostCategorySheetOpener?.call(context),
        ),
      ],
    );
    final Widget right = Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        // 删页：删掉正在看的这一页（二次确认）。单页面板=唯一一页，
        // 删掉等于把整个面板移出库，弹窗里会写明这一点。
        _chip(
          s,
          icon: Icons.delete_outline,
          label: '删页',
          tintOverride: const Color(0xFFFF7B72),
          onTap: _loading || _loaded == null ? null : _confirmDeletePage,
        ),
        // 合并设置弹层：切换面板 + 皮肤 + 显示效果 + 页面导航 + 导入/删除
        // （2026-11-18 用户确认管理页功能全部并入后，顶栏撤「管理」chip）。
        _chip(
          s,
          icon: Icons.tune,
          label: '设置',
          onTap: _loading ? null : _openSettingsSheet,
        ),
        // 震动开关：开＝亮图标，关＝半透明+斜杠（照蓝牙页手柄震动 chip）。
        _vibrationChip(s),
        _iconChip(
          s,
          KeySound.enabled ? Icons.volume_up : Icons.volume_off,
          _toggleSound,
          on: KeySound.enabled,
        ),
      ],
    );
    return LayoutBuilder(
      builder: (BuildContext _, BoxConstraints c) {
        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: ConstrainedBox(
            constraints: BoxConstraints(minWidth: c.maxWidth),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: <Widget>[left, SizedBox(width: 12 * s), right],
            ),
          ),
        );
      },
    );
  }

  Widget _iconChip(
    double s,
    IconData icon,
    VoidCallback onTap, {
    bool on = true,
  }) {
    return Padding(
      padding: EdgeInsets.only(right: 6 * s),
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          width: 30 * s,
          height: 30 * s,
          alignment: Alignment.center,
          decoration: _chipDecoration(s, circle: true),
          child: Icon(
            icon,
            size: 15 * s,
            color: on ? _ink : _ink.withValues(alpha: 0.35),
          ),
        ),
      ),
    );
  }

  /// 震动开关 chip：素色方块，开＝亮震动图标，关＝半透明+斜杠（照蓝牙页）。
  Widget _vibrationChip(double s) {
    final bool on = MacroHaptics.vibration;
    return Padding(
      padding: EdgeInsets.only(right: 6 * s),
      child: GestureDetector(
        onTap: _toggleVibration,
        child: Container(
          width: 34 * s,
          height: 30 * s,
          alignment: Alignment.center,
          decoration: _chipDecoration(s),
          child: Stack(
            alignment: Alignment.center,
            children: <Widget>[
              Icon(
                Icons.vibration,
                size: 15 * s,
                color: _ink.withValues(alpha: on ? 1 : 0.35),
              ),
              if (!on)
                Transform.rotate(
                  angle: 0.7854,
                  child: Container(
                    width: 18 * s,
                    height: 1.4 * s,
                    color: _ink.withValues(alpha: 0.75),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _chip(
    double s, {
    IconData? icon,
    String? label,
    Color? swatch,
    bool active = false,
    VoidCallback? onTap,
    VoidCallback? onLongPress,
    Color? tintOverride,
  }) {
    final Color tint = tintOverride ?? (active ? _accent : _ink);
    return Padding(
      padding: EdgeInsets.only(right: 6 * s),
      child: GestureDetector(
        onTap: onTap,
        onLongPress: onLongPress,
        child: Container(
          padding: EdgeInsets.symmetric(horizontal: 9 * s),
          decoration: _chipDecoration(s, active: active),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              if (swatch != null) ...<Widget>[
                Container(
                  width: 10 * s,
                  height: 10 * s,
                  decoration: BoxDecoration(
                    color: swatch,
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: _ink.withValues(alpha: 0.65),
                      width: 1,
                    ),
                  ),
                ),
                SizedBox(width: 5 * s),
              ],
              if (icon != null) ...<Widget>[
                Icon(icon, size: 13 * s, color: tint),
                if (label != null) SizedBox(width: 4 * s),
              ],
              if (label != null)
                Text(
                  label,
                  maxLines: 1,
                  style: TextStyle(
                    color: tint,
                    fontSize: 10.5 * s,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.2,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBody() {
    if (_loading) {
      return const Center(child: CircularProgressIndicator(color: _accent));
    }
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const Icon(Icons.error_outline, color: Colors.orange, size: 40),
              const SizedBox(height: 12),
              Text(
                _error!,
                style: const TextStyle(color: Colors.white70, fontSize: 14),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              ElevatedButton(
                onPressed: _pickAndImport,
                style: ElevatedButton.styleFrom(backgroundColor: _accent),
                child: const Text('选择 zip'),
              ),
            ],
          ),
        ),
      );
    }
    final MacroLoadedPanel? loaded = _loaded;
    if (loaded == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const Icon(Icons.dashboard_customize, color: _accent, size: 56),
              const SizedBox(height: 16),
              const Text(
                '导入 MacroDeck 便携包',
                style: TextStyle(color: Colors.white, fontSize: 18),
              ),
              const SizedBox(height: 8),
              const Text(
                'zip 里的按钮会变成手机触控键，点击后在已连接的 PC 上执行对应按键。',
                style: TextStyle(color: Colors.white54, fontSize: 13),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 20),
              ElevatedButton.icon(
                onPressed: _pickAndImport,
                icon: const Icon(Icons.file_open),
                label: const Text('选择 zip'),
                style: ElevatedButton.styleFrom(backgroundColor: _accent),
              ),
            ],
          ),
        ),
      );
    }

    // 多页面板：翻页方式由 [MacroPageNav] 决定（滑动 / 边缘菜单 / 两者都开）。
    final List<MacroPanel> pages = loaded.allPages;
    if (pages.length <= 1 || !MacroPageNav.canSwipe) {
      return _buildGridPage(loaded, pages.isEmpty ? 0 : _pageIndex);
    }
    return PageView.builder(
      controller: _pageCtrl,
      itemCount: pages.length,
      onPageChanged: (int i) {
        if (i == _pageIndex) return;
        setState(() {
          _pageIndex = i;
          _stateIndex.clear(); // 换页后多态键状态按新页重建
        });
      },
      itemBuilder: (BuildContext _, int i) => _buildGridPage(loaded, i),
    );
  }

  /// 单页网格。页码越界自动取模，避免面板从 2 页换成 1 页后越界。
  Widget _buildGridPage(MacroLoadedPanel loaded, int pageIndex) {
    final List<MacroPanel> pages = loaded.allPages;
    final MacroPanel p = pages[pages.isEmpty ? 0 : pageIndex % pages.length];
    // 首次进页/换面板后初始化多态键的起始态（幂等：已有索引不重置）。
    for (final MacroWidget w in p.widgets) {
      if (w.stateMode &&
          w.states.isNotEmpty &&
          !_stateIndex.containsKey(w.id)) {
        int idx = 0;
        if (w.activeStateId != null) {
          final int found = w.states.indexWhere(
            (MacroState s) => s.id == w.activeStateId,
          );
          if (found >= 0) idx = found;
        }
        _stateIndex[w.id] = idx;
      }
    }
    final PanelSkin skin = _skin;
    // 本页只要有一个键带文字，就把「文字带」高度对全页键统一预留，
    // 否则带文字的键图标矮一截、纯图标键撑满格，同一页出现两种大小。
    final bool pageHasLabel = p.widgets.any(_hasAnyLabel);
    final _Look look = _look;
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints c) {
        const double pad = 10;
        final double cellW = (c.maxWidth - pad * (p.columns + 1)) / p.columns;
        final double cellH = (c.maxHeight - pad * (p.rows + 1)) / p.rows;
        // 图标放缩上限：按格子实际尺寸算，供设置抽屉给滑杆封顶（不越屏）。
        final double cellShort =
            (cellW < cellH ? cellW : cellH).clamp(40.0, 400.0);
        final double padForCap = _floatStyle == FloatStyle.soft
            ? (cellShort * 0.08).clamp(3.0, 12.0) * 2.4
            : (cellShort * 0.08).clamp(3.0, 12.0);
        final double labelForCap =
            look.size > 0 ? look.size.toDouble() : (cellShort * 0.14).clamp(9.0, 14.0);
        _iconCapPct =
            iconScaleCapPct(
              cellW: cellW,
              cellH: cellH,
              sidePad: padForCap,
              labelBand: pageHasLabel ? labelForCap + 2 : 0,
            ).round();
        return GridView.count(
          crossAxisCount: p.columns,
          physics: const NeverScrollableScrollPhysics(), // 交给 PageView 横划
          padding: const EdgeInsets.all(pad),
          mainAxisSpacing: pad,
          crossAxisSpacing: pad,
          childAspectRatio: cellH <= 0 ? 1 : cellW / cellH,
          children: <Widget>[
            for (final MacroWidget w in p.widgets)
              _MacroKey(
                widget: w,
                stateIndex: _stateIndex[w.id] ?? 0,
                resolveIcon: (String? guid) {
                  final String? abs = loaded.iconAbsolutePath(guid);
                  return abs == null ? null : File(abs);
                },
                isAnimatedIcon: (String? guid) => p.isAnimated(guid),
                onTap: () => _onTap(w),
                onRemoveKey: () => _removeKey(p.folderId, w),
                skin: skin,
                floatStyle: _floatStyle,
                iconMasked: _maskForPage(p.folderId),
                glassFrame: _glassFrame,
                shadow: _shadowForPage(p.folderId),
                reserveLabelBand: pageHasLabel,
                iconScale: look.scaleFactor,
                labelSizeOverride: look.size,
                labelColorOverride: look.color,
              ),
          ],
        );
      },
    );
  }

  /// 该键是否存在任何会显示的文字（顶层 label 或任一状态的 label）。
  /// 逐状态检查而不是只看当前态：多态键切态时文字有无变化，不应让图标跟着跳大小。
  static bool _hasAnyLabel(MacroWidget w) {
    if (w.label.isNotEmpty) return true;
    for (final MacroState s in w.states) {
      if (s.label.isNotEmpty) return true;
    }
    return false;
  }

  /// 多页面板：左侧常驻窄栏（列全部页，点一条直接跳）。
  /// 显示与否由设置里的「页面导航」决定（[MacroPageNav.showRail]）。
  Widget _withPageNav(Widget child, double s) {
    final MacroLoadedPanel? l = _loaded;
    if (l == null || l.pageCount < 2 || !MacroPageNav.showRail) return child;
    return Row(
      children: <Widget>[
        _PageRail(
          pages: l.allPages,
          current: _pageIndex,
          entry: _entry,
          customs: _library?.customSkins() ?? const <PanelSkin>[],
          scale: s,
          onTap: _goPage,
        ),
        Expanded(child: child),
      ],
    );
  }
}

/// 左侧常驻页面栏：竖排页名，点一条跳页。
///
/// 窄栏不压缩键位到不可用的程度——宽度约 96dp，5 列键位仍留 ~780dp；
/// 每页左侧小色块取**该页自己的皮肤发光色**（每页可单独设皮肤），
/// 当前页整行浅底 + 左侧竖条，跟参考图（PocketNAS 侧栏）一个形态。
class _PageRail extends StatelessWidget {
  const _PageRail({
    required this.pages,
    required this.current,
    required this.entry,
    required this.customs,
    required this.scale,
    required this.onTap,
  });

  final List<MacroPanel> pages;
  final int current;
  final LibraryEntry? entry;

  /// 库里的自定义皮肤：侧栏取色必须走 WithCustom 链路，否则自定义皮肤页
  /// 会回退到预设第一档（淡绿），和顶栏/键区不同色系（2026-11-19 用户实测）。
  final List<PanelSkin> customs;
  final double scale;
  final ValueChanged<int> onTap;

  @override
  Widget build(BuildContext context) {
    final double w = (108 * scale).clamp(92.0, 120.0);
    final double rowH = (30 * scale).clamp(24.0, 34.0);
    final PanelSkin cur = entry?.skinForPageWithCustom(
          pages.isEmpty ? null : pages[current.clamp(0, pages.length - 1)].folderId,
          customs,
        ) ??
        kPanelSkins.first;
    return Container(
      width: w,
      margin: const EdgeInsets.fromLTRB(6, 4, 0, 6),
      decoration: BoxDecoration(
        // 侧栏是导航控件，视频壁纸/动态背景不能透上来（用户实测反馈）。
        // 取当前页皮肤底色并强制不透明；自定义皮肤即使给了 alpha 也不透。
        color: cur.background.withValues(alpha: 1.0),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.white12),
      ),
      child: ListView.builder(
        padding: const EdgeInsets.symmetric(vertical: 5),
        itemCount: pages.length,
        itemBuilder: (BuildContext _, int i) {
          final MacroPanel p = pages[i];
          final bool on = i == current;
          final Color dot =
              (entry?.skinForPageWithCustom(p.folderId, customs).glowC ??
                  cur.glowC);
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => onTap(i),
            child: Container(
              height: rowH,
              margin: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
              decoration: BoxDecoration(
                color:
                    on
                        ? cur.glowC.withValues(alpha: 0.16)
                        : Colors.transparent,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                children: <Widget>[
                  Container(
                    width: 3,
                    height: rowH * 0.55,
                    decoration: BoxDecoration(
                      color: on ? cur.glowC : Colors.transparent,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  const SizedBox(width: 5),
                  Container(
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(
                      color:
                          on
                              ? dot
                              : dot.withValues(alpha: 0.55),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      p.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        color: on ? Colors.white : Colors.white70,
                        fontWeight: on ? FontWeight.w500 : FontWeight.w400,
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

/// 图标渲染：逐图判定透明通道后分流。
/// - 四角真透明：原样 contain，不裁剪（保五角星尖角/玻璃图标自带透明）。
/// - 无通道：正方形 cover + ClipRRect 圆角蒙板（半径=边长×0.21）。
/// - 动画 webp：首帧带透明就原样逐帧播放；否则静态首帧兜底。
class _MacroIcon extends StatefulWidget {
  final File file;
  final bool animated;
  final bool masked;

  const _MacroIcon({
    required this.file,
    required this.animated,
    required this.masked,
  });

  @override
  State<_MacroIcon> createState() => _MacroIconState();
}

class _MacroIconState extends State<_MacroIcon> {
  bool? _transparent;

  @override
  void didUpdateWidget(covariant _MacroIcon old) {
    super.didUpdateWidget(old);
    if (old.file.path != widget.file.path) {
      _transparent = null;
      _probe();
    }
  }

  @override
  void initState() {
    super.initState();
    _probe();
  }

  Future<void> _probe() async {
    final bool result = await IconAlphaCache.I.probe(widget.file);
    if (mounted) setState(() => _transparent = result);
  }

  Widget _raw() {
    return widget.animated
        ? AnimatedWebpIcon(
          key: ValueKey<String>(widget.file.path),
          file: widget.file,
          fit: BoxFit.contain,
        )
        : Image.file(
          widget.file,
          fit: BoxFit.contain,
          gaplessPlayback: true,
          errorBuilder: (_, __, ___) => const SizedBox.shrink(),
        );
  }

  @override
  Widget build(BuildContext context) {
    // 判定未完成先按蒙板画（多数包无通道），探测完再切换，避免闪一下。
    final bool transparent = _transparent ?? false;
    if (transparent || !widget.masked) return _raw();
    // 无通道：填进正方格 + cover + 圆角裁切，四角透出键帽底色。
    return LayoutBuilder(
      builder: (BuildContext ctx, BoxConstraints c) {
        final double side =
            (c.maxWidth < c.maxHeight ? c.maxWidth : c.maxHeight)
                .clamp(1.0, 4000.0);
        return Center(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(side * 0.21),
            child: SizedBox(
              width: side,
              height: side,
              child: widget.animated
                  ? AnimatedWebpIcon(
                    key: ValueKey<String>(widget.file.path),
                    file: widget.file,
                    fit: BoxFit.cover,
                  )
                  : Image.file(
                    widget.file,
                    fit: BoxFit.cover,
                    gaplessPlayback: true,
                    errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                  ),
            ),
          ),
        );
      },
    );
  }
}

/// 单个触控键：图标 + 文字 + 按下态 + 多态状态。
class _MacroKey extends StatefulWidget {
  final MacroWidget widget;
  final int stateIndex;
  final File? Function(String? guid) resolveIcon;
  final bool Function(String? guid) isAnimatedIcon;
  final VoidCallback onTap;

  /// 长按 2 秒进度走满后回调（父级落盘移除该键）。不传 = 长按无删除行为。
  final VoidCallback? onRemoveKey;
  final PanelSkin skin;
  final FloatStyle floatStyle;
  final bool iconMasked;
  final bool glassFrame;

  /// 阴影浮空参数 [on, dist, blur, opacity, angle]（opacity 0..1 归一，
  /// angle 为 PS 投影角度：0°=右、90°=正下方）。
  final List<double> shadow;

  /// 本页是否统一预留「文字带」高度。
  /// 有文字的键要给下方文字让位，没文字的键若不让位，图标就会撑大到
  /// 满格 —— 同一页里出现大小不一的键帽（用户 2026-11-19 指出）。
  /// 因此只要本页存在文字键，全部键都按同一份文字带预留，图标尺寸严格一致。
  final bool reserveLabelBand;

  /// 图标统一放缩倍数（1.0 = 适配尺寸），全页同值。
  final double iconScale;

  /// 统一字号（0 = 自动跟随键帽），全页同值。
  final int labelSizeOverride;

  /// 统一文字颜色（'' = 保留各键原包配色），全页同值。
  final String labelColorOverride;

  const _MacroKey({
    required this.widget,
    required this.stateIndex,
    required this.resolveIcon,
    required this.isAnimatedIcon,
    required this.onTap,
    required this.onRemoveKey,
    required this.skin,
    this.floatStyle = FloatStyle.off,
    this.iconMasked = true,
    this.glassFrame = false,
    this.shadow = const <double>[1, 3, 7, 0.35, 90],
    this.reserveLabelBand = false,
    this.iconScale = 1.0,
    this.labelSizeOverride = 0,
    this.labelColorOverride = '',
  });

  @override
  State<_MacroKey> createState() => _MacroKeyState();
}

class _MacroKeyState extends State<_MacroKey>
    with SingleTickerProviderStateMixin {
  bool _pressed = false;
  bool _glow = false; // 松手后的余辉标记（约 250ms）
  Timer? _glowTimer;

  // ── 长按删除（2026-11-19 用户：「长按2秒应当出现一个删除进度条。
  // 时间到自动移除」）──
  late final AnimationController _rmCtrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 2000),
  );
  bool _removing = false;

  @override
  void initState() {
    super.initState();
    _rmCtrl.addStatusListener((AnimationStatus st) {
      if (st != AnimationStatus.completed) return;
      // 2 秒进度走满：落盘移除并收掉进度条。
      widget.onRemoveKey?.call();
      if (mounted) {
        setState(() {
          _removing = false;
          _pressed = false;
        });
      }
      _rmCtrl.value = 0;
    });
  }

  void _removeStart() {
    if (widget.onRemoveKey == null || _removing) return;
    setState(() => _removing = true);
    _rmCtrl.forward(from: 0);
  }

  void _removeCancel() {
    if (!_removing) return;
    _rmCtrl.stop();
    _rmCtrl.value = 0;
    setState(() => _removing = false);
  }

  @override
  void dispose() {
    _glowTimer?.cancel();
    _rmCtrl.dispose();
    super.dispose();
  }

  void _onDown() {
    _glowTimer?.cancel();
    if (!mounted) return;
    setState(() {
      _pressed = true;
      _glow = false;
    });
  }

  void _onUp() {
    if (!mounted) return;
    setState(() {
      _pressed = false;
      _glow = true;
    });
    // 余辉：松手后高亮保留 250ms 再退去，短按也看得清"我按到了"。
    _glowTimer?.cancel();
    _glowTimer = Timer(const Duration(milliseconds: 250), () {
      if (mounted) setState(() => _glow = false);
    });
  }

  Color _hexColor(String hex, Color fallback) {
    final String h = hex.replaceFirst('#', '');
    if (h.length != 6 && h.length != 8) return fallback;
    final int? v = int.tryParse(h.length == 6 ? 'FF$h' : h, radix: 16);
    return v == null ? fallback : Color(v);
  }

  @override
  Widget build(BuildContext context) {
    final MacroWidget w = widget.widget;
    // 只要带 states 就取用：单态键（stateMode=false）的图标/文字也存在 states[0] 里，
    // 例如「桌面启动」包的 launch-application 键——data.icon 为空，图标只在 states 中。
    final bool hasStates = w.states.isNotEmpty;
    final MacroState? state =
        hasStates
            ? w.states[widget.stateIndex.clamp(0, w.states.length - 1)]
            : null;
    final String label =
        (state?.label.isNotEmpty ?? false) ? state!.label : w.label;
    final String? iconGuid = state?.iconRef ?? w.iconRef;
    final File? iconFile = widget.resolveIcon(iconGuid);
    final bool iconAnimated = widget.isAnimatedIcon(iconGuid);
    final PanelSkin skin = widget.skin;
    final FloatStyle style = widget.floatStyle;
    // 底色优先用皮肤 keyColor（用户换肤要"底色"随预设变）；图标自身背景色兜底。
    Color bg = _hexColor(w.backgroundColor, const Color(0xFF16202C));
    if (skin.keyColor != kPanelSkins.first.keyColor ||
        w.backgroundColor.isEmpty) {
      bg = skin.key;
    }
    final Color glowColor = skin.glowC;

    final bool active = _pressed || _glow;
    // 常态边框全统一（暗灰），不按多态/瞬时区分；按下与否只靠 active 的亮绿发光表达。
    final Color borderColor = active ? glowColor : Colors.white12;
    final double borderWidth = active ? 2.5 : 1;

    // ===== 浮起三态：off / glass / soft 各自独立的装饰 =====
    BoxDecoration decoration;
    if (style == FloatStyle.glass) {
      // 外框开关关：不画白色玻璃壳，只留极淡按下反馈，让图标自身的边框显示。
      // 开：画白色半透明 38% 玻璃壳 + 四边高光，底色从壳里透出（规格图）。
      decoration = widget.glassFrame
          ? glassShellDecoration(
            glowColor: glowColor,
            active: active,
            pressed: _pressed,
          )
          : BoxDecoration(
            color: active ? glowColor.withValues(alpha: _pressed ? 0.16 : 0.08) : Colors.transparent,
            borderRadius: BorderRadius.circular(12),
          );
    } else if (style == FloatStyle.soft) {
      // 软拟态：凸起=同族底色提亮一档 + 45° 微渐变 + 亮/暗双阴影；
      // 按下=内凹反向渐变。算法收敛在 softKeyDecoration 里，和设置页同一套。
      decoration = softKeyDecoration(skin.background, bg, inset: _pressed);
    } else {
      // off：键帽不再自绘底板/外框线（用户 2026-11-18 指定移除 App 自加外围，
      // 玻璃图标要直接透出页面底色）。只保留按下/余辉的发光反馈。
      // 纯文字键没有图标兜底，仍给底色，否则文字悬空不可读。
      final bool iconless =
          iconFile == null || !iconFile.existsSync();
      decoration = BoxDecoration(
        color:
            iconless
                ? bg
                : (_pressed
                    ? glowColor.withAlpha(60)
                    : (_glow ? glowColor.withAlpha(28) : Colors.transparent)),
        borderRadius: BorderRadius.circular(10),
        border:
            iconless
                ? Border.all(color: borderColor, width: borderWidth)
                : (active
                    ? Border.all(color: glowColor, width: 2)
                    : Border.all(color: Colors.transparent, width: 0)),
        boxShadow:
            active && skin.glow
                ? <BoxShadow>[
                  BoxShadow(
                    color: glowColor.withAlpha(_pressed ? 150 : 90),
                    blurRadius: _pressed ? 18 : 12,
                    spreadRadius: 1,
                  ),
                ]
                : null,
      );
    }

    return GestureDetector(
      onTapDown: (_) => _onDown(),
      onTapUp: (_) => _onUp(),
      onTapCancel: () => _onUp(),
      onTap: widget.onTap,
      onLongPressStart: (_) => _removeStart(),
      onLongPressEnd: (_) => _removeCancel(),
      onLongPressCancel: _removeCancel,
      child: Stack(
        fit: StackFit.passthrough,
        children: <Widget>[
          AnimatedScale(
        scale: _pressed ? skin.pressedScale : 1.0,
        duration: const Duration(milliseconds: 90),
        curve: Curves.easeOut,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 90),
          decoration: decoration,
          child: LayoutBuilder(
            builder: (BuildContext ctx, BoxConstraints c) {
              // 图标与字号跟着键帽尺寸走：侧栏占走宽度后键变窄，图标自动缩，
              // 文字自动缩到 9~16 之间，不会被裁或压到图标上。
              final double hh = c.maxHeight.isFinite ? c.maxHeight : 90;
              final double shortSide =
                  (c.maxWidth < hh ? c.maxWidth : hh).clamp(40.0, 220.0);
              final double iconPad = (shortSide * 0.08).clamp(3.0, 12.0);
              // 字号：设置里指定了就按指定的（全页统一），否则跟随键帽自动缩。
              final double autoLabel =
                  (w.fontSize > 0
                          ? w.fontSize.toDouble()
                          : shortSide * 0.14)
                      .clamp(9.0, 14.0);
              final double labelSize =
                  widget.labelSizeOverride > 0
                      ? widget.labelSizeOverride.toDouble().clamp(9.0, 20.0)
                      : autoLabel;
              // 底部文字带：本页只要存在文字键，全部键（含纯图标键）都留同一份，
              // 否则纯图标键会吃掉这段高度把图标撑大，同页出现两种尺寸。
              final double labelBand = keyLabelBand(
                hasLabel: label.isNotEmpty,
                pageReserve: widget.reserveLabelBand,
                labelSize: labelSize,
              );
              // 图标统一放缩：以「适配格子后的尺寸」为 100%，全页同倍数；
              // 上限按格子算（见 iconScaleCapPct），超出的部分由格子裁掉，
              // 不会压到隔壁键或盖住文字。
              final double sidePad =
                  style == FloatStyle.soft ? iconPad * 2.4 : iconPad;
              final double fitW = (c.maxWidth - sidePad * 2).clamp(1.0, 4000.0);
              final double fitH =
                  (c.maxHeight - sidePad * 2 - labelBand).clamp(1.0, 4000.0);
              final double fitSide = fitW < fitH ? fitW : fitH;
              final double capScale =
                  iconScaleCapPct(
                    cellW: c.maxWidth,
                    cellH: c.maxHeight,
                    sidePad: sidePad,
                    labelBand: labelBand,
                  ) /
                  100;
              final double effScale =
                  widget.iconScale.clamp(0.4, capScale < 0.4 ? 0.4 : capScale);
              final double iconSide = fitSide * effScale;
              // 统一文字颜色：设置里有值就覆盖各键原包配色。
              final Color labelColor =
                  widget.labelColorOverride.isNotEmpty
                      ? _hexColor(widget.labelColorOverride, Colors.white)
                      : _hexColor(w.labelColor, Colors.white);
              return Stack(
                alignment: Alignment.center,
                children: <Widget>[
                  // glass + 外框开：淡彩半透明内屏 + 四角青色角标。
                  if (style == FloatStyle.glass && widget.glassFrame)
                    Positioned.fill(
                      child: Padding(
                        padding: EdgeInsets.all((iconPad * 0.6).clamp(2.0, 8.0)),
                        child: CustomPaint(
                          painter: GlassInnerPainter(
                            accent: glowColor,
                            active: active,
                          ),
                        ),
                      ),
                    ),
                  // 阴影浮空：玻璃图标下方投一层跟随轮廓的黑色剪影
                  // 参数可调（PS 投影参照：扩展 0）：
                  // dist=距离，blur=大小（sigma=blur/2），opacity=浓度，
                  // angle=角度（0°=右、90°=正下方，用户 2026-11-19 要求可调）。
                  // 用同款图标渲染成黑色剪影；软拟态自带凸起不用。
                  if (iconFile != null &&
                      iconFile.existsSync() &&
                      style != FloatStyle.soft &&
                      widget.shadow.isNotEmpty &&
                      widget.shadow[0] > 0)
                    Positioned.fill(
                      // 剪影必须与图标同尺寸同位置，否则阴影会「飘」。
                      // 图标现在按统一倍数缩放，剪影跟着缩放倍数走。
                      child: Padding(
                        padding: EdgeInsets.only(bottom: labelBand),
                        child: Center(
                          child: SizedBox(
                            width: iconSide,
                            height: iconSide,
                            child: Transform.translate(
                              // 角度位移：90°=(0,dist) 正下方，与旧版硬编码一致。
                              offset: shadowOffsetForAngle(
                                (widget.shadow.length >= 5
                                        ? widget.shadow[4]
                                        : 90)
                                    .round(),
                                widget.shadow[1],
                              ),
                              child: Opacity(
                                opacity: widget.shadow[3].clamp(0.0, 1.0),
                                child: ImageFiltered(
                                  imageFilter: ImageFilter.blur(
                                    sigmaX: (widget.shadow[2] / 2).clamp(0.0, 20.0),
                                    sigmaY: (widget.shadow[2] / 2).clamp(0.0, 20.0),
                                  ),
                                  child: ColorFiltered(
                                    colorFilter: const ColorFilter.mode(
                                      Colors.black,
                                      BlendMode.srcIn,
                                    ),
                                    child: _MacroIcon(
                                      file: iconFile,
                                      animated: iconAnimated,
                                      masked: widget.iconMasked,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  if (iconFile != null && iconFile.existsSync())
                    Positioned.fill(
                      // 图标统一尺寸：居中一个 iconSide 见方的盒子，放缩超出格子
                      // 的部分被裁掉（格子之间不会互相压住）。
                      // 底边让出文字带：图标放得再大也不能盖住下方文字
                      // （放大到 139% 时文字被压到键帽边缘看不清——用户实测）。
                      child: Padding(
                        padding: EdgeInsets.only(bottom: labelBand),
                        child: ClipRect(
                          child: Center(
                            child: SizedBox(
                              width: iconSide,
                              height: iconSide,
                              child: _MacroIcon(
                                file: iconFile,
                                animated: iconAnimated,
                                masked: widget.iconMasked,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  if (label.isNotEmpty)
                    Positioned(
                      bottom: 4,
                      left: 2,
                      right: 2,
                      child: Text(
                        label,
                        textAlign: TextAlign.center,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: labelColor,
                          fontSize: labelSize,
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      ),
        // 长按删除进度条：红色细条从左往右走满 2 秒即移除；键面同步压暗。
        if (_removing) ...<Widget>[
          const Positioned.fill(
            child: IgnorePointer(
              child: ColoredBox(color: Color(0x22000000)),
            ),
          ),
          Positioned(
            left: 10,
            right: 10,
            bottom: 8,
            child: IgnorePointer(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(3),
                child: SizedBox(
                  height: 5,
                  child: AnimatedBuilder(
                    animation: _rmCtrl,
                    builder: (BuildContext _, Widget? __) =>
                        LinearProgressIndicator(
                          value: _rmCtrl.value,
                          backgroundColor: Colors.black54,
                          valueColor: const AlwaysStoppedAnimation<Color>(
                            Color(0xFFE5484D),
                          ),
                        ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ],
      ),
    );
  }
}

/// 合并设置弹层（2026-11-18 用户指令：设置与切换合并、全宽贴边、上下滚动）：
/// ① 切换面板（复用 _PanelSheet，点卡即切并关闭弹层）
/// ② 面板皮肤（莫兰迪 6 组轮播，单组浅/中/深三档色块，点块即换肤）
/// ③ 显示效果（浮起 / 外框 / 图标圆角 / 视频壁纸）
/// 结果类型：LibraryEntry = 切换了面板；PanelSkin = 自定义皮肤需应用。
class _SettingsSheet extends StatefulWidget {
  const _SettingsSheet({
    required this.entries,
    this.onPreviewSkin,
    required this.currentPanelId,
    required this.currentSkinId,
    required this.library,
    required this.floatStyle,
    required this.iconMasked,
    required this.glassFrame,
    required this.hasWallpaper,
    required this.perPage,
    required this.onSkin,
    required this.onFloat,
    required this.onMask,
    required this.onGlassFrame,
    required this.onPickWallpaper,
    required this.onClearWallpaper,
    required this.shadow,
    required this.onShadow,
    required this.onSwitchPanel,
    required this.onDeletePanel,
    required this.onImportZip,
    required this.onPageNav,
    required this.iconScale,
    required this.labelSizePx,
    required this.labelColor,
    required this.iconScaleMax,
    required this.onLook,
  });

  /// 图标统一放缩（%）、统一字号（0=自动）、统一文字颜色（''=原包配色）。
  final int iconScale;
  final int labelSizePx;
  final String labelColor;

  /// 放缩上限（%），面板按当前格子尺寸算出来，保证不越出屏幕格子。
  final int iconScaleMax;
  final void Function(int scale, int size, String color) onLook;

  /// 当前阴影参数 [on, dist, blur, opacity%, angle]（opacity 0..100）。
  final List<double> shadow;
  final void Function(bool on, int dist, int blur, int opacity, int angle)
      onShadow;

  /// 面板页：选中即切换（不关闭抽屉）/ 删除某面板 / 发起导入。
  final ValueChanged<LibraryEntry> onSwitchPanel;
  final ValueChanged<LibraryEntry> onDeletePanel;
  final VoidCallback onImportZip;
  final ValueChanged<String> onPageNav;

  final List<LibraryEntry> entries;
  final String currentPanelId;
  final String currentSkinId;
  final MacroLibrary library;
  final FloatStyle floatStyle;
  final bool iconMasked;
  final bool glassFrame;
  final bool hasWallpaper;
  final bool perPage;
  final ValueChanged<PanelSkin> onSkin;
  final ValueChanged<FloatStyle> onFloat;
  final ValueChanged<bool> onMask;
  final ValueChanged<bool> onGlassFrame;
  final VoidCallback onPickWallpaper;
  final VoidCallback onClearWallpaper;

  /// 皮肤编辑实时预览：草稿皮肤（null=清除草稿，回到已保存的皮肤）。
  final void Function(PanelSkin? skin)? onPreviewSkin;

  @override
  State<_SettingsSheet> createState() => _SettingsSheetState();
}

/// 设置抽屉宽度（逻辑 px）：按屏高分档，替代旧版固定屏宽 55%。
/// 小屏手机横屏 (~360-420dp) 收窄给面板留视野；平板横屏 (~826dp) 不撑散；
/// 大屏比例再降并设上限，避免超宽拉伸；下限保证三列色编区放得下。
/// 顶层公开纯函数便于单测覆盖各档边界。
double settingsSheetWidthFor(double width, double height) {
  if (height <= 500) return (width * 0.44).clamp(380.0, 450.0).toDouble();
  if (height <= 900) return (width * 0.46).clamp(460.0, 600.0).toDouble();
  return (width * 0.40).clamp(500.0, 680.0).toDouble();
}

class _SettingsSheetState extends State<_SettingsSheet>
    with SingleTickerProviderStateMixin {

  late final TabController _tabCtrl = TabController(length: 3, vsync: this);
  // 芯片横滑条（2026-11-20 修正清单）：连续滚动替代整页翻，宽度由内容决定，
  // 两端渐隐遮罩提示可滑；圆点页数 = 滚动范围/视口宽。
  final ScrollController _chipCtrl = ScrollController();
  final GlobalKey _selKey = GlobalKey();
  bool _chipInitialized = false;
  bool _chipCanScroll = false;
  int _chipPages = 1;
  int _chipActive = 0;
  late List<PanelSkin> _customs;
  /// 面板卡列表的可变副本（2026-11-20：widget.entries 是打开抽屉时的快照，
  /// library.entries() 每次读索引都生成新对象；删除后必须同步这个副本，
  /// 否则 setState 重建抽屉卡片仍在，表现为「删除不马上刷新」）。
  List<LibraryEntry> _entries = const <LibraryEntry>[];
  late String _panelId = widget.currentPanelId;
  late String _skinId = widget.currentSkinId;
  PanelSkin? _draftSkin; // 编辑中的草稿皮肤（实时预览用），保存/切换即清
  late FloatStyle _float = widget.floatStyle;
  late bool _mask = widget.iconMasked;
  late bool _frame = widget.glassFrame;
  late bool _shadowOn = widget.shadow[0] > 0;
  late double _shadowDist = widget.shadow[1];
  late double _shadowBlur = widget.shadow[2];
  late double _shadowOpacity = widget.shadow[3];
  late int _shadowAngle =
      (widget.shadow.length >= 5 ? widget.shadow[4] : 90).round() % 360;
  late int _iconScale = widget.iconScale;
  late int _labelSizePx = widget.labelSizePx;
  late String _labelColor = widget.labelColor;

  /// 内联皮肤编辑器的展开目标：null/''=新建；否则是自定义皮肤 id。
  String? _editingSkinId;

  /// 每次切换/保存后自增，强制重建编辑器。否则连续两次「新建」的 ValueKey
  /// 相同，第二套会沿用第一套的 uuid 覆盖它（2026-11-20「只能保存一个」）。
  int _editorEpoch = 0;

  void _pushLook() =>
      widget.onLook(_iconScale, _labelSizePx, _labelColor);

  /// 放缩滑杆上限：面板按格子算出的值，再夹进 60..150 的可用区间。
  int get _sliderMax => widget.iconScaleMax.clamp(60, 150);
  String get _iconScaleMaxLabel => '$_sliderMax%';

  static String _hexOf(Color c) {
    int ch(double v) => (v * 255).round().clamp(0, 255);
    return '#${ch(c.r).toRadixString(16).padLeft(2, '0')}'
            '${ch(c.g).toRadixString(16).padLeft(2, '0')}'
            '${ch(c.b).toRadixString(16).padLeft(2, '0')}'
        .toUpperCase();
  }

  /// 文字颜色块：44 高、8px 栅格，选中时描边+底色变强调色。
  Widget _colorTile({
    required bool selected,
    required String label,
    Color? color,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        height: 44,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: selected ? _accent.withValues(alpha: 0.16) : _cardBg,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: selected ? _accent : Colors.white12),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: <Widget>[
            Container(
              width: 16,
              height: 16,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: color,
                gradient: color == null
                    ? const LinearGradient(
                      colors: <Color>[Colors.white, Colors.black54],
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                    )
                    : null,
                border: Border.all(color: Colors.white24),
              ),
            ),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: selected ? _accent : Colors.white70,
                  fontSize: 11,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 面板页卡片缩略：进抽屉时一次性读出各面板内容。
  final Map<String, MacroLoadedPanel?> _loadedPanels =
      <String, MacroLoadedPanel?>{};

  void _pushShadow() {
    widget.onShadow(
      _shadowOn,
      _shadowDist.round().clamp(0, 10),
      _shadowBlur.round().clamp(0, 20),
      _shadowOpacity.round().clamp(0, 100),
      _shadowAngle % 360,
    );
  }
  // 芯片条：预设+自定义同级连续横滑，没有分组标题、没有「＋新建」卡 ——
  // 创建入口就是下方常驻的编辑面板（点「保存」自动追加到尾部）。

  /// 抽屉当前皮肤（含自定义）：抽屉自身的底色/卡底色/强调色都从它派生。
  /// 编辑草稿存在时优先用草稿 —— 抽屉配色跟着实时变（2026-11-19）。
  PanelSkin get _skin =>
      _draftSkin ?? skinByIdWithCustom(_skinId, widget.library.customSkins());

  /// 抽屉配色（用户 2026-11-18：「这几个应当和皮肤色彩一样」）：
  /// 同一个色相压暗到深色档 —— 既保证白字可读，又不会出现
  /// "抽屉是深藏青、面板是莫兰迪灰蓝" 的撞色。
  Color get _sheetBg => Color.lerp(_skin.background, Colors.black, 0.82)!;
  Color get _cardBg => Color.lerp(_skin.background, Colors.black, 0.70)!;
  Color get _accent => _skin.glowC;

  @override
  void initState() {
    super.initState();
    _customs = widget.library.customSkins();
    _entries = List<LibraryEntry>.from(widget.entries);
    for (final LibraryEntry e in _entries) {
      _loadedPanels[e.id] = widget.library.load(e.id);
    }
    _chipCtrl.addListener(_syncChipMetrics);
  }

  @override
  void dispose() {
    _tabCtrl.dispose();
    _chipCtrl.dispose();
    super.dispose();
  }

  void _goPage(int delta) {
    if (!_chipCtrl.hasClients) return;
    final ScrollPosition pos = _chipCtrl.position;
    final double max = pos.maxScrollExtent;
    double next = pos.pixels + delta * pos.viewportDimension;
    // 到头就绕回另一端（与旧版整页翻的循环行为一致）。
    if (next > max) next = 0;
    if (next < 0) next = max;
    _chipCtrl.animateTo(
      next.clamp(0.0, max),
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOut,
    );
  }

  /// 保存后跳到尾部：新皮肤卡追加在芯片序列末尾，用户要立刻看到它。
  void _jumpToTail() {
    if (!_chipCtrl.hasClients) return;
    _chipCtrl.animateTo(
      _chipCtrl.position.maxScrollExtent,
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOut,
    );
  }

  /// 依滚动位置同步圆点（页数=滚动范围/视口宽上取整）与渐隐开关。
  void _syncChipMetrics() {
    if (!mounted || !_chipCtrl.hasClients) return;
    final ScrollPosition pos = _chipCtrl.position;
    final bool can = pos.maxScrollExtent > 1;
    final int pages = can
        ? ((pos.maxScrollExtent + pos.viewportDimension) / pos.viewportDimension)
              .ceil()
        : 1;
    final int active = can
        ? (pos.pixels / pos.viewportDimension).round().clamp(0, pages - 1)
        : 0;
    if (can != _chipCanScroll || pages != _chipPages || active != _chipActive) {
      setState(() {
        _chipCanScroll = can;
        _chipPages = pages;
        _chipActive = active;
      });
    }
  }

  /// 内联展开皮肤编辑器（2026-11-19 用户：「这个不要点进去，直接展开到
  /// 当前面板」）——不再 push 二级页，直接嵌在「皮肤」页里就地改。
  /// 传 null = 新建；传皮肤 = 编辑该套。
  void _expandEditor(PanelSkin? existing) {
    setState(() {
      _editingSkinId = existing?.id ?? '';
      _editorEpoch++;
      _draftSkin = null; // 切换编辑对象，旧草稿作废
    });
    widget.onPreviewSkin?.call(null);
  }

  /// 当前正在内联编辑的皮肤（新建返回 null）。
  PanelSkin? get _editingSkin {
    final String? id = _editingSkinId;
    if (id == null || id.isEmpty) return null;
    for (final PanelSkin s in _customs) {
      if (s.id == id) return s;
    }
    return null;
  }

  void _pickSkin(PanelSkin skin) {
    setState(() {
      _skinId = skin.id;
      _draftSkin = null; // 选了正式皮肤，草稿作废
    });
    widget.onPreviewSkin?.call(null);
    widget.onSkin(skin);
  }

  /// 箭头槽位：与芯片行同高（44），图标垂直居中。
  Widget _chipArrow(IconData icon, VoidCallback onTap, String tip) {
    return SizedBox(
      width: 32,
      height: 44,
      child: IconButton(
        onPressed: onTap,
        padding: EdgeInsets.zero,
        icon: Icon(icon, color: Colors.white70, size: 20),
        tooltip: tip,
      ),
    );
  }

  /// 芯片条：所有皮肤（预设+自定义）一张横滑列表，芯片宽度由内容决定；
  /// 可滑时两端加渐隐遮罩（dstIn），提示「往两边还有」。
  Widget _chipStrip() {
    final List<Widget> chips = <Widget>[
      for (final PanelSkin s in kPanelSkins)
        _SkinChip(
          key: s.id == _skinId ? _selKey : null,
          skin: s,
          label: s.name.split(' · ').last,
          selected: s.id == _skinId,
          onTap: () => _pickSkin(s),
        ),
      for (final PanelSkin s in _customs)
        _SkinChip(
          key: s.id == _skinId ? _selKey : null,
          skin: s,
          label: s.name,
          selected: s.id == _skinId,
          onTap: () => _pickSkin(s),
          onEdit: () => _expandEditor(s),
        ),
    ];
    final Widget strip = SingleChildScrollView(
      controller: _chipCtrl,
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          for (int i = 0; i < chips.length; i++) ...<Widget>[
            if (i > 0) const SizedBox(width: 8),
            chips[i],
          ],
        ],
      ),
    );
    return SizedBox(
      height: 44,
      child: _chipCanScroll
          ? ShaderMask(
              blendMode: BlendMode.dstIn,
              shaderCallback: (Rect bounds) => const LinearGradient(
                begin: Alignment.centerLeft,
                end: Alignment.centerRight,
                colors: <Color>[
                  Colors.transparent,
                  Colors.white,
                  Colors.white,
                  Colors.transparent,
                ],
                stops: <double>[0, 0.04, 0.96, 1],
              ).createShader(bounds),
              child: strip,
            )
          : strip,
    );
  }

  @override
  Widget build(BuildContext context) {
    // 首帧把芯片条滚到当前选中皮肤（此时才知道视口宽度），并同步圆点。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (!_chipInitialized &&
          _chipCtrl.hasClients &&
          _selKey.currentContext != null) {
        _chipInitialized = true;
        Scrollable.ensureVisible(
          _selKey.currentContext!,
          duration: const Duration(milliseconds: 1),
        );
      }
      _syncChipMetrics();
    });
    // 左侧抽屉（2107 形态）+ 顶部三分页 Tab（2026-11-18 用户定稿：太长→分页）。
    // 每页只显示自己的功能段，页面内部各自滚动；8px 栅格、44/96 两种可点高度。
    // 宽度按逻辑屏高分档（2026-11-20 用户：「大小屏体验不一样，小屏太大、大屏不适配」）：
    // 旧版固定屏宽 55% 在平板上太宽（内容撑散）、手机横屏上又占去大半视野。
    // 逻辑高度：手机横屏 ~360-420dp、平板横屏 ~826dp（density=400→dpr=2.5）。
    // 收窄后有上限，大屏不再无限拉伸；下限保证三列色编区（140/52/flex）放得下。
    final Size mq = MediaQuery.of(context).size;
    final double w = settingsSheetWidthFor(mq.width, mq.height);
    return Container(
      width: w,
      height: double.infinity,
      margin: const EdgeInsets.only(top: 6, bottom: 6),
      decoration: BoxDecoration(
        // 抽屉底色随皮肤走（同色相压暗），不再写死深藏青。
        color: _sheetBg,
        borderRadius: BorderRadius.horizontal(right: Radius.circular(18)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          // 拖拽条 + 关闭钮（行高 44）。
          SizedBox(
            height: 44,
            child: Stack(
              alignment: Alignment.center,
              children: <Widget>[
                Center(
                  child: Container(
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                      color: Colors.white24,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                Positioned(
                  right: 4,
                  top: 0,
                  bottom: 0,
                  child: IconButton(
                    icon: const Icon(Icons.close, size: 20, color: Colors.white70),
                    tooltip: '关闭',
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ),
              ],
            ),
          ),
          // 三分页 Tab（高 48）。
          TabBar(
            controller: _tabCtrl,
            indicatorColor: _accent,
            indicatorSize: TabBarIndicatorSize.label,
            labelColor: _accent,
            unselectedLabelColor: const Color(0xFF8FA0B3),
            labelStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
            tabs: const <Widget>[
              Tab(height: 48, text: '面板', iconMargin: EdgeInsets.only(bottom: 2)),
              Tab(height: 48, text: '皮肤', iconMargin: EdgeInsets.only(bottom: 2)),
              Tab(height: 48, text: '显示', iconMargin: EdgeInsets.only(bottom: 2)),
            ],
          ),
          const Divider(height: 1, color: Colors.white12),
          Expanded(
            child: TabBarView(
              controller: _tabCtrl,
              children: <Widget>[
                // ── 面板页：卡片选中即切换（不关抽屉）+ 卡上删除 + 导入 ──
                ListView(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                  children: <Widget>[
                    Text('切换面板 · 共 ${_entries.length} 个（皮肤随面板各自保留）',
                        style: const TextStyle(color: Colors.white54, fontSize: 12)),
                    const SizedBox(height: 8),
                    for (final LibraryEntry e in _entries) ...<Widget>[
                      _PanelCard(
                        entry: e,
                        loaded: _loadedPanels[e.id],
                        selected: e.id == _panelId,
                        onTap: () {
                          setState(() => _panelId = e.id);
                          widget.onSwitchPanel(e);
                        },
                        onDelete: e.id == _panelId
                            ? null
                            : () {
                                widget.library.remove(e.id);
                                // 同步本地快照并立即重建：卡片当场消失、计数当场减一，
                                // 不等关抽屉再开（2026-11-20「删除不马上刷新」）。
                                setState(() {
                                  _entries.removeWhere(
                                      (LibraryEntry x) => x.id == e.id);
                                  _loadedPanels.remove(e.id);
                                });
                                widget.onDeletePanel(e);
                              },
                      ),
                      const SizedBox(height: 8),
                    ],
                    if (_entries.isEmpty)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 24),
                        child: Center(
                          child: Text('还没有面板，点下方「导入 zip」',
                              style: TextStyle(color: Colors.white38, fontSize: 13)),
                        ),
                      ),
                    const SizedBox(height: 8),
                    OutlinedButton.icon(
                      onPressed: widget.onImportZip,
                      style: OutlinedButton.styleFrom(
                        foregroundColor: const Color(0xFF4ECCA3),
                        side: const BorderSide(color: Color(0x554ECCA3)),
                        minimumSize: const Size.fromHeight(44),
                      ),
                      icon: const Icon(Icons.add_circle_outline, size: 20),
                      label: const Text('导入 zip'),
                    ),
                  ],
                ),
                // ── 皮肤页：平铺卡片流（预设+自定义同级连续翻）+ 内联编辑器 ──
                ListView(
                  padding: const EdgeInsets.fromLTRB(0, 12, 0, 0),
                  children: <Widget>[
                    // 芯片行（2026-11-20 修正清单）：44 高胶囊芯片统一样式、
                    // 宽度由内容决定，连续横滑 + 两端渐隐遮罩；箭头与芯片行
                    // 垂直居中（同高 44 的槽位）。
                    Row(
                      children: <Widget>[
                        _chipArrow(Icons.chevron_left, () => _goPage(-1), '上一页'),
                        const SizedBox(width: 4),
                        Expanded(child: _chipStrip()),
                        const SizedBox(width: 4),
                        _chipArrow(Icons.chevron_right, () => _goPage(1), '下一页'),
                      ],
                    ),
                    const SizedBox(height: 8),
                    // 分页圆点：统一 8px，激活态只变长、不变高。
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: <Widget>[
                        for (int g = 0; g < _chipPages; g++) ...<Widget>[
                          if (g > 0) const SizedBox(width: 6),
                          Container(
                            width: _chipActive == g ? 18 : 8,
                            height: 8,
                            decoration: BoxDecoration(
                              color: _chipActive == g
                                  ? const Color(0xFF4ECCA3)
                                  : Colors.white24,
                              borderRadius: BorderRadius.circular(4),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 12),
                    // 编辑面板常驻（2026-11-19 用户定稿：「没有新建，我的图就是
                    // 直接展开状态」）：默认新建态，点卡上 ✏️ 载入对应皮肤。
                    // ValueKey 保证新建/编辑切换时编辑器整体重建（内部状态按
                    // existing 重新初始化，不会串味）。
                    Padding(
                      key: ValueKey<String>(
                        '${_editingSkinId ?? ''}@$_editorEpoch',
                      ),
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                      child: _SkinEditor(
                          library: widget.library,
                          existing: _editingSkin,
                          inline: true,
                          onPreview: (PanelSkin draft) {
                            setState(() => _draftSkin = draft);
                            widget.onPreviewSkin?.call(draft);
                          },
                          onDone: (PanelSkin? skin) {
                            setState(() {
                              // 保存/删除后都回到「新建草稿」态：想再存一套直接
                              // 改色按保存即可；改旧的点芯片上的 ✏️ 载入。
                              // 旧版保存后停在编辑态，第二次保存就覆盖了同一套
                              //（2026-11-20 用户：「现在自定义只能保存一个了」）。
                              _editingSkinId = '';
                              _editorEpoch++; // 强制换 uuid，绝不复用刚存的 id
                              _customs = widget.library.customSkins();
                              if (skin != null) _skinId = skin.id;
                              _draftSkin = null; // 草稿转正/作废
                            });
                            widget.onPreviewSkin?.call(null);
                            // 保存后立即应用（父级负责按页持久化并刷新面板），
                            // 新皮肤卡已追加到平铺尾部，轮播跟着跳过去看它
                            //（2026-11-19 用户：「保存后加进尾部」）。
                            if (skin != null) {
                              widget.onSkin(skin);
                              _jumpToTail();
                              return;
                            }
                            // 删除分支：如果删的正是当前在用的自定义皮肤，
                            // 回落到预设色卡（2026-11-19 用户：「如果当前是
                            // 自定义删除」），并立刻刷新面板，不能再用已删皮肤。
                            final bool gone = _customs.every(
                              (PanelSkin s) => s.id != _skinId,
                            );
                            final bool wasCustom = _skinId.startsWith('custom-');
                            if (wasCustom && gone) {
                              final PanelSkin fb = kPanelSkins.firstWhere(
                                (PanelSkin s) => s.id == 'default',
                                orElse: () => kPanelSkins.first,
                              );
                              setState(() => _skinId = fb.id);
                              widget.onSkin(fb);
                            }
                            if (_chipCtrl.hasClients &&
                                _chipCtrl.offset >
                                    _chipCtrl.position.maxScrollExtent) {
                              _chipCtrl.jumpTo(_chipCtrl.position.maxScrollExtent);
                            }
                            _syncChipMetrics();
                          },
                        ),
                      ),
                    // ── 视频壁纸（2026-11-25 用户要求：归到皮肤页）──
                    // 壁纸是「这一页长什么样」的一部分，跟皮肤同级，不属显示参数。
                    const SizedBox(height: 12),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          _sectionSub('视频壁纸', hint: 'MP4/WebM 全局循环静音播放；软拟态自动切玻璃，移除后恢复'),
                          Row(
                            children: <Widget>[
                              Expanded(child: _optionTile(false, '＋ 选择视频', () => widget.onPickWallpaper())),
                              if (widget.hasWallpaper) ...<Widget>[
                                const SizedBox(width: 8),
                                Expanded(child: _optionTile(false, '清除壁纸', () => widget.onClearWallpaper())),
                              ],
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                  ],
                ),
                // ── 显示页：浮起 / 外框 / 圆角 / 阴影 / 壁纸 ──
                ListView(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                  children: <Widget>[
                    Text(widget.perPage ? '只作用于正在看的这一页' : '作用于整个面板',
                        style: const TextStyle(color: Colors.white54, fontSize: 12)),
                    const SizedBox(height: 8),
                    // 实时效果预览条已删除（2026-11-18 用户：「这个区为什么这个色彩，
                    // 有多余的控件吗？一直没去掉」）——它只是把面板自身的底色再画一遍，
                    // 跟抽屉的深色底撞色，看着像一块多余的空控件；抽屉又是半透明叠加，
                    // 背后的面板本来就在实时反映参数，不需要再来一条预览。
                    _sectionSub('页面导航', hint: '多页面板怎么翻页（跨面板共用）'),
                    Row(
                      children: <Widget>[
                        for (final String m in MacroPageNav.options) ...<Widget>[
                          if (m != MacroPageNav.options.first) const SizedBox(width: 8),
                          Expanded(
                            child: _optionTile(
                              MacroPageNav.mode == m,
                              MacroPageNav.labelOf(m),
                              () {
                                MacroPageNav.mode = m;
                                widget.onPageNav(m);
                                setState(() {});
                              },
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 4),
                    _sectionSub('按钮浮起'),
                    Row(
                      children: <Widget>[
                        Expanded(child: _optionTile(_float == FloatStyle.off, '关闭', () {
                          setState(() => _float = FloatStyle.off);
                          widget.onFloat(FloatStyle.off);
                        })),
                        const SizedBox(width: 8),
                        Expanded(child: _optionTile(_float == FloatStyle.glass, '玻璃透底', () {
                          setState(() => _float = FloatStyle.glass);
                          widget.onFloat(FloatStyle.glass);
                        })),
                        const SizedBox(width: 8),
                        Expanded(child: _optionTile(_float == FloatStyle.soft, '软拟态', () {
                          setState(() => _float = FloatStyle.soft);
                          widget.onFloat(FloatStyle.soft);
                        })),
                      ],
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      activeColor: const Color(0xFF4ECCA3),
                      title: const Text('按钮外框', style: TextStyle(color: Colors.white70, fontSize: 13)),
                      subtitle: const Text('玻璃壳+淡彩内屏，默认关（图标自带边框）', style: TextStyle(color: Colors.white38, fontSize: 11)),
                      value: _frame,
                      onChanged: (bool v) {
                        setState(() => _frame = v);
                        widget.onGlassFrame(v);
                      },
                    ),
                    _sectionSub('图标圆角', hint: '只影响无透明通道的方形图；有通道的图标不受影响'),
                    Row(
                      children: <Widget>[
                        Expanded(child: _optionTile(_mask, '裁圆角', () {
                          setState(() => _mask = true);
                          widget.onMask(true);
                        })),
                        const SizedBox(width: 8),
                        Expanded(child: _optionTile(!_mask, '原图', () {
                          setState(() => _mask = false);
                          widget.onMask(false);
                        })),
                      ],
                    ),
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Row(
                        children: <Widget>[
                          Expanded(child: _maskLegendTile(rounded: true, selected: _mask)),
                          const SizedBox(width: 8),
                          Expanded(child: _maskLegendTile(rounded: false, selected: !_mask)),
                        ],
                      ),
                    ),
                    // ===== 图标统一放缩（用户 2026-11-19：统一规格按百分比缩放） =====
                    // 上限不是拍脑袋定的：面板按当前格子尺寸算出还能放大多少
                    // （iconScaleCapPct），这里直接用那个数给滑杆封顶。
                    _sectionSub(
                      '图标大小',
                      hint: '统一按百分比缩放，100% 为原始尺寸；上限 $_iconScaleMaxLabel 由屏幕格子算出',
                    ),
                    _sliderRow(
                      '缩放',
                      _iconScale.toDouble().clamp(60, _sliderMax.toDouble()),
                      60,
                      _sliderMax.toDouble(),
                      '%',
                      (double v) {
                        setState(() => _iconScale = v.round());
                        _pushLook();
                      },
                    ),
                    // ===== 文字：统一字号 + 颜色 =====
                    _sectionSub('文字', hint: '字号与颜色统一作用于本页所有按钮'),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      activeColor: _accent,
                      title: const Text('自动字号', style: TextStyle(color: Colors.white70, fontSize: 13)),
                      subtitle: const Text('跟随键帽尺寸自动缩放；关掉可手动指定', style: TextStyle(color: Colors.white38, fontSize: 11)),
                      value: _labelSizePx == 0,
                      onChanged: (bool auto) {
                        setState(() => _labelSizePx = auto ? 0 : 14);
                        _pushLook();
                      },
                    ),
                    if (_labelSizePx > 0)
                      _sliderRow(
                        '字号',
                        _labelSizePx.toDouble(),
                        9,
                        20,
                        'px',
                        (double v) {
                          setState(() => _labelSizePx = v.round());
                          _pushLook();
                        },
                      ),
                    Padding(
                      padding: const EdgeInsets.only(top: 4, bottom: 2),
                      child: Row(
                        children: <Widget>[
                          Expanded(
                            child: _colorTile(
                              selected: _labelColor.isEmpty,
                              label: '原包配色',
                              onTap: () {
                                setState(() => _labelColor = '');
                                _pushLook();
                              },
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: _colorTile(
                              selected: _labelColor.toUpperCase() == '#FFFFFF',
                              label: '白',
                              color: Colors.white,
                              onTap: () {
                                setState(() => _labelColor = '#FFFFFF');
                                _pushLook();
                              },
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: _colorTile(
                              selected: _labelColor.toUpperCase() == '#1B2226',
                              label: '深墨',
                              color: const Color(0xFF1B2226),
                              onTap: () {
                                setState(() => _labelColor = '#1B2226');
                                _pushLook();
                              },
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: _colorTile(
                              selected:
                                  _labelColor.toUpperCase() ==
                                  _hexOf(_accent).toUpperCase(),
                              label: '强调色',
                              color: _accent,
                              onTap: () {
                                setState(() => _labelColor = _hexOf(_accent));
                                _pushLook();
                              },
                            ),
                          ),
                        ],
                      ),
                    ),
                    _sectionSub('阴影浮起',
                        hint: '参照 PS 投影：角度可调（0°=右、90°=正下方）、扩展 0'),                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      activeColor: const Color(0xFF4ECCA3),
                      title: const Text('阴影浮空', style: TextStyle(color: Colors.white70, fontSize: 13)),
                      subtitle: const Text('开＝图标下方投影，看起来浮在底色上', style: TextStyle(color: Colors.white38, fontSize: 11)),
                      value: _shadowOn,
                      onChanged: (bool v) {
                        setState(() => _shadowOn = v);
                        _pushShadow();
                      },
                    ),
                    if (_shadowOn) ...<Widget>[
                      _angleRow(),
                      _sliderRow('距离', _shadowDist, 0, 10, 'px',
                        (double v) { setState(() => _shadowDist = v); _pushShadow(); }),
                      _sliderRow('大小', _shadowBlur, 0, 20, 'px',
                        (double v) { setState(() => _shadowBlur = v); _pushShadow(); }),
                      _sliderRow('浓度', _shadowOpacity, 0, 100, '%',
                        (double v) { setState(() => _shadowOpacity = v); _pushShadow(); }),
                    ],
                    // 视频壁纸已挪到皮肤页（2026-11-25 用户要求：
                    //「清除壁纸 ＋选择视频 这些不应当放在皮肤下边？」）。
                    const SizedBox(height: 16),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _sectionSub(String title, {String? hint}) => Padding(
    padding: const EdgeInsets.only(top: 10, bottom: 6),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(title, style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w600)),
        if (hint != null) Text(hint, style: const TextStyle(color: Colors.white38, fontSize: 11)),
      ],
    ),
  );

  /// 图标圆角图例：左=裁圆角（四角切圆融入底色），右=原图（保留方角）。
  Widget _maskLegendTile({required bool rounded, required bool selected}) {
    const Color pageBg = Color(0xFF0E1A16); // 模拟页面底色
    const Color iconFace = Color(0xFF9FB8AC); // 模拟方图面
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: const Color(0xFF1A232C),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: selected ? const Color(0xFF4ECCA3) : Colors.white12,
        ),
      ),
      child: Row(
        children: <Widget>[
          // 迷你示意：页面底色上放一个方形图标。
          Container(
            width: 52,
            height: 52,
            color: pageBg,
            alignment: Alignment.center,
            child: rounded
                ? Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: iconFace,
                      borderRadius: BorderRadius.circular(10),
                    ),
                  )
                : SizedBox(
                    width: 36,
                    height: 36,
                    child: Stack(
                      children: <Widget>[
                        // 四角残留：方图的四个直角露在页面底色上。
                        Positioned(left: 0, top: 0, child: Container(width: 8, height: 8, color: iconFace.withValues(alpha: 0.35))),
                        Positioned(right: 0, top: 0, child: Container(width: 8, height: 8, color: iconFace.withValues(alpha: 0.35))),
                        Positioned(left: 0, bottom: 0, child: Container(width: 8, height: 8, color: iconFace.withValues(alpha: 0.35))),
                        Positioned(right: 0, bottom: 0, child: Container(width: 8, height: 8, color: iconFace.withValues(alpha: 0.35))),
                        Container(width: 36, height: 36, color: iconFace),
                      ],
                    ),
                  ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              rounded ? '四角切圆\n融入底色' : '保留方角\n四角露底',
              style: TextStyle(
                color: selected ? const Color(0xFF4ECCA3) : Colors.white54,
                fontSize: 11,
                height: 1.3,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 阴影角度控件（用户 2026-11-19：「投影界面无角度调置」）。
  ///
  /// 不做 PS 那种可拖表盘：面板本身靠**划动翻页**，表盘上的旋转手势会跟
  /// 翻页/滚动抢事件、让用户误判指令（用户明确指出的问题）。这里只用
  /// 横向滑杆 + 四个方向快捷块 —— 滑杆在自己的命中区内拖动，不会和
  /// 页面划动冲突；方向块一次点到目标角度。
  /// 角度语义同 PS：0°=右、90°=正下方、180°=左、270°=正上方。
  Widget _angleRow() {
    return Column(
      children: <Widget>[
        _sliderRow(
          '角度',
          _shadowAngle.toDouble(),
          0,
          360,
          '°',
          (double v) {
            // 本地保留 0..360（拖到最右显示 360°，滑块不跳回）；落盘时
            // _pushShadow 里 % 360 归一（360≡0，同一方向）。
            setState(() => _shadowAngle = v.round());
            _pushShadow();
          },
          divisions: 72,
        ),
        Padding(
          padding: const EdgeInsets.only(bottom: 4),
          child: Row(
            children: <Widget>[
              const SizedBox(
                width: 44,
                child: Text(
                  '方向',
                  style: TextStyle(color: Colors.white70, fontSize: 13),
                ),
              ),
              _dirTile(0, '右'),
              const SizedBox(width: 8),
              _dirTile(90, '正下'),
              const SizedBox(width: 8),
              _dirTile(180, '左'),
              const SizedBox(width: 8),
              _dirTile(270, '正上'),
            ],
          ),
        ),
      ],
    );
  }

  /// 方向快捷块：点一下把阴影移到该方向（当前角度命中则高亮）。
  Widget _dirTile(int deg, String label) {
    final bool selected = _shadowAngle == deg;
    return Expanded(
      child: GestureDetector(
        onTap: () {
          setState(() => _shadowAngle = deg);
          _pushShadow();
        },
        child: Container(
          height: 40,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected ? _accent.withValues(alpha: 0.18) : _cardBg,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: selected ? _accent : Colors.white12),
          ),
          child: Text(
            '$label $deg°',
            style: TextStyle(
              color: selected ? _accent : Colors.white70,
              fontSize: 11,
            ),
          ),
        ),
      ),
    );
  }

  Widget _sliderRow(
    String label,
    double value,
    double min,
    double max,
    String unit,
    ValueChanged<double> onChanged, {
    int? divisions,
  }) {
    return Row(
      children: <Widget>[
        SizedBox(
          width: 44,
          child: Text(label, style: const TextStyle(color: Colors.white70, fontSize: 13)),
        ),
        Expanded(
          child: Slider(
            value: value.clamp(min, max),
            min: min,
            max: max,
            divisions: divisions ?? (max - min).round(),
            activeColor: const Color(0xFF4ECCA3),
            label: '${value.round()}$unit',
            onChanged: onChanged,
          ),
        ),
        SizedBox(
          width: 56,
          child: Text(
            '${value.round()}$unit',
            textAlign: TextAlign.right,
            style: const TextStyle(color: Colors.white54, fontSize: 12),
          ),
        ),
      ],
    );
  }

  /// 显示页选项块：等宽满排、高 44、居中文字（8px 栅格节奏）。
  Widget _optionTile(bool selected, String label, VoidCallback onTap) => GestureDetector(
    onTap: onTap,
    child: Container(
      height: 44,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        // 选中＝皮肤强调色；未选中＝皮肤卡片底色（不再用写死的藏青）。
        color: selected ? _accent.withValues(alpha: 0.18) : _cardBg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: selected ? _accent : Colors.white12),
      ),
      child: Text(label, style: TextStyle(color: selected ? _accent : Colors.white70, fontSize: 13)),
    ),
  );
}

/// 面板页面板卡：真实图标缩略 + zip 名底条；当前卡=绿描边+「✓当前」徽章，
/// 非当前卡降透明 55% 并提供卡上删除 ×（用户 2026-11-18 汇总要求）。
class _PanelCard extends StatelessWidget {
  const _PanelCard({
    required this.entry,
    required this.loaded,
    required this.selected,
    required this.onTap,
    this.onDelete,
  });

  final LibraryEntry entry;
  final MacroLoadedPanel? loaded;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    return Opacity(
      opacity: selected ? 1.0 : 0.55,
      child: Stack(
        children: <Widget>[
          _PanelTile(
            entry: entry,
            loaded: loaded,
            selected: selected,
            onTap: onTap,
          ),
          if (selected)
            Positioned(
              top: 6,
              right: 6,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: entry.skinForPage(null).glowC.withValues(alpha: 0.9),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: const Text(
                  '✓ 当前',
                  style: TextStyle(color: Color(0xFF0A0F14), fontSize: 10, fontWeight: FontWeight.w500),
                ),
              ),
            ),
          if (!selected && onDelete != null)
            Positioned(
              top: 6,
              right: 6,
              child: InkWell(
                onTap: onDelete,
                child: Container(
                  padding: const EdgeInsets.all(4),
                  decoration: const BoxDecoration(
                    color: Color(0xAA000000),
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(Icons.close, size: 12, color: Colors.white70),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 皮肤芯片（2026-11-20 修正清单「芯片统一样式」）：预设/自定义同款 ——
/// 44 高胶囊、宽度由内容决定、名字 + 键区缩略图；选中态发光色描边；
/// 自定义芯片带 ✏️ 就地编辑。
///
/// 旧版只画两色细带，浅底色上根本看不出这套皮肤铺到界面是什么样；现在
/// 缩略图直接用皮肤的 底色/键色/发光色 画一小块键区，选哪套一眼可见。
class _SkinChip extends StatelessWidget {
  const _SkinChip({
    super.key,
    required this.skin,
    required this.label,
    required this.selected,
    required this.onTap,
    this.onEdit,
  });

  final PanelSkin skin;
  final String label;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback? onEdit;

  /// 40×26 的「界面缩略图」：底色铺满，2×3 小键帽取键色，其中一个键用
  /// 发光色高亮——三色同时出现，且呈现的是铺到面板上的样子而非色条。
  Widget _preview() {
    final bool light =
        ThemeData.estimateBrightnessForColor(skin.background) ==
        Brightness.light;
    return Container(
      width: 40,
      height: 26,
      decoration: BoxDecoration(
        color: skin.background,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(
          color: light ? Colors.black26 : Colors.white24,
          width: 0.8,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(3),
        child: Column(
          children: <Widget>[
            for (int r = 0; r < 2; r++) ...<Widget>[
              Expanded(
                child: Row(
                  children: <Widget>[
                    for (int c = 0; c < 3; c++) ...<Widget>[
                      Expanded(
                        child: Container(
                          margin: const EdgeInsets.symmetric(
                            horizontal: 1.2,
                            vertical: 1,
                          ),
                          decoration: BoxDecoration(
                            color:
                                r == 0 && c == 1
                                    ? Color.lerp(
                                      skin.glowC,
                                      skin.key,
                                      0.35,
                                    )
                                    : skin.key,
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // 莫兰迪浅色档是浅底，白字会糊成一片（用户截图反馈）；按底色亮度切字色。
    final bool light =
        ThemeData.estimateBrightnessForColor(skin.background) ==
        Brightness.light;
    final Color textColor =
        selected
            ? (light
                ? Color.lerp(skin.glowC, Colors.black, 0.55)!
                : skin.glowC)
            : (light ? Colors.black87 : Colors.white.withValues(alpha: 0.88));
    return Material(
      color: skin.background,
      borderRadius: BorderRadius.circular(22),
      child: InkWell(
        borderRadius: BorderRadius.circular(22),
        onTap: onTap,
        child: Container(
          height: 44,
          padding: const EdgeInsets.symmetric(horizontal: 11),
          decoration: BoxDecoration(
            border: Border.all(
              color: selected ? skin.glowC : Colors.white12,
              width: selected ? 2 : 1,
            ),
            borderRadius: BorderRadius.circular(22),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(
                label,
                style: TextStyle(
                  color: textColor,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(width: 6),
              _preview(),
              if (onEdit != null)
                InkWell(
                  onTap: onEdit,
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: Icon(
                      Icons.edit,
                      size: 14,
                      color: light ? Colors.black54 : Colors.white70,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}


/// HSV 取色面：横向饱和度、纵向明度，右缘一条色相竖条（截图参考样式）。
///
/// 手势用 [EagerGestureRecognizer] 独占：取色时立刻赢得竞技场，外层设置
/// 抽屉的列表不会跟着滚。用户之前抱怨过「划动误判」——同一个问题的正向解法。
class _HsvPicker extends StatefulWidget {
  const _HsvPicker({required this.color, required this.onChanged});

  final Color color;
  final ValueChanged<Color> onChanged;

  @override
  State<_HsvPicker> createState() => _HsvPickerState();
}

class _HsvPickerState extends State<_HsvPicker> {
  static const double _barW = 22;
  static const double _gap = 8;

  double _h = 0;
  double _s = 0;
  double _v = 0;
  bool _selfEcho = false;

  @override
  void initState() {
    super.initState();
    _fromColor(widget.color);
  }

  @override
  void didUpdateWidget(_HsvPicker old) {
    super.didUpdateWidget(old);
    // 自己发出去的颜色不回收，否则拖动时色相会被量化值反复覆盖、指针打滑。
    if (!_selfEcho && old.color != widget.color) _fromColor(widget.color);
    _selfEcho = false;
  }

  void _fromColor(Color c) {
    final HSVColor hsv = HSVColor.fromColor(c);
    _h = hsv.hue;
    _s = hsv.saturation;
    _v = hsv.value;
  }

  void _emit() {
    _selfEcho = true;
    widget.onChanged(HSVColor.fromAHSV(1, _h, _s, _v).toColor());
  }

  void _pick(Offset p, Size size) {
    final double svW = size.width - _barW - _gap;
    if (svW <= 0) return;
    if (p.dx <= svW) {
      setState(() {
        _s = (p.dx / svW).clamp(0.0, 1.0);
        _v = (1 - p.dy / size.height).clamp(0.0, 1.0);
      });
    } else {
      setState(() => _h = (p.dy / size.height).clamp(0.0, 1.0) * 360);
    }
    _emit();
  }

  @override
  Widget build(BuildContext context) {
    return RawGestureDetector(
      gestures: <Type, GestureRecognizerFactory>{
        EagerGestureRecognizer:
            GestureRecognizerFactoryWithHandlers<EagerGestureRecognizer>(
          () => EagerGestureRecognizer(),
          (EagerGestureRecognizer _) {},
        ),
      },
      child: LayoutBuilder(
        builder: (BuildContext _, BoxConstraints c) {
          final Size size = Size(c.maxWidth, c.maxHeight);
          return Listener(
            onPointerDown: (PointerDownEvent e) => _pick(e.localPosition, size),
            onPointerMove: (PointerMoveEvent e) => _pick(e.localPosition, size),
            child: CustomPaint(
              size: size,
              painter: _HsvPainter(
                h: _h,
                s: _s,
                v: _v,
                barW: _barW,
                gap: _gap,
              ),
            ),
          );
        },
      ),
    );
  }
}

/// HSV 取色面绘制：色相底 + 白→透明（饱和度）+ 透明→黑（明度）+ 指针圈。
class _HsvPainter extends CustomPainter {
  final double h;
  final double s;
  final double v;
  final double barW;
  final double gap;

  const _HsvPainter({
    required this.h,
    required this.s,
    required this.v,
    required this.barW,
    required this.gap,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final double svW = size.width - barW - gap;
    if (svW <= 0 || size.height <= 0) return;
    final Rect sv = Rect.fromLTWH(0, 0, svW, size.height);
    canvas.drawRect(
      sv,
      Paint()..color = HSVColor.fromAHSV(1, h, 1, 1).toColor(),
    );
    canvas.drawRect(
      sv,
      Paint()
        ..shader = const LinearGradient(
          colors: <Color>[Colors.white, Color(0x00FFFFFF)],
        ).createShader(sv),
    );
    canvas.drawRect(
      sv,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: <Color>[Color(0x00000000), Colors.black],
        ).createShader(sv),
    );
    final Offset dot = Offset(s * svW, (1 - v) * size.height);
    canvas.drawCircle(
      dot,
      7,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..color = Colors.black26,
    );
    canvas.drawCircle(
      dot,
      6,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6
        ..color = Colors.white,
    );

    // 色相条：顶部 0°（红）→ 底部 360°。
    final Rect bar = Rect.fromLTWH(svW + gap, 0, barW, size.height);
    final List<Color> rainbow = <Color>[
      for (int i = 0; i <= 6; i++)
        HSVColor.fromAHSV(1, (i * 60).toDouble() % 360, 1, 1).toColor(),
    ];
    canvas.drawRRect(
      RRect.fromRectAndRadius(bar, const Radius.circular(4)),
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: rainbow,
        ).createShader(bar),
    );
    final double hy = (h % 360) / 360 * size.height;
    final Paint mark = Paint()
      ..color = Colors.white
      ..strokeWidth = 2;
    canvas.drawLine(Offset(bar.left - 4, hy), Offset(bar.left, hy), mark);
    canvas.drawLine(Offset(bar.right, hy), Offset(bar.right + 4, hy), mark);
  }

  @override
  bool shouldRepaint(_HsvPainter old) =>
      old.h != h || old.s != s || old.v != v;
}

/// 自定义皮肤编辑器：三列色位网格（140 标签 / 52 色块 / flex 取色面）
/// + 按下缩放/发光，实时预览。ARGB hex 精调已删（2026-11-20 用户：「红色的
/// 不要了」）。
///
/// 2026-11-19 用户要求「不要点进去，直接展开到当前面板」：编辑器现在支持
/// [inline] 内联模式——不再 push 二级页，而是直接嵌在设置抽屉的「皮肤」
/// 页里就地展开，左右两侧的面板始终可见、改一下立刻能看到效果。
class _SkinEditor extends StatefulWidget {
  const _SkinEditor({
    required this.library,
    this.existing,
    this.inline = false,
    this.onDone,
    this.onPreview,
  });

  final MacroLibrary library;
  final PanelSkin? existing;

  /// true = 嵌在抽屉里（无 Scaffold/AppBar），false = 独立页（保留旧入口）。
  final bool inline;

  /// 内联模式的结果回调：保存=回传皮肤，删除/取消=回传 null。
  final void Function(PanelSkin? skin)? onDone;

  /// 实时预览（2026-11-19 用户：「预览直接在主界面啊」）：每改一处就把
  /// 草稿皮肤回传，抽屉/面板立即换装，保存前就能看到真实效果。
  final void Function(PanelSkin skin)? onPreview;

  @override
  State<_SkinEditor> createState() => _SkinEditorState();
}

class _SkinEditorState extends State<_SkinEditor> {
  PanelSkin? _lastNotified;
  late String _id;
  late TextEditingController _name;
  late int _bg, _key, _glow;
  late double _pressedScale;
  late bool _glowOn;
  int _editing = 0; // 0=底色 1=键色 2=发光色

  int get _current => <int>[_bg, _key, _glow][_editing];
  set _current(int v) {
    if (_editing == 0) _bg = v;
    if (_editing == 1) _key = v;
    if (_editing == 2) _glow = v;
  }

  @override
  void initState() {
    super.initState();
    final PanelSkin? e = widget.existing;
    _id = e?.id ?? 'custom-${const Uuid().v4()}';
    _name = TextEditingController(text: e?.name ?? '我的皮肤');
    _bg = e?.bgColor ?? 0xFF0B1017;
    _key = e?.keyColor ?? 0xFF16202C;
    _glow = e?.glowColor ?? 0xFF4ECCA3;
    _pressedScale = e?.pressedScale ?? 0.92;
    _glowOn = e?.glow ?? true;
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  /// 色位按钮：44 高、选中＝强调色描边（放进 52 的行里垂直居中）。
  Widget _slotButton(int i) {
    final bool selected = _editing == i;
    return GestureDetector(
      onTap: () => setState(() => _editing = i),
      child: Container(
        height: 44,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: selected
              ? const Color(0xFF4ECCA3).withValues(alpha: 0.16)
              : const Color(0xFF1A232C),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: selected ? const Color(0xFF4ECCA3) : Colors.white24,
          ),
        ),
        child: Text(
          <String>['页面底色', '键帽色', '发光色'][i],
          style: TextStyle(
            color: selected ? const Color(0xFF4ECCA3) : Colors.white70,
            fontSize: 12,
          ),
        ),
      ),
    );
  }

  /// 当前色块：52×52（2026-11-20 修正清单）。
  Widget _swatchBox(int v) {
    return Container(
      width: 52,
      height: 52,
      decoration: BoxDecoration(
        color: Color(v),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.white24),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.3),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
    );
  }

  PanelSkin _draftFromState() => PanelSkin(
    id: _id, name: _name.text.isEmpty ? '我的皮肤' : _name.text,
    bgColor: _bg, keyColor: _key, glowColor: _glow,
    pressedScale: _pressedScale, glow: _glowOn,
  );

  static bool _sameDraft(PanelSkin a, PanelSkin b) =>
      a.background == b.background &&
      a.key == b.key &&
      a.glowC == b.glowC &&
      a.name == b.name &&
      a.pressedScale == b.pressedScale &&
      a.glow == b.glow;

  @override
  Widget build(BuildContext context) {
    // 实时预览：本帧构造出的草稿与上次不同（改了颜色/名字/滑杆）就回传。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || widget.onPreview == null) return;
      final PanelSkin cur = _draftFromState();
      if (_lastNotified != null && _sameDraft(_lastNotified!, cur)) return;
      _lastNotified = cur;
      widget.onPreview!.call(cur);
    });
    final List<Widget> bodyChildren = <Widget>[
          // 编辑器内预览块已删（2026-11-19 用户：「预览直接在主界面啊」）——
          // 抽屉是半透明叠加，身后的真实面板就是实时预览，再画一个静态假
          // 键帽纯属多余。
          // 名称 + 保存 + 删除压到一行（2026-11-19 用户：「保存和删除完全可
          // 压到一行」），编辑器整体更紧凑。
          Row(
            children: <Widget>[
              Expanded(
                // 「皮肤名称」标签也删（2026-11-19 用户：「直接用那几个字」）：
                // 输入框里直接就是皮肤名字本身。
                child: TextField(
                  controller: _name,
                  onChanged: (_) => setState(() {}),
                  style: const TextStyle(color: Colors.white, fontSize: 15),
                  // 去掉贯穿式下划线（2026-11-20 修正清单）：卡片本身就是
                  // 分区容器，行间距代替分隔线。
                  decoration: const InputDecoration(
                    isDense: true,
                    border: InputBorder.none,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              ElevatedButton.icon(
                onPressed: () => _save(_draftFromState()),
                icon: const Icon(Icons.save, size: 18),
                label: const Text('保存', style: TextStyle(fontSize: 13)),
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF4ECCA3),
                  foregroundColor: Colors.black87,
                  minimumSize: const Size(0, 40),
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                ),
              ),
              if (widget.existing != null)
                IconButton(
                  onPressed: _deleteSkin,
                  tooltip: '删除',
                  icon: const Icon(Icons.delete_outline, color: Colors.redAccent),
                ),
            ],
          ),
          const SizedBox(height: 12),
          // 颜色编辑（2026-11-19 用户给出的参考样式）：左列三行「色位按钮 +
          // 当前色块」，右侧一块 HSV 取色面（横轴饱和度、纵轴明度，右缘色相条）。
          // 比原来的 12 色板 + RGBA 滑杆更接近专业取色器，也少占两行高度。
          // 三列网格（2026-11-20 修正清单）：140 标签 / 52 色块 / flex 取色
          // 面，gap 16、行高统一 52（标签 44 行内垂直居中），取色面跨满 3 行
          // 且左缘严格落在色块列之后。
          SizedBox(
            height: 188, // 3×52 + 2×16
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                SizedBox(
                  width: 140,
                  child: Column(
                    children: <Widget>[
                      for (int i = 0; i < 3; i++) ...<Widget>[
                        if (i > 0) const SizedBox(height: 16),
                        SizedBox(
                          height: 52,
                          child: Center(child: _slotButton(i)),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: 16),
                SizedBox(
                  width: 52,
                  child: Column(
                    children: <Widget>[
                      for (int i = 0; i < 3; i++) ...<Widget>[
                        if (i > 0) const SizedBox(height: 16),
                        _swatchBox(<int>[_bg, _key, _glow][i]),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: _HsvPicker(
                    color: Color(_current),
                    onChanged: (Color c) => setState(() {
                      // 皮肤色恒不透明：A 通道固定 FF，避免把面板底色调成半透明。
                      _current = 0xFF000000 | (c.toARGB32() & 0x00FFFFFF);
                    }),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          Row(
            children: <Widget>[
              const Text('按下缩放', style: TextStyle(color: Colors.white70, fontSize: 12)),
              Expanded(child: Slider(value: _pressedScale, min: 0.8, max: 1.0, onChanged: (double v) => setState(() => _pressedScale = v))),
            ],
          ),
          // 开关贴右缘，与滑杆行共用同一条左缘线（SwitchListTile 自带内缩
          // 会错位，2026-11-20 修正清单）。
          Row(
            children: <Widget>[
              const Text('按下发光', style: TextStyle(color: Colors.white70, fontSize: 12)),
              const Spacer(),
              Switch(
                value: _glowOn,
                activeColor: const Color(0xFF4ECCA3),
                onChanged: (bool v) => setState(() => _glowOn = v),
              ),
            ],
          ),
        ];
    // 内联模式（2026-11-19 用户要求「不要点进去，直接展开到当前面板」；
    // 后续追加：「编辑『我的皮肤』」标题太占位无用→删；整块融入外层滚动，
    // 与轮播统一上下划，不再有内嵌二级滚动）。
    if (widget.inline) {
      return Container(
        margin: const EdgeInsets.fromLTRB(16, 10, 16, 0),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: const Color(0xFF131A22),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: const Color(0xFF4ECCA3).withValues(alpha: 0.45),
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: bodyChildren,
        ),
      );
    }
    return Scaffold(
      backgroundColor: const Color(0xFF151D26),
      appBar: AppBar(
        backgroundColor: const Color(0xFF151D26),
        title: Text(
          widget.existing == null ? '新建自定义皮肤' : '编辑皮肤',
          style: const TextStyle(color: Colors.white, fontSize: 16),
        ),
        iconTheme: const IconThemeData(color: Colors.white70),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: bodyChildren,
      ),
    );
  }

  /// 保存：写库；内联模式回传给抽屉（就地收起并应用），独立页则 pop 返回。
  void _save(PanelSkin preview) {
    widget.library.saveCustomSkin(preview);
    if (widget.inline) {
      widget.onDone?.call(preview);
    } else {
      Navigator.of(context).pop(preview);
    }
  }

  /// 删除：写库；内联模式回传 null 表示「已删，别应用」。
  void _deleteSkin() {
    widget.library.deleteCustomSkin(_id);
    if (widget.inline) {
      widget.onDone?.call(null);
    } else {
      Navigator.of(context).pop();
    }
  }
}

/// 面板选择弹层：与皮肤弹层同款横排卡片，一张卡片 = 一个已导入面板。
///
/// 卡片配色取该面板自己的皮肤（底色 / 键色 / 发光色），中间画键位缩略网格，
/// 底部 `>_` + 键数；当前面板显示亮边 + 勾。
class _PanelSheet extends StatefulWidget {
  const _PanelSheet({
    required this.entries,
    required this.currentId,
    required this.library,
  });

  final List<LibraryEntry> entries;
  final String? currentId;
  final MacroLibrary library;

  @override
  State<_PanelSheet> createState() => _PanelSheetState();
}

class _PanelSheetState extends State<_PanelSheet> {
  /// 打开弹层时一次性把每个面板读出来，供卡片做真实图标缩略（避免每帧重读）。
  final Map<String, MacroLoadedPanel?> _loaded = <String, MacroLoadedPanel?>{};

  @override
  void initState() {
    super.initState();
    for (final LibraryEntry e in widget.entries) {
      _loaded[e.id] = widget.library.load(e.id);
    }
  }

  @override
  Widget build(BuildContext context) {
    final List<LibraryEntry> entries = widget.entries;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 0),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          const Text(
            '切换面板',
            style: TextStyle(color: Colors.white, fontSize: 15),
          ),
          const SizedBox(height: 4),
          Text(
            '共 ${entries.length} 个，点一张即切换（皮肤随面板各自保留）',
            style: const TextStyle(color: Colors.white54, fontSize: 12),
          ),
          const SizedBox(height: 12),
          SizedBox(
            height: 176,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: entries.length,
              separatorBuilder: (_, __) => const SizedBox(width: 10),
              itemBuilder: (BuildContext _, int i) {
                final LibraryEntry e = entries[i];
                return SizedBox(
                  width: 152,
                  child: _PanelTile(
                    entry: e,
                    loaded: _loaded[e.id],
                    selected: e.id == widget.currentId,
                    onTap: () => Navigator.of(context).pop(e),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _PanelTile extends StatelessWidget {
  const _PanelTile({
    required this.entry,
    required this.loaded,
    required this.selected,
    required this.onTap,
  });

  final LibraryEntry entry;

  /// 该面板已解析的内容，用来画真实图标缩略（缩放打开弹层时批量读好）。
  final MacroLoadedPanel? loaded;
  final bool selected;
  final VoidCallback onTap;

  /// 缩略预览：优先用面板真实按钮图标（与管理页小卡一致）；读不到才退化成色块网格。
  Widget _thumb(PanelSkin skin) {
    final MacroLoadedPanel? l = loaded;
    if (l == null) return _miniGrid(skin);
    final MacroPanel p = l.panel;
    final List<MacroWidget> ws = p.widgets;
    if (ws.isEmpty) return _miniGrid(skin);
    final int cols = p.columns.clamp(1, 6);
    final int rows = (ws.length / cols).ceil().clamp(1, 3);
    return SizedBox(
      height: 34.0 * rows,
      child: Column(
        children: List<Widget>.generate(rows, (int r) {
          return Expanded(
            child: Row(
              children: List<Widget>.generate(cols, (int c) {
                final int idx = r * cols + c;
                if (idx >= ws.length) {
                  return const Expanded(child: SizedBox.shrink());
                }
                return Expanded(
                  child: Padding(
                    padding: const EdgeInsets.all(1),
                    child: _cell(ws[idx], skin),
                  ),
                );
              }),
            ),
          );
        }),
      ),
    );
  }

  Widget _cell(MacroWidget w, PanelSkin skin) {
    final String? guid =
        w.iconRef ?? (w.states.isNotEmpty ? w.states.first.iconRef : null);
    final String? abs = loaded?.iconAbsolutePath(guid);
    if (abs != null) {
      final File f = File(abs);
      if (f.existsSync()) {
        return Image.file(
          f,
          fit: BoxFit.contain,
          errorBuilder: (_, __, ___) => _blankCell(skin),
        );
      }
    }
    return _blankCell(skin);
  }

  Widget _blankCell(PanelSkin skin) => Container(
    decoration: BoxDecoration(
      color: Colors.white.withValues(alpha: 0.06),
      borderRadius: BorderRadius.circular(3),
      border: Border.all(color: skin.glowC.withValues(alpha: 0.28)),
    ),
  );

  /// 底行计数：多页面板显示「N 页 · 总键数」，单页仍是「N 键」。
  String _countLabel() {
    final MacroLoadedPanel? l = loaded;
    if (l == null || l.pageCount < 2) return '${entry.keyCount} 键';
    final int total = l.allPages.fold(
      0,
      (int n, MacroPanel p) => n + p.widgets.length,
    );
    return '${l.pageCount} 页 · $total 键';
  }

  /// 键位缩略网格：固定 5 列（不足 5 键按实际数），最多 3 行，超出部分忽略。
  Widget _miniGrid(PanelSkin skin) {
    final int count = entry.keyCount;
    final int cols = count >= 5 ? 5 : (count < 1 ? 1 : count);
    final int rows = ((count < 1 ? 1 : count) / cols).ceil().clamp(1, 3);
    return SizedBox(
      height: 20,
      child: Column(
        children: List<Widget>.generate(
          rows,
          (int r) => Expanded(
            child: Row(
              children: List<Widget>.generate(
                cols,
                (int c) {
                  final int idx = r * cols + c;
                  final bool filled = idx < count;
                  return Expanded(
                    child: Container(
                      margin: const EdgeInsets.all(1),
                      decoration: BoxDecoration(
                        color: filled
                            ? skin.key
                            : Colors.white.withValues(alpha: 0.04),
                        borderRadius: BorderRadius.circular(2),
                        border: Border.all(
                          color: filled
                              ? skin.glowC.withValues(alpha: 0.55)
                              : Colors.white.withValues(alpha: 0.08),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final PanelSkin skin = entry.skin;
    return Material(
      color: skin.background,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            border: Border.all(
              color: selected ? skin.glowC : Colors.white12,
              width: selected ? 2 : 1,
            ),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      entry.displayTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: selected ? skin.glowC : Colors.white,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (selected)
                    Icon(Icons.check, size: 14, color: skin.glowC),
                ],
              ),
              const Spacer(),
              _thumb(skin),
              const SizedBox(height: 8),
              Row(
                children: <Widget>[
                  Text(
                    '>_',
                    style: TextStyle(
                      color: selected ? skin.glowC : Colors.white38,
                      fontSize: 13,
                      fontFamily: 'monospace',
                    ),
                  ),
                  const Spacer(),
                  Text(
                    _countLabel(),
                    style: const TextStyle(color: Colors.white38, fontSize: 11),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 一页的图标/文字规格：放缩百分比、字号、文字颜色。
/// 编码成一行 'scale,size,color' 存在 LibraryEntry 里（每页可各设一套）。
class _Look {
  /// 放缩百分比（100 = 按格子适配的原始尺寸）。
  final int scale;

  /// 字号（0 = 自动跟随键帽）。
  final int size;

  /// 文字颜色 '#RRGGBB'；空串 = 保留各键原包配色。
  final String color;

  const _Look(this.scale, this.size, this.color);

  double get scaleFactor => scale / 100.0;

  static _Look parse(String raw) {
    final List<String> p = raw.split(',');
    final int s = (int.tryParse(p.isNotEmpty ? p[0] : '') ?? 100).clamp(40, 150);
    final int z = (p.length > 1 ? (int.tryParse(p[1]) ?? 0) : 0).clamp(0, 20);
    final String c = p.length > 2 ? p[2].trim() : '';
    return _Look(s, z, c);
  }
}

/// 内置视频选择面板（2026-11-19）：只列系统媒体库里的视频文件——
/// 「选择时应当自动过滤出支持的格式。现在进入选择没有返回？」的解法：
/// 不再进系统 DocumentsUI，自己的卡片自带 ✕ 返回，点行即选。
class _VideoChooser extends StatelessWidget {
  const _VideoChooser({required this.videos});

  final List<Map<String, dynamic>> videos;

  static String _fmtSize(dynamic bytes) {
    final double b = (bytes is num ? bytes : 0).toDouble();
    if (b >= 1024 * 1024 * 1024) return '${(b / 1024 / 1024 / 1024).toStringAsFixed(1)}GB';
    if (b >= 1024 * 1024) return '${(b / 1024 / 1024).toStringAsFixed(1)}MB';
    return '${(b / 1024).toStringAsFixed(0)}KB';
  }

  static String _fmtDuration(dynamic ms) {
    final int m = ((ms is num ? ms : 0) / 60000).floor();
    final int s = (((ms is num ? ms : 0) % 60000) / 1000).round();
    return '$m:${s.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      width: MediaQuery.of(context).size.width * 0.62,
      constraints: const BoxConstraints(maxHeight: 520),
      decoration: BoxDecoration(
        color: const Color(0xFF131A22),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0x554ECCA3)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          // 头部：标题 + ✕ 返回（用户：系统选择器「没有返回」）。
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 4, 6),
            child: Row(
              children: <Widget>[
                const Text(
                  '选择视频壁纸',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const Spacer(),
                IconButton(
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close, color: Colors.white70, size: 20),
                  tooltip: '返回',
                ),
              ],
            ),
          ),
          const Divider(height: 1, color: Colors.white12),
          Flexible(
            child: ListView.builder(
              shrinkWrap: true,
              padding: const EdgeInsets.symmetric(vertical: 4),
              itemCount: videos.length,
              itemBuilder: (BuildContext _, int i) {
                final Map<String, dynamic> v = videos[i];
                return InkWell(
                  onTap: () => Navigator.of(context).pop(v['path'] as String),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                    child: Row(
                      children: <Widget>[
                        const Icon(Icons.videocam, color: Color(0xFF4ECCA3), size: 20),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            (v['name'] ?? '').toString(),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: Colors.white, fontSize: 13),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          '${_fmtDuration(v['duration'])} · ${_fmtSize(v['size'])}',
                          style: const TextStyle(color: Colors.white38, fontSize: 11),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// 内置 zip 选择面板（2026-11-19 用户：「导入 zip 也是同理，原来的太差了」）：
/// 只列媒体库里的 zip、自带 ✕ 返回；点行回传原始路径（由原生 stageZip 搬运）。
class _ZipChooser extends StatelessWidget {
  const _ZipChooser({required this.zips});

  final List<Map<String, dynamic>> zips;

  static String _fmtSize(dynamic bytes) {
    final double b = (bytes is num ? bytes : 0).toDouble();
    if (b >= 1024 * 1024 * 1024) return '${(b / 1024 / 1024 / 1024).toStringAsFixed(1)}GB';
    if (b >= 1024 * 1024) return '${(b / 1024 / 1024).toStringAsFixed(1)}MB';
    return '${(b / 1024).toStringAsFixed(0)}KB';
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      width: MediaQuery.of(context).size.width * 0.62,
      constraints: const BoxConstraints(maxHeight: 520),
      decoration: BoxDecoration(
        color: const Color(0xFF131A22),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0x554ECCA3)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 4, 6),
            child: Row(
              children: <Widget>[
                const Text(
                  '选择面板 zip',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const Spacer(),
                IconButton(
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close, color: Colors.white70, size: 20),
                  tooltip: '返回',
                ),
              ],
            ),
          ),
          const Divider(height: 1, color: Colors.white12),
          Flexible(
            child: ListView.builder(
              shrinkWrap: true,
              padding: const EdgeInsets.symmetric(vertical: 4),
              itemCount: zips.length,
              itemBuilder: (BuildContext _, int i) {
                final Map<String, dynamic> z = zips[i];
                return InkWell(
                  onTap: () => Navigator.of(context).pop(z['path'] as String),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                    child: Row(
                      children: <Widget>[
                        const Icon(Icons.folder_zip, color: Color(0xFF4ECCA3), size: 20),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            (z['name'] ?? '').toString(),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: Colors.white, fontSize: 13),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          _fmtSize(z['size']),
                          style: const TextStyle(color: Colors.white38, fontSize: 11),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
