// 软件 B（手机当电视的蓝牙键盘）专用 HID 常量。
// 与软件 A（MoVo PC 的 WS / 端口 / 服务）完全无关，不 import 任何现有界面。

/// Report ID。描述符只有两个顶层集合：键盘 + Consumer。
const int kReportKeyboard = 1;
const int kReportConsumer = 2;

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

/// 导航键的「逻辑」方案：同一套界面、同一套键位，只切换这几个键发什么字节。
/// 这不是三套布局，界面始终只有弹出式那一版。
///
/// 依据（2026-11-13 用 adb 在「主卧的智慧屏」KANT-350C / Android 10 上实测，
/// 原始证据见 reports/huawei_KANT-350C.md）：
///  * 蓝牙栈有 HidHostService；自带遥控器 HDRC-BV1 是 bus=0x0005 的 HID 设备，
///    声明了 KEY_UP/DOWN/LEFT/RIGHT(103/108/105/106)、KEY_ENTER(28)、
///    KEY_BACK(158)、KEY_HOMEPAGE(172)。
///  * Generic.kl：103/105/106/108 → DPAD_*，353 → DPAD_CENTER，158 → BACK，
///    172 → HOME，28 → ENTER（**不是** DPAD_CENTER），1 → ESCAPE（**不是** BACK）。
///  * Linux hid-input.c：Consumer 0x042..0x045 → KEY_UP/DOWN/LEFT/RIGHT，
///    0x041 → KEY_SELECT(353)，0x223 → KEY_HOMEPAGE，0x224 → KEY_BACK；
///    键盘 0x4F..0x52 → 同一组 KEY_LEFT/RIGHT/UP/DOWN。
///    所以两套方向键在 Android 上**等价**，都落到 DPAD。
///  * 用户实测「回车也没用」的原因就是这个：键盘 0x28 只出 ENTER，
///    电视焦点确认要的是 0x041 → DPAD_CENTER；键盘 0x29 出 ESCAPE 而非 BACK。
///  * Bluke「全部键无反应」另有根因：HidHostService.mInputDevices 里手机
///    HID 状态为 0（未连接），自带遥控器为 2（已连接）——配对成功但 HID 通道
///    没建立，属于 combo 描述符 / SDP 缓存问题，不是键码问题。
///
/// 描述符的 Consumer 集合 Logical Maximum = 0x03FF，0x0223/0x0224 在范围内，
/// 无需改动即可发送。
class NavScheme {
  final String id;
  final String label;
  final String hint;
  final Map<String, HidAction> actions;

  const NavScheme(this.id, this.label, this.hint, this.actions);
}

const NavScheme kNavRemote = NavScheme(
  'remote',
  '遥控器',
  '默认：方向/确认/返回/主页全走电视遥控语义',
  <String, HidAction>{
    'up': HidAction.consumer(ConsumerUsage.menuUp),
    'down': HidAction.consumer(ConsumerUsage.menuDown),
    'left': HidAction.consumer(ConsumerUsage.menuLeft),
    'right': HidAction.consumer(ConsumerUsage.menuRight),
    'ok': HidAction.consumer(ConsumerUsage.menuSelect),
    'back': HidAction.consumer(ConsumerUsage.acBack),
    'home': HidAction.consumer(ConsumerUsage.acHome),
  },
);

const NavScheme kNavHybrid = NavScheme(
  'hybrid',
  '兼容',
  '华为实机复刻：键盘方向 + Enter 确认 + 遥控返回/主页',
  <String, HidAction>{
    'up': HidAction.keyboard(0x52),
    'down': HidAction.keyboard(0x51),
    'left': HidAction.keyboard(0x50),
    'right': HidAction.keyboard(0x4F),
    // HDRC-BV1 声明了 KEY_ENTER(28) 却没声明 KEY_SELECT(353)，
    // 说明华为自带遥控器的「确认」就是键盘 Enter。
    'ok': HidAction.keyboard(0x28),
    'back': HidAction.consumer(ConsumerUsage.acBack),
    'home': HidAction.consumer(ConsumerUsage.acHome),
  },
);

const NavScheme kNavKeyboard = NavScheme(
  'keyboard',
  '键盘',
  '仅 PC / 输入框：Enter 不是 DPAD_CENTER、Esc 不是 BACK',
  <String, HidAction>{
    'up': HidAction.keyboard(0x52),
    'down': HidAction.keyboard(0x51),
    'left': HidAction.keyboard(0x50),
    'right': HidAction.keyboard(0x4F),
    'ok': HidAction.keyboard(0x28),
    'back': HidAction.keyboard(0x29),
    'home': HidAction.consumer(ConsumerUsage.acHome),
  },
);

const List<NavScheme> kNavSchemes = <NavScheme>[
  kNavRemote,
  kNavHybrid,
  kNavKeyboard,
];
