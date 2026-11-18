import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import 'macro_library.dart';
import 'macro_manifest.dart';
import 'macro_page_nav.dart';
import 'macro_zip_loader.dart';

/// MacroDeck 面板管理页（从面板页顶栏「设置」进入，MacroDeck 专用）。
///
/// 一行小卡列出已导入面板，**头部是该面板真实按钮图标拼的缩略预览**（各不一样，
/// 一眼分清用到哪套），套用主页「连接主机」4 卡的样式：圆角卡 / 深色预览区 / 标题 / 说明。
/// 点卡 = 设当前；右上 × = 移除；底部导入 zip。面板多了分页（每页 4 张 2×2）。
class MacroPanelManageScreen extends StatefulWidget {
  const MacroPanelManageScreen({super.key, required this.library});

  final MacroLibrary library;

  @override
  State<MacroPanelManageScreen> createState() => _MacroPanelManageScreenState();
}

class _MacroPanelManageScreenState extends State<MacroPanelManageScreen> {
  static const int _perPage = 4;
  static const Color _bg = Color(0xFF151D26);
  static const Color _accent = Color(0xFF4ECCA3);

  List<LibraryEntry> _entries = <LibraryEntry>[];
  String? _currentId;
  int _page = 0;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  void _refresh() {
    setState(() {
      _entries = widget.library.entries();
      _currentId = widget.library.currentId();
      final int maxPage = ((_entries.length - 1) / _perPage).floor();
      if (maxPage < 0) {
        _page = 0;
      } else if (_page > maxPage) {
        _page = maxPage;
      }
    });
  }

  /// 换页导航方式：常驻侧栏 / 划动翻页 / 两者都开。存 index.json 的 `pageNav`。
  void _setPageNav(String mode) {
    if (MacroPageNav.mode == mode) return;
    setState(() => MacroPageNav.mode = mode);
    widget.library.setPageNav(mode);
  }

  Future<void> _import() async {
    setState(() => _busy = true);
    try {
      final FilePickerResult? result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: <String>['zip'],
        withData: false,
      );
      final String? path = result?.files.single.path;
      if (path != null) {
        final LibraryEntry e = widget.library.importZip(path);
        widget.library.setCurrent(e.id);
        // 导入后跳到最后一页，直接看到新面板。
        _page = ((widget.library.entries().length - 1) / _perPage).floor();
        _refresh();
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              '导入失败：${e.toString().replaceFirst('MacroManifestException: ', '')}',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _remove(LibraryEntry e) async {
    final bool? ok = await showDialog<bool>(
      context: context,
      builder:
          (BuildContext ctx) => AlertDialog(
            backgroundColor: const Color(0xFF1E2730),
            title: const Text('移除面板', style: TextStyle(color: Colors.white)),
            content: Text(
              '移除「${e.name}」？面板将从手机删除（Download 里的原 zip 不受影响）。',
              style: const TextStyle(color: Colors.white70),
            ),
            actions: <Widget>[
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(false),
                child: const Text('取消'),
              ),
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(true),
                child: const Text('移除', style: TextStyle(color: Colors.orange)),
              ),
            ],
          ),
    );
    if (ok != true) return;
    widget.library.remove(e.id);
    _refresh();
  }

  void _setCurrent(LibraryEntry e) {
    widget.library.setCurrent(e.id);
    _refresh();
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text('当前面板：${e.name}')));
  }

  @override
  Widget build(BuildContext context) {
    final int maxPage = ((_entries.length - 1) / _perPage).floor();
    final int start = _page * _perPage;
    final List<LibraryEntry> pageEntries =
        _entries.isEmpty
            ? <LibraryEntry>[]
            : _entries.sublist(
              start,
              (start + _perPage).clamp(0, _entries.length),
            );

    return Scaffold(
      backgroundColor: _bg,
      appBar: AppBar(
        backgroundColor: _bg,
        elevation: 0,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back, color: Colors.white70),
          onPressed: () => Navigator.of(context).pop(),
        ),
        title: const Text(
          '面板管理',
          style: TextStyle(color: Colors.white, fontSize: 16),
        ),
        actions: <Widget>[
          if (maxPage > 0)
            Center(
              child: Padding(
                padding: const EdgeInsets.only(right: 16),
                child: Text(
                  '${_page + 1} / ${maxPage + 1}',
                  style: const TextStyle(color: _accent, fontSize: 13),
                ),
              ),
            ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 10, 14, 0),
              child: Row(
                children: <Widget>[
                  const Text(
                    '页面导航',
                    style: TextStyle(color: Colors.white70, fontSize: 13),
                  ),
                  const SizedBox(width: 10),
                  for (final String m in MacroPageNav.options)
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: GestureDetector(
                        onTap: () => _setPageNav(m),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 6,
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
                              fontSize: 12,
                              color:
                                  MacroPageNav.mode == m
                                      ? _accent
                                      : Colors.white70,
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            Expanded(
              child:
                  _entries.isEmpty
                      ? const Center(
                        child: Text(
                          '还没有面板，点下方「导入 zip」添加',
                          style: TextStyle(color: Colors.white54, fontSize: 14),
                        ),
                      )
                      : GridView.count(
                        // 2026-11-18 用户要求「用小卡片，能看清样式就可以」：
                        // 2 列大卡占空间太多，改 3 列紧凑小卡，一屏能看更多面板。
                        crossAxisCount: 3,
                        padding: const EdgeInsets.all(10),
                        mainAxisSpacing: 10,
                        crossAxisSpacing: 10,
                        childAspectRatio: 2.7,
                        children: <Widget>[
                          for (final LibraryEntry e in pageEntries)
                            _PanelCard(
                              entry: e,
                              library: widget.library,
                              isCurrent: e.id == _currentId,
                              onTap: () => _setCurrent(e),
                              onRemove: () => _remove(e),
                            ),
                        ],
                      ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 6, 14, 14),
              child: Row(
                children: <Widget>[
                  IconButton(
                    icon: const Icon(Icons.chevron_left, color: Colors.white70),
                    onPressed: _page > 0 ? () => setState(() => _page--) : null,
                  ),
                  Expanded(
                    child:
                        _busy
                            ? const Center(
                              child: CircularProgressIndicator(color: _accent),
                            )
                            : OutlinedButton.icon(
                              onPressed: _import,
                              icon: const Icon(Icons.file_open),
                              label: const Text('导入 zip'),
                              style: OutlinedButton.styleFrom(
                                foregroundColor: _accent,
                                side: const BorderSide(color: _accent),
                              ),
                            ),
                  ),
                  IconButton(
                    icon: const Icon(
                      Icons.chevron_right,
                      color: Colors.white70,
                    ),
                    onPressed:
                        _page < maxPage ? () => setState(() => _page++) : null,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 单张面板小卡：套用主页「连接主机」4 卡样式，头部是真实按钮缩略预览。
class _PanelCard extends StatelessWidget {
  const _PanelCard({
    required this.entry,
    required this.library,
    required this.isCurrent,
    required this.onTap,
    required this.onRemove,
  });

  final LibraryEntry entry;
  final MacroLibrary library;
  final bool isCurrent;
  final VoidCallback onTap;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final MacroLoadedPanel? loaded = library.load(entry.id);
    return Material(
      color: isCurrent ? const Color(0xFF1E3530) : const Color(0xFF222B33),
      borderRadius: BorderRadius.circular(11),
      child: InkWell(
        borderRadius: BorderRadius.circular(11),
        onTap: onTap,
        child: Stack(
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(7, 7, 7, 6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  // 小卡缩略图：只放第一行按钮，占满卡片剩余高度（卡片已压扁）。
                  Expanded(
                    child: Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(4),
                      decoration: BoxDecoration(
                        color: const Color(0xFF181F26),
                        borderRadius: BorderRadius.circular(7),
                      ),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(5),
                        child:
                            loaded == null
                                ? const Center(
                                  child: Icon(
                                    Icons.broken_image_outlined,
                                    color: Colors.white30,
                                    size: 16,
                                  ),
                                )
                                : _PanelThumb(loaded: loaded),
                      ),
                    ),
                  ),
                  const SizedBox(height: 5),
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: Text(
                          entry.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Color(0xFFE7EBEF),
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      if (isCurrent)
                        const Padding(
                          padding: EdgeInsets.only(left: 3),
                          child: Text(
                            '当前',
                            style: TextStyle(
                              color: Color(0xFF4ECCA3),
                              fontSize: 9,
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${entry.keyCount} 键 · ${entry.dateLabel}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Color(0xFF6F7A83),
                      fontSize: 9,
                      height: 1.15,
                    ),
                  ),
                ],
              ),
            ),
            Positioned(
              top: 3,
              right: 3,
              child: InkWell(
                onTap: onRemove,
                child: Container(
                  width: 19,
                  height: 19,
                  decoration: const BoxDecoration(
                    color: Color(0x99333B44),
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(
                    Icons.close,
                    size: 12,
                    color: Colors.white70,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 头部缩略预览：小卡只显示第一行按钮，能看出这套面板的样式即可。
/// 原来铺满整卡的 GridView 在 3 列小卡（40px 高）里会把图标挤没。
class _PanelThumb extends StatelessWidget {
  const _PanelThumb({required this.loaded});

  final MacroLoadedPanel loaded;

  @override
  Widget build(BuildContext context) {
    final MacroPanel p = loaded.panel;
    final int cols = p.columns.clamp(1, 8);
    // 只取第一行：够认出样式，且高度可控。
    final List<MacroWidget> firstRow =
        p.widgets.take(cols).toList(growable: false);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        for (final MacroWidget w in firstRow)
          Expanded(
            child: Padding(padding: const EdgeInsets.all(1.5), child: _thumbCell(w)),
          ),
      ],
    );
  }

  Widget _thumbCell(MacroWidget w) {
    final String? guid =
        w.iconRef ?? (w.states.isNotEmpty ? w.states.first.iconRef : null);
    final String? abs = loaded.iconAbsolutePath(guid);
    if (abs != null) {
      final File f = File(abs);
      if (f.existsSync()) {
        return ClipRRect(
          borderRadius: BorderRadius.circular(2),
          child: Image.file(
            f,
            fit: BoxFit.contain,
            errorBuilder: (_, __, ___) => const _FallbackCell(),
          ),
        );
      }
    }
    return const _FallbackCell();
  }
}

class _FallbackCell extends StatelessWidget {
  const _FallbackCell();

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white10,
        borderRadius: BorderRadius.circular(2),
      ),
    );
  }
}
