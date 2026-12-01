// 2148：PadBridge 的 WSS 键盘/鼠标出口在未 attach 通道时必须返回 false，
// 让调用方走「MoVo PC 未连接」提示，而不是静默丢消息或误回落蓝牙。
import 'package:flutter_test/flutter_test.dart';
import 'package:movo_input/services/pad_bridge.dart';

void main() {
  setUp(() => PadBridge.I.attach(null));
  tearDown(() => PadBridge.I.attach(null));

  test('未 attach：sendKey / sendMouse 都返回 false', () {
    expect(PadBridge.I.connected, isFalse);
    expect(PadBridge.I.sendKey('a', const <String>[]), isFalse);
    expect(PadBridge.I.sendMouse(dx: 1, dy: -1, wheel: 0, buttons: 1), isFalse);
  });

  test('空键名不发（防御性）', () {
    expect(PadBridge.I.sendKey('', const <String>[]), isFalse);
  });
}
