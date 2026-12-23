/// 四种输入模式（产品规划）。
///
/// **架构约束（重要）**：蓝牙 HID 的 report descriptor 是**配对时**交换、由主机缓存的，
/// 之后每次连接都不重问。所以四种模式**必须共用同一份描述符、一次注册**，
/// 切换模式只换「发什么报文」，不能换描述符——否则每切一次都要用户在电视上
/// 「忘记此设备」重配，这在产品上不可接受（坚果那次的教训即为此）。
///
/// 对应描述符里要有 5 个顶层集合：
///   Report 1 Keyboard / 2 Consumer / 3 Mouse / 4 Gamepad / 5 Joystick
/// 集合越多描述符越长，个别主机（如小米 MiTV2-49）会截断过长描述符，
/// 所以加集合必须逐台回归，不能只在一台上验证。
library;

enum InputMode {
  /// 电视/投影蓝牙键盘：方向+确认+返回+音量，宿主只吃键盘/Consumer 集合。
  tvKeyboard('tv', 'Keyboard Mode', 'TV', '电视 / 投影键盘'),

  /// 游戏手柄：Xbox / PS 布局，走 Gamepad 集合（Report 4）。
  gamepad('gamepad', 'Gamepad Mode', 'PAD', '游戏手柄'),

  /// 摇杆 / 飞行手柄：ABS 轴 + HAT，走 Joystick 集合（Report 5）。
  flightStick('stick', 'Stick Mode', 'STK', '摇杆 / 飞行手柄'),

  /// PC 自定义键盘：同一套键盘集合，但键位与宏由用户自己排（PC 不需要遥控语义）。
  pcKeyboard('pc', 'PC Keyboard', 'PC', 'PC 自定义键盘');

  const InputMode(this.id, this.chipLabel, this.shortLabel, this.description);

  final String id;

  /// 顶栏 chip 上的完整文案（长按模式面板里用，横屏顶栏放不下）。
  final String chipLabel;

  /// 顶栏 chip 上的短标（2–3 字符）：横屏顶栏只剩这么点宽度。
  final String shortLabel;

  final String description;

  /// 界面已可进入：四种模式的界面都已落地（键盘 / 触控手柄 / 穿越机摇杆 /
  /// PC 自定义键盘 + 布局编辑器）。
  bool get uiReady => true;

  /// 报文已真正发得出去：电视键盘 / PC 键盘（都走键盘 + Consumer + 鼠标集合，
  /// 只是布局与键位语义不同）与游戏手柄（Report 4）。
  /// 摇杆/飞行手柄需要 Joystick 集合（Report 5）——描述符现在没有该集合，
  /// 补它会迫使所有主机重新配对（描述符只在配对时交换），暂不开放 HID。
  bool get hidReady =>
      this == InputMode.tvKeyboard ||
      this == InputMode.gamepad ||
      this == InputMode.pcKeyboard;

  /// 界面入口是否显示（2026-12-23 用户要求：隐藏「游戏手柄」）。
  ///
  /// 飞行手柄已按美式双云台重做，旧游戏手柄面板从全部入口撤下：
  /// 首页「连接主机」分类卡、顶栏模式循环、长按模式面板都不再出现。
  /// 枚举值、GamepadPanel 与报文代码保留，把这里改回 true 即可恢复。
  bool get uiVisible => this != InputMode.gamepad;

  /// 界面上可进入的模式（被隐藏的不参与顶栏循环与模式面板）。
  static List<InputMode> get visibleModes =>
      InputMode.values.where((InputMode m) => m.uiVisible).toList();
}
