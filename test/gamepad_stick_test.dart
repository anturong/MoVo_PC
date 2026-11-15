// 摇杆手势回归：**从摇杆圆心起拖**必须能动。
//
// 真机 Bug（PHW110 横屏，HID 四集合枚举正常）：手柄面板的两个摇杆从圆心按下
// 拖动完全没反应（帽体不跟手、不发 Report 4）；改从帽体之外、底座之内的环带
// 起拖则立刻正常。根因是 _stick() 的 Stack 里帽体 / 视差投影两层的 CustomPaint
// 参与了命中测试（RenderCustomPaint.hitTestSelf 在 painter.hitTest 返回 null 时
// 默认算命中），把底下手势层的 GestureDetector 挡掉。
//
// 这组测试刻意从圆心（也就是帽体正中心）起拖：修复前一条报文都发不出来，
// 修复后必须发出 Report 4 且对应轴离开中位，松手还要回中。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:movo_input/bt/gamepad_panel.dart';
import 'package:movo_input/bt/hid_codes.dart';

/// 一条发出的报文（id + 字节快照）。
class _Sent {
  _Sent(this.id, this.bytes);
  final int id;
  final List<int> bytes;
}

/// Report 4 里的轴中值（16 位小端 0xFF 0x7F）。
const int _kAxisNeutral = 0x7FFF;

/// 轴序号：0 左摇杆 X / 1 左摇杆 Y / 2 右摇杆 X / 3 右摇杆 Y
/// （见 hid_protocol.gamepadReport 的字节布局）。
int _axis(List<int> bytes, int index) =>
    bytes[4 + index * 2] | (bytes[5 + index * 2] << 8);

bool _axisNeutral(List<int> bytes, int index) =>
    _axis(bytes, index) == _kAxisNeutral;

/// 面板内的 pan 手势层矩形：2 个摇杆（90*k）+ 1 个十字键（114*k）。
/// 按宽度取最窄的两个作为摇杆，再按中心 x 分出左 / 右。
List<Rect> _stickRects(WidgetTester tester) {
  final Finder pans = find.byWidgetPredicate(
    (Widget w) => w is GestureDetector && w.onPanStart != null,
    description: '摇杆 / 十字键的 pan 手势层',
  );
  final int count = tester.widgetList(pans).length;
  expect(count, 3, reason: '非编辑态面板只有 2 个摇杆 + 1 个十字键带 pan');

  final List<Rect> rects = <Rect>[
    for (int i = 0; i < count; i++) tester.getRect(pans.at(i)),
  ]..sort((Rect a, Rect b) => a.width.compareTo(b.width));
  return rects.take(2).toList()
    ..sort((Rect a, Rect b) => a.center.dx.compareTo(b.center.dx));
}

/// 从 [center] 按下并分步拖动：前两步累加 36 还没越过 pan 的 slop，
/// 第三/四步才被识别——于是 onPanStart 拿到的起点就是按下点（圆心）本身，
/// 复刻真机「从圆心按下再拖」的操作路径。
Future<void> _dragFromCenter(WidgetTester tester, Offset center) async {
  final TestGesture gesture = await tester.startGesture(center);
  await tester.pump();
  for (int i = 0; i < 4; i++) {
    await gesture.moveBy(const Offset(18, 0));
    await tester.pump();
  }
  await gesture.up();
  await tester.pump();
}

Future<List<_Sent>> _pumpPanel(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1000, 360);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  final List<_Sent> sent = <_Sent>[];
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Center(
          // 高 320 → k = min(1, (320-2)/276) = 1.0，手势层就是 90x90。
          child: SizedBox(
            width: 1000,
            height: 320,
            child: GamepadPanel(
              scale: 1,
              controller: GamepadController(),
              onSend: (int id, List<int> bytes) =>
                  sent.add(_Sent(id, List<int>.of(bytes))),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  return sent;
}

void main() {
  testWidgets('左摇杆：从圆心起拖必须发出 Report 4 且 X 轴离开中位',
      (WidgetTester tester) async {
    final List<_Sent> sent = await _pumpPanel(tester);
    final Rect leftStick = _stickRects(tester).first;

    await _dragFromCenter(tester, leftStick.center);
    expect(tester.takeException(), isNull);

    final List<_Sent> pad =
        sent.where((_Sent r) => r.id == kReportGamepad).toList();
    expect(pad, isNotEmpty,
        reason: '从圆心按下拖动必须发出 Report 4（修复前一条都没有）');

    // 向右拖 → 左摇杆 X 往正方向走，且 Y 保持中位。
    final bool moved = pad.any(
      (_Sent r) => _axis(r.bytes, 0) > _kAxisNeutral && _axisNeutral(r.bytes, 1),
    );
    expect(moved, isTrue,
        reason: '左摇杆 X 必须离开中位 0x7FFF（真机现象：圆心拖不动）');
    // 空拖右摇杆：右摇杆 X 全程中位。
    expect(
      pad.every((_Sent r) => _axisNeutral(r.bytes, 2)),
      isTrue,
      reason: '拖左摇杆不该动到右摇杆',
    );

    // 松手必须回中，否则主机认为摇杆一直推着。
    final List<int> last = pad.last.bytes;
    expect(_axisNeutral(last, 0) && _axisNeutral(last, 1), isTrue,
        reason: '松手后最后一帧要把左摇杆 X/Y 打回中位');
  });

  testWidgets('右摇杆：从圆心起拖必须发出 Report 4 且 X 轴离开中位',
      (WidgetTester tester) async {
    final List<_Sent> sent = await _pumpPanel(tester);
    final Rect rightStick = _stickRects(tester).last;

    await _dragFromCenter(tester, rightStick.center);
    expect(tester.takeException(), isNull);

    final List<_Sent> pad =
        sent.where((_Sent r) => r.id == kReportGamepad).toList();
    expect(pad, isNotEmpty,
        reason: '从圆心按下拖动必须发出 Report 4（修复前一条都没有）');

    final bool moved = pad.any(
      (_Sent r) => _axis(r.bytes, 2) > _kAxisNeutral && _axisNeutral(r.bytes, 3),
    );
    expect(moved, isTrue,
        reason: '右摇杆 X 必须离开中位 0x7FFF（真机现象：圆心拖不动）');
    expect(
      pad.every((_Sent r) => _axisNeutral(r.bytes, 0)),
      isTrue,
      reason: '拖右摇杆不该动到左摇杆',
    );

    final List<int> last = pad.last.bytes;
    expect(_axisNeutral(last, 2) && _axisNeutral(last, 3), isTrue,
        reason: '松手后最后一帧要把右摇杆 X/Y 打回中位');
  });

  testWidgets('摇杆帽体之外的环带仍可拖（不得因 IgnorePointer 误伤底座手势）',
      (WidgetTester tester) async {
    final List<_Sent> sent = await _pumpPanel(tester);
    final Rect leftStick = _stickRects(tester).first;
    // 圆心右侧 43：帽体方框（76/2=38）和视差投影（82/2=41）之外、
    // 底座手势层（90/2=45）之内——真机实测能拖的那条环带。
    final Offset ring = leftStick.center + const Offset(43, 0);

    await _dragFromCenter(tester, ring);
    expect(tester.takeException(), isNull);

    final List<_Sent> pad =
        sent.where((_Sent r) => r.id == kReportGamepad).toList();
    expect(
      pad.any((_Sent r) => _axis(r.bytes, 0) != _kAxisNeutral),
      isTrue,
      reason: '环带起拖原本就正常，修复后不能反而失效',
    );
  });
}
