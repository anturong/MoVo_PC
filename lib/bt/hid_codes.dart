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

/// 导航键的「逻辑」方案：同一套界面、同一套键位，只切换这几个键发什么字节。
/// 这不是三套布局，界面始终只有弹出式那一版。
///
/// 依据一（adb 静态反推，2026-11-13，见 reports/huawei_KANT-350C.md）：
///  * 电视「主卧的智慧屏」KANT-350C / Android 10 有 HidHostService，
///    原装遥控器 HDRC-BV1 是 bus=0x0005 的蓝牙 HID 设备。
///  * Generic.kl：103/105/106/108 → DPAD_*，353 → DPAD_CENTER，158 → BACK，
///    172 → HOME，28 → ENTER（**不是** DPAD_CENTER），1 → ESCAPE（**不是** BACK）。
///  * 原装遥控器位图里有 KEY_ENTER(28) 却没有 KEY_SELECT(353)，
///    说明这台电视的「确认」就是键盘 Enter。
///
/// 依据二（端到端实测，2026-11-13 17:49，HID 通道已连通 / 状态 2）：
///  * 电视把手机枚举为 `Device 6: OPPO Reno10 5G`（bus=0005, event5）。
///  * `getevent -l` 抓到键盘集合报文有效：`0007001e → KEY_1`、
///    `0007001a → KEY_W`，数字字母都能输入（也会正常唤起百度电视输入法）。
///  * **Consumer 0x042–0x045（Menu Up/Down/Left/Right）没有产生任何输入事件**，
///    所以方向键和触控板滑动全都没反应。`getevent -i` 的位图里虽然列了
///    KEY_UP(103)/KEY_BACK(158)/KEY_HOMEPAGE(172)/KEY_SELECT(353)，
///    那是描述符 usage 范围 0x0000–0x03FF 声明出来的，不代表每个 usage
///    在这台内核里都有事件映射 —— 这是上一版判断失误的地方。
///  * 结论：默认方案改回「键盘方向 + 键盘 Enter + Consumer 返回/主页」，
///    也就是原装遥控器实际走的那套；字母数字一个不动。
///  * Consumer 0x0224(AC Back) / 0x0223(AC Home) 仍留给返回/主页，
///    其它电视若也不认，可现场切到「纯键盘」方案。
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

/// 默认方案：华为 KANT-350C 端到端实测可用。
/// 方向、确认走已验证有效的键盘集合；返回/主页仍走 Consumer。
/// 原装遥控器 HDRC-BV1 也是这一套（KEY_ENTER 而非 KEY_SELECT）。
const NavScheme kNavRemote = NavScheme(
  'remote',
  '遥控器',
  '默认（实机可用）：键盘方向 + Enter 确认 + 遥控返回/主页',
  <String, HidAction>{
    'up': HidAction.keyboard(0x52),
    'down': HidAction.keyboard(0x51),
    'left': HidAction.keyboard(0x50),
    'right': HidAction.keyboard(0x4F),
    'ok': HidAction.keyboard(0x28),
    'back': HidAction.consumer(ConsumerUsage.acBack),
    'home': HidAction.consumer(ConsumerUsage.acHome),
  },
);

/// 备用方案：全 Consumer 遥控 usage。华为这台内核不认 0x042–0x045，
/// 但别的电视（小米等）可能认，保留供现场切换验证。
const NavScheme kNavHybrid = NavScheme(
  'hybrid',
  'Consumer',
  '备用：全走 Consumer 遥控 usage（华为不认，留给其它电视试）',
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

/// 纯键盘语义：给 PC / 输入框用，Esc 键在此方案下才真的发 ESCAPE。
const NavScheme kNavKeyboard = NavScheme(
  'keyboard',
  '纯键盘',
  '仅 PC / 输入框：方向键与 Enter/Esc 都是标准键盘语义',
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
