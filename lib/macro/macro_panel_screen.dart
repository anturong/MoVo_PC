import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../services/orientation.dart';
import 'macro_manifest.dart';
import 'macro_zip_loader.dart';

/// 软件 C：MacroDeck 便携包面板页。
///
/// 与软件 A（语音到 PC）/ 软件 B（电视蓝牙键盘）并列，独立页面、独立生命周期。
/// 不占蓝牙 HID 注册、不碰 WS 单例连接——发键通过 [onKey] 回调交给主页现有通道。
///
/// 职责边界：解析出的 flows 只做「短按 → press-key → key 消息」这一条翻译；
/// 不执行 MacroDeck 插件、不解释其它 blockType（降级为灰块 + 提示）。
class MacroPanelScreen extends StatefulWidget {
  /// 发键回调：(键名, 修饰键列表)。由主页注入，接到现有 WS 的 `key` 消息。
  final Future<void> Function(String key, List<String> mods)? onKey;

  const MacroPanelScreen({super.key, this.onKey});

  @override
  State<MacroPanelScreen> createState() => _MacroPanelScreenState();
}

class _MacroPanelScreenState extends State<MacroPanelScreen> {
  MacroLoadedPanel? _loaded;
  String? _error;
  bool _loading = false;
  final Map<String, int> _stateIndex = <String, int>{}; // widgetId -> 当前态序号

  static const Color _bg = Color(0xFF0B1017);
  static const Color _accent = Color(0xFF4ECCA3);

  @override
  void initState() {
    super.initState();
    // 复用键盘页的方向接管位：面板页同样全屏横屏，防止主页竖屏请求抢方向。
    lockLandscapeKeyboard();
  }

  @override
  void dispose() {
    unlockKeyboardOrientation();
    super.dispose();
  }

  Future<void> _pickAndLoad() async {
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
      final Directory support = await getApplicationSupportDirectory();
      // 解压放后台线程？zip 最大 40 MB / 200 MB 解压，Isolate 更稳；
      // 但 loader 用同步 IO，先直接跑（真机 6 MB 包 < 1s），后续量大再切 Isolate。
      final MacroLoadedPanel loaded =
          const MacroZipLoader().load(path, support.path);
      if (!mounted) return;
      setState(() {
        _loaded = loaded;
        _stateIndex.clear();
        for (final MacroWidget w in loaded.panel.widgets) {
          if (w.stateMode && w.states.isNotEmpty) {
            int idx = 0;
            if (w.activeStateId != null) {
              final int found =
                  w.states.indexWhere((MacroState s) => s.id == w.activeStateId);
              if (found >= 0) idx = found;
            }
            _stateIndex[w.id] = idx;
          }
        }
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString().replaceFirst('MacroManifestException: ', '');
        _loading = false;
      });
    }
  }

  /// 按钮点击：短按动作 → key 消息；多态按钮同时推进状态。
  Future<void> _onTap(MacroWidget w) async {
    final MacroAction? a = w.shortPressAction;
    if (a != null) {
      if (a.isPressKey && a.key.isNotEmpty) {
        final int times = a.repeat < 1 ? 1 : a.repeat > 20 ? 20 : a.repeat;
        for (int i = 0; i < times; i++) {
          await widget.onKey?.call(a.pcKey, a.pcMods);
        }
        HapticFeedback.lightImpact();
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

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg)));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _bg,
      appBar: AppBar(
        backgroundColor: _bg,
        elevation: 0,
        leading: IconButton(
          icon: const Icon(Icons.close, color: Colors.white70),
          tooltip: '返回',
          onPressed: () => Navigator.of(context).pop(),
        ),
        title: Text(
          _loaded?.panel.name ?? 'MacroDeck 面板',
          style: const TextStyle(color: Colors.white, fontSize: 16),
        ),
        actions: <Widget>[
          TextButton.icon(
            onPressed: _loading ? null : _pickAndLoad,
            icon: const Icon(Icons.file_open, size: 18),
            label: Text(_loaded == null ? '导入 zip' : '换面板'),
            style: TextButton.styleFrom(foregroundColor: _accent),
          ),
        ],
      ),
      body: SafeArea(child: _buildBody()),
    );
  }

  Widget _buildBody() {
    if (_loading) {
      return const Center(
        child: CircularProgressIndicator(color: _accent),
      );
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
                onPressed: _pickAndLoad,
                style: ElevatedButton.styleFrom(backgroundColor: _accent),
                child: const Text('重新选择 zip'),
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
                onPressed: _pickAndLoad,
                icon: const Icon(Icons.file_open),
                label: const Text('选择 zip'),
                style: ElevatedButton.styleFrom(backgroundColor: _accent),
              ),
            ],
          ),
        ),
      );
    }

    final MacroPanel p = loaded.panel;
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints c) {
        const double pad = 10;
        final double cellW = (c.maxWidth - pad * (p.columns + 1)) / p.columns;
        final double cellH = (c.maxHeight - pad * (p.rows + 1)) / p.rows;
        return GridView.count(
          crossAxisCount: p.columns,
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
                onTap: () => _onTap(w),
              ),
          ],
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
  final VoidCallback onTap;

  const _MacroKey({
    required this.widget,
    required this.stateIndex,
    required this.resolveIcon,
    required this.onTap,
  });

  @override
  State<_MacroKey> createState() => _MacroKeyState();
}

class _MacroKeyState extends State<_MacroKey> {
  bool _pressed = false;
  static const Color _card = Color(0xFF16202C);

  Color _hexColor(String hex, Color fallback) {
    final String h = hex.replaceFirst('#', '');
    if (h.length != 6 && h.length != 8) return fallback;
    final int? v = int.tryParse(h.length == 6 ? 'FF$h' : h, radix: 16);
    return v == null ? fallback : Color(v);
  }

  @override
  Widget build(BuildContext context) {
    final MacroWidget w = widget.widget;
    final bool hasStates = w.stateMode && w.states.isNotEmpty;
    final MacroState? state =
        hasStates ? w.states[widget.stateIndex.clamp(0, w.states.length - 1)] : null;
    final String label = state?.label ?? w.label;
    final String? iconGuid = state?.iconRef ?? w.iconRef;
    final File? iconFile = widget.resolveIcon(iconGuid);
    final Color bg = _hexColor(w.backgroundColor, _card);

    return GestureDetector(
      onTapDown: (_) => setState(() => _pressed = true),
      onTapUp: (_) => setState(() => _pressed = false),
      onTapCancel: () => setState(() => _pressed = false),
      onTap: widget.onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 80),
        decoration: BoxDecoration(
          color: _pressed ? bg.withAlpha(200) : bg,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: hasStates ? const Color(0xFF4ECCA3) : Colors.white12,
            width: hasStates ? 1.5 : 1,
          ),
        ),
        child: Stack(
          alignment: Alignment.center,
          children: <Widget>[
            if (iconFile != null && iconFile.existsSync())
              Positioned.fill(
                child: Padding(
                  padding: const EdgeInsets.all(6),
                  child: Image.file(
                    iconFile,
                    fit: BoxFit.contain,
                    errorBuilder: (_, __, ___) => const SizedBox.shrink(),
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
    );
  }
}
