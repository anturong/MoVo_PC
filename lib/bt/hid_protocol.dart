import 'hid_codes.dart';

/// 报文组装。原生层只做透传 sendReport(device, id, bytes)，
/// 所有键码 / usage 映射都留在 Dart，换映射不需要重编原生代码。

/// 键盘 Report ID 1：8 字节 = 修饰键 1B + 保留 1B + 最多 6 个键码。
List<int> keyboardReport({
  int modifier = 0,
  List<int> keys = const <int>[],
}) {
  final List<int> out = List<int>.filled(8, 0);
  out[0] = modifier & 0xFF;
  for (int i = 0; i < keys.length && i < 6; i++) {
    out[2 + i] = keys[i] & 0xFF;
  }
  return out;
}

/// Consumer Report ID 2：16 位 usage 数组，小端 2 字节。
/// 注意不是位图，Bluke 源码确认过这一点。
List<int> consumerReport(int usage) => <int>[
      usage & 0xFF,
      (usage >> 8) & 0xFF,
    ];

/// 鼠标 Report ID 3：4 字节 = 按键位 + REL_X + REL_Y + 滚轮。
/// X/Y 是**相对位移**（有符号单字节），主机收到后自己累加并移动光标；
/// 单次超过 ±127 会被截断，所以在调用侧先分量、再分帧发送。
List<int> mouseReport({
  int buttons = 0,
  int dx = 0,
  int dy = 0,
  int wheel = 0,
}) =>
    <int>[
      buttons & 0xFF,
      _clamp127(dx),
      _clamp127(dy),
      _clamp127(wheel),
    ];

int _clamp127(int v) => v > 127 ? 127 : (v < -127 ? -127 : v);

// ---------------------------------------------------------------------------
// 手柄（Report ID 4 / Generic Desktop · Gamepad）
//
// 字节布局与 Bluke `bluetooth/GamepadReport.kt` 的 buildGamepadReport 逐字节一致
// （只换 Report ID，原生描述符 gamepadCollection 与之配套）：
//   byte0-2  19 个按钮位图（小端；bit2 只取低 3 位，bit19+ 恒 0）
//   byte3    低 4 位 Hat Switch，高 4 位 padding
//   byte4-13 五根 16 位小端轴：X / Y / Z / Rx / Rz，0..65535，中值 32767
// 逻辑输入统一用 -1..1 的归一化浮点，在这里换算成 16 位无符号。
// ---------------------------------------------------------------------------

/// D-pad 输出档位（与 gamepad_panel.dart 的 GamepadDpadMode.index 一一对应；
/// 放在这里是为了让报文编码不反向依赖 UI 库）。
const int kGamepadDpadModeNative = 0;
const int kGamepadDpadModeAndroid = 1;
const int kGamepadDpadModeWeb = 2;

/// Hat Switch 的 null state（十字键回中）。
const int kGamepadHatNeutral = 0x0F;

/// Web 模式下 D-pad 落到的按钮位（Button 12–15）。
const int _kDpadFirstButton = 12;
const int _kDpadButtonMask = 0x0F << _kDpadFirstButton;

/// UI 位索引（与 gamepad_panel.dart 的 kPad* 常量一致）。
const int _kGuideBit = 16;
const int _kShareBit = 17;
const int _kTouchpadBit = 18;

/// 十字键位图 → Hat Switch 值。位定义照抄 Bluke dpadMaskToHat：
/// bit0=上 bit1=下 bit2=左 bit3=右（与手柄 UI 的 _dpad 位一致）。
int _dpadMaskToHat(int mask) {
  switch (mask & 0x0F) {
    case 0x01:
      return 0; // up
    case 0x09:
      return 1; // up-right
    case 0x08:
      return 2; // right
    case 0x0A:
      return 3; // down-right
    case 0x02:
      return 4; // down
    case 0x06:
      return 5; // down-left
    case 0x04:
      return 6; // left
    case 0x05:
      return 7; // up-left
    default:
      return kGamepadHatNeutral;
  }
}

/// Web 模式：十字键变成 Button 12–15 的按钮位。
int _dpadMaskToButtonMask(int mask) => (mask & 0x0F) << _kDpadFirstButton;

/// Android 模式的按钮位重排（照抄 Bluke androidGamepadButtonMask）：
/// UI 位索引 → Android Generic.kl 认的 BTN_GAMEPAD 偏移
/// （偏移 2/5 是 BUTTON_C/Z 而不是 X/Y；12 是 MODE，13/14 是摇杆按压）。
const List<int> _kAndroidButtonIndices = <int>[0, 1, 3, 4, 6, 7, 8, 9, 10, 11, 13, 14];

int _androidGamepadButtonMask(int buttonMask) {
  int encoded = 0;
  for (int source = 0; source < _kAndroidButtonIndices.length; source++) {
    if (buttonMask & (1 << source) != 0) {
      encoded |= 1 << _kAndroidButtonIndices[source];
    }
  }
  // Guide → Android MODE 键（bit12）；Share/Touchpad 原样保留，不造系统语义。
  if (buttonMask & (1 << _kGuideBit) != 0) encoded |= 1 << 12;
  return encoded |
      (buttonMask & ((1 << _kShareBit) | (1 << _kTouchpadBit)));
}

/// 手柄 Report ID 4：14 字节。
/// [buttonMask] 用 UI 位索引（kPadA..kPadTouchpad），D-pad 位（如有）会被剔除；
/// [dpadMask] 是十字键位图（bit0=上 bit1=下 bit2=左 bit3=右）；
/// 四轴取 -1..1；[dpadMode] 取 kGamepadDpadMode* 常量。
List<int> gamepadReport({
  int buttonMask = 0,
  int dpadMask = 0,
  double leftX = 0,
  double leftY = 0,
  double rightX = 0,
  double rightY = 0,
  int dpadMode = kGamepadDpadModeNative,

  /// 飞行手柄形态（1.30.0-③）：油门 0..1，写入轴槽 4（Z/Rz 位）。
  /// null = 不占用（旧行为：android 模式下该槽镜像右摇杆 Y，否则 0）。
  double? throttle,
}) {
  final int buttonsWithoutDpad = buttonMask & ~_kDpadButtonMask;
  final int encoded;
  switch (dpadMode) {
    case kGamepadDpadModeAndroid:
      encoded = _androidGamepadButtonMask(buttonsWithoutDpad);
      break;
    case kGamepadDpadModeWeb:
      encoded = buttonsWithoutDpad | _dpadMaskToButtonMask(dpadMask);
      break;
    default:
      encoded = buttonsWithoutDpad;
  }
  final List<int> out = List<int>.filled(14, 0);
  out[0] = encoded & 0xFF;
  out[1] = (encoded >> 8) & 0xFF;
  out[2] = (encoded >> 16) & 0x07;
  out[3] = (dpadMode == kGamepadDpadModeWeb
          ? kGamepadHatNeutral
          : _dpadMaskToHat(dpadMask)) &
      0xFF;
  // Native/Web 保持 X/Y/Z/Rx 原位、Rz 居中；Android 游戏吃 Z/Rz，
  // Chromium 会优先认 Rx，所以把右摇杆 X 镜像到 Rx（Bluke 同款）。
  final bool android = dpadMode == kGamepadDpadModeAndroid;
  final List<double> axes = <double>[
    leftX,
    leftY,
    rightX,
    android ? rightX : rightY,
    // 飞行形态：油门占 Z/Rz 槽；否则维持旧行为（android 镜像右摇杆 Y）。
    throttle != null ? throttle * 2 - 1 : (android ? rightY : 0),
  ];
  for (int i = 0; i < axes.length; i++) {
    final double v = axes[i].clamp(-1.0, 1.0).toDouble();
    // 与 Bluke 一致用截断：(v+1)*32767.5 → 0..65535
    final int axis = ((v + 1) * 32767.5).truncate().clamp(0, 65535);
    out[4 + i * 2] = axis & 0xFF;
    out[5 + i * 2] = (axis >> 8) & 0xFF;
  }
  return out;
}

/// 飞行 CH1–CH7 → Report 4 Mode 2 四轴（PC 端只读 axes[0..3]）。
///
///   leftX = CH4 偏航、leftY = CH3 油门（0..1 → -1..1）、
///   rightX = CH1 横滚、rightY = CH2 俯仰；CH5 解锁 → A 位（bit0）。
///
/// **Y 轴符号**：HID 摇杆 Y 轴「数值小 = 向上」，与 XInput 相反（PC 端
/// `virtual_pad.py` 再取反一次）。游戏手柄面板向上推发的是负值，这里保持同一约定：
/// 屏幕上向上推（加油门 / 抬头）→ 写负值，PC 端虚拟摇杆才是「向上」。
/// 2026-12-23 修正：此前油门满、抬头都写成了正值，到 PC 端方向是反的。
///
/// 不传 [gamepadReport] 的 `throttle`（第 5 轴会被 virtual_pad 丢弃）。
List<int> flightChannelsReport(Map<String, int> ch) {
  double axis(String key) => (((ch[key] ?? 1500) - 1500) / 500).clamp(-1.0, 1.0);
  final double throttle =
      ((((ch['CH3'] ?? 1000) - 1000) / 1000).clamp(0.0, 1.0)) * 2 - 1;
  final int mask = (ch['CH5'] ?? 1000) >= 1500 ? 1 : 0; // bit0 = kPadA
  return gamepadReport(
    leftX: axis('CH4'),
    leftY: -throttle,
    rightX: axis('CH1'),
    rightY: -axis('CH2'),
    buttonMask: mask,
  );
}

/// 松开按键必须补发一个全 0 报文，否则主机会认为键一直按着。
List<int> releaseReport(int reportId) {
  if (reportId == kReportConsumer) return consumerReport(0);
  if (reportId == kReportMouse) return mouseReport();
  return keyboardReport();
}

/// 把一个 HidAction 转成按下时发出的字节。
List<int> pressReport(HidAction action) {
  if (action.report == kReportConsumer) return consumerReport(action.code);
  return keyboardReport(modifier: action.modifier, keys: <int>[action.code]);
}

/// 供日志 / 自检页显示的十六进制。
String hexOf(List<int> bytes) =>
    bytes.map((int b) => b.toRadixString(16).padLeft(2, '0').toUpperCase()).join(' ');
