import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:movo_input/bt/input_mode.dart';
import 'package:movo_input/services/link_mode.dart';
import 'package:movo_input/services/pad_bridge.dart';
import 'package:movo_input/widgets/tri_switch.dart';

void main() {
  group('连接链路（2026-12：TV=蓝牙；PC/手柄/飞行=WSS，手柄蓝牙档已砍）', () {
    test('四模式链路断言', () {
      expect(LinkModeStore.forMode(InputMode.tvKeyboard), LinkKind.bt);
      expect(LinkModeStore.forMode(InputMode.pcKeyboard), LinkKind.wss);
      expect(LinkModeStore.forMode(InputMode.gamepad), LinkKind.wss);
      expect(LinkModeStore.forMode(InputMode.flightStick), LinkKind.wss);
    });

    test('桥接恒开：ensureLoaded 后 PadBridge.enabled=true', () async {
      PadBridge.I.enabled = false;
      await LinkModeStore.ensureLoaded();
      expect(PadBridge.I.enabled, isTrue,
          reason: 'PC/手柄/飞行都走 WSS，桥接不能再被手柄档位关掉');
    });

    test('两档枚举仍保留给 TV 文案，但不再有 setPad 入口', () {
      expect(LinkKind.values.length, 2);
      expect(LinkKind.bt.next, LinkKind.wss);
      expect(LinkKind.wss.next, LinkKind.bt);
    });
  });

  group('TriSwitch 多档滑块', () {
    testWidgets('渲染两档标签，点按切档回调', (WidgetTester tester) async {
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
      await tester.tap(find.text('WSS'));
      await tester.pumpAndSettle();
      expect(idx, 1);
      await tester.tap(find.text('蓝牙'));
      await tester.pumpAndSettle();
      expect(idx, 0);
    });
  });
}
