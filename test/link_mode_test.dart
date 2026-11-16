import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:movo_input/services/link_mode.dart';
import 'package:movo_input/services/pad_bridge.dart';
import 'package:movo_input/widgets/tri_switch.dart';

void main() {
  group('连接链路三档（1.30.0 计划 ③④）', () {
    tearDown(() async {
      await LinkModeStore.setMode(LinkMode.auto);
    });

    test('默认自动档', () {
      expect(LinkModeStore.I.value, LinkMode.auto);
    });

    test('桥接开关由档位推导：蓝牙关 / 自动开 / WSS 开', () async {
      await LinkModeStore.setMode(LinkMode.bt);
      expect(PadBridge.I.enabled, isFalse);
      await LinkModeStore.setMode(LinkMode.auto);
      expect(PadBridge.I.enabled, isTrue);
      await LinkModeStore.setMode(LinkMode.wss);
      expect(PadBridge.I.enabled, isTrue);
    });

    test('档位循环顺序 蓝牙→自动→WSS→蓝牙', () {
      expect(LinkMode.bt.next, LinkMode.auto);
      expect(LinkMode.auto.next, LinkMode.wss);
      expect(LinkMode.wss.next, LinkMode.bt);
    });

    test('档位标签', () {
      expect(LinkMode.bt.label, '蓝牙');
      expect(LinkMode.auto.label, '自动');
      expect(LinkMode.wss.label, 'WSS');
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
                labels: const <String>['蓝牙', '自动', 'WSS'],
                index: idx,
                onIndexChanged: (int i) => setState(() => idx = i),
              ),
            ),
          ),
        ),
      );
      expect(find.text('蓝牙'), findsOneWidget);
      expect(find.text('自动'), findsOneWidget);
      expect(find.text('WSS'), findsOneWidget);
      // 点最右档
      await tester.tap(find.text('WSS'));
      await tester.pumpAndSettle();
      expect(idx, 2);
      // 点最左档
      await tester.tap(find.text('蓝牙'));
      await tester.pumpAndSettle();
      expect(idx, 0);
    });
  });
}
