// 游戏手柄入口隐藏回归（2026-12-23）：
// 首页分类卡、顶栏模式循环、长按模式面板都不再出现游戏手柄；
// 但枚举值与面板代码保留，改 InputMode.gamepad.uiVisible 即可恢复。
import 'package:flutter_test/flutter_test.dart';
import 'package:movo_input/bt/input_mode.dart';

void main() {
  test('visibleModes 不含游戏手柄，顺序为 TV → 飞行 → PC', () {
    expect(InputMode.gamepad.uiVisible, isFalse);
    expect(
      InputMode.visibleModes,
      orderedEquals(<InputMode>[
        InputMode.tvKeyboard,
        InputMode.flightStick,
        InputMode.pcKeyboard,
      ]),
    );
  });

  test('游戏手柄枚举值仍保留（隐藏不等同于删除）', () {
    expect(InputMode.values.contains(InputMode.gamepad), isTrue);
    expect(InputMode.gamepad.hidReady, isTrue);
  });
}
