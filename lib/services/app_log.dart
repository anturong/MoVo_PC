/// App-wide in-memory log, shown by the debug screen and mirrored to the PC
/// when debug mode is on.
class AppLog {
  static final List<String> _lines = [];
  static const int _maxLines = 500;

  static void add(String message) {
    final now = DateTime.now();
    final hh = now.hour.toString().padLeft(2, '0');
    final mm = now.minute.toString().padLeft(2, '0');
    final ss = now.second.toString().padLeft(2, '0');
    _lines.add('[$hh:$mm:$ss] $message');
    if (_lines.length > _maxLines) {
      _lines.removeRange(0, _lines.length - _maxLines);
    }
  }

  static String get text => _lines.isEmpty ? '' : _lines.join('\n');

  static void clear() => _lines.clear();
}
