import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/app_log.dart';
import '../services/orientation.dart';
import '../services/runtime_log.dart';
import '../version.dart';

class DebugScreen extends StatefulWidget {
  const DebugScreen({super.key});

  @override
  State<DebugScreen> createState() => _DebugScreenState();
}

class _DebugScreenState extends State<DebugScreen> {
  String _logs = '';
  // 0 = 落盘日志（10 天滚动，全面）；1 = 本次内存日志。
  int _source = 0;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    // 日志页是竖屏长文本，锁竖屏。
    lockPortraitOnly();
    _refresh();
  }

  @override
  void dispose() {
    lockPortraitOnly();
    super.dispose();
  }

  Future<void> _refresh() async {
    setState(() => _loading = true);
    final String text = _source == 0
        ? await AppLog.readDisk(maxLines: 3000)
        : AppLog.text;
    if (!mounted) return;
    setState(() {
      _logs = text.isEmpty ? '日志为空' : text;
      _loading = false;
    });
  }

  void _switchSource(int source) {
    setState(() => _source = source);
    _refresh();
  }

  Future<void> _clear() async {
    AppLog.clear();
    if (_source == 0) await RuntimeLog.clearDisk();
    _refresh();
  }

  Widget _sourceChip(String label, int source) {
    final bool active = _source == source;
    return SizedBox(
      height: 40,
      child: TextButton(
        onPressed: () => _switchSource(source),
        style: TextButton.styleFrom(
          foregroundColor: active ? const Color(0xFF4ECCA3) : Colors.white54,
          shape: const RoundedRectangleBorder(borderRadius: BorderRadius.zero),
        ),
        child: Text(label),
      ),
    );
  }

  void _copy() {
    Clipboard.setData(ClipboardData(text: _logs));
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('日志已复制到剪贴板'),
          duration: Duration(seconds: 2),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF121212),
      appBar: AppBar(
        title: const Text('调试日志'),
        backgroundColor: const Color(0xFF1A1A2E),
        foregroundColor: Colors.white,
        actions: [
          IconButton(
            icon: const Icon(Icons.copy, color: Colors.white70),
            tooltip: '复制日志',
            onPressed: _copy,
          ),
          IconButton(
            icon: const Icon(Icons.refresh, color: Colors.white70),
            tooltip: '刷新',
            onPressed: _refresh,
          ),
          IconButton(
            icon: const Icon(Icons.delete_outline, color: Colors.white70),
            tooltip: '清除日志',
            onPressed: _clear,
          ),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(40),
          child: Row(
            children: [
              _sourceChip('落盘（10天）', 0),
              _sourceChip('本次内存', 1),
            ],
          ),
        ),
      ),
      body: Stack(
        children: [
          GestureDetector(
            onLongPress: _copy,
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 28),
              child: SelectableText(
                _logs,
                style: const TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 11,
                  color: Color(0xFF4ECCA3),
                  height: 1.4,
                ),
              ),
            ),
          ),
          if (_loading)
            const Center(child: CircularProgressIndicator(color: Color(0xFF4ECCA3))),
          Positioned(
            left: 0,
            right: 0,
            bottom: 4,
            child: Center(
              child: Text(
                'v${AppVersion.version} · ${_source == 0 ? "落盘/10天" : "内存/本次"}',
                style: const TextStyle(
                  fontSize: 10,
                  color: Color(0xFF555555),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
