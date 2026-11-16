/// 手柄形态预设（1.30.0-③）。
///
/// 桥接模式下的「形态」不是新设备——Report 4 结构不变（14 字节：3B 按键 +
/// 1B HAT + 5×2B 轴），预设只换**键位映射与轴分配**：
///
///   游戏手柄（标准 XInput 键位）
///     LX/LY = 左摇杆，RX/RY = 右摇杆，LT/RT = 按钮 bit6/7（数字扳机）。
///
///   飞行手柄（飞行游戏键位预设）
///     LX = 副翼（roll）、LY = 俯仰（pitch）、RX = 方向舵（yaw）；
///     右摇杆 Y 变油门杆：轴槽 3（右摇杆 Y 位）与轴槽 4（Z/Rz 位）**同时**
///     发油门 −1..1（上推加满）。旧 PC 端把槽 3 当右摇杆 Y——游戏里手动
///     绑成油门即可用；新 PC 端识别形态后：槽 3 归零、槽 4 映射右扳机，
///     飞行游戏按扳机读油门就能拿到真模拟量。
///
/// LT/RT 按钮 bit6/7 不动（数字扳机兜底满舵）。
enum GamepadForm {
  gamepad('游戏手柄', '标准 XInput 键位'),
  flight('飞行手柄', '副翼/俯仰/方向舵 + 油门杆');

  const GamepadForm(this.label, this.desc);

  final String label;

  final String desc;

  GamepadForm get next =>
      this == GamepadForm.gamepad ? GamepadForm.flight : GamepadForm.gamepad;
}
