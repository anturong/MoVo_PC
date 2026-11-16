import 'package:flutter_test/flutter_test.dart';
import 'package:movo_input/bt/gamepad_form.dart';
import 'package:movo_input/bt/gamepad_panel.dart';
import 'package:movo_input/bt/hid_protocol.dart';
import 'package:movo_input/bt/host_type.dart';
import 'package:movo_input/services/pad_bridge.dart';

void main() {
  group('宿主类型判定（1.30.0-②）', () {
    test('PC 命名启发式', () {
      expect(HostTypeStore.guess('DESKTOP-AB12CD'), HostType.pc);
      expect(HostTypeStore.guess('我的笔记本'), HostType.pc);
      expect(HostTypeStore.guess('MacBook Pro'), HostType.pc);
      expect(HostTypeStore.guess('HONOR-PC-XXX'), HostType.pc);
    });
    test('电视/未知命名默认 TV', () {
      expect(HostTypeStore.guess('KANT-350C'), HostType.tv);
      expect(HostTypeStore.guess('小米电视'), HostType.tv);
      expect(HostTypeStore.guess(''), HostType.tv);
    });
    test('PC 名不误伤常见 TV 型号', () {
      expect(HostTypeStore.guess('MiTV2-49'), HostType.tv);
      expect(HostTypeStore.guess('TCL PCTV'), HostType.tv);
      expect(HostTypeStore.guess('WIN10-PC'), HostType.pc);
    });
  });

  group('手柄形态预设（1.30.0-③）', () {
    test('标准形态：第 5 轴槽为 0，右摇杆 Y 照常', () {
      final List<int> b = gamepadReport(
        rightX: 0.5,
        rightY: -0.25,
      );
      // 轴槽 3（右摇杆 Y）：(-0.25+1)*32767.5 ≈ 24575
      final int ry = b[11] << 8 | b[10];
      expect(ry, closeTo(24576, 2));
      // 轴槽 4（Z/Rz）：0 → 中值 32767
      final int z = b[13] << 8 | b[12];
      expect(z, closeTo(32767, 2));
    });
    test('飞行形态：油门写轴槽 4，结构仍是 14 字节', () {
      final List<int> b = gamepadReport(
        rightY: 1.0, // 油门推满
        throttle: 1.0,
      );
      expect(b.length, 14);
      // 轴槽 4：throttle=1 → (1*2-1)=1 → 65535
      final int z = b[13] << 8 | b[12];
      expect(z, closeTo(65535, 2));
      // 油门一半
      final List<int> half = gamepadReport(throttle: 0.5);
      final int zh = half[13] << 8 | half[12];
      expect(zh, closeTo(32767, 2));
    });
    test('形态枚举互相切换', () {
      expect(GamepadForm.gamepad.next, GamepadForm.flight);
      expect(GamepadForm.flight.next, GamepadForm.gamepad);
    });
    test('PadBridge 默认 gamepad，可切 flight', () {
      final PadBridge bridge = PadBridge.I;
      expect(bridge.form, 'gamepad');
      bridge.form = 'flight';
      expect(bridge.form, 'flight');
      bridge.form = 'gamepad';
    });
    test('GamepadController 形态切换通知', () async {
      final GamepadController c = GamepadController();
      int notified = 0;
      c.addListener(() => notified++);
      await c.setForm(GamepadForm.flight);
      expect(c.form, GamepadForm.flight);
      expect(notified, greaterThanOrEqualTo(1));
    });
  });
}
