import 'package:flutter_test/flutter_test.dart';
import 'package:movo_input/bt/gamepad_panel.dart'
    show kPadB, kPadTouchpad, kPadX;
import 'package:movo_input/bt/hid_codes.dart';
import 'package:movo_input/bt/hid_protocol.dart';

void main() {
  test('gamepadReport：全 0 → 14 字节，hat 回中 0x0F，轴中值 32767', () {
    final List<int> r = gamepadReport();
    expect(r.length, 14);
    expect(r[0], 0);
    expect(r[1], 0);
    expect(r[2], 0);
    expect(r[3], 0x0F);
    // 中值 (0+1)*32767.5 truncate = 32767 = 0x7FFF 小端
    for (int i = 0; i < 5; i++) {
      expect(r[4 + i * 2], 0xFF, reason: 'axis $i low byte');
      expect(r[5 + i * 2], 0x7F, reason: 'axis $i high byte');
    }
  });

  test('gamepadReport：Native 模式按钮直传 + hat 映射', () {
    // A(bit0) + 十字键上(bit0 of dpad)
    final List<int> r = gamepadReport(buttonMask: 0x01, dpadMask: 0x01);
    expect(r[0], 0x01);
    expect(r[3], 0x00); // up → hat 0
    // 右下角 = down|right = 0x0A → hat 3
    expect(gamepadReport(dpadMask: 0x0A)[3], 3);
    // 左上角 = up|left = 0x05 → hat 7
    expect(gamepadReport(dpadMask: 0x05)[3], 7);
  });

  test('gamepadReport：Web 模式 D-pad 变按钮 12–15，hat 恒回中', () {
    final List<int> r = gamepadReport(
      buttonMask: 0x01,
      dpadMask: 0x08, // right
      dpadMode: kGamepadDpadModeWeb,
    );
    // Bluke dpadMaskToButtonMask：整个 4 位十字键位图左移 12，
    // up→bit12 / down→bit13 / left→bit14 / right→bit15。
    // dpad right (0x08) → bit15 = byte1 bit7 = 0x80；A → byte0 bit0。
    expect(r[0], 0x01);
    expect(r[1], 0x80);
    expect(r[3], 0x0F);
  });

  test('gamepadReport：Android 模式按钮重排 + Z/Rz 右摇杆 + Rx 镜像', () {
    // UI bit1 (B) → Android 偏移 1；UI bit2 (X) → Android 偏移 3（不是 2）
    final List<int> r = gamepadReport(
      buttonMask: (1 << kPadB) | (1 << kPadX),
      leftX: 1.0,
      rightX: -1.0,
      rightY: 0.5,
      dpadMode: kGamepadDpadModeAndroid,
    );
    // UI bit1 (B) → Android 偏移 1（byte0 bit1 = 0x02）；
    // UI bit2 (X) → Android 偏移 3（BUTTON_C，byte0 bit3 = 0x08，不是 bit2）
    expect(r[0] & 0x02, 0x02);
    expect(r[0] & 0x08, 0x08);
    expect(r[0] & 0x04, 0x00);
    // 左摇杆 X = 1.0 → 65535 → 0xFFFF
    expect(r[4], 0xFF);
    expect(r[5], 0xFF);
    // 右摇杆 X = -1.0 → 0
    expect(r[8], 0x00);
    expect(r[9], 0x00);
    // Android：Rx 镜像右 X（-1.0 → 0），Rz = rightY 0.5 → (1.5*32767.5)=49151=0xBFFF
    expect(r[10], 0x00);
    expect(r[11], 0x00);
    expect(r[12], 0xFF);
    expect(r[13], 0xBF);
  });

  test('gamepadReport：触摸板按键 bit18 落到 byte2 bit2（Native / Android）', () {
    // UI 位 18 → encoded >> 16 的第 2 位 = 0x04，描述符已预留该按钮。
    final int mask = 1 << kPadTouchpad;
    expect(kPadTouchpad, 18);
    // 只按触摸板时 byte0/byte1 必须全 0，byte2 必须恰好是 0x04（不是位掩码命中）。
    final List<int> nativeReport = gamepadReport(buttonMask: mask);
    expect(nativeReport[0], 0x00);
    expect(nativeReport[1], 0x00);
    expect(nativeReport[2], 0x04);
    final List<int> androidReport = gamepadReport(
      buttonMask: mask,
      dpadMode: kGamepadDpadModeAndroid,
    );
    expect(androidReport[0], 0x00);
    expect(androidReport[1], 0x00);
    expect(androidReport[2], 0x04,
        reason: 'Android 位重排时 Share/Touchpad 原样保留');
  });

  test('keyboardReport / mouseReport 回归不破', () {
    expect(keyboardReport(modifier: 0x02, keys: <int>[0x04]), <int>[2, 0, 4, 0, 0, 0, 0, 0]);
    expect(mouseReport(buttons: kMouseLeft, dx: 5, dy: -3, wheel: 1),
        <int>[1, 5, -3, 1]);
  });
}
