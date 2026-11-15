// 软件 B（手机当电视的蓝牙键盘）专用 HID 常量。
// 与软件 A（MoVo PC 的 WS / 端口 / 服务）完全无关，不 import 任何现有界面。

/// Report ID。描述符有四个顶层集合：键盘 + Consumer + 鼠标 + 手柄。
/// 全量描述符 = keyboardCollection 65 + consumerCollection 25 +
/// mouseCollection 54 + gamepadCollection 85 = **229B**
/// （见 BluetoothHidController.kt 的四个 hidBytes 集合；不是 230B）。
/// 宿主缓存过旧描述符时不认新增集合，需删除配对重连，见 docs/BT_HID_TROUBLESHOOTING.md。
const int kReportKeyboard = 1;
const int kReportConsumer = 2;

/// 鼠标集合（Generic Desktop / Mouse，相对坐标）。
/// 报文 4 字节：[按键位, REL_X, REL_Y, 滚轮]，X/Y 为有符号单字节（-127..127）。
/// 电视框架收到后才创建带 REL 轴的输入设备并画出光标 —— 这是「真指针」的唯一途径。
const int kReportMouse = 3;

/// 手柄集合（Generic Desktop / Gamepad，Report ID 4）。
/// 报文 14 字节，布局见 hid_protocol.dart 的 gamepadReport()；
/// 描述符对应 BluetoothHidController.kt 的 gamepadCollection。
/// ⚠️ 宿主缓存过旧描述符（如坚果 H70）需删除配对重连才能吃到这个集合。
const int kReportGamepad = 4;

/// 鼠标按键位（第 0 字节）。
const int kMouseLeft = 0x01;
const int kMouseRight = 0x02;
const int kMouseMiddle = 0x04;

/// HID Usage Page 0x07 Keyboard/Keypad 键码。
const Map<String, int> kHidKeyCodes = <String, int>{
  'a': 0x04, 'b': 0x05, 'c': 0x06, 'd': 0x07, 'e': 0x08, 'f': 0x09,
  'g': 0x0A, 'h': 0x0B, 'i': 0x0C, 'j': 0x0D, 'k': 0x0E, 'l': 0x0F,
  'm': 0x10, 'n': 0x11, 'o': 0x12, 'p': 0x13, 'q': 0x14, 'r': 0x15,
  's': 0x16, 't': 0x17, 'u': 0x18, 'v': 0x19, 'w': 0x1A, 'x': 0x1B,
  'y': 0x1C, 'z': 0x1D,
  '1': 0x1E, '2': 0x1F, '3': 0x20, '4': 0x21, '5': 0x22, '6': 0x23,
  '7': 0x24, '8': 0x25, '9': 0x26, '0': 0x27,
  'Enter': 0x28, 'Esc': 0x29, 'Backspace': 0x2A, 'Tab': 0x2B,
  'Space': 0x2C, '-': 0x2D, '=': 0x2E, '[': 0x2F, ']': 0x30,
  '\\': 0x31, ';': 0x33, "'": 0x34, '`': 0x35, ',': 0x36,
  '.': 0x37, '/': 0x38, 'Caps': 0x39,
  'F1': 0x3A, 'F2': 0x3B, 'F3': 0x3C, 'F4': 0x3D, 'F5': 0x3E,
  'F6': 0x3F, 'F7': 0x40, 'F8': 0x41, 'F9': 0x42, 'F10': 0x43,
  'F11': 0x44, 'F12': 0x45,
  'Right': 0x4F, 'Left': 0x50, 'Down': 0x51, 'Up': 0x52,
  'Insert': 0x49, 'Home': 0x4A, 'PgUp': 0x4B, 'Delete': 0x4C,
  'End': 0x4D, 'PgDn': 0x4E,
  'PrtSc': 0x46, 'Scroll': 0x47, 'Pause': 0x48, 'Num': 0x53, 'Menu': 0x65,
};

/// 键盘报文第 1 字节的修饰键位。
const int kModLCtrl = 0x01;
const int kModLShift = 0x02;
const int kModLAlt = 0x04;
const int kModLWin = 0x08;
const int kModRCtrl = 0x10;
const int kModRShift = 0x20;
const int kModRAlt = 0x40;
const int kModRWin = 0x80;

/// HID Usage Page 0x0C Consumer Control，16 位 usage（报文小端 2 字节）。
class ConsumerUsage {
  static const int power = 0x0030;
  static const int sleep = 0x0032;
  static const int menu = 0x0040;
  static const int menuSelect = 0x0041;
  static const int menuUp = 0x0042;
  static const int menuDown = 0x0043;
  static const int menuLeft = 0x0044;
  static const int menuRight = 0x0045;
  static const int mute = 0x00E2;
  static const int volumeUp = 0x00E9;
  static const int volumeDown = 0x00EA;
  static const int playPause = 0x00CD;
  static const int stop = 0x00B7;
  static const int previousTrack = 0x00B6;
  static const int nextTrack = 0x00B5;
  static const int acHome = 0x0223;
  static const int acBack = 0x0224;
  static const int acSearch = 0x0221;
  static const int brightnessUp = 0x006F;
  static const int brightnessDown = 0x0070;
}

/// 一个按键最终要发出的东西。
/// [report] 为 kReportKeyboard 时 [code] 是键码、[modifier] 是修饰键位；
/// 为 kReportConsumer 时 [code] 是 16 位 usage。
class HidAction {
  final int report;
  final int code;
  final int modifier;

  const HidAction(this.report, this.code, {this.modifier = 0});

  const HidAction.keyboard(int code, {int modifier = 0})
      : this(kReportKeyboard, code, modifier: modifier);

  const HidAction.consumer(int usage) : this(kReportConsumer, usage);
}

// 导航键的码表已升级为「宿主能力表 + 每键兜底顺序」（路线图计划 3 N2）。
// 三档用户可见切换保留为同一能力表的三个预设包（遥控器 / Consumer / 纯键盘），
// 定义与候选解析见 host_capability.dart（NavPreset / HostCapability /
// kDefaultKeyOrders）；本文件只保留 usage 常量、HidAction 与报文组装所需
// 的基础类型。
