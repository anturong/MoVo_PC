import 'dart:io';

import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';

/// 动态视频壁纸：循环播放用户提供的 MP4/WebM，只铺在背景层。
/// - 静音、循环、自动播放；不参与按键命中（外层 IgnorePointer）。
/// - 4K 源在手机上软解很重，用 [MacroLibrary] 落盘后由播放器按屏幕尺寸解码。
/// - 页面不可见 / 被软拟态压制时上层通过 [active] 暂停，省电。
class VideoWallpaper extends StatefulWidget {
  final File? file;
  final bool active;
  final Color fallback;

  const VideoWallpaper({
    super.key,
    required this.file,
    required this.fallback,
    this.active = true,
  });

  @override
  State<VideoWallpaper> createState() => _VideoWallpaperState();
}

class _VideoWallpaperState extends State<VideoWallpaper> {
  VideoPlayerController? _controller;

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(covariant VideoWallpaper old) {
    super.didUpdateWidget(old);
    if (old.file?.path != widget.file?.path) {
      _disposeController();
      _sync();
    } else if (old.active != widget.active) {
      _applyActive();
    }
  }

  Future<void> _sync() async {
    final File? f = widget.file;
    if (f == null || !f.existsSync()) return;
    final VideoPlayerController c = VideoPlayerController.file(f);
    _controller = c;
    try {
      await c.initialize();
      if (!mounted || _controller != c) {
        await c.dispose();
        return;
      }
      await c.setLooping(true);
      await c.setVolume(0);
      await c.play();
      _applyActive();
      if (mounted) setState(() {});
    } catch (_) {
      // 播放失败：保持下层纯色兜底，不影响按键。
      if (mounted) setState(() => _controller = null);
    }
  }

  void _applyActive() {
    final VideoPlayerController? c = _controller;
    if (c == null || !c.value.isInitialized) return;
    if (widget.active && !c.value.isPlaying) {
      c.play();
    } else if (!widget.active && c.value.isPlaying) {
      c.pause();
    }
  }

  void _disposeController() {
    final VideoPlayerController? c = _controller;
    _controller = null;
    c?.dispose();
  }

  @override
  void dispose() {
    _disposeController();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final VideoPlayerController? c = _controller;
    if (c == null || !c.value.isInitialized) {
      return SizedBox.expand(child: ColoredBox(color: widget.fallback));
    }
    return SizedBox.expand(
      child: FittedBox(
        fit: BoxFit.cover,
        child: SizedBox(
          width: c.value.size.width,
          height: c.value.size.height,
          child: VideoPlayer(c),
        ),
      ),
    );
  }
}
