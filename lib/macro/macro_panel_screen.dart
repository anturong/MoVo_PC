import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../bt/key_sound.dart';
import '../services/orientation.dart';
import '../services/pad_bridge.dart';
import 'animated_webp.dart';
import 'macro_library.dart';
import 'macro_manifest.dart';
import 'macro_panel_manage_screen.dart';
import 'panel_skin.dart';
import 'macro_zip_loader.dart';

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

/// 翻页方式（多页面板怎么翻）：存 library index 的 `pageNav` 字段，跨面板共用。
///
/// 用户要求「划动翻页或者边框选择菜单，允许用户设置」——三种模式任选，
/// 默认两者都开：能划、也能点屏幕左右边缘弹页面菜单。
class MacroPageNav {
  static const String swipe = 'swipe';
  static const String edge = 'edge';
  static const String both = 'both';

  static String mode = both;

  static bool get canSwipe => mode == swipe || mode == both;
  static bool get canEdge => mode == edge || mode == both;

  static String labelOf(String m) {
    switch (m) {
      case swipe:
        return '滑动翻页';
      case edge:
        return '边缘菜单';
      default:
        return '两者都开';
    }
  }

  static String hintOf(String m) {
    switch (m) {
      case swipe:
        return '左右划动切换页面，屏幕边缘不拦手';
      case edge:
        return '点屏幕左/右边缘弹页面菜单';
      default:
        return '既能划动，也能点边缘弹菜单';
    }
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

class _MacroPanelScreenState extends State<MacroPanelScreen> {
  MacroLoadedPanel? _loaded;
  LibraryEntry? _entry;
  MacroLibrary? _library;
  String? _error;
  bool _loading = false;
  final Map<String, int> _stateIndex = <String, int>{}; // widgetId -> 当前态序号
  int _pageIndex = 0; // 多页面板（profile 多个 folders）当前页，0 起
  final PageController _pageCtrl = PageController();

  static const Color _bg = Color(0xFF0B1017);
  static const Color _accent = Color(0xFF4ECCA3);
  // 顶栏矮 chip 行配色，跟蓝牙页一致（深色胶囊 + 白字 + 墨绿强调）。
  static const Color _chipBg = Color(0xFF222C36);
  static const Color _ink = Color(0xFFE6EBF0);
  static const Color _ok = Color(0xFF4CAF50);
  static const Color _warn = Color(0xFFFFB74D);

  /// 当前生效皮肤（默认墨绿）。底色/按下特效从 [PanelSkin] 取。
  PanelSkin get _skin => _entry?.skin ?? kPanelSkins.first;

  /// WS/PC 连接状态（主页把通道 attach 到 PadBridge，这里只读）。
  bool get _connected => PadBridge.I.connected;

  @override
  void initState() {
    super.initState();
    // 复用键盘页的方向接管位：面板页同样全屏横屏，防止主页竖屏请求抢方向。
    lockLandscapeKeyboard();
    // 沉浸式全屏：隐藏状态栏/手势条，让矮标头顶到屏幕最上（和蓝牙键盘页一致）。
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    _initLibrary();
  }

  /// 建库并自动加载当前面板——解决"每次重装/重进都要重新选 zip"。
  Future<void> _initLibrary() async {
    try {
      final Directory support = await getApplicationSupportDirectory();
      final MacroLibrary lib = MacroLibrary(support.path);
      final LibraryEntry? cur = lib.currentEntry();
      final MacroLoadedPanel? loaded = lib.loadCurrent();
      final String nav = lib.pageNav();
      if (nav.isNotEmpty) MacroPageNav.mode = nav;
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

  /// 管理页返回后可能换了当前面板/皮肤——重新从库加载。
  Future<void> _reloadFromLibrary() async {
    final MacroLibrary? lib = _library;
    if (lib == null) return;
    final LibraryEntry? cur = lib.currentEntry();
    final MacroLoadedPanel? loaded = lib.loadCurrent();
    if (!mounted) return;
    setState(() {
      _entry = cur;
      _loaded = loaded;
      _stateIndex.clear();
      _pageIndex = 0;
    });
    _resetPageView();
  }

  /// 打开顶栏「设置」——面板管理页（导入/移除/设当前/缩略预览）。
  Future<void> _openManage() async {
    final MacroLibrary? lib = _library;
    if (lib == null) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => MacroPanelManageScreen(library: lib),
      ),
    );
    await _reloadFromLibrary();
  }

  /// 打开顶栏「皮肤」——选预设（底色 + 按下特效），存进当前面板。
  Future<void> _openSkinPicker() async {
    final MacroLibrary? lib = _library;
    final LibraryEntry? entry = _entry;
    if (lib == null || entry == null) {
      _toast('先导入一个面板再换肤');
      return;
    }
    final PanelSkin? picked = await showModalBottomSheet<PanelSkin>(
      context: context,
      backgroundColor: const Color(0xFF151D26),
      isScrollControlled: true,
      builder: (BuildContext ctx) => _SkinSheet(currentId: entry.skinId),
    );
    if (picked == null || !mounted) return;
    lib.setSkin(entry.id, picked.id);
    setState(() => _entry = lib.currentEntry());
  }

  /// 顶栏「切换」：弹卡片列表选面板（与皮肤弹层同款横排卡片，一张一个面板）。
  Future<void> _openPanelPicker() async {
    final MacroLibrary? lib = _library;
    if (lib == null) return;
    final List<LibraryEntry> all = lib.entries();
    if (all.isEmpty) {
      _toast('还没有面板，先去「设置」导入 zip');
      return;
    }
    final String? curId = _entry?.id;
    final LibraryEntry? picked = await showModalBottomSheet<LibraryEntry>(
      context: context,
      backgroundColor: const Color(0xFF151D26),
      isScrollControlled: true,
      builder: (BuildContext ctx) => _PanelSheet(
        entries: all,
        currentId: curId,
        library: lib,
      ),
    );
    if (picked == null || !mounted || picked.id == curId) return;
    lib.setCurrent(picked.id);
    final MacroLoadedPanel? loaded = lib.load(picked.id);
    if (!mounted) return;
    setState(() {
      _entry = lib.currentEntry();
      _loaded = loaded;
      _stateIndex.clear();
      _pageIndex = 0;
    });
    _resetPageView();
    _toast('已切换：${picked.name}');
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
      _toast('已删除面板：${entry.name}');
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

  /// 记翻页方式：内存立即生效 + 落盘（跨面板共用）。
  void _setPageNav(String mode) {
    if (MacroPageNav.mode == mode) return;
    setState(() => MacroPageNav.mode = mode);
    _library?.setPageNav(mode);
    KeySound.tap();
  }

  /// 页面菜单：列出所有页（点一页即跳）＋ 翻页方式三选一。
  Future<void> _openPageSheet() async {
    final MacroLoadedPanel? l = _loaded;
    if (l == null || l.pageCount < 2) return;
    final List<MacroPanel> pages = l.allPages;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF151D26),
      isScrollControlled: true,
      builder:
          (BuildContext ctx) => StatefulBuilder(
            builder:
                (BuildContext ctx, StateSetter setSheet) => Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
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
                      const SizedBox(height: 12),
                      const Text(
                        '页面',
                        style: TextStyle(color: Colors.white, fontSize: 15),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '共 ${pages.length} 页，点一页即切换',
                        style: const TextStyle(
                          color: Colors.white54,
                          fontSize: 12,
                        ),
                      ),
                      const SizedBox(height: 10),
                      ...List<Widget>.generate(pages.length, (int i) {
                        final bool cur = i == _pageIndex;
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: GestureDetector(
                            onTap: () {
                              Navigator.of(ctx).pop();
                              _goPage(i);
                            },
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 10,
                              ),
                              decoration: BoxDecoration(
                                color:
                                    cur
                                        ? const Color(0xFF1E2B33)
                                        : const Color(0xFF1A232C),
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(
                                  color: cur ? _accent : Colors.white12,
                                ),
                              ),
                              child: Row(
                                children: <Widget>[
                                  Text(
                                    '${i + 1}',
                                    style: TextStyle(
                                      color: cur ? _accent : Colors.white38,
                                      fontSize: 13,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Text(
                                      pages[i].name,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color:
                                            cur ? Colors.white : Colors.white70,
                                        fontSize: 13.5,
                                      ),
                                    ),
                                  ),
                                  Text(
                                    '${pages[i].widgets.length} 键',
                                    style: const TextStyle(
                                      color: Colors.white38,
                                      fontSize: 11.5,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        );
                      }),
                      const SizedBox(height: 6),
                      const Text(
                        '翻页方式',
                        style: TextStyle(color: Colors.white, fontSize: 13.5),
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: <Widget>[
                          for (final String m in <String>[
                            MacroPageNav.swipe,
                            MacroPageNav.edge,
                            MacroPageNav.both,
                          ])
                            Padding(
                              padding: const EdgeInsets.only(right: 8),
                              child: GestureDetector(
                                onTap: () {
                                  _setPageNav(m);
                                  setSheet(() {});
                                },
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 7,
                                  ),
                                  decoration: BoxDecoration(
                                    color:
                                        MacroPageNav.mode == m
                                            ? _accent.withValues(alpha: 0.16)
                                            : const Color(0xFF1A232C),
                                    borderRadius: BorderRadius.circular(8),
                                    border: Border.all(
                                      color:
                                          MacroPageNav.mode == m
                                              ? _accent
                                              : Colors.white12,
                                    ),
                                  ),
                                  child: Text(
                                    MacroPageNav.labelOf(m),
                                    style: TextStyle(
                                      color:
                                          MacroPageNav.mode == m
                                              ? _accent
                                              : Colors.white70,
                                      fontSize: 12.5,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        MacroPageNav.hintOf(MacroPageNav.mode),
                        style: const TextStyle(
                          color: Colors.white38,
                          fontSize: 11.5,
                        ),
                      ),
                    ],
                  ),
                ),
          ),
    );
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
    return Scaffold(
      backgroundColor: _bg,
      body: SafeArea(
        top: false, // 沉浸式全屏，标头顶到屏幕最上（左右下安全区仍保留）。
        child: Container(
          color: _skin.background,
          child: Column(
            children: <Widget>[
              // 矮 chip 顶栏——照蓝牙页同款排法（×Close | 切换 | 皮肤 | 连接 | 声音 | 设置）。
              SizedBox(height: 30 * s, child: _buildTopBar(s)),
              Expanded(child: _withPageEdges(_buildBody())),
            ],
          ),
        ),
      ),
    );
  }

  /// 顶栏：单行 chip，内容与蓝牙页同构（关闭 / 切换 / 皮肤 / 连接 / 声音 / 设置）。
  Widget _buildTopBar(double s) {
    final bool conn = _connected;
    final Color connTint = conn ? _ok : _warn;
    final PanelSkin skin = _skin;
    final Widget left = Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        _chip(
          s,
          icon: Icons.close,
          label: 'Close',
          onTap: () => Navigator.of(context).maybePop(),
        ),
        _chip(
          s,
          icon: Icons.swap_horiz,
          label: '切换',
          onTap: _loading ? null : _openPanelPicker,
        ),
        // 皮肤 chip 放在 MacroDeck 自己标头这一行（用户指定「他自己的这个位置」）。
        // 平时显示当前皮肤名 + 发光色圆点，点开选 6 套预设。
        _chip(
          s,
          icon: Icons.palette_outlined,
          label: skin.name,
          swatch: skin.glowC,
          onTap: _entry == null || _loading ? null : _openSkinPicker,
        ),
        // 页码 chip：多页面板才出现，点开「页面」弹层（选页 + 设翻页方式）。
        if ((_loaded?.pageCount ?? 1) > 1)
          _chip(
            s,
            icon: Icons.layers_outlined,
            label: '${_pageIndex + 1}/${_loaded!.pageCount} 页',
            onTap: _loading ? null : _openPageSheet,
          ),
        _chip(
          s,
          icon: conn ? Icons.cloud_done : Icons.cloud_off,
          label: conn ? '已连接' : '未连接',
          tintOverride: connTint,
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
        _chip(
          s,
          icon: Icons.tune,
          label: '设置',
          onTap: _loading ? null : _openManage,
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
          decoration: const BoxDecoration(
            color: _chipBg,
            shape: BoxShape.circle,
          ),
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
          decoration: BoxDecoration(
            color: _chipBg,
            borderRadius: BorderRadius.circular(8 * s),
          ),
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
    Color? tintOverride,
  }) {
    final Color tint = tintOverride ?? (active ? _accent : _ink);
    return Padding(
      padding: EdgeInsets.only(right: 6 * s),
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: EdgeInsets.symmetric(horizontal: 9 * s),
          decoration: BoxDecoration(
            color: _chipBg,
            borderRadius: BorderRadius.circular(8 * s),
            border: Border.all(
              color: active ? _accent : Colors.transparent,
              width: 0.8,
            ),
          ),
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
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints c) {
        const double pad = 10;
        final double cellW = (c.maxWidth - pad * (p.columns + 1)) / p.columns;
        final double cellH = (c.maxHeight - pad * (p.rows + 1)) / p.rows;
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
                skin: skin,
              ),
          ],
        );
      },
    );
  }

  /// 边缘热区：多页 + 边缘菜单模式时，左右各一条透明窄条，点开页面菜单。
  /// 只占 26px 宽，面板本身有 10px padding，不会压到键上。
  Widget _withPageEdges(Widget child) {
    final MacroLoadedPanel? l = _loaded;
    if (l == null || l.pageCount < 2 || !MacroPageNav.canEdge) return child;
    return Stack(
      children: <Widget>[
        Positioned.fill(child: child),
        _edgeTab(Alignment.centerLeft, Icons.chevron_left, -1),
        _edgeTab(Alignment.centerRight, Icons.chevron_right, 1),
      ],
    );
  }

  Widget _edgeTab(Alignment align, IconData icon, int dir) {
    return Align(
      alignment: align,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _openPageSheet,
        child: Container(
          width: 26,
          height: 120,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: dir < 0 ? Alignment.centerLeft : Alignment.centerRight,
              end: dir < 0 ? Alignment.centerRight : Alignment.centerLeft,
              colors: <Color>[
                Colors.white.withValues(alpha: 0.07),
                Colors.transparent,
              ],
            ),
            borderRadius: BorderRadius.horizontal(
              left: Radius.circular(dir < 0 ? 8 : 0),
              right: Radius.circular(dir > 0 ? 8 : 0),
            ),
          ),
          child: Icon(
            icon,
            size: 18,
            color: Colors.white.withValues(alpha: 0.16),
          ),
        ),
      ),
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
  final PanelSkin skin;

  const _MacroKey({
    required this.widget,
    required this.stateIndex,
    required this.resolveIcon,
    required this.isAnimatedIcon,
    required this.onTap,
    required this.skin,
  });

  @override
  State<_MacroKey> createState() => _MacroKeyState();
}

class _MacroKeyState extends State<_MacroKey> {
  bool _pressed = false;
  bool _glow = false; // 松手后的余辉标记（约 250ms）
  Timer? _glowTimer;

  @override
  void dispose() {
    _glowTimer?.cancel();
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

    return GestureDetector(
      onTapDown: (_) => _onDown(),
      onTapUp: (_) => _onUp(),
      onTapCancel: () => _onUp(),
      onTap: widget.onTap,
      child: AnimatedScale(
        scale: _pressed ? skin.pressedScale : 1.0,
        duration: const Duration(milliseconds: 90),
        curve: Curves.easeOut,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 90),
          decoration: BoxDecoration(
            color:
                _pressed
                    ? glowColor.withAlpha(60)
                    : (_glow ? glowColor.withAlpha(28) : bg),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: borderColor, width: borderWidth),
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
          ),
          child: Stack(
            alignment: Alignment.center,
            children: <Widget>[
              if (iconFile != null && iconFile.existsSync())
                Positioned.fill(
                  child: Padding(
                    padding: const EdgeInsets.all(6),
                    child:
                        iconAnimated
                            // 动画 webp：逐帧播放（Image.file 只会画第一帧）。
                            ? AnimatedWebpIcon(
                              key: ValueKey<String>(iconFile.path),
                              file: iconFile,
                              fit: BoxFit.contain,
                            )
                            : Image.file(
                              iconFile,
                              fit: BoxFit.contain,
                              errorBuilder:
                                  (_, __, ___) => const SizedBox.shrink(),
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
                      color: _hexColor(w.labelColor, Colors.white),
                      fontSize: w.fontSize > 0 ? w.fontSize.toDouble() : 13,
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

/// 皮肤选择弹层：6 套现成预设（底色 + 按下特效），点选即返回。
class _SkinSheet extends StatelessWidget {
  const _SkinSheet({required this.currentId});

  final String currentId;

  @override
  Widget build(BuildContext context) {
    // 横向滑动卡片（照「键盘外观 · 选择主题」样式）：名字 + 色带 + 符号。
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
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
          const SizedBox(height: 12),
          const Text(
            '面板皮肤（底色 + 按下特效）',
            style: TextStyle(color: Colors.white, fontSize: 15),
          ),
          const SizedBox(height: 4),
          const Text(
            '只作用于当前面板，切换面板各自保留',
            style: TextStyle(color: Colors.white54, fontSize: 12),
          ),
          const SizedBox(height: 12),
          SizedBox(
            height: 112,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: kPanelSkins.length,
              separatorBuilder: (_, __) => const SizedBox(width: 10),
              itemBuilder: (BuildContext _, int i) {
                final PanelSkin s = kPanelSkins[i];
                return SizedBox(
                  width: 118,
                  child: _SkinTile(
                    skin: s,
                    selected: s.id == currentId,
                    onTap: () => Navigator.of(context).pop(s),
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

class _SkinTile extends StatelessWidget {
  const _SkinTile({
    required this.skin,
    required this.selected,
    required this.onTap,
  });

  final PanelSkin skin;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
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
              Text(
                skin.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: selected ? skin.glowC : Colors.white,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const Spacer(),
              // 色带预览（底色 → 按键色 → 发光色），照参考主题卡。
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: SizedBox(
                  height: 20,
                  width: double.infinity,
                  child: Row(
                    children: <Widget>[
                      Expanded(child: Container(color: skin.background)),
                      Expanded(child: Container(color: skin.key)),
                      Expanded(child: Container(color: skin.glowC)),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                '>_',
                style: TextStyle(
                  color: selected ? skin.glowC : Colors.white38,
                  fontSize: 13,
                  fontFamily: 'monospace',
                ),
              ),
            ],
          ),
        ),
      ),
    );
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
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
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
          const SizedBox(height: 12),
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
                      entry.name,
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
