// 面键位掩码回归：按 A 只能置 A 位（bit0），绝不能串 GUIDE（bit16）。
//
// 真机症状（2026-11-16）：手机手柄页按绿 A 时，中间的 XBOX/Home 键同时点亮，
// PC 侧同时弹出 NVIDIA 覆盖层（GUIDE 的典型副作用）。该测试用确定性断言
// 锁死 A 键报文：按下时 bit0=1 且 bit16=0，松开后全 0。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:movo_input/bt/gamepad_panel.dart';
import 'package:movo_input/bt/hid_codes.dart';

void main() {
  testWidgets('按 A 只置 bit0，不串 GUIDE(bit16)', (WidgetTester tester) async {
    final List<List<int>> sent = <List<int>>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: GamepadPanel(
              scale: 1.0,
              controller: GamepadController(),
              onSend: (int id, List<int> bytes) {
                if (id == kReportGamepad) sent.add(bytes);
              },
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final Finder aBtn = find.text('A');
    expect(aBtn, findsWidgets, reason: '面键 A 的图例必须存在');

    final TestGesture g = await tester.startGesture(
      tester.getCenter(aBtn.first),
    );
    await tester.pump();
    expect(sent, isNotEmpty, reason: '按下必须发出 Report 4');

    final List<int> press = sent.last;
    final int buttons =
        press[0] | (press[1] << 8) | ((press[2] & 0x07) << 16);
    expect(buttons & (1 << 0), 1 << 0, reason: 'A（bit0）必须置位');
    expect(buttons & (1 << 16), 0, reason: 'GUIDE（bit16）绝不能串位');

    await g.up();
    await tester.pump();
    final List<int> release = sent.last;
    final int buttonsUp =
        release[0] | (release[1] << 8) | ((release[2] & 0x07) << 16);
    expect(buttonsUp & (1 << 0), 0, reason: '松开后 A 必须清零');
  });
}
