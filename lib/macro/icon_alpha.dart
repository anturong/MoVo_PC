import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

/// 软件 C ①：图标透明通道混合包处理。
///
/// 同一个面板库里，有的图标组带透明通道、有的没有，必须逐图判定、分流渲染，
/// 不能按包一刀切。最终判据用**解码后的 RGBA 像素**，格式标志只做预筛。

/// 纯函数：解码后的 RGBA 像素是否算「四角真透明」。
///
/// 判据（与 docs/ICON_ALPHA_MIXED_2026-11-18.md 一致）：
///   hasUsableAlpha = 全图存在 alpha<250 的像素 AND 四角 8×8 块平均 alpha<250
/// 加「四角」条件是为了让四角透出键帽底色；只有内部半透明阴影、四角仍实心的
/// 图标仍走兜底蒙板。阈值写成常量，配单测，避免把抗锯齿误判成透明。
///
/// [rgba] 为 rawRgba（每像素 4 字节 R,G,B,A），[w]/[h] 为像素尺寸。
bool hasUsableAlpha(
  Uint8List rgba,
  int w,
  int h, {
  int alphaThreshold = 250,
  int cornerSize = 8,
}) {
  if (w <= 0 || h <= 0 || rgba.length < w * h * 4) return false;
  bool anyTransparent = false;
  // 四角各取 cornerSize×cornerSize 块，累计 alpha 与像素数。
  final int cs = cornerSize < w ? cornerSize : w;
  final int rs = cornerSize < h ? cornerSize : h;
  int tlSum = 0, trSum = 0, blSum = 0, brSum = 0;
  for (int y = 0; y < h; y++) {
    for (int x = 0; x < w; x++) {
      final int a = rgba[(y * w + x) * 4 + 3];
      if (a < alphaThreshold) anyTransparent = true;
      final bool inTop = y < rs;
      final bool inBottom = y >= h - rs;
      final bool inLeft = x < cs;
      final bool inRight = x >= w - cs;
      if (inTop && inLeft) tlSum += a;
      if (inTop && inRight) trSum += a;
      if (inBottom && inLeft) blSum += a;
      if (inBottom && inRight) brSum += a;
    }
  }
  if (!anyTransparent) return false;
  final int count = cs * rs;
  // 四块里只要有任意一块平均 alpha 仍 ≥ 阈值，就不算「四角透明」。
  final bool cornersTransparent =
      tlSum / count < alphaThreshold &&
      trSum / count < alphaThreshold &&
      blSum / count < alphaThreshold &&
      brSum / count < alphaThreshold;
  return cornersTransparent;
}

/// 同步格式预筛（免费，只读文件前若干字节）：从 WebP 头判断「很可能带通道」。
///
/// 返回 true 只表示值得走像素判定；最终结论永远以 [hasUsableAlpha] 为准。
/// - VP8 基础块：一定无通道 → false
/// - VP8X 且 ALPHA 位(0x10)置位且存在 ALPH 块：很可能透明 → true
bool likelyTransparentByHeader(List<int> head) {
  if (head.length < 16) return false;
  final String fmt = String.fromCharCodes(head, 12, 16);
  if (fmt == 'VP8 ') return false;
  if (fmt != 'VP8X') return false;
  if (head.length < 24) return false;
  if ((head[20] & 0x10) == 0) return false;
  // 在头部窗口里找 ALPH 块标记（ALPH = alpha plane）。
  for (int i = 12; i + 8 <= head.length; i++) {
    if (head[i] == 0x41 &&
        head[i + 1] == 0x4C &&
        head[i + 2] == 0x50 &&
        head[i + 3] == 0x48) {
      return true;
    }
  }
  return false;
}

/// 带缓存的透明探针：同一文件（路径+长度+mtime+算法版本）只解码一次。
class IconAlphaCache {
  IconAlphaCache._();
  static final IconAlphaCache I = IconAlphaCache._();

  static const String _algo = 'alpha_v1';
  final Map<String, bool> _cache = <String, bool>{};

  String _key(File f, int len, int mtime) =>
      '${f.path}|$len|$mtime|$_algo';

  /// 清除缓存（切包/算法升级时可调用）。
  void clear() => _cache.clear();

  /// 判定文件是否「四角真透明」。失败一律按无通道（走蒙板）兜底。
  Future<bool> probe(File f) async {
    int len = 0, mtime = 0;
    try {
      final FileStat st = f.statSync();
      len = st.size;
      mtime = st.modified.millisecondsSinceEpoch;
    } catch (_) {
      return false;
    }
    final String key = _key(f, len, mtime);
    final bool? hit = _cache[key];
    if (hit != null) return hit;

    // 同步预筛：VP8 基础块直接判无通道，省去解码。
    bool result = false;
    try {
      final RandomAccessFile raf = f.openSync();
      final List<int> head = raf.readSync(64);
      raf.closeSync();
      if (likelyTransparentByHeader(head)) {
        final Uint8List bytes = await f.readAsBytes();
        final ui.Codec codec = await ui.instantiateImageCodec(bytes);
        final ui.FrameInfo frame = await codec.getNextFrame();
        final ByteData? bd = await frame.image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        );
        codec.dispose();
        if (bd != null) {
          result = hasUsableAlpha(
            bd.buffer.asUint8List(),
            frame.image.width,
            frame.image.height,
          );
        }
      }
    } catch (_) {
      result = false;
    }
    _cache[key] = result;
    return result;
  }
}
