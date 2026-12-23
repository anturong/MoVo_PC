// 飞行 CH1–CH5 → Report 4 Mode 2 四轴回归。
//
// PC 端 virtual_pad 只取 axes[0..3]（左/右摇杆），第 5 轴被丢弃，
// 所以油门必须落在 leftY（字节 6-7），不能用 gamepadReport 的 throttle。
//
// Y 轴符号：HID 摇杆「数值小 = 向上」，PC 端 virtual_pad 再取反一次。
// 所以屏幕上「向上推」（加油门 / 抬头）= 这里写负值，与游戏手柄面板同约定。
import 'package:flutter_test/flutter_test.dart';
import 'package:movo_input/bt/hid_protocol.dart';

double _axis(List<int> b, int offset) {
  final int raw = b[offset] | (b[offset + 1] << 8);
  return raw / 32767.5 - 1;
}

/// PC 端 virtual_pad 的换算：只有 Y 轴取反。
double _xinputY(List<int> b, int offset) => -_axis(b, offset);

void main() {
  test('CH3 油门 → leftY（字节 6-7）：1000/1500/2000 → +1/0/-1（向上推为负）', () {
    for (final (int pwm, double want) in <(int, double)>[
      (1000, 1),
      (1500, 0),
      (2000, -1),
    ]) {
      final List<int> b = flightChannelsReport(<String, int>{
        'CH1': 1500,
        'CH2': 1500,
        'CH3': pwm,
        'CH4': 1500,
      });
      expect(b.length, 14);
      expect(_axis(b, 6), closeTo(want, 0.001), reason: 'CH3=$pwm');
    }
  });

  test('油门满 → XInput 左摇杆向上（+1）；收到底 → 向下（-1）', () {
    final List<int> full = flightChannelsReport(<String, int>{
      'CH3': 2000,
    });
    final List<int> idle = flightChannelsReport(<String, int>{
      'CH3': 1000,
    });
    expect(_xinputY(full, 6), closeTo(1, 0.001));
    expect(_xinputY(idle, 6), closeTo(-1, 0.001));
  });

  test('CH1 横滚 → rightX（字节 8-9）：1000/1500/2000 → -1/0/+1', () {
    for (final (int pwm, double want) in <(int, double)>[
      (1000, -1),
      (1500, 0),
      (2000, 1),
    ]) {
      final List<int> b = flightChannelsReport(<String, int>{
        'CH1': pwm,
        'CH2': 1500,
        'CH3': 1000,
        'CH4': 1500,
      });
      expect(_axis(b, 8), closeTo(want, 0.001), reason: 'CH1=$pwm');
    }
  });

  test('CH2 俯仰 → rightY（字节 10-11）：1000/1500/2000 → +1/0/-1（抬头为负）', () {
    for (final (int pwm, double want) in <(int, double)>[
      (1000, 1),
      (1500, 0),
      (2000, -1),
    ]) {
      final List<int> b = flightChannelsReport(<String, int>{
        'CH1': 1500,
        'CH2': pwm,
        'CH3': 1000,
        'CH4': 1500,
      });
      expect(_axis(b, 10), closeTo(want, 0.001), reason: 'CH2=$pwm');
    }
  });

  test('抬头 → XInput 右摇杆向上（+1）', () {
    final List<int> b = flightChannelsReport(<String, int>{'CH2': 2000});
    expect(_xinputY(b, 10), closeTo(1, 0.001));
  });

  test('CH4 偏航 → leftX（字节 4-5）：1000/1500/2000', () {
    for (final (int pwm, double want) in <(int, double)>[
      (1000, -1),
      (1500, 0),
      (2000, 1),
    ]) {
      final List<int> b = flightChannelsReport(<String, int>{
        'CH1': 1500,
        'CH2': 1500,
        'CH3': 1000,
        'CH4': pwm,
      });
      expect(_axis(b, 4), closeTo(want, 0.001), reason: 'CH4=$pwm');
    }
  });

  test('CH5 解锁 → A 位（byte0 bit0）；未解锁为 0', () {
    final List<int> armed = flightChannelsReport(<String, int>{
      'CH1': 1500,
      'CH2': 1500,
      'CH3': 1000,
      'CH4': 1500,
      'CH5': 2000,
    });
    expect(armed[0] & 1, 1);
    final List<int> disarmed = flightChannelsReport(<String, int>{
      'CH1': 1500,
      'CH2': 1500,
      'CH3': 1000,
      'CH4': 1500,
      'CH5': 1000,
    });
    expect(disarmed[0] & 1, 0);
  });

  test('第 5 轴保持 0：throttle 不占用 axes[4]（字节 12-13）', () {
    final List<int> b = flightChannelsReport(<String, int>{
      'CH1': 2000,
      'CH2': 2000,
      'CH3': 2000,
      'CH4': 2000,
      'CH5': 2000,
    });
    expect(_axis(b, 12), closeTo(0, 0.001),
        reason: 'PC virtual_pad 不读第 5 轴，油门必须走 leftY');
  });
}
