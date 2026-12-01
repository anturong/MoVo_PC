import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:movo_input/bt/input_mode.dart';
import 'package:movo_input/services/link_mode.dart';
import 'package:movo_input/services/pad_bridge.dart';
import 'package:movo_input/widgets/tri_switch.dart';

void main() {
  group('连接链路（2026-11-25：TV=蓝牙，PC/飞行=WSS，手柄双链路）', () {
    tearDown(() async {
      await LinkModeStore.setPad(LinkKind.wss);
    });

    test('默认档：PC 键盘固定 WSS、手柄默认 WSS', () {
      expect(LinkModeStore.forMode(InputMode.pcKeyboard), LinkKind.wss);
      expect(LinkModeStore.forMode(InputMode.gamepad), LinkKind.wss);
    });

    test('单链路面板固定：TV=蓝牙、飞行=WSS、PC=WSS', () {
      expect(LinkModeStore.forMode(InputMode.tvKeyboard), LinkKind.bt);
      expect(LinkModeStore.forMode(InputMode.flightStick), LinkKind.wss);
      expect(LinkModeStore.forMode(InputMode.pcKeyboard), LinkKind.wss);
    });

    test('两档循环：蓝牙 ⇄ WSS（没有自动）', () {
      expect(LinkKind.values.length, 2);
      expect(LinkKind.bt.next, LinkKind.wss);
      expect(LinkKind.wss.next, LinkKind.bt);
    });

    test('桥接开关只由手柄档位推导', () async {
      await LinkModeStore.setPad(LinkKind.bt);
      expect(PadBridge.I.enabled, isFalse);
      await LinkModeStore.setPad(LinkKind.wss);
      expect(PadBridge.I.enabled, isTrue);
      // 手柄切蓝牙不影响 PC 键盘：PC 始终固定 WSS。
      await LinkModeStore.setPad(LinkKind.bt);
      expect(PadBridge.I.enabled, isFalse);
      expect(LinkModeStore.forMode(InputMode.pcKeyboard), LinkKind.wss);
    });

    test('手柄档位不影响 PC 固定 WSS', () async {
      await LinkModeStore.setPad(LinkKind.bt);
      expect(LinkModeStore.forMode(InputMode.pcKeyboard), LinkKind.wss);
      expect(LinkModeStore.forMode(InputMode.gamepad), LinkKind.bt);
      await LinkModeStore.setPad(LinkKind.wss);
      expect(LinkModeStore.forMode(InputMode.pcKeyboard), LinkKind.wss);
      expect(LinkModeStore.forMode(InputMode.gamepad), LinkKind.wss);
    });
  });

  group('TriSwitch 三档滑块', () {
    testWidgets('渲染三档标签，点按切档回调', (WidgetTester tester) async {
      int idx = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (BuildContext ctx, StateSetter setState) => TriSwitch(
                labels: const <String>['蓝牙', 'WSS'],
                index: idx,
                onIndexChanged: (int i) => setState(() => idx = i),
              ),
            ),
          ),
        ),
      );
      expect(find.text('蓝牙'), findsOneWidget);
      expect(find.text('WSS'), findsOneWidget);
      // 点最右档
      await tester.tap(find.text('WSS'));
      await tester.pumpAndSettle();
      expect(idx, 1);
      // 点最左档
      await tester.tap(find.text('蓝牙'));
      await tester.pumpAndSettle();
      expect(idx, 0);
    });
  });
}
