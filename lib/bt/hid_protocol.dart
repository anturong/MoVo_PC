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
