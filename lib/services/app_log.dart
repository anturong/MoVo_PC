/// App-wide log: in-memory ring (shown by debug screen) + optional disk sink.
///
/// 2142：新增 [installDiskSink] 把每条日志镜像到原生落盘文件（10 天滚动）。
/// 默认 sink 为空——纯 Dart 单测里没有 MethodChannel，保持原有内存行为不变，
/// 只有 App 真正的 main() 才会安装磁盘 sink。
class AppLog {
  static final List<String> _lines = [];
  static const int _maxLines = 500;

  /// 原生落盘回调：(level, tag, msg)。由 [installDiskSink] 安装。
  static void Function(String level, String tag, String msg)? _sink;

  /// 安装落盘 sink。重复安装是幂等的（只保留最后一个）。
  static void installDiskSink(void Function(String level, String tag, String msg) sink) {
    _sink = sink;
  }

  /// 仅供测试/热重启：卸载 sink 回到纯内存模式。
  static void uninstallDiskSink() => _sink = null;

  static void add(String message) => log('I', 'Dart', message);

  /// 记录一条带级别与来源的日志。
  static void log(String level, String tag, String message) {
    final now = DateTime.now();
    final hh = now.hour.toString().padLeft(2, '0');
    final mm = now.minute.toString().padLeft(2, '0');
    final ss = now.second.toString().padLeft(2, '0');
    _lines.add('[$hh:$mm:$ss] $level/$tag $message');
    if (_lines.length > _maxLines) {
      _lines.removeRange(0, _lines.length - _maxLines);
    }
    final sink = _sink;
    if (sink != null) {
      try {
        sink(level, tag, message);
      } catch (_) {
        // 落盘失败绝不影响主流程（原生侧也有同样的吞异常策略）。
      }
    }
  }

  /// 记录异常（含堆栈首行），用于全局错误捕获。
  static void error(String tag, Object error, [StackTrace? stack]) {
    final firstFrame = stack == null ? '' : stack.toString().split('\n').take(3).join(' | ');
    log('E', tag, '$error${firstFrame.isNotEmpty ? ' @ $firstFrame' : ''}');
  }

  static String get text => _lines.isEmpty ? '' : _lines.join('\n');

  static void clear() => _lines.clear();

  /// 异步读取落盘日志全文（Debug 页用；未安装 sink 时返回内存日志）。
  static Future<String> readDisk({int maxLines = 2000}) async {
    final reader = _reader;
    if (reader == null) return text;
    try {
      return await reader(maxLines: maxLines);
    } catch (_) {
      return text;
    }
  }

  static Future<String> Function({int maxLines})? _reader;
  static void installDiskReader(Future<String> Function({int maxLines}) reader) =>
      _reader = reader;
}
