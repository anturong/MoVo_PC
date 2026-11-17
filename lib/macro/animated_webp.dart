import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

/// 动画 WebP 图标播放器。
///
/// Flutter 的 `Image` widget 对动画 WebP 只画第一帧，没有内置多帧播放，
/// 所以这里用 `ui.instantiateImageCodec` 拿到全部帧 + 每帧时长，自己定时切换。
///
/// 用法限制（也是安全边界）：
///  * 只给 `pack.json` 里 `isAnimated=true` 的图标用，静态图仍走 `Image.file`。
///  * 帧数与总时长都设上限，异常/超大文件直接降级为静态首帧，不拖垮面板。
class AnimatedWebpIcon extends StatefulWidget {
  final File file;
  final BoxFit fit;

  const AnimatedWebpIcon({
    super.key,
    required this.file,
    this.fit = BoxFit.contain,
  });

  @override
  State<AnimatedWebpIcon> createState() => _AnimatedWebpIconState();
}

class _AnimatedWebpIconState extends State<AnimatedWebpIcon> {
  static const int _maxFrames = 60; // 超过就当异常，降级静态

  final List<ui.Image> _frames = <ui.Image>[];
  final List<int> _durationsMs = <int>[];
  Timer? _timer;
  int _index = 0;
  bool _failed = false;
  int _loadToken = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant AnimatedWebpIcon oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.file.path != widget.file.path) {
      _reset();
      _load();
    }
  }

  void _reset() {
    _timer?.cancel();
    _timer = null;
    for (final ui.Image img in _frames) {
      img.dispose();
    }
    _frames.clear();
    _durationsMs.clear();
    _index = 0;
    _failed = false;
  }

  Future<void> _load() async {
    final int token = ++_loadToken;
    try {
      final Uint8List bytes = await widget.file.readAsBytes();
      if (!mounted || token != _loadToken) return;
      final ui.Codec codec = await ui.instantiateImageCodec(bytes);
      if (!mounted || token != _loadToken) {
        codec.dispose();
        return;
      }
      final int count = codec.frameCount;
      if (count <= 1 || count > _maxFrames) {
        // 单帧或异常多帧：走静态，交给上层 Image.file 更稳。
        codec.dispose();
        if (mounted && token == _loadToken) {
          setState(() => _failed = true);
        }
        return;
      }
      final List<ui.Image> frames = <ui.Image>[];
      final List<int> durs = <int>[];
      for (int i = 0; i < count; i++) {
        final ui.FrameInfo f = await codec.getNextFrame();
        frames.add(f.image);
        durs.add(f.duration.inMilliseconds.clamp(16, 2000));
      }
      codec.dispose();
      if (!mounted || token != _loadToken) {
        for (final ui.Image img in frames) {
          img.dispose();
        }
        return;
      }
      setState(() {
        _frames
          ..clear()
          ..addAll(frames);
        _durationsMs
          ..clear()
          ..addAll(durs);
        _index = 0;
      });
      _schedule();
    } catch (_) {
      if (mounted && token == _loadToken) {
        setState(() => _failed = true);
      }
    }
  }

  void _schedule() {
    _timer?.cancel();
    if (_frames.length <= 1) return;
    final int ms = _durationsMs[_index % _durationsMs.length];
    _timer = Timer(Duration(milliseconds: ms), () {
      if (!mounted) return;
      setState(() => _index = (_index + 1) % _frames.length);
      _schedule();
    });
  }

  @override
  void dispose() {
    _loadToken++;
    _timer?.cancel();
    for (final ui.Image img in _frames) {
      img.dispose();
    }
    _frames.clear();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_failed || _frames.isEmpty) {
      // 降级：静态首帧（不能用 Image.file，动画 webp 它也只画第一帧，
      // 但至少能出图；这里直接用 Image.file 保证和普通图标一致）。
      return Image.file(
        widget.file,
        fit: widget.fit,
        gaplessPlayback: true,
        errorBuilder: (_, __, ___) => const SizedBox.shrink(),
      );
    }
    final ui.Image img = _frames[_index % _frames.length];
    return RawImage(image: img, fit: widget.fit, filterQuality: FilterQuality.medium);
  }
}
