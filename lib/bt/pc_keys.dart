// PC（WSS）键盘的键名映射：把手机键帽翻译成 PC 端 server.py `key` 协议
// 认的键名 / 修饰键。
//
// PC 协议（D:\PCBuild\server.py:486 起）：`{"type":"key","key":...,"mods":[...]}`
// → input_ops.combo_for + send_combo。支持 a-z、0-9、符号、enter/esc/tab/space/
// backspace/delete/方向键/home/end/page up/page down/f1-f12；大写字母与上档符号
// 由 combo_for 依据 shift 自动补，手机端只传基础字符。
//
// 本文件是纯函数，不依赖 Flutter，便于单测。
import 'hid_codes.dart';
import 'key_layouts.dart';

/// 键帽标签（小写）→ PC 协议键名。
const Map<String, String> _kPcNamedKeys = <String, String>{
  'space': 'space',
  'enter': 'enter',
  'return': 'enter',
  'backspace': 'backspace',
  'tab': 'tab',
  'esc': 'esc',
  'escape': 'esc',
  'delete': 'delete',
  'del': 'delete',
  'up': 'up',
  'down': 'down',
  'left': 'left',
  'right': 'right',
  'home': 'home',
  'end': 'end',
  'pgup': 'page up',
  'pagedown': 'page down',
  'pgdn': 'page down',
  'caps': 'caps lock',
  'capslock': 'caps lock',
  'num': 'num lock',
  'numlock': 'num lock',
  'scroll': 'scroll lock',
  'scrolllock': 'scroll lock',
  'f1': 'f1',
  'f2': 'f2',
  'f3': 'f3',
  'f4': 'f4',
  'f5': 'f5',
  'f6': 'f6',
  'f7': 'f7',
  'f8': 'f8',
  'f9': 'f9',
  'f10': 'f10',
  'f11': 'f11',
  'f12': 'f12',
};

/// 可直接透传的单字符符号（PC 端 combo_for 负责按基础键 + shift 处理）。
const String _kPcSymbols = "`-=[];',./\\";

/// 导航角色（touchpad 三键条 / 方向键）→ PC 协议键名。
String? pcKeyNameOfRole(String? role) {
  switch (role) {
    case 'up':
      return 'up';
    case 'down':
      return 'down';
    case 'left':
      return 'left';
    case 'right':
      return 'right';
    case 'ok':
      return 'enter';
    case 'back':
      return 'esc';
    case 'home':
      return 'home';
    default:
      return null;
  }
}

/// 锁键 HID 键码 → PC 协议键名（顶栏三灯点击走这条）。
String? pcKeyNameOfLockCode(int code) {
  switch (code) {
    case 0x39:
      return 'caps lock';
    case 0x53:
      return 'num lock';
    case 0x47:
      return 'scroll lock';
    default:
      return null;
  }
}

/// 锁键 HID 键码 → 本地灯状态字段名（caps / num / scroll）。
String? lockStateKeyOf(int code) {
  switch (code) {
    case 0x39:
      return 'caps';
    case 0x53:
      return 'num';
    case 0x47:
      return 'scroll';
    default:
      return null;
  }
}

/// Consumer 媒体键 → PC 协议键名；不可映射（亮度/睡眠等）返回 null。
///
/// Fn 打开后 F 行会解析成 [HidAction.consumer]（mute / 音量 / 播放控制），
/// PC 模式必须翻译成 keyboard 库认的媒体键名，否则 Fn 媒体键在 WSS 下无效。
String? pcKeyNameOfAction(HidAction? action) {
  if (action == null || action.report != kReportConsumer) return null;
  switch (action.code) {
    case ConsumerUsage.mute:
      return 'volume mute';
    case ConsumerUsage.volumeDown:
      return 'volume down';
    case ConsumerUsage.volumeUp:
      return 'volume up';
    case ConsumerUsage.previousTrack:
      return 'previous track';
    case ConsumerUsage.playPause:
      return 'play/pause';
    case ConsumerUsage.nextTrack:
      return 'next track';
    default:
      return null;
  }
}

/// 有符号单字节解码（鼠标报文 dx/dy/wheel 是 int8）。
int int8Of(int byte) => byte > 127 ? byte - 256 : byte;

/// 键帽 → PC 协议键名；映射不到返回 null（调用方跳过，绝不误发）。
///
/// 顺序：显式命名键 → 单字符字母/数字/符号 → 导航角色 → HID 键码反查。
/// 最后一步专门照顾空格键：它的 `label` 是空串，只有 action code（0x2C）。
String? pcKeyNameOf(KeyDef k) {
  final String label = k.label;

  final String? named = _kPcNamedKeys[label.toLowerCase()];
  if (named != null) return named;

  if (label.length == 1) {
    final String lower = label.toLowerCase();
    final bool alphaNum = RegExp(r'^[a-z0-9]$').hasMatch(lower);
    if (alphaNum || _kPcSymbols.contains(lower)) return lower;
  }

  final String? byRole = pcKeyNameOfRole(k.navRole);
  if (byRole != null) return byRole;

  final int? code = k.action?.code;
  if (code != null) {
    for (final MapEntry<String, int> e in kHidKeyCodes.entries) {
      if (e.value != code) continue;
      final String key = e.key.toLowerCase();
      final String? byName = _kPcNamedKeys[key];
      if (byName != null) return byName;
      if (key.length == 1) {
        final bool alphaNum = RegExp(r'^[a-z0-9]$').hasMatch(key);
        if (alphaNum || _kPcSymbols.contains(key)) return key;
      }
      return null;
    }
  }
  return null;
}

/// HID 修饰键位掩码 → PC 协议 mods 列表（顺序固定，便于断言）。
List<String> modsOf(int modifier) => <String>[
      if ((modifier & (kModLCtrl | kModRCtrl)) != 0) 'ctrl',
      if ((modifier & (kModLShift | kModRShift)) != 0) 'shift',
      if ((modifier & (kModLAlt | kModRAlt)) != 0) 'alt',
      if ((modifier & (kModLWin | kModRWin)) != 0) 'windows',
    ];
