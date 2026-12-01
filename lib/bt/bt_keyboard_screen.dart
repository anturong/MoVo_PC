import 'dart:async';
import 'dart:math' as math;

import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'flight_stick_panel.dart';
import 'gamepad_panel.dart';
import '../services/link_mode.dart';
import '../widgets/tri_switch.dart';
import 'hid_channel.dart';
import 'hid_codes.dart';
import 'hid_protocol.dart';
import 'host_capability.dart';
import 'host_override.dart';
import 'key_layouts.dart';
import 'pc_keys.dart';
import 'input_mode.dart';
import 'key_sound.dart';
import 'mouse_throttle.dart';
import '../services/device_profile.dart';
import '../services/orientation.dart';
import '../services/pad_bridge.dart';
import '../widgets/theme_picker.dart';
import 'keyboard_theme.dart';

/// 软件 B 的唯一界面：独立横屏蓝牙键盘页。
///
/// 版式来自设计稿（16 列、木框 + 奶油键帽、左侧竖排触控板按钮、顶栏 chip），
/// 网格模型沿用 Bluke：全局单位坐标 + 绝对定位，保证列对齐与正方形键帽。
/// 不 import 软件 A 的任何界面、WS 服务或设置。
class BtKeyboardScreen extends StatefulWidget {
  /// 从主机选择页进来时触控板默认收起，要用时点左侧竖条展开。
  final bool initialPadOpen;

  /// 主机选择页已经做过 start + connect，这里不要重复注册（会掉线）。
  final bool alreadyStarted;

  /// 入口类别卡片选定的初始模式（1.30.0-①）：TV / PC / 手柄 / 摇杆。
  /// null = 默认 TV 键盘（老路径不变）。
  final InputMode? initialMode;

  const BtKeyboardScreen({
    super.key,
    this.initialPadOpen = false,
    this.alreadyStarted = false,
    this.initialMode,
  });

  @override
  State<BtKeyboardScreen> createState() => _BtKeyboardScreenState();
}

class _BtKeyboardScreenState extends State<BtKeyboardScreen> {
  final BtHidChannel _hid = BtHidChannel.instance;
  StreamSubscription<Map<String, dynamic>>? _sub;

  Map<String, dynamic> _state = <String, dynamic>{'state': 'idle'};

  /// 打开中的设置抽屉刷新器：setState 时同步刷新抽屉值，
  /// 覆盖测试注入与真机外部状态变化（2026-11-16）。
  StateSetter? _drawerSetState;

  @override
  void setState(VoidCallback fn) {
    _drawerSetState?.call(fn);
    super.setState(fn);
  }

  /// 当前宿主能力表（N2）：三集合 + 每键兜底顺序。初值 = 未知设备的保守
  /// 安全默认（= 遥控器预设包：键盘标准 usage、Consumer 只认返回/主页、
  /// 不假设鼠标集合）。档案匹配 / 手动选预设后整体替换。
  HostCapability _capability = kCapDefault;

  /// 当前导航预设包 id；空串 = 机型档案自定义能力表（诊断弹窗预设 chips
  /// 无选中项，见 [_showDebug]）。与 `device_overrides` 的 `nav` 字段同域。
  String _navPreset = kPresetRemote.id;
  KeyLayout _layout = kKeyLayouts.first;
  bool _padOpen = false;
  int _modifier = 0;
  final Set<int> _sticky = <int>{};

  /// Fn 层：粘滞切换。按一下 Fn，F 行整体换成音量/播放等 Consumer 键。
  bool _fnLatch = false;

  /// 顶栏三灯的「本地已翻转、主机尚未确认」集合（Caps / Num / Scroll 的键码）。
  ///
  /// 灯的真值只有主机 LED 回传（`_state` 的 caps/num/scroll）说了算。但点灯时
  /// 主机回传有往返延迟，未连接时更是永远不会有 —— 所以点击先做乐观翻转
  /// （记进这里 → 半透明亮，见 [_ledChip]），等主机回传后清掉、以主机为准；
  /// [_kLockConfirmTimeout] 内没等到回传就撤掉，视觉回到主机状态。
  final Set<int> _pendingLocks = <int>{};
  final Map<int, Timer> _pendingLockTimers = <int, Timer>{};
  static const int _kLockCaps = 0x39;
  static const int _kLockNum = 0x53;
  static const int _kLockScroll = 0x47;
  static const Duration _kLockConfirmTimeout = Duration(milliseconds: 500);

  /// 最近一次报文（只有连接诊断弹窗会看）。改用 ValueNotifier + 局部刷新：
  /// 发送路径不再 setState 刷整屏，没有监听者时零 rebuild 开销。
  final ValueNotifier<String> _lastReportNotifier = ValueNotifier<String>('');
  String _lastReportText = '';
  static const int _kReportUiThrottleMs = 100;
  DateTime _lastReportUiAt = DateTime.fromMillisecondsSinceEpoch(0);
  Timer? _reportUiTimer;

  /// 当前键盘主题：由 [KeyboardThemeController] 单例广播，顶栏 / 板面 / 键帽都读它。
  /// 初值取默认（胡桃木），initState 里再读磁盘上的选中项。
  KeyboardTheme _theme = KeyboardThemeCatalog.defaultTheme;
  final KeyboardThemeController _themeCtl = KeyboardThemeController.instance;

  String _message = '';

  /// 发送失败提示（floating SnackBar）的节流：同一句 1.2s 内只浮一次。
  /// 未连主机时每次按键都会失败，不节流会连续 hide/show 抖动。
  static const int _kSendToastThrottleMs = 1200;
  DateTime _lastSendToastAt = DateTime.fromMillisecondsSinceEpoch(0);
  String _lastSendToastText = '';

  /// Win 键上一次单击时间（双击判定 ≤320ms：双击 = 一次性锁定组合）。
  DateTime _lastWinTapAt = DateTime.fromMillisecondsSinceEpoch(0);

  /// 当前面板的链路（2026-11-25 定稿：TV 固定蓝牙，PC/飞行固定 WSS，
  /// 仅手柄双链路、默认 WSS，档位按面板存一份）。
  LinkKind _link = LinkKind.bt;

  List<Map<String, String>> _devices = <Map<String, String>>[];
  String _lastAddress = '';
  final TextEditingController _addrCtrl = TextEditingController();

  KeyDef? _pressedKey;
  HidAction? _activeAction;

  /// 当前输入模式（四种规划，当前版本只有电视键盘可用）。
  InputMode _mode = InputMode.tvKeyboard;

  /// 手柄的 D-pad 输出档位。原来放在手柄面板内部的一行 chip 里，
  /// 那块和顶栏重复，改成提到顶栏右上（原版也是顶栏那颗「Mode: Android」）。
  GamepadDpadMode _dpadMode = GamepadDpadMode.native;

  /// 手柄面板与顶栏共用的 UI 状态（编辑态 / 主机 / 震动 / 布局）。
  final GamepadController _pad = GamepadController();

  /// 按键音开关（顶栏喇叭 chip）。真实状态在 KeySound 里，这里只做界面同步。
  bool _soundOn = KeySound.enabled;

  /// 旧主机兼容（顶栏 Host chip）。真状态在原生侧，这里跟随上报。
  bool _legacyHost = false;

  /// 当前 Compat 值的来历：`manual`（用户手动改过）/ `auto`（档案或默认）。
  /// 原生每次 emit 都会带 `legacySource`，顶栏 chip 据此显示「手动 / 自动」。
  String _legacySource = HostOverride.kSourceAuto;

  /// PC / 飞行的本地锁灯（null = 还没点过，先跟随首次宿主值）。
  ///
  /// WSS 没有蓝牙 HID，原生 `movo/bt_hid_state` 约每 3s 推一次且
  /// caps/num/scroll 恒为 false；若灯仍读 `_state`，本地翻转会被下一次推送
  /// 抹掉（真机表现：亮 0.6s、3.6s 就灭）。PC/飞行只认这三个本地值。
  bool? _localCaps;
  bool? _localNum;
  bool? _localScroll;

  /// 当前主机在原生 `device_overrides` 表里的记忆（null = 这台设备还没记忆）。
  /// 手动记忆优先于机型档案，`_applyQuirks` 会先看它再决定要不要套档案值。
  HostOverride? _override;

  /// 已经同步过设备记忆的主机地址，避免每次状态上报都去读一遍表。
  String _overrideSyncedFor = '';

  /// 机型适配档案（profiles/*.md 导入）：连接宿主时按蓝牙名前缀自动匹配。
  final DeviceProfileStore _profileStore = DeviceProfileStore();

  /// 当前命中的档案（没有则 null，顶栏不显示）。
  DeviceProfile? _profile;

  /// 已做过匹配检查的设备名，避免每次状态上报都重复匹配/弹提示。
  String _profileCheckedFor = '';

  /// 当前主机的蓝牙地址（设备级记忆的主键）。原生状态里带了 `address`；
  /// 老原生没有这个字段时才退回「上次连过的地址」，而且**只在已连接状态**退回 ——
  /// 没连主机时用旧地址会把这次改动错记到别人头上（就是串味本身）。
  String get _currentAddress {
    final String fromState = _state['address']?.toString() ?? '';
    if (fromState.isNotEmpty) return fromState;
    return _state['state'] == 'connected' ? _lastAddress : '';
  }

  /// 主机兼容三档（0=自动 / 1=Std 手动 / 2=Compat 手动）。
  ///
  /// 自动 = 清掉当前设备的手动记忆，回到「有档案按档案、没档案 Std」；
  /// Std/Compat = 写「当前这台设备」的 manual 记忆（原生按地址落表）。
  /// 没连主机时没有可归属的地址 —— 原生只改内存态、不落表，这里如实提示，
  /// 不能假装记住了（否则换台设备还以为带着 Compat）。
  Future<void> _setLegacyMode(int index) async {
    if (index == 0) {
      // 自动：复用现有清除逻辑（删条目 + 复位 Std + 重新匹配档案）。
      await _clearCurrentOverride();
      return;
    }
    final ({bool legacy, bool manual}) mode = legacyModeForIndex(index);
    final String address = _currentAddress;
    try {
      await _hid.setLegacy(mode.legacy, source: HostOverride.kSourceManual);
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _legacyHost = mode.legacy;
      _legacySource =
          mode.manual ? HostOverride.kSourceManual : HostOverride.kSourceAuto;
      if (address.isNotEmpty) {
        _override = (_override ?? HostOverride(address: address)).copyWith(
          legacy: mode.legacy,
          source: HostOverride.kSourceManual,
        );
      }
    });
    if (address.isEmpty) {
      _toast('未连接主机：只对本次生效，连上后按那台设备自己的记忆');
    }
  }

  /// 触控板模式：true = 真鼠标指针（Report 3，宿主肯建鼠标设备时出光标）；
  /// false = 方向键降级（给不认鼠标集合的主机兜底）。
  ///
  /// N2：初值跟能力表走 —— 未知设备保守默认**不假设宿主有鼠标集合**，
  /// 默认方向键降级；档案匹配后在 [_applyQuirks] 里按 touchpad.pointer 修正
  /// （华为/坚果档案 pointer: true → 仍默认指针，已验证行为不变）。
  /// 触控板模式：true = 鼠标指针，false = 方向键降级。
  /// 2026-11-16 用户要求：**PC 面板默认指针模式**；TV 仍走保守默认
  /// （有档案跟档案、无档案方向键降级）——见 initState / _applyMode。
  bool _padPointer = kCapDefault.mouseAxes;

  final Map<int, Offset> _padPointers = <int, Offset>{};

  /// 方向键降级模式的指尖光晕位置。改用 ValueNotifier + 局部刷新：PointerMove
  /// 每帧只重建这一小块，不再 setState 刷整屏（触控板 + 顶栏十几颗 chip 全重绘
  /// 会占满 UI 线程，PC 上的指针就跟不上手指了）。显隐仍由 [_glowOn] 的
  /// setState 驱动（低频：按下 / 抬起后 200ms）。
  final ValueNotifier<Offset?> _glowAtNotifier = ValueNotifier<Offset?>(null);
  bool _glowOn = false;
  Timer? _glowOff;
  Timer? _holdTimer;

  /// 荧光指针位置：归一化到触控板可用区（0..1），窗口尺寸变化不会丢。
  /// 同样走 ValueNotifier，拖动时只有荧光点那一小块重建。
  final ValueNotifier<Offset> _cursorPosNotifier =
      ValueNotifier<Offset>(const Offset(0.5, 0.5));
  Size _padSize = Size.zero;
  double _padTravel = 0;
  int _padButtons = 0;
  bool _padWheeled = false;
  DateTime _padDownAt = DateTime.now();
  double _dx = 0;
  double _dy = 0;

  /// 触控板位移 / 滚轮的发送节流器（16ms 一帧 + 尾帧补发，抬手前 flush）。
  /// 报文组装留在 [_emitPadMove]：按钮位必须读当下最新的 [_padButtons]。
  late final MouseMoveThrottle _padThrottle = MouseMoveThrottle(
    emit: _emitPadMove,
  );

  // ---------- 配色：全部由当前主题提供 ----------
  // 原来是 21 个 static const Color（写死木框 + 奶油键帽）。现在换成同名实例
  // getter 指向 _theme：所有调用点（顶栏 chip / 定位板 / 键帽 / 三灯 / 消息）
  // 不用改名，换主题时只 setState 一次即可整屏换肤。原先引用了这些常量的
  // const 表达式（渐变、阴影、Icon、Switch 颜色）已在下方逐处去掉 const。
  Color get _page => _theme.page;
  Color get _app => _theme.app;
  Color get _chipBg => _theme.chipBg;
  Color get _case => _theme.caseColor;
  Color get _plateTop => _theme.plateTop;
  Color get _plateBottom => _theme.plateBottom;
  Color get _plateEdge => _theme.plateEdge;
  Color get _plateShadow => _theme.plateShadow;
  Color get _capTop => _theme.capTop;
  Color get _capBottom => _theme.capBottom;
  Color get _capInk => _theme.capInk;
  Color get _capEdge => _theme.capEdge;
  Color get _capSub => _theme.capSub;
  Color get _fnTop => _theme.fnTop;
  Color get _fnBottom => _theme.fnBottom;
  Color get _fnInk => _theme.fnInk;
  Color get _fnSub => _theme.fnSub;
  Color get _acTop => _theme.acTop;
  Color get _acBottom => _theme.acBottom;
  Color get _acInk => _theme.acInk;
  Color get _acSub => _theme.acSub;
  Color get _stickyTop => _theme.stickyTop;
  Color get _stickyBottom => _theme.stickyBottom;
  Color get _stickyInk => _theme.stickyInk;
  Color get _accent => _theme.accent;
  Color get _ink => _theme.ink;
  Color get _ok => _theme.ok;
  Color get _ledOn => _theme.ledOn;
  Color get _capShadow => _theme.capShadow;
  Color get _capShadowSoft => _theme.capShadowSoft;

  @override
  void initState() {
    super.initState();
    // 主题：先用单例的当前值立刻上屏，再异步读磁盘选中项；之后设置页/顶栏
    // 改主题都由同一个 controller 广播，这里只负责跟着重建。
    _theme = _themeCtl.value;
    _themeCtl.addListener(_onThemeChanged);
    _themeCtl.load();
    // 顶栏那几颗手柄设置项读的是同一份 controller，状态一变要跟着重建。
    _pad.addListener(_onPadChanged);
    // 链路档位（蓝牙/自动/WSS）全局单一来源：设置页或弹卡切档都通知到这里，
    // 顶栏主机位图标与文案跟着变。
    LinkModeStore.padLink.addListener(_onLinkChanged);
    _link = LinkModeStore.forMode(_mode);
    LinkModeStore.ensureLoaded();
    _padOpen = widget.initialPadOpen;
    // 入口类别卡片选定的模式直接落位（1.30.0-①）： initState 里 setState
    // 是合法的——只标脏本 State，_applyMode 会同步绑定 TV/PC 键盘布局。
    if (widget.initialMode != null && widget.initialMode != _mode) {
      _applyMode(widget.initialMode!);
    }
    // PC 面板触控板默认指针模式（TV 不动）。
    if (_mode == InputMode.pcKeyboard) _padPointer = true;
    // 沉浸式全屏：横屏遥控面板是「一直按着拖」的界面，系统手势条必须收起来。
    // 否则从屏幕下缘起手的竖向拖动会被系统抢走（上滑 = 回桌面 / 上滑停 = 最近任务），
    // 表现就是「油门一推就切出 app」。immersiveSticky 下首次上滑只唤出临时系统栏，不会退出。
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    // 方向放在最后发：避免被上面这条系统 UI 模式切换的副作用覆盖（详见 [_lockLandscape]）。
    _lockLandscape();
    _loadProfiles();
    _sub = _hid.states.listen(
      (Map<String, dynamic> s) {
        if (!mounted) return;
        setState(() {
          // 先拿新旧值比对、把主机已确认的锁键 pending 清掉，再覆盖 _state。
          _confirmLocksFromHost(s);
          _state = s;
          // PC/飞行的本地锁灯不受宿主推送影响（两套状态完全隔离）。
          if (s['legacy'] is bool) _legacyHost = s['legacy'] as bool;
          if (s['legacySource'] is String) {
            _legacySource = s['legacySource'] as String;
          }
        });
        // 设备级记忆要先于机型档案生效（手动记忆优先级更高）。
        _afterState(s);
      },
      onError: (Object e) {
        if (mounted) setState(() => _message = '状态通道错误: $e');
      },
    );
    _boot();
  }

  /// 状态变化后的异步补差，顺序不能反：
  /// 1. 主机地址变了 → 读原生设备记忆，恢复 nav / dpad / 来源（B2/B3）；
  /// 2. 再按设备名匹配机型档案（档案只填「这台设备还没记忆」的部分）。
  Future<void> _afterState(Map<String, dynamic> s) async {
    final String address = s['address']?.toString() ?? '';
    if (address.isEmpty) {
      if (_overrideSyncedFor.isNotEmpty) {
        _overrideSyncedFor = '';
        if (mounted) setState(() => _override = null);
      }
    } else if (address != _overrideSyncedFor) {
      _overrideSyncedFor = address;
      await _loadOverrideFor(address);
    }
    if (!mounted) return;
    await _maybeApplyProfile(s['device']?.toString() ?? '');
  }

  /// 读某台主机的设备级记忆并落到 UI。没有条目 = 没记忆，什么都不做
  /// （legacy 用原生上报的安全默认 Std，nav/dpad 保持当前值）。
  Future<void> _loadOverrideFor(String address) async {
    HostOverrides all = HostOverrides.empty();
    try {
      all = await _hid.getOverrides();
    } catch (_) {
      // 读记忆失败不影响键盘主功能：当成「没记忆」，一切走默认。
    }
    if (!mounted) return;
    // 读表期间用户可能又切了主机：地址已经变了就别拿旧结果套上去。
    if (_overrideSyncedFor != address) return;
    final HostOverride? entry = all[address];
    setState(() {
      _override = entry;
      // 表里的 `source` 是**条目级**单值（legacy / nav / dpad 三个字段共用一份），
      // 而 chip 的「·手动 / ·自动」描述的是 legacy 这一个值。所以只有当这条记忆
      // 里真的有 legacy 时，entry.source 才是 legacy 的权威来源；否则（典型：
      // 只手动改过 dpad）保留原生上报的 legacySource —— 不能凭空告诉用户
      // 「你手动设过 Compat」，那个标签对应的是错误的开关。
      if (entry != null && entry.legacy != null) {
        _legacySource = entry.source;
      }
    });
    if (entry == null) return;
    if (entry.nav != null) {
      // 手动记忆的预设包优先于档案能力表：按 id 找预设包，找不到保持当前。
      final NavPreset? preset = navPresetById(entry.nav!);
      if (preset != null && preset.id != _navPreset) {
        setState(() {
          _capability = preset.capability;
          _navPreset = preset.id;
        });
      }
    }
    if (entry.dpad != null) {
      final GamepadDpadMode mode = GamepadDpadMode.values.firstWhere(
        (GamepadDpadMode m) => m.label.toLowerCase() == entry.dpad,
        orElse: () => _dpadMode,
      );
      if (mode != _dpadMode) setState(() => _dpadMode = mode);
    }
  }

  /// 键盘页是 App 里唯一的横屏页：进页锁横屏，而且**首帧后再补一次**。
  ///
  /// 只发一次请求会被路由时序吃掉：`BtConnectScreen` 用 `Navigator.pushReplacement`
  /// 进本页，被替换页的 `dispose()` 与本页 `initState()` 在同一帧里的先后顺序
  /// 不由我们控制。真机（PHW110 / 1080×2412）实测过这个回归：
  /// `dumpsys activity activities` 里当前实例是 `requestedOrientation=PORTRAIT`，
  /// 而 `screencap` 输出 1080×2412（竖屏视口）却渲染着横屏布局 → 顶栏 chip 被
  /// 截断成 `Recon…`、键盘板缩成中间一小块。
  ///
  /// 兜底分两层：
  /// 1. [lockLandscapeKeyboard] 同步置「键盘页接管方向」位，置位期间所有
  ///    [lockPortraitOnly] 一律忽略（见 `services/orientation.dart`），
  ///    谁先谁后都抢不走横屏；
  /// 2. 首帧后（此时被替换页的 dispose 一定已经执行完）再补发一次横屏请求，
  ///    把可能已经按竖屏完成的第一次 relayout 硬掰回来。
  void _lockLandscape() {
    lockLandscapeKeyboard();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      lockLandscapeKeyboard();
    });
  }

  Future<void> _boot() async {
    if (!widget.alreadyStarted) {
      try {
        await _hid.start();
      } catch (e) {
        if (mounted) setState(() => _message = '启动失败: $e');
      }
    }
    await _loadDevices();
    // 直进模式（1.30.0 计划 ①）：入口不再经过选主机页，这里后台自动连
    // 上次用过的宿主。连不上就静默留着「未连接设备」，用户点主机位换设备。
    await _autoConnectOnce();
    // 自动/WSS 档：进页面先静默拉一次 WSS 桥接（不弹任何东西，
    // 连不上就留「未连接」状态，用户点主机位/连接方式 chip 就地弹卡）。
    if (_link == LinkKind.wss && !PadBridge.I.connected) {
      PadBridge.I.onReconnectRequest?.call();
    }
  }

  /// 自动连上次主机（只跑一次，进页面时）。WSS 档等桥接链路，不主动连蓝牙。
  Future<void> _autoConnectOnce() async {
    if (widget.alreadyStarted) return;
    if (_currentAddress.isNotEmpty) return;
    // WSS 档不抢蓝牙连接（链路是桥接，蓝牙由用户点卡选）。
    if (_link == LinkKind.wss) return;
    final String addr = _lastAddress;
    if (addr.isEmpty) return;
    try {
      final bool ok = await _hid.reconnect(addr);
      if (!ok && mounted) {
        setState(() => _message = '自动连接失败，点主机位选择设备');
      }
    } catch (_) {}
  }

  Future<void> _loadDevices() async {
    final List<Map<String, String>> d = await _hid.pairedDevices();
    String saved = '';
    try {
      saved = await _hid.lastHost();
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _devices = d;
      if (saved.isNotEmpty) _lastAddress = saved;
    });
  }

  // ---------------- 机型适配档案 ----------------

  Future<void> _loadProfiles() async {
    try {
      final DeviceProfile? hit = await _profileStore.matchFor(
        _state['device']?.toString() ?? '',
      );
      if (!mounted) return;
      if (hit != null) {
        setState(() => _profile = hit);
        _applyQuirks(hit);
        // TV 档案命中：用 TV 版布局（现役紧凑/带遥控键的那套）。
        if (_layout.id == 'pc75') setState(() => _layout = kLayoutFull);
      } else {
        // 无档案 = 非电视宿主（PC/模拟器/未知）：默认 PC 75% 布局
        // （真 F1–F12 + Home/PgUp/PgDn/End + Win）。用户仍可在顶栏手动切换。
        if (_layout.id != 'pc75') setState(() => _layout = kLayoutPc75);
      }
    } catch (_) {
      // 档案读取失败不影响键盘主功能。
    }
  }

  /// 设备名变化时按 model_aliases 别名匹配档案并自动套用 quirks。
  /// 同一台设备只检查一次；匹配不到只在第一次提示（可去设置页导入）。
  Future<void> _maybeApplyProfile(String device) async {
    if (device.trim().isEmpty) return;
    if (device == _profileCheckedFor) return;
    _profileCheckedFor = device;
    DeviceProfile? hit;
    try {
      hit = await _profileStore.matchFor(device);
    } catch (_) {}
    if (!mounted) return;
    setState(() => _profile = hit);
    if (hit != null) {
      _applyQuirks(hit);
      _toast('已套用机型档案：${hit.displayName}');
    } else {
      _toast('未找到「$device」的机型档案，可在设置页导入');
    }
  }

  /// 把档案里的 quirks 落到现有开关：legacyHost → 原生开关通道，
  /// 能力表（档案 cap.* / keys.* 或 nav_scheme 映射的预设包）→ 键盘屏码表，
  /// dpad_mode → 手柄面板 GamepadDpadMode，touchpad.pointer → 触控板初值。
  /// 其余 quirks（consumer_keys / axes_supported）只存档不生效。
  ///
  /// **手动记忆优先**：这台设备被用户手动改过的那一项不回退到档案值。
  /// 另外 legacy 走 `source: auto` 下发 —— 档案值不是用户的选择，若记成
  /// manual，之后「清除本机手动设置」就恢复不回档案值了。
  ///
  /// 能力表优先级（N2）：手动记忆 nav > 档案自定义能力表 > nav_scheme 旧键
  /// 映射的预设包 > 保守安全默认。指针模式只跟档案 touchpad.pointer 走
  /// （既有字段，语义不变），能力表的 mouseAxes 只在无档案时作为保守初值。
  Future<void> _applyQuirks(DeviceProfile p) async {
    final bool manualLegacy = _override?.isManual == true && _override?.legacy != null;
    // legacyHost：只在与原生当前状态不同时下发，避免触发无谓的 emit 回环。
    if (!manualLegacy && p.keyboard.legacyHost != _legacyHost) {
      try {
        await _hid.setLegacy(
          p.keyboard.legacyHost,
          source: HostOverride.kSourceAuto,
        );
        if (mounted) setState(() => _legacyHost = p.keyboard.legacyHost);
      } catch (_) {}
    }
    // 能力表：档案自定义能力表整体替换；没写 cap.* / keys.* 时按旧键
    // nav_scheme 映射到预设包（remote / hybrid / keyboard），旧档案继续生效。
    // （QA-BUG-1 修复：这里不许加「_navPreset 已为空就跳过」的守卫 ——
    // 同屏切主机时 A 机档案的自定义表会残留到 B 机。同档案重放本来就
    // 是等值替换，幂等无害，直接整体替换即可。）
    if (_override?.nav == null) {
      if (p.capability != null) {
        setState(() {
          _capability = p.capability!;
          _navPreset = '';
        });
      } else {
        final NavPreset? preset = navPresetById(p.keyboard.navScheme);
        if (preset != null && preset.id != _navPreset) {
          setState(() {
            _capability = preset.capability;
            _navPreset = preset.id;
          });
        }
      }
    }
    // 指针模式跟随档案 touchpad.pointer；无档案的未知设备保持保守默认
    // （方向键降级，见 _padPointer 初值）。
    if (p.touchpad.pointer != _padPointer) {
      setState(() => _padPointer = p.touchpad.pointer);
    }
    // dpad_mode：native / android / web。
    if (_override?.dpad == null) {
      final GamepadDpadMode mode = GamepadDpadMode.values.firstWhere(
        (GamepadDpadMode m) => m.label.toLowerCase() == p.gamepad.dpadMode,
        orElse: () => _dpadMode,
      );
      if (mode != _dpadMode) setState(() => _dpadMode = mode);
    }
  }

  /// 手柄 D-pad 档位也记进当前设备的记忆（原生单字段写入，来源 manual）。
  /// 没连主机就不落表：没有地址可归属，宁可下次用默认值。
  Future<void> _persistDpadMode(GamepadDpadMode mode) async {
    final String address = _currentAddress;
    if (address.isEmpty) return;
    final String value = mode.label.toLowerCase();
    try {
      await _hid.setOverrideField(address, 'dpad', value);
    } catch (_) {
      return;
    }
    if (!mounted) return;
    setState(() {
      _override = (_override ?? HostOverride(address: address)).copyWith(
        dpad: value,
        source: HostOverride.kSourceManual,
      );
    });
  }

  /// 手动切换导航预设包：记进当前设备的记忆（原生单字段写入 nav，来源
  /// manual）。没连主机就不落表 —— 与 dpad 记忆同一规则：没有地址可归属，
  /// 宁可下次用默认值。
  Future<void> _persistNavPreset(String id) async {
    final String address = _currentAddress;
    if (address.isEmpty) return;
    try {
      await _hid.setOverrideField(address, 'nav', id);
    } catch (_) {
      return;
    }
    if (!mounted) return;
    setState(() {
      _override = (_override ?? HostOverride(address: address)).copyWith(
        nav: id,
        source: HostOverride.kSourceManual,
      );
    });
  }

  void _onLinkChanged() {
    if (!mounted) return;
    setState(() => _link = LinkModeStore.forMode(_mode));
  }

  void _onPadChanged() {
    if (mounted) setState(() {});
  }

  /// 主题被别处（顶栏面板 / 设置页）改了：整屏重建一次换肤。
  void _onThemeChanged() {
    if (mounted) setState(() => _theme = _themeCtl.value);
  }

  @override
  void dispose() {
    _sub?.cancel();
    _hid.stop();
    _themeCtl.removeListener(_onThemeChanged);
    _pad.removeListener(_onPadChanged);
    LinkModeStore.padLink.removeListener(_onLinkChanged);
    _pad.dispose();
    _addrCtrl.dispose();
    _reportUiTimer?.cancel();
    _lastReportNotifier.dispose();
    // 触控板的几个 Timer / Notifier 一起收尾：退出页面时不能留下补发帧
    // （否则会在 dispose 之后往原生通道丢报文）或未 dispose 的监听源。
    _padThrottle.dispose();
    _glowOff?.cancel();
    _holdTimer?.cancel();
    _glowAtNotifier.dispose();
    _cursorPosNotifier.dispose();
    for (final Timer t in _pendingLockTimers.values) {
      t.cancel();
    }
    _pendingLockTimers.clear();
    _pendingLocks.clear();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    // 把方向交还给调用页：[unlockKeyboardOrientation] 先清「键盘页接管」位，
    // 再锁回竖屏。顺序不能反——先锁竖屏会被接管位忽略掉，退出键盘页就残留横屏。
    unlockKeyboardOrientation();
    super.dispose();
  }

  HidAction? _actionOf(KeyDef k) {
    // 导航键按能力表解析：兜底顺序里第一个「该宿主认」的候选；候选全空
    // 返回 null（键帽置灰、按下不发）。
    if (k.navRole != null) return _capability.actionFor(k.navRole!);
    if (_fnLatch && k.label.startsWith('F')) {
      final HidAction? fn = fnActionOf(k.label);
      if (fn != null) return fn;
    }
    return k.action;
  }

  /// 发报文。[quiet] = 失败时不弹错误提示：锁键（Caps/Num/Scroll）点击走这条，
  /// 未连接时用户只想看到灯在本地翻一下，弹「还没连上主机」属于噪音。
  ///
  /// 2148：PC / 飞行固定 WSS 后没有蓝牙 HID，键盘报文必须走 PadBridge 的
  /// `key` 协议（[key] 指定键帽，[pcKey] 给触控板导航这类没有 KeyDef 的调用）。
  /// 一次按键只发一条完整组合，[release] 在 WSS 下直接忽略（PC 端
  /// press_and_release 自带抬手），避免同一个字符发两遍。
  Future<void> _send(
    int id,
    List<int> bytes, {
    bool quiet = false,
    KeyDef? key,
    String? pcKey,
    bool release = false,
  }) async {
    // 诊断文本只局部刷新；报文本身立刻往下发，绝不等 UI 节流。
    _noteReport('ID=$id  ${hexOf(bytes)}');
    try {
      // 手柄桥接：Report 4 走 WSS 发给 PC 的 ViGEm 虚拟手柄（计划 1）；
      // 桥接未开启/未连接时走蓝牙原生，行为不变。
      if (id == kReportGamepad && PadBridge.I.enabled &&
          PadBridge.I.sendReport4(bytes)) {
        return;
      }
      if (_wssOnly) {
        if (release) return;
        if (id == kReportMouse) {
          // 触控板/滚轮走 WSS：报文 [buttons, dx, dy, wheel]，后三字节 int8。
          if (bytes.length >= 4) {
            final bool ok = PadBridge.I.sendMouse(
              dx: int8Of(bytes[1]).toDouble(),
              dy: int8Of(bytes[2]).toDouble(),
              wheel: int8Of(bytes[3]),
              buttons: bytes[0],
            );
            if (!ok && mounted && !quiet) {
              _sendToast('MoVo PC 未连接：先在电脑上启动 MoVo PC');
            }
          }
          return;
        }
        final String? name = pcKey ??
            pcKeyNameOfAction(key == null ? null : _actionOf(key)) ??
            (key == null ? null : pcKeyNameOf(key));
        if (name != null) {
          final bool ok = PadBridge.I.sendKey(
            name,
            modsOf(_modifier | (key?.action?.modifier ?? 0)),
          );
          if (!ok && mounted && !quiet) {
            _sendToast('MoVo PC 未连接：先在电脑上启动 MoVo PC');
          }
          return;
        }
        // 键盘类报文映射不到键名：跳过，绝不回落到蓝牙（PC 模式没有蓝牙链路）。
        if (id == kReportKeyboard || id == kReportConsumer) {
          if (!quiet && mounted) {
            _sendToast('这个键在 MoVo PC 模式下没有对应键位');
          }
          return;
        }
      }
      final bool ok = await _hid.sendReport(id, bytes);
      if (!ok && mounted && !quiet) {
        // 不写 _message：那是 build 里插在顶栏与键区之间的占位 widget，
        // 一旦从空变非空会挤压键区、整页布局跳动。走 floating SnackBar 浮层。
        _sendToast('报文未送出：还没连上主机');
      }
    } catch (e) {
      if (mounted && !quiet) _sendToast('发送失败: $e');
    }
  }

  /// 发送失败提示：同一句 1.2s 内只浮一次，避免连续按键反复 hide/show。
  /// 用 [_toast] 的 floating SnackBar（overlay），不参与页面布局。
  void _sendToast(String text) {
    final DateTime now = DateTime.now();
    if (text == _lastSendToastText &&
        now.difference(_lastSendToastAt).inMilliseconds <
            _kSendToastThrottleMs) {
      return;
    }
    _lastSendToastText = text;
    _lastSendToastAt = now;
    _toast(text);
  }

  /// `_lastReport` 的刷新节流：距上次 >= 100ms 才更新 ValueNotifier；
  /// 高频拖动时挂一个尾部 timer 补最后一次，保证诊断弹窗看到的是终态。
  /// 本方法不 setState：只有诊断弹窗里的 ValueListenableBuilder 会重建。
  /// 注意措辞边界——`_send` 全路径零 setState：成功路径不刷新；
  /// 发送失败（`!ok` 或异常）走 floating SnackBar（overlay，不占布局），
  /// 同一句提示 1.2s 内节流，不再写 _message。
  void _noteReport(String text) {
    _lastReportText = text;
    final DateTime now = DateTime.now();
    final int elapsed = now.difference(_lastReportUiAt).inMilliseconds;
    if (elapsed >= _kReportUiThrottleMs) {
      _reportUiTimer?.cancel();
      _reportUiTimer = null;
      _flushReportUi(now);
      return;
    }
    // 已经排了尾部补发就不重复挂 timer；回调读的是最新的 _lastReportText。
    if (_reportUiTimer != null) return;
    _reportUiTimer = Timer(
      Duration(milliseconds: _kReportUiThrottleMs - elapsed),
      () {
        _reportUiTimer = null;
        _flushReportUi(DateTime.now());
      },
    );
  }

  void _flushReportUi(DateTime now) {
    _lastReportUiAt = now;
    if (!mounted) return;
    _lastReportNotifier.value = _lastReportText;
  }

  void _onKeyDown(KeyDef k) {
    KeySound.tap();
    setState(() {
      _pressedKey = k;
      _message = '';
    });

    if (k.local) {
      setState(() => _padOpen = !_padOpen);
      return;
    }
    if (k.label == 'Fn') {
      setState(() => _fnLatch = !_fnLatch);
      return;
    }
    // 锁键：按 HID 动作码识别（TV 布局标签是 'Caps Lock'，旧判断
    // `label == 'Caps'` 永远不成立）。
    //   PC/飞行：翻本地灯（宿主推送不参与）；
    //   TV/手柄：只做 pending 半亮反馈，主机回传才是权威，超时自动回落。
    final int? lockCode = k.action?.code;
    final String? lockKey = lockStateKeyOf(lockCode ?? -1);
    if (lockKey != null) {
      if (_wssOnly) {
        final bool before = switch (lockKey) {
          'caps' => _localCaps ?? _state['caps'] == true,
          'num' => _localNum ?? _state['num'] == true,
          _ => _localScroll ?? _state['scroll'] == true,
        };
        setState(() {
          switch (lockKey) {
            case 'caps':
              _localCaps = !before;
            case 'num':
              _localNum = !before;
            default:
              _localScroll = !before;
          }
        });
      } else if (lockCode != null) {
        _markLockPending(lockCode);
      }
    }
    if (k.modifier != null) {
      final int m = k.modifier!;
      // 统一粘键语言（2026-11-16 用户定稿）：单击修饰键 = **锁定/解锁**，
      // 键帽高亮表示锁定中——就是 TV 原本那套，PC 跟着走。
      // 特例：Win（只有 PC 有）
      //   单击 = 直接弹开始菜单（立刻发 Win 按下 + 30ms 后抬起）；
      //   双击 = 一次性锁定（下一颗键带上 Win，用完自动解除）。
      if (m == kModLWin && _mode == InputMode.pcKeyboard) {
        final DateTime now = DateTime.now();
        final bool dbl = now.difference(_lastWinTapAt).inMilliseconds < 320;
        _lastWinTapAt = now;
        if (dbl) {
          setState(() {
            _sticky.add(m);
            _modifier |= m;
          });
          _toast('Win 已锁定：下一颗键带它');
          return;
        }
        // 先当成单独按键：电脑立刻弹开始菜单（不牺牲手感）。
        if (_wssOnly) {
          // PC 走 WSS：直接发 windows 单键（server.py combo_for 认这个键名）。
          final bool ok = PadBridge.I.sendKey(
            'windows',
            modsOf(_modifier & ~kModLWin),
          );
          if (!ok && mounted) _sendToast('MoVo PC 未连接：先在电脑上启动 MoVo PC');
          return;
        }
        _send(kReportKeyboard, keyboardReport(modifier: m));
        Future<void>.delayed(const Duration(milliseconds: 30), () {
          if (!mounted) return;
          _send(kReportKeyboard, keyboardReport());
        });
        return;
      }
      // 其它修饰键：点一下锁定、再点解锁。
      setState(() {
        if (_sticky.contains(m)) {
          _sticky.remove(m);
          _modifier &= ~m;
        } else {
          _sticky.add(m);
          _modifier |= m;
        }
      });
      return;
    }
    final HidAction? a = _actionOf(k);
    if (a == null) return;
    _activeAction = a;
    _send(
      a.report,
      a.report == kReportKeyboard
          ? keyboardReport(
            modifier: _modifier | a.modifier,
            keys: <int>[a.code],
          )
          : pressReport(a),
      key: k,
    );
  }

  void _onKeyUp(KeyDef k) {
    setState(() => _pressedKey = null);
    if (k.local || k.label == 'Fn' || k.modifier != null) return;
    final HidAction? a = _activeAction;
    _activeAction = null;
    if (a == null) return;
    _send(
      a.report,
      a.report == kReportKeyboard
          ? keyboardReport(modifier: _modifier)
          : consumerReport(0),
      key: k,
      release: true,
    );
  }

  /// 短按一下导航键：按下 + 释放。浮动触控板与三键条都走这里。
  /// 候选全空（这台宿主不认任何候选码）时静默不发 —— 键帽已置灰，
  /// 不静默发无效码。
  Future<void> _tapNav(String role) async {
    final HidAction? a = _capability.actionFor(role);
    if (a == null) return;
    // PC/飞行走 WSS：触控板导航没有 KeyDef，直接把角色翻成 PC 键名。
    final String? pcKey = _wssOnly ? pcKeyNameOfRole(role) : null;
    await _send(a.report, pressReport(a), pcKey: pcKey);
    await Future<void>.delayed(const Duration(milliseconds: 45));
    await _send(a.report, releaseReport(a.report), release: true);
  }

  @override
  Widget build(BuildContext context) {
    final double s =
        (MediaQuery.of(context).size.width / 900).clamp(0.82, 1.3).toDouble();
    return Scaffold(
      backgroundColor: _page,
      body: SafeArea(
        child: Container(
          margin: EdgeInsets.all(4 * s),
          padding: EdgeInsets.fromLTRB(8 * s, 6 * s, 8 * s, 10 * s),
          decoration: BoxDecoration(
            color: _app,
            borderRadius: BorderRadius.circular(14 * s),
          ),
          child: Column(
            children: <Widget>[
              _buildTopBar(s),
              SizedBox(height: 8 * s),
              Expanded(child: _modeBody(s)),
              if (_message.isNotEmpty) _buildMessage(s),
            ],
          ),
        ),
      ),
    );
  }

  /// 按当前模式换主体。四种模式共用同一份描述符、同一次注册，
  /// 所以这里只是换「画什么、发什么报文」，不重启蓝牙也不重配。
  Widget _modeBody(double s) {
    switch (_mode) {
      case InputMode.gamepad:
        return GamepadPanel(
          scale: s,
          controller: _pad,
          deviceName: _state['device']?.toString() ?? '',
          // D-pad 输出档位（顶栏 Mode chip），只影响报文编码不改描述符。
          dpadMode: _dpadMode,
          // 报文出口：Report 4（原生 gamepadCollection）。
          // ⚠️ 宿主缓存过旧描述符（如坚果 H70）需删除配对重连才能吃到集合。
          onSend: _send,
        );
      case InputMode.flightStick:
        return FlightStickPanel(
          scale: s,
          // 飞行面板也跟皮肤走（2026-11-16 用户要求：飞行也能换皮）。
          theme: _theme,
          deviceName: _state['device']?.toString() ?? '',
          // onChannels 暂不接：描述符里还没有 Joystick 集合（Report 5）。
        );
      case InputMode.tvKeyboard:
      case InputMode.pcKeyboard:
        return _keyboardBody(s);
    }
  }

  Widget _keyboardBody(double s) => Row(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: <Widget>[
      _buildRail(s),
      SizedBox(width: 6 * s),
      Expanded(
        child: Stack(
          children: <Widget>[
            Positioned.fill(child: _buildBoard()),
            if (_padOpen) Positioned.fill(child: _buildPadPanel(s)),
          ],
        ),
      ),
    ],
  );

  // ---------------- 顶栏 ----------------

  Widget _buildTopBar(double s) {
    final String st = _state['state']?.toString() ?? 'idle';
    // PC / 飞行只有 WSS 链路（2146 起 PC 也固定 WSS）：连接态必须看
    // PadBridge 的 WSS 通道，不能再看蓝牙 HID 状态，否则顶栏永远「未连接设备」。
    final bool wssOnline = PadBridge.I.connected;
    final String device = _wssOnly
        ? (wssOnline ? 'MoVo PC' : '未连接设备')
        : (_state['device']?.toString() ?? '');
    final bool connected = _wssOnly ? wssOnline : st == 'connected';
    // 两套锁灯完全独立：
    //   PC/飞行（WSS）没有蓝牙 HID、宿主推送恒 false → 只用本地值；
    //   TV/手柄走 HID，宿主 LED 回传才是权威 → 仍用 _state。
    final bool caps =
        _wssOnly ? (_localCaps ?? _state['caps'] == true) : _state['caps'] == true;
    final bool num =
        _wssOnly ? (_localNum ?? _state['num'] == true) : _state['num'] == true;
    final bool scr = _wssOnly
        ? (_localScroll ?? _state['scroll'] == true)
        : _state['scroll'] == true;

    // 照 Bluke 原版（GamepadScreen 顶部）的排法：单行、左右两组、中间留空。
    // 左边是「这是哪台设备、连没连上」，右边是「面板怎么显示」。
    // 原来九颗 chip 一路排到底、还把 Cafe 那颗挤掉半个，就是没有分组造成的。
    final Widget left = Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        _chip(
          s,
          icon: Icons.close,
          label: 'Close',
          onTap: () => Navigator.of(context).maybePop(),
        ),
        _chip(
          s,
          icon: switch (_mode) {
            InputMode.gamepad => Icons.sports_esports,
            InputMode.flightStick => Icons.flight,
            InputMode.pcKeyboard => Icons.computer,
            InputMode.tvKeyboard => Icons.keyboard,
          },
          label: _mode.shortLabel,
          active: true,
          onTap: _cycleMode,
          onLongPress: _showModeSheet,
        ),
        // 手柄 = 不显示皮肤 chip（没有皮肤），同位置放「连接方式」指示；
        // TV/PC 键盘 + 飞行面板都跟皮肤走（2026-11-16 用户要求：
        // 飞行面板也要能换皮——面板底色/仪表盘/强调色全部由皮肤派生）。
        // 点击 = 主题选择面板；长按 = 基于当前主题编辑配色。
        if (_mode == InputMode.gamepad)
          _connChip(s)
        else
          _chip(
            s,
            icon: Icons.palette_outlined,
            label: _theme.name,
            swatch: _theme.accent,
            onTap: () {
              showThemePicker(context);
            },
            onLongPress: () {
              showThemeEditor(context, base: _theme);
            },
          ),
        _chip(
          s,
          // 图标跟链路走（1.30.0 计划 ③/⑦）：蓝牙档 = 蓝牙图标、
          // WSS 档 = 网桥图标、自动档 = 双链路图标；单链路面板永远是那一种。
          // 2026-11-16 用户反馈：图标+文字已够，前置小圆点去掉。
          icon: _linkIconForPanel(),
          label: device.isEmpty ? '未连接设备' : device,
          tintOverride: connected ? _ok : null,
          // 点主机位 = 就地弹小卡排（2026-11-16 用户要求：不跳整页列表）。
          // 双链路面板弹带三档滑块的混列；单链路面板只列该链路设备。
          onTap: _onHostChipTap,
          // 长按 = 完整「连接主机」页（手动 MAC / 全量列表）。
          onLongPress: _showPairing,
        ),
        // 机型适配入口（2026-11-16 用户要求：TV 顶栏三灯之后一颗按钮，
        // 点开是卡片式面板）。命中档案时 chip 直接显示档案名，没命中显示
        // 「机型适配」；点了能选自动 / 手动指定同品牌。
        if (_mode == InputMode.tvKeyboard)
          _chip(
            s,
            icon: Icons.fact_check,
            label: _profile?.displayName ?? '机型适配',
            tintOverride: _profile != null ? _accent : null,
            onTap: _showProfileCards,
          )
        else if (_profile != null)
          _chip(s, icon: Icons.fact_check, label: _profile!.displayName),
        // CAPS/NUM/SCR 是键盘指示灯：只在 TV/PC 键盘面板显示
        // （2026-11-16 用户反馈：飞行手柄顶栏这排灯不知道是干什么的）。
        if (_mode == InputMode.tvKeyboard || _mode == InputMode.pcKeyboard)
          _ledChip(s, caps, num, scr),
      ],
    );

    final Widget right = Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        // 手柄的四颗设置项照原版并进这一行（原版就是单行：
        // Mode / Edit Layout / 主机 / 震动），面板里不再单开一条设置条。
        // 2026-11-16 用户要求：Mode / 皮肤 / 兼容 / 按键音全部收进面板内的
        // 「⚙ 手柄设置」抽屉，顶栏只留编辑与震动两颗高频按钮。
        if (_mode == InputMode.gamepad) ...<Widget>[
          _chip(
            s,
            icon: Icons.tune,
            label: '设置',
            onTap: _showGamepadSettings,
          ),
          // 2026-11-16 用户要求：进入编辑模式就该有 Reset Defaults，
          // 不用等改过布局（存盘）才出现——编辑中随时可一键复位。
          if (_pad.edit)
            _chip(
              s,
              icon: Icons.refresh,
              label: 'Reset Defaults',
              onTap: _pad.resetLayout,
            ),
          _chip(
            s,
            icon: _pad.edit ? Icons.check : Icons.edit,
            label: _pad.edit ? 'Done' : 'Edit Layout',
            onTap: _pad.toggleEdit,
          ),
          _vibrationChip(s),
        ],
        // 旧主机兼容开关：TV 键盘也要能看见（老电视把报文当成鼠标的兜底）。
        // B1/B2：值是「这台设备」的记忆；B3：`·手动 / ·自动` 区分来源，
        // 用户手动切过的能一眼看出来（自动 = 档案匹配或安全默认）。
        // B4：长按弹面板，可清除本机手动设置回到自动。
        // 键盘模式（TV/PC）：兼容/按键音/音量收进 ⚙ 键盘设置抽屉
        // （2026-11-16 用户要求，照手柄同款收纳；皮肤/三灯/主机位留页面）。
        if (_mode != InputMode.gamepad) ...<Widget>[
          _chip(s, icon: Icons.tune, label: '设置', onTap: _showKeyboardSettings),
          // 音量开关留页面（2026-11-16 用户要求：音量不收）。
          _iconChip(
            s,
            _soundOn ? Icons.volume_up : Icons.volume_off,
            _toggleSound,
            on: _soundOn,
          ),
        ],
      ],
    );

    // 顶栏单行：左 7 颗（默认态）+ 右 3 颗，真机横屏（2412×1080 → 逻辑宽 804dp、
    // 缩放 s = 804/900 ≈ 0.89）扣掉外边距后可用 ~782dp，宽裕但**不是无限的**：
    // 一旦设备名较长、命中机型档案多出那颗 chip、或系统字号放大，就会超过可用宽，
    // 旧写法 `Row(left, Spacer(), right)` 溢出后会直接把右侧 chip 裁掉
    // （装到竖屏视口里那版截图里 Reconnect 被截成 `Recon…`）。
    //
    // 现在改成「内容不足时两组顶到两端（等价于原来的 Spacer）、超宽时可横向滑动」：
    // `SingleChildScrollView(horizontal)` 给子级无限宽 → `Row` 退化为 min 尺寸，
    // 外层 `ConstrainedBox(minWidth)` 再把宽度顶回可用宽，于是 spaceBetween
    // 在正常情况下的表现和 Spacer 完全一致，溢出时侧滑即可看到被遮的 chip。
    return SizedBox(
      height: 30 * s,
      child: LayoutBuilder(
        builder: (BuildContext _, BoxConstraints c) {
          return SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: ConstrainedBox(
              constraints: BoxConstraints(minWidth: c.maxWidth),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: <Widget>[left, SizedBox(width: 12 * s), right],
              ),
            ),
          );
        },
      ),
    );
  }

  /// 连接方式指示（手柄页顶栏，替代被删的皮肤 chip，2026-11-16 用户要求）：
  /// WSS·桥接 = 手柄报文走电脑的 ViGEm 虚拟 Xbox 360；蓝牙 = 直连 HID。
  Widget _connChip(double s) {
    // 2026-11-16 用户定稿：chip 身份跟着**手柄自己的档位**走——
    // WSS 档显示「WSS·已连接/未连接」，蓝牙档显示「蓝牙」（不再永远挂着 WSS）。
    final bool wss = _link == LinkKind.wss;
    final bool up = wss && PadBridge.I.connected;
    final bool btUp = !wss && _state['state'] == 'connected';
    final Color st = wss
        ? (up ? const Color(0xFF4CAF50) : const Color(0xFFFFB74D))
        : (btUp ? const Color(0xFF4CAF50) : const Color(0xFFB8C2CB));
    return _chip(
      s,
      icon: wss ? Icons.cable : Icons.bluetooth,
      label: wss ? (up ? 'WSS·已连接' : 'WSS·未连接') : '蓝牙',
      dot: st,
      tintOverride: st,
      onLongPress: _showDebug,
      // 2026-11-16 用户反馈「这里逻辑有问题」：以前点击只弹一句
      // 「回主页连接电脑」，既不连也不给选择。现在点击 = 就地弹主机卡排
      // （自动/WSS 档里就是 WSS 卡 + 三档滑块，选完立刻连）。
      onTap: _onHostChipTap,
    );
  }

  /// 手柄设置抽屉：把原先挤在顶栏的 Mode / 皮肤 / 兼容 / 按键音 / 震动收进来。
  /// 顶栏由此瘦身（2026-11-16 用户要求：这些全收在一起）。
  void _showGamepadSettings() {
    // 2026-11-16 用户要求：设置面板要**全屏**（半屏抽屉不算）。
    // 用全屏 dialog 承载同一份内容：内容、_drawerSetState 实时刷新都不变，
    // 只是呈现从底部半屏改为铺满整屏。
    showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: '设置',
      barrierColor: Colors.black54,
      transitionDuration: const Duration(milliseconds: 160),
      pageBuilder: (BuildContext ctx, Animation<double> a1,
          Animation<double> a2) {
        return Material(
          color: const Color(0xFF1E242B),
          child: StatefulBuilder(
          builder: (BuildContext ctx, StateSetter setSheet) {
            _drawerSetState = setSheet;
            Widget row(String title, String value, VoidCallback onTap) {
              return ListTile(
                dense: true,
                title: Text(
                  title,
                  style: const TextStyle(
                    color: Color(0xFFE7EBEF),
                    fontSize: 14,
                  ),
                ),
                trailing: Text(
                  value,
                  style: TextStyle(color: _accent, fontSize: 13),
                ),
                onTap: () {
                  onTap();
                  setSheet(() {});
                  setState(() {});
                },
              );
            }

            return SafeArea(
              // 内容可滚动（2026-11-16：加链路三档后「布局复位」行会被挤出屏）。
              child: SingleChildScrollView(
                child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 8, 0),
                    child: Row(
                      children: <Widget>[
                        const Text(
                          '手柄设置',
                          style: TextStyle(
                            color: Color(0xFFE7EBEF),
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const Spacer(),
                        IconButton(
                          icon: const Icon(Icons.close,
                              size: 18, color: Color(0xFF9AA4AD)),
                          onPressed: () {
                            _drawerSetState = null;
                            Navigator.of(ctx).pop();
                          }
                        ),
                      ],
                    ),
                  ),
                  row('D-pad 输出档位', _dpadMode.label, () {
                    final GamepadDpadMode next = _dpadMode.next();
                    _dpadMode = next;
                    // 记进当前设备的记忆（B2 的 dpad 字段），换设备不互相覆盖。
                    _persistDpadMode(next);
                  }),
                  row('手柄皮肤', _pad.consoleName, _pad.cycleConsole),
                  // 手柄形态预设（1.30.0-③）：只换键位映射与轴分配，
                  // Report 4 结构不变。桥接模式下 PC 端按形态路由轴位。
                  ListTile(
                    dense: true,
                    title: const Text(
                      '手柄形态',
                      style: TextStyle(color: Color(0xFFE7EBEF), fontSize: 14),
                    ),
                    subtitle: Text(
                      _pad.form.desc,
                      style: const TextStyle(
                          color: Color(0xFF6F7A83), fontSize: 11),
                    ),
                    trailing: Text(
                      _pad.form.label,
                      style: TextStyle(color: _accent, fontSize: 13),
                    ),
                    onTap: () => _pad.setForm(_pad.form.next),
                  ),
                  // 连接链路两档（2026-11-16 定稿：没有「自动」；手柄默认 WSS）。
                  _linkTile('连接链路', '蓝牙=手柄走 HID 直连 · WSS=经电脑桥接虚拟手柄'),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                    child: TriSwitch(
                      labels: const <String>['蓝牙', 'WSS'],
                      index: _link.index,
                      onIndexChanged: _onLinkPicked,
                    ),
                  ),
                  // 主机兼容 / 机型适配档案都是 TV 宿主专属（2026-11-16 用户
                  // 定稿：PC 与飞行面板没有可导入的 TV 档案，不摆这两行）。
                  if (_mode == InputMode.tvKeyboard) _legacyModeBlock(),
                  // 2026-11-25 用户定稿：PC 键盘只有 WSS 模式，固定说明、不摆蓝牙档。
                  if (_mode == InputMode.pcKeyboard)
                    _linkTile('连接链路', 'WSS 桥接（固定）· 数据经电脑端桥接'),
                  row(
                    '按键音',
                    '${KeySound.packLabel}${_soundOn ? '' : ' · 关'}',
                    _cycleSoundPack,
                  ),
                  row('震动', _pad.vibration ? '开' : '关', _pad.toggleVibration),
                  // 配对面板收进设置抽屉（2026-11-16 用户要求）
                  ListTile(
                    dense: true,
                    title: const Text(
                      '配对 / 连接主机',
                      style: TextStyle(color: Color(0xFFE7EBEF), fontSize: 14),
                    ),
                    trailing: Icon(Icons.chevron_right,
                        size: 18, color: _accent),
                    onTap: () {
                      Navigator.of(ctx).pop();
                      _showPairing();
                    },
                  ),
                  if (_pad.edit)
                    row('布局', _pad.modified ? '已修改 · 点此重置' : '默认', () {
                      if (_pad.modified) _pad.resetLayout();
                    }),
                  const SizedBox(height: 8),
                ],
              ),
              ),
            );
          },
        ),
        );
      },
    );
  }

  /// 素色图标 chip（音量开关等常驻页面的小开关用）。
  Widget _iconChip(
    double s,
    IconData icon,
    VoidCallback onTap, {
    bool on = true,
  }) {
    return Padding(
      padding: EdgeInsets.only(right: 6 * s),
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          width: 30 * s,
          height: 30 * s,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: _chipBg,
            shape: BoxShape.circle,
          ),
          child: Icon(
            icon,
            size: 15 * s,
            color: on ? Colors.white : Colors.white.withValues(alpha: 0.35),
          ),
        ),
      ),
    );
  }

  /// 键盘设置抽屉（TV/PC 键盘同款，2026-11-16 用户要求）：
  /// 主机兼容 / 蓝牙机型适配 / 按键音 / 音量——照手柄 ⚙ 抽屉的收纳方式。
  void _showKeyboardSettings() {
    // 2026-11-16 用户要求：设置面板要**全屏**（半屏抽屉不算）。
    // 用全屏 dialog 承载同一份内容：内容、_drawerSetState 实时刷新都不变，
    // 只是呈现从底部半屏改为铺满整屏。
    showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: '设置',
      barrierColor: Colors.black54,
      transitionDuration: const Duration(milliseconds: 160),
      pageBuilder: (BuildContext ctx, Animation<double> a1,
          Animation<double> a2) {
        return Material(
          color: const Color(0xFF1E242B),
          child: StatefulBuilder(
          builder: (BuildContext ctx, StateSetter setSheet) {
            _drawerSetState = setSheet;
            Widget row(String title, String value, VoidCallback onTap) {
              return ListTile(
                dense: true,
                title: Text(
                  title,
                  style: const TextStyle(
                    color: Color(0xFFE7EBEF),
                    fontSize: 14,
                  ),
                ),
                trailing: Text(
                  value,
                  style: TextStyle(color: _accent, fontSize: 13),
                ),
                onTap: () {
                  onTap();
                  setSheet(() {});
                  setState(() {});
                },
              );
            }

            return SafeArea(
              // 抽屉行数增长后小屏会纵向溢出 → 内容可滚动
              // （2026-11-16 加机型适配导入行时踩到 7.8px overflow）。
              child: SingleChildScrollView(
                child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 8, 0),
                    child: Row(
                      children: <Widget>[
                        Text(
                          '键盘设置 · ${_mode == InputMode.pcKeyboard ? "PC" : "TV"}',
                          style: const TextStyle(
                            color: Color(0xFFE7EBEF),
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const Spacer(),
                        IconButton(
                          icon: const Icon(Icons.close,
                              size: 18, color: Color(0xFF9AA4AD)),
                          onPressed: () {
                            _drawerSetState = null;
                            Navigator.of(ctx).pop();
                          }
                        ),
                      ],
                    ),
                  ),
                  // 主机兼容是蓝牙 HID 的兼容开关（老电视把报文改成 2 字节），
                  // PC 键盘固定 WSS 时毫无意义 —— 只在 TV 键盘设置里显示。
                  if (_mode == InputMode.tvKeyboard) _legacyModeBlock(),
                  if (_mode == InputMode.tvKeyboard)
                  ListTile(
                    dense: true,
                    title: const Text(
                      '机型适配档案（导入 / 管理）',
                      style: TextStyle(color: Color(0xFFE7EBEF), fontSize: 14),
                    ),
                    // 设置页的导入区整体搬到这里（2026-11-16 用户要求）：
                    // 探针生成的 .md（华为/坚果同款三码合一）从这里导入。
                    subtitle: const Text(
                      '导入 .md 档案（YAML 头部 + 证据正文），连宿主按别名自动套用',
                      style: TextStyle(
                          color: Color(0xFF6F7A83), fontSize: 11),
                    ),
                    trailing: Icon(Icons.chevron_right,
                        size: 18, color: _accent),
                    onTap: () {
                      Navigator.of(ctx).pop();
                      _showProfileCards();
                    },
                  ),
                  row(
                    '按键音',
                    '${KeySound.packLabel}${_soundOn ? '' : ' · 关'}',
                    _cycleSoundPack,
                  ),
                  const SizedBox(height: 8),
                ],
              ),
              ),
            );
          },
        ),
        );
      },
    );
  }

  /// 震动开关：照原版做成素色方块（开＝白图标，关＝半透明图标加斜杠），
  /// 不用 _iconChip 的橙色描边，那颗描边是应用自己的「选中态」语义。
  Widget _vibrationChip(double s) {
    final bool on = _pad.vibration;
    return Padding(
      padding: EdgeInsets.only(right: 6 * s),
      child: GestureDetector(
        onTap: _pad.toggleVibration,
        child: Container(
          width: 34 * s,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: _chipBg,
            borderRadius: BorderRadius.circular(8 * s),
          ),
          child: Stack(
            alignment: Alignment.center,
            children: <Widget>[
              Icon(
                Icons.vibration,
                size: 15 * s,
                color: _ink.withValues(alpha: on ? 1 : 0.35),
              ),
              if (!on)
                Transform.rotate(
                  angle: 0.7854,
                  child: Container(
                    width: 18 * s,
                    height: 1.4 * s,
                    color: _ink.withValues(alpha: 0.75),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _chip(
    double s, {
    IconData? icon,
    String? label,
    Color? dot,
    Color? swatch,
    bool active = false,
    VoidCallback? onTap,
    VoidCallback? onLongPress,
    Color? tintOverride,
  }) {
    // tintOverride：整字+图标全改色（WSS 连接状态三态用，2026-11-16 用户要求）
    final Color tint = tintOverride ?? (active ? _accent : _ink);
    return Padding(
      padding: EdgeInsets.only(right: 6 * s),
      child: GestureDetector(
        onTap: onTap,
        onLongPress: onLongPress,
        child: Container(
          padding: EdgeInsets.symmetric(horizontal: 9 * s),
          decoration: BoxDecoration(
            color: _chipBg,
            borderRadius: BorderRadius.circular(8 * s),
            border: Border.all(
              color: active ? _accent : Colors.transparent,
              width: 0.8,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              if (dot != null) ...<Widget>[
                Container(
                  width: 6 * s,
                  height: 6 * s,
                  decoration: BoxDecoration(color: dot, shape: BoxShape.circle),
                ),
                SizedBox(width: 5 * s),
              ],
              if (swatch != null) ...<Widget>[
                Container(
                  width: 10 * s,
                  height: 10 * s,
                  decoration: BoxDecoration(
                    color: swatch,
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: _ink.withValues(alpha: 0.65),
                      width: 1,
                    ),
                  ),
                ),
                SizedBox(width: 5 * s),
              ],
              if (icon != null) ...<Widget>[
                Icon(icon, size: 13 * s, color: tint),
                if (label != null) SizedBox(width: 4 * s),
              ],
              if (label != null)
                Text(
                  label,
                  maxLines: 1,
                  style: TextStyle(
                    color: tint,
                    fontSize: 10.5 * s,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.2,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _ledChip(double s, bool caps, bool num, bool scr) {
    // 三态：
    //   主机确认亮 → 实心 `_ledOn` + 满色文字
    //   pending（点了、主机还没回）→ 同色 45% 透明度 + 80% 文字
    //   灭 → 20% 白（原来的灰）
    // 选半透明而不是虚线：6dp 的圆点上虚线根本看不出来，而半透明不新增颜色常量、
    // 不改 chip 尺寸（任何主题下都成立），配上文字透明度形成三档层次。
    Widget led(bool on, String name, int code) {
      final bool pending = _pendingLocks.contains(code);
      final bool lit = on && !pending;
      final Color dot = lit
          ? _ledOn
          : (pending ? _ledOn.withValues(alpha: 0.45) : const Color(0x33FFFFFF));
      final Color labelColor = lit
          ? _ink
          : (pending
              ? _ink.withValues(alpha: 0.8)
              : const Color(0x66FFFFFF));
      return GestureDetector(
        onTap: () => _tapLock(code),
        behavior: HitTestBehavior.opaque,
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: 4 * s),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Container(
                width: 6 * s,
                height: 6 * s,
                decoration: BoxDecoration(color: dot, shape: BoxShape.circle),
              ),
              SizedBox(width: 3 * s),
              Text(
                name,
                style: TextStyle(
                  color: labelColor,
                  fontSize: 9 * s,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Padding(
      padding: EdgeInsets.only(right: 6 * s),
      child: Container(
        padding: EdgeInsets.symmetric(horizontal: 5 * s),
        decoration: BoxDecoration(
          color: _chipBg,
          borderRadius: BorderRadius.circular(8 * s),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            led(caps, 'CAPS', _kLockCaps),
            led(num, 'NUM', _kLockNum),
            led(scr, 'SCR', _kLockScroll),
          ],
        ),
      ),
    );
  }

  /// 主机 LED 回传是唯一权威：caps/num/scroll 只要变了就说明主机认了这次翻转，
  /// 把对应 pending 清掉（灯从「半透明」变「实心」或直接熄）。必须在 `_state`
  /// 被覆盖**之前**调用 —— 它要用旧值做比较。
  void _confirmLocksFromHost(Map<String, dynamic> next) {
    // 只有灯值真的变了才清 pending；主机连续推相同的 false 不能动本地灯，
    // 也不能把「点了等回」的 pending 当成已确认。
    void settle(int code, bool before, bool after) {
      if (before == after) return;
      if (_pendingLocks.remove(code)) {
        _pendingLockTimers.remove(code)?.cancel();
      }
    }

    settle(_kLockCaps, _state['caps'] == true, next['caps'] == true);
    settle(_kLockNum, _state['num'] == true, next['num'] == true);
    settle(_kLockScroll, _state['scroll'] == true, next['scroll'] == true);
  }

  /// 乐观翻转：先记 pending（灯立刻变半透明）+ 挂 500ms 超时兜底，
  /// 超时说明主机没认（或压根没连），撤掉 pending 让灯回到主机状态。
  void _markLockPending(int code) {
    _pendingLockTimers.remove(code)?.cancel();
    setState(() => _pendingLocks.add(code));
    _pendingLockTimers[code] = Timer(_kLockConfirmTimeout, () {
      if (!mounted) return;
      setState(() {
        _pendingLocks.remove(code);
        _pendingLockTimers.remove(code);
      });
    });
  }

  /// 顶栏 LED 不是只用来看的：点一下真的把锁键发过去（和 Bluke 一致）。
  ///
  /// 发送序列不变（按下键码 → 40ms → 只带修饰键的空报文）。区别是发送前后
  /// 多了本地乐观翻转：未连接时 `quiet: true`，只在本地翻灯、不弹
  /// 「报文未送出：还没连上主机」这类报错（点了没反应比弹错更像正常行为）。
  Future<void> _tapLock(int code) async {
    KeySound.tap();
    final String? stateKey = lockStateKeyOf(code);
    if (stateKey == null) return;
    if (_wssOnly) {
      // PC/飞行走 WSS：本地灯是唯一依据，先翻灯再发键。
      final bool before = switch (stateKey) {
        'caps' => _localCaps ?? _state['caps'] == true,
        'num' => _localNum ?? _state['num'] == true,
        _ => _localScroll ?? _state['scroll'] == true,
      };
      setState(() {
        switch (stateKey) {
          case 'caps':
            _localCaps = !before;
          case 'num':
            _localNum = !before;
          default:
            _localScroll = !before;
        }
      });
      final String? name = pcKeyNameOfLockCode(code);
      if (name == null) return;
      final bool ok = PadBridge.I.sendKey(name, const <String>[]);
      if (!ok && mounted) {
        _sendToast('MoVo PC 未连接：先在电脑上启动 MoVo PC');
      }
      return;
    }
    // TV/手柄走蓝牙 HID：只做 pending 半亮反馈；主机 LED 回传才是权威，
    // 超时未回自动回落（不写本地字段，两套状态不共用）。
    _markLockPending(code);
    await _send(
      kReportKeyboard,
      keyboardReport(keys: <int>[code]),
      quiet: true,
    );
    await Future<void>.delayed(const Duration(milliseconds: 40));
    await _send(
      kReportKeyboard,
      keyboardReport(modifier: _modifier),
      quiet: true,
    );
  }

  Widget _buildMessage(double s) => Padding(
    padding: EdgeInsets.only(top: 4 * s),
    child: Align(
      alignment: Alignment.centerLeft,
      child: Text(
        _message,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: _accent, fontSize: 10.5 * s),
      ),
    ),
  );

  void _toast(String text) {
    final ScaffoldMessengerState m = ScaffoldMessenger.of(context);
    m.hideCurrentSnackBar();
    m.showSnackBar(
      SnackBar(
        // 深色胶囊，不用默认白底横条：白条横跨整块面板，挡键帽又跳眼。
        content: Text(
          text,
          style: TextStyle(fontSize: 12, color: _ink),
        ),
        backgroundColor: const Color(0xF21B2229),
        elevation: 0,
        width: 360,
        duration: const Duration(milliseconds: 1400),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  /// 四模式循环。界面没做的模式只提示、不切走 —— 宁可让用户看到边界，
  /// 也不要给一个「切过去什么都不动」的空壳。
  void _cycleMode() {
    final int i = InputMode.values.indexOf(_mode);
    final InputMode next = InputMode.values[(i + 1) % InputMode.values.length];
    if (!next.uiReady) {
      _toast('${next.description}：下一版');
      return;
    }
    _applyMode(next);
    if (!next.hidReady) {
      _toast('${next.description}：界面可用，HID 报文待接');
    }
  }

  /// 切模式并同步「TV / PC 键盘分离」的布局绑定（2026-11-16 用户要求）：
  /// 电视键盘 → TV 板（遥控键位）；PC 键盘 → PC 75%（真 F 行 + 导航列 + Win）。
  /// 手柄 / 摇杆模式不动键盘布局，切回键盘时按模式恢复。
  void _applyMode(InputMode next) {
    setState(() {
      _mode = next;
      // 锁灯两套数据源隔离：切模式必须清掉 PC 的本地锁灯，否则 PC 的亮态
      // 会被 TV 继承（用户反馈「改 PC 又把 TV 带歪」）。null = 从 _state 起步。
      _localCaps = null;
      _localNum = null;
      _localScroll = null;
      // TV 的 pending 也不能跨模式残留，否则 PC 页会短暂半亮。
      for (final Timer t in _pendingLockTimers.values) {
        t.cancel();
      }
      _pendingLockTimers.clear();
      _pendingLocks.clear();
      if (next == InputMode.tvKeyboard) _layout = kLayoutFull;
      if (next == InputMode.pcKeyboard) {
        _layout = kLayoutPc75;
        // PC 面板触控板默认指针（2026-11-16 用户要求；TV 不动）。
        _padPointer = true;
      }
    });
  }

  void _showModeSheet() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF1B2229),
      builder:
          (BuildContext ctx) => SafeArea(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                for (final InputMode m in InputMode.values)
                  ListTile(
                    dense: true,
                    leading: Icon(
                      m == InputMode.gamepad
                          ? Icons.sports_esports
                          : m == InputMode.flightStick
                          ? Icons.flight
                          : m == InputMode.pcKeyboard
                          ? Icons.computer
                          : Icons.keyboard,
                      size: 18,
                      color: m.uiReady ? _accent : const Color(0xFF6F7A83),
                    ),
                    title: Text(
                      m.description,
                      style: TextStyle(
                        fontSize: 13,
                        color:
                            m.uiReady ? Colors.white : const Color(0xFF6F7A83),
                      ),
                    ),
                    subtitle:
                        m.hidReady
                            ? null
                            : Text(
                              m.uiReady ? '界面可用 · HID 报文待接' : '下一版',
                              style: const TextStyle(
                                fontSize: 11,
                                color: Color(0xFF59646D),
                              ),
                            ),
                    trailing:
                        m == _mode
                            ? Icon(Icons.check, size: 16, color: _accent)
                            : null,
                    onTap: () {
                      Navigator.of(ctx).pop();
                      if (!m.uiReady) {
                        _toast('${m.description}：下一版');
                        return;
                      }
                      _applyMode(m);
                    },
                  ),
                const Divider(height: 1, color: Color(0xFF2A333B)),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                  child: Row(
                    children: <Widget>[
                      const Text(
                        '键盘版式',
                        style: TextStyle(
                          fontSize: 12,
                          color: Color(0xFF8B959D),
                        ),
                      ),
                      const SizedBox(width: 14),
                      for (final KeyLayout l in kKeyLayouts)
                        Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: GestureDetector(
                            onTap: () {
                              Navigator.of(ctx).pop();
                              setState(() => _layout = l);
                              _toast(l.description);
                            },
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 7,
                              ),
                              decoration: BoxDecoration(
                                color:
                                    l.id == _layout.id
                                        ? _accent.withValues(alpha: 0.18)
                                        : const Color(0xFF232B33),
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(
                                  color:
                                      l.id == _layout.id
                                          ? _accent
                                          : Colors.transparent,
                                  width: 0.8,
                                ),
                              ),
                              child: Text(
                                l.label,
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color:
                                      l.id == _layout.id
                                          ? _accent
                                          : const Color(0xFFB7C0C7),
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
    );
  }

  /// 清除当前设备的手动设置。
  ///
  /// 原生侧删条目 + 把内存里的 legacy 复位成 Std 并 emit；这里再按档案重新
  /// 匹配一次，「有档案回档案值 / 没档案回 Std」这条语义才算闭环。
  Future<void> _clearCurrentOverride() async {
    final String address = _currentAddress;
    if (address.isEmpty) {
      _toast('未连接主机：没有可清除的设备记忆');
      return;
    }
    bool ok = false;
    try {
      ok = await _hid.clearOverride(address);
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _override = null;
      _legacyHost = false;
      _legacySource = HostOverride.kSourceAuto;
    });
    _toast(ok ? '已清除本机设置，恢复自动' : '这台设备本来就没有手动设置');
    _profileCheckedFor = '';
    await _maybeApplyProfile(_state['device']?.toString() ?? '');
  }

  void _toggleSound() {
    setState(() {
      KeySound.enabled = !KeySound.enabled;
      _soundOn = KeySound.enabled;
    });
    if (KeySound.enabled) KeySound.tap();
  }

  void _cycleSoundPack() {
    final int i = KeySound.packs.indexOf(KeySound.pack);
    KeySound.pack = KeySound.packs[(i + 1) % KeySound.packs.length];
    setState(() => _soundOn = KeySound.enabled);
    KeySound.tap();
    _toast('按键音：${KeySound.packLabel}');
  }

  Future<void> _reconnect() async {
    final String addr =
        _lastAddress.isNotEmpty
            ? _lastAddress
            : (_devices.isNotEmpty ? (_devices.first['address'] ?? '') : '');
    if (addr.isEmpty) {
      _showPairing();
      return;
    }
    // Reconnect 走原生 reconnect：未注册时先重注册再连（注册掉线后裸 connect
    // 必然 ok=false，老行为是无效按钮，用户只能 force-stop）。
    final bool ok = await _hid.reconnect(addr);
    if (ok) {
      // ok=true 只是请求被接受：4s 没真连上由单例记失败（Windows 类宿主
      // 不认设备端重连时的「电视没响应？」入口就靠这个点亮）。
      _hid.noteConnectAttempt(addr);
    } else {
      _hid.noteConnectFailure(addr);
    }
    await _loadDevices();
  }

  // ---------------- 左侧竖排按钮 ----------------

  Widget _buildRail(double s) {
    return SizedBox(
      width: 38 * s,
      child: Center(
        child: GestureDetector(
          onTap: () => setState(() => _padOpen = !_padOpen),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 150),
            width: 32 * s,
            height: 150 * s,
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: <Color>[_case, _app],
              ),
              borderRadius: BorderRadius.circular(15 * s),
              border: Border.all(
                color: _padOpen ? _accent : const Color(0x33FFFFFF),
                width: 1.2,
              ),
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: <Widget>[
                Container(
                  width: 8 * s,
                  height: 8 * s,
                  decoration: BoxDecoration(
                    color: _padOpen ? _accent : const Color(0xFF59646D),
                    shape: BoxShape.circle,
                  ),
                ),
                SizedBox(height: 10 * s),
                RotatedBox(
                  quarterTurns: 1,
                  child: Text(
                    _padOpen ? '收起' : '触控板',
                    style: TextStyle(
                      color: const Color(0xFFE5EAEE),
                      fontSize: 12 * s,
                      letterSpacing: 3,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ---------------- 键盘 ----------------

  Widget _buildBoard() {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints c) {
        const double platePad = 9;
        // 板内「虚拟边距」：键帽有 0.8 描边、max(4, u*0.16) 圆角和两层
        // y=3/5、blur=6 的阴影。原来右列 / 底行的键帽右(下)边缘距 Stack
        // 边界只有 ~1px，Stack 默认 Clip.hardEdge 会把描边、圆角与阴影裁掉，
        // 真机放大后就是「右边框缺失、右侧圆角被切平」「底行少边」。
        // 四周各留 edgeUnits/2 = 0.08u（约 3px）虚拟边距，键位整体内移；
        // 键位坐标空间仍是 16u × 7.25u（kRowGap=0.25 不变），只多 0.16u 边距。
        const double edgeUnits = kBoardEdgeUnits;
        final double usableW = c.maxWidth - platePad * 2;
        final double usableH = c.maxHeight - platePad * 2;
        // 用键位实际包围盒兜底：_layout.cols/rows 若算错（右列/底行漏算），
        // 就会出现「右侧一列或最底一行被裁掉」。坐标模型已把行间隔编进 y
        // （每行 +0.25 单位，见 key_layouts.dart 的 kRowGap），包围盒自然含总高。
        double spanX = 0;
        double spanY = 0;
        for (final KeyDef k in _layout.keys) {
          if (k.x + k.w > spanX) spanX = k.x + k.w;
          if (k.y + k.h > spanY) spanY = k.y + k.h;
        }
        final double cols = math.max(spanX, _layout.cols);
        final double rows = math.max(spanY, _layout.rows);
        // 留 1.5% 余量（宽度受限时板宽紧贴可用宽会像被切）+ 四周虚拟边距。
        final double u = math.min(
              usableW / (cols + edgeUnits),
              usableH / (rows + edgeUnits),
            ) *
            0.985;
        final double boardW = u * (cols + edgeUnits) + platePad * 2;
        final double boardH = u * (rows + edgeUnits) + platePad * 2;
        final double gap = math.max(2.0, u * 0.055);
        // 右列 / 底行距 Stack 边界的实际余量 = 半格边距 + 半个 gap。
        final double edgePx = edgeUnits / 2 * u;
        final double marginPx = edgePx + gap / 2;
        debugPrint(
          'MoVoBoard box=${c.maxWidth.toStringAsFixed(1)}x${c.maxHeight.toStringAsFixed(1)} '
          'span=${spanX.toStringAsFixed(2)}x${spanY.toStringAsFixed(2)} '
          'cols=$cols rows=$rows u=${u.toStringAsFixed(2)} '
          'board=${boardW.toStringAsFixed(1)}x${boardH.toStringAsFixed(1)} '
          'edgeUnits=$edgeUnits edgePx=${edgePx.toStringAsFixed(2)} '
          'margin=${marginPx.toStringAsFixed(2)} gap=${gap.toStringAsFixed(2)}',
        );
        // 双重保险：外框严格不超过可用约束，FittedBox 只负责在内部等比缩放。
        // 之前直接把 FittedBox 放在 Center 里，某些约束下板子会画到父级外面去
        // （右列「桌面/语音/静音/播放」被屏幕边缘切掉 1/4 键宽）。
        return Center(
          child: SizedBox(
            width: math.min(boardW, c.maxWidth),
            height: math.min(boardH, c.maxHeight),
            child: FittedBox(
              fit: BoxFit.contain,
              alignment: Alignment.center,
              child: SizedBox(
                width: boardW,
                height: boardH,
                child: Container(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: <Color>[_plateTop, _plateBottom],
                    ),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: _plateEdge, width: 1),
                    boxShadow: <BoxShadow>[
                      BoxShadow(
                        color: _plateShadow,
                        offset: const Offset(0, 8),
                        blurRadius: 18,
                      ),
                    ],
                  ),
                  padding: const EdgeInsets.all(platePad),
                  child: Stack(
                    // 允许键帽阴影画进 padding 区（9px）而不被硬裁；配合上面的
                    // edgeUnits 虚拟边距，右列 / 底行的描边与圆角都完整。
                    clipBehavior: Clip.none,
                    children: <Widget>[
                      for (final KeyDef k in _layout.keys)
                        Positioned(
                          left: (k.x + edgeUnits / 2) * u + gap / 2,
                          top: (k.y + edgeUnits / 2) * u + gap / 2,
                          width: k.w * u - gap,
                          height: k.h * u - gap,
                          child: _keycap(k, u, gap: gap),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  /// 画一颗键帽。[gap] 是键位间距——键帽实际宽度是 `k.w * u - gap`
  /// （见 `_buildBoard` 里的 `Positioned`），字号必须按这个真实宽度算，
  /// 按槽位宽 `k.w * u` 算会偏大一档，长文案就会溢出成省略号。
  Widget _keycap(KeyDef k, double u, {double gap = 0}) {
    final bool pressed = identical(k, _pressedKey);
    final bool sticky = k.modifier != null && _sticky.contains(k.modifier);
    final bool caps = _state['caps'] == true;
    final bool shift =
        _sticky.contains(kModLShift) || _sticky.contains(kModRShift);

    Color top = _capTop;
    Color bottom = _capBottom;
    Color ink = _capInk;
    Color sub = _capSub;
    double lift = 1.0;
    if (k.visual == KeyVisual.fn) {
      top = _fnTop;
      bottom = _fnBottom;
      ink = _fnInk;
      sub = _fnSub;
    } else if (k.visual == KeyVisual.accent) {
      top = _acTop;
      bottom = _acBottom;
      ink = _acInk;
      sub = _acSub;
      lift = 1.03;
    }
    if (sticky || (k.local && _padOpen)) {
      top = _stickyTop;
      bottom = _stickyBottom;
      ink = _stickyInk;
    }

    // N2：宿主能力表里候选全空的界面键 → 置灰（不静默发无效码）。
    // 键位照常显示、字迹降到 35% 不透明度，用户能看出「这颗键在这台主机上没路走」。
    final bool navUnavailable =
        k.navRole != null && _capability.actionFor(k.navRole!) == null;
    if (navUnavailable) {
      ink = ink.withValues(alpha: 0.35);
      sub = sub.withValues(alpha: 0.35);
    }

    // 字母键大小写：带 F 行版按设计稿恒为大写（像实体键帽印字），
    // 无 F 行版跟随 Shift / Caps 实时变化。
    String legend = k.label;
    final bool isLetter =
        k.label.length == 1 && RegExp('[a-zA-Z]').hasMatch(k.label);
    if (isLetter) {
      final bool upper = _layout.id == 'full' || caps || shift;
      legend = upper ? k.label.toUpperCase() : k.label.toLowerCase();
    }

    final String? fnLegend = _fnLatch ? fnLegendOf(k.label) : null;
    final bool capsGlow = k.label == 'Caps Lock' && caps;
    // 键帽实际宽度（`_buildBoard` 的 Positioned 就是 `k.w*u - gap`）。
    final double capW = math.max(1.0, k.w * u - gap);
    // 文案与字号统一由 key_layouts 决定：Fn 图例装不下 / 小到看不清就退回键名，
    // 保证任何情况下键帽都不空白（老 Bug 见 resolveKeycapLegend 的注释）。
    final KeycapLegend cap = resolveKeycapLegend(
      label: legend,
      fnLegend: fnLegend,
      u: u,
      keyW: capW,
    );
    legend = cap.text;
    final double fontSize = cap.fontSize;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (TapDownDetails d) {
        debugPrint(
          'MoVoKey tap=${k.label} code=${k.action?.code} '
          'g=${d.globalPosition.dx.toStringAsFixed(0)},${d.globalPosition.dy.toStringAsFixed(0)} '
          'l=${d.localPosition.dx.toStringAsFixed(0)},${d.localPosition.dy.toStringAsFixed(0)}',
        );
        _onKeyDown(k);
      },
      onTapUp: (_) => _onKeyUp(k),
      onTapCancel: () => _onKeyUp(k),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 70),
        transform: Matrix4.translationValues(0, pressed ? 2.5 : 0, 0),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: <Color>[top, bottom],
          ),
          borderRadius: BorderRadius.circular(math.max(4.0, u * 0.16)),
          border: Border.all(
            color: capsGlow ? _accent : _capEdge,
            width: capsGlow ? 1.4 : 0.8,
          ),
          boxShadow:
              pressed
                  ? const <BoxShadow>[]
                  : <BoxShadow>[
                    BoxShadow(
                      color: _capShadow,
                      offset: Offset(0, 3 * lift),
                      blurRadius: 0,
                    ),
                    BoxShadow(
                      color: _capShadowSoft,
                      offset: Offset(0, 5 * lift),
                      blurRadius: 6,
                    ),
                  ],
        ),
        alignment: Alignment.center,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: <Widget>[
            if (k.sub.isNotEmpty && fnLegend == null)
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  k.sub,
                  maxLines: 1,
                  softWrap: false,
                  style: TextStyle(
                    color: sub,
                    fontSize: math.max(7.0, fontSize * 0.62),
                    height: 1,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            if (legend.isNotEmpty)
              Padding(
                padding: EdgeInsets.only(top: k.sub.isEmpty ? 0 : 2),
                // 算出的字号只当上限，FittedBox 兜底：任何 4–6 字符键名
                // （Home/PgUp/Delete/PrtSc…）都不会再被 ellipsis 裁掉。
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    legend,
                    maxLines: 1,
                    softWrap: false,
                    style: TextStyle(
                      color: ink,
                      // 不再有 max(8.0, …) 硬下限：字号已经按「装得下」算好，
                      // 再抬下限就会把整串文案挤成省略号（老 Bug：Fn 层整排空白）。
                      fontSize: fontSize,
                      height: 1,
                      fontWeight:
                          k.visual == KeyVisual.accent
                              ? FontWeight.w700
                              : FontWeight.w600,
                      letterSpacing: 0.1,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  // ---------------- 触控板 ----------------

  /// 触控板弹出面板（原型 `键盘1/2` 的 `.padpanel`）：
  /// 铺满整个键盘区，标题 + 状态 + 「返回键盘」在顶部，三键条在其下，
  /// 剩下全部留给触控面——之前只给 46% 宽的一条，滑动行程太短，指针根本走不动。
  Widget _buildPadPanel(double s) {
    return Container(
      padding: EdgeInsets.fromLTRB(12 * s, 10 * s, 12 * s, 8 * s),
      decoration: BoxDecoration(
        color: _page,
        borderRadius: BorderRadius.circular(12 * s),
        border: Border.all(color: const Color(0x33FFFFFF)),
        boxShadow: const <BoxShadow>[
          BoxShadow(
            color: Color(0xB3000000),
            offset: Offset(0, 10),
            blurRadius: 26,
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    '触控板',
                    style: TextStyle(
                      color: const Color(0xFFE8ECEF),
                      fontSize: 15 * s,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  SizedBox(height: 2 * s),
                  Text(
                    _padPointer
                        ? '单指滑 = 指针 · 轻点 = 左键'
                        : '滑动 = 方向键 · 三键 = 确认 / 主页 / 返回',
                    style: TextStyle(
                      color: const Color(0xFF828D97),
                      fontSize: 10 * s,
                    ),
                  ),
                ],
              ),
              const Spacer(),
              _padModeSwitch(s),
              SizedBox(width: 8 * s),
              GestureDetector(
                onTap: () => setState(() => _padOpen = false),
                child: Container(
                  height: 30 * s,
                  padding: EdgeInsets.symmetric(horizontal: 12 * s),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: const Color(0xFF243039),
                    borderRadius: BorderRadius.circular(15 * s),
                    border: Border.all(color: const Color(0x1FFFFFFF)),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text(
                        '×',
                        style: TextStyle(
                          color: const Color(0xFFDFE4E8),
                          fontSize: 13 * s,
                        ),
                      ),
                      SizedBox(width: 6 * s),
                      Text(
                        '返回键盘',
                        style: TextStyle(
                          color: const Color(0xFFDFE4E8),
                          fontSize: 11 * s,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          SizedBox(height: 8 * s),
          SizedBox(
            height: 34 * s,
            child: Row(
              children: <Widget>[
                _padButton('左键', kMouseLeft, 'ok', s),
                SizedBox(width: 6 * s),
                _padButton('中键', kMouseMiddle, 'home', s),
                SizedBox(width: 6 * s),
                _padButton('右键', kMouseRight, 'back', s),
              ],
            ),
          ),
          SizedBox(height: 8 * s),
          Expanded(child: _buildSurface(s)),
        ],
      ),
    );
  }

  /// 触控板模式开关（顶栏右侧）：带标签的 Switch，风格跟 _chipBg 深色胶囊。
  /// 开 = 指针（Report 3 真指针，与进入页面时的默认一致）；关 = 方向键降级。
  Widget _padModeSwitch(double s) {
    return Container(
      padding: EdgeInsets.symmetric(horizontal: 10 * s, vertical: 3 * s),
      decoration: BoxDecoration(
        color: _chipBg,
        borderRadius: BorderRadius.circular(15 * s),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Text(
            '方向键',
            style: TextStyle(
              color: _padPointer
                  ? const Color(0xFF9AA4AD)
                  : _accent,
              fontSize: 10 * s,
              fontWeight: FontWeight.w600,
            ),
          ),
          SizedBox(width: 6 * s),
          SizedBox(
            height: 20 * s,
            width: 40 * s,
            child: Transform.scale(
              scale: 0.62,
              child: Switch(
                value: _padPointer,
                onChanged: (bool v) => setState(() {
                  _padPointer = v;
                  // 切回指针模式时把荧光点放回中心，免得它停在上次边缘位置
                  // 让人以为没动。
                  if (v) _cursorPosNotifier.value = const Offset(0.5, 0.5);
                }),
                activeColor: _accent,
                activeTrackColor: _accent,
                inactiveThumbColor: const Color(0xFF9AA4AD),
                inactiveTrackColor: const Color(0xFF3A454F),
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
            ),
          ),
          SizedBox(width: 6 * s),
          Text(
            '指针',
            style: TextStyle(
              color: _padPointer
                  ? _accent
                  : const Color(0xFF9AA4AD),
              fontSize: 10 * s,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }

  /// 触控板上方三个按键（左 / 中 / 右）。
  ///
  /// **指针模式下这三个是真鼠标按键**：发 Report 3 的按键位
  /// （0x01 左 / 0x04 中 / 0x02 右），主机表现为左键点击、中键、右键菜单。
  ///
  /// 此前这里一律走 [_tapNav]，把「右键」发成了导航返回键——PC 上点右键会
  /// 直接触发「返回上一页」，不会弹上下文菜单；「中键」发 Home 更危险。
  /// 按钮名写着鼠标键、报文却是键盘键，是典型的语义错位。
  ///
  /// 方向键模式（老电视没有鼠标集合、指针发不出去）才退化成导航键：
  /// 确认 / 首页 / 返回。
  Widget _padButton(String label, int mouseBit, String navRole, double s) =>
      Expanded(
        child: GestureDetector(
          onTap: () {
            KeySound.tap();
            _clickPadButton(mouseBit, navRole);
          },
          child: Container(
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: _chipBg,
              borderRadius: BorderRadius.circular(5 * s),
            ),
            child: Text(
              label,
              style: TextStyle(color: const Color(0xFFCFD6DC), fontSize: 10 * s),
            ),
          ),
        ),
      );

  /// 点一次上方按键：指针模式发真鼠标键（按下 → 45ms → 抬起），
  /// 方向键模式发导航键。
  ///
  /// 按下期间用 `prev | bit` 而不是直接赋值：万一触控板正按着（长按拖拽 = 左键
  /// 已置位），点右键只该叠加一位，抬手时也不能把左键一起清掉。
  Future<void> _clickPadButton(int mouseBit, String navRole) async {
    if (!_padPointer) {
      await _tapNav(navRole);
      return;
    }
    final int prev = _padButtons;
    _padButtons = prev | mouseBit;
    await _send(kReportMouse, mouseReport(buttons: _padButtons));
    await Future<void>.delayed(const Duration(milliseconds: 45));
    _padButtons = prev & ~mouseBit;
    await _send(kReportMouse, mouseReport(buttons: _padButtons));
  }

  /// 压感 → 指针速度增益。设备不报压感（pressureMax - pressureMin 几乎为 0）时恒为 1。
  double _pressGain(double p, double pMin, double pMax) {
    if (pMax - pMin < 0.05) return 1.0;
    final double t = ((p - pMin) / (pMax - pMin)).clamp(0.0, 1.0).toDouble();
    return 0.55 + t * 1.45;
  }

  Widget _buildSurface(double s) => Container(
    decoration: BoxDecoration(
      color: _page,
      border: Border.all(color: const Color(0x22FFFFFF)),
      borderRadius: BorderRadius.circular(8 * s),
    ),
    child: ClipRRect(
      borderRadius: BorderRadius.circular(8 * s),
      child: LayoutBuilder(
        builder: (BuildContext ctx, BoxConstraints c) {
          _padSize = Size(c.maxWidth, c.maxHeight);
          return Listener(
            behavior: HitTestBehavior.opaque,
            onPointerDown: _padDown,
            onPointerMove: _padMove,
            onPointerUp: _padUp,
            onPointerCancel: _padUp,
            child: Stack(
              fit: StackFit.expand,
              children: <Widget>[
                Center(
                  child: Text(
                    _padPointer ? '滑动移动指针' : '滑动控制方向',
                    style: TextStyle(
                      color: const Color(0xFF6E7A84),
                      fontSize: 10.5 * s,
                    ),
                  ),
                ),
                // 指针模式：荧光点常驻，跟着相对位移走（宿主不画光标，这里给本地反馈）；
                // 方向键模式：只有按住时的指尖光晕，避免两套指示混在一起。
                // 两层都用 Positioned.fill + ValueListenableBuilder：拖动时只有
                // 这一小块重建 / 重绘，不再整屏 setState。
                if (_padPointer) _cursorDot(s, c) else _glowDot(),
              ],
            ),
          );
        },
      ),
    ),
  );

  /// 常驻荧光点：位置用归一化坐标存，窗口尺寸变化（旋转/分屏）不会丢。
  ///
  /// 位置来自 [_cursorPosNotifier]（每帧只重建这一小块），按下脉冲环读
  /// [_padButtons]。外层 RepaintBoundary 让荧光点重绘不牵连整块触控板。
  Widget _cursorDot(double s, BoxConstraints c) {
    return Positioned.fill(
      child: IgnorePointer(
        child: ValueListenableBuilder<Offset>(
          valueListenable: _cursorPosNotifier,
          builder: (BuildContext ctx, Offset pos, Widget? _) {
            final double x = (pos.dx * c.maxWidth).clamp(0.0, c.maxWidth);
            final double y = (pos.dy * c.maxHeight).clamp(0.0, c.maxHeight);
            final bool pressed = _padButtons != 0;
            final double halo = (pressed ? 64.0 : 54.0) * s;
            final double core = 11 * s;
            return Stack(
              children: <Widget>[
                Positioned(
                  left: x - halo / 2,
                  top: y - halo / 2,
                  child: RepaintBoundary(
                    child: SizedBox(
                      width: halo,
                      height: halo,
                      child: Stack(
                        alignment: Alignment.center,
                        children: <Widget>[
                          // 外层荧光晕
                          Container(
                            decoration: const BoxDecoration(
                              shape: BoxShape.circle,
                              gradient: RadialGradient(
                                colors: <Color>[
                                  Color(0x884DFFC2),
                                  Color(0x2E4DFFC2),
                                  Color(0x004DFFC2),
                                ],
                              ),
                            ),
                          ),
                          // 按下时加一圈脉冲环
                          if (pressed)
                            Container(
                              width: halo * 0.52,
                              height: halo * 0.52,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: const Color(0xCC4DFFC2),
                                  width: 1.4 * s,
                                ),
                              ),
                            ),
                          Container(
                            width: core,
                            height: core,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: const Color(0xFFD8FFF0),
                              boxShadow: <BoxShadow>[
                                BoxShadow(
                                  color: const Color(0xCC4DFFC2),
                                  blurRadius: 12 * s,
                                  spreadRadius: 3 * s,
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  void _padDown(PointerDownEvent e) {
    _padPointers[e.pointer] = e.localPosition;
    _glowOff?.cancel();
    // 位置走 ValueNotifier（局部刷新），显隐仍走 setState（低频）。
    _glowAtNotifier.value = e.localPosition;
    if (mounted) setState(() => _glowOn = true);
    if (!_padPointer) return;
    if (_padPointers.length == 1) {
      _padDownAt = DateTime.now();
      _padTravel = 0;
      _padWheeled = false;
      _holdTimer?.cancel();
      _holdTimer = Timer(const Duration(milliseconds: 380), () {
        if (!mounted || _padPointers.length > 1 || _padTravel >= 10) return;
        if (_padButtons != 0) return;
        _padButtons = kMouseLeft;
        _send(kReportMouse, mouseReport(buttons: _padButtons));
      });
    } else {
      _holdTimer?.cancel();
      _padWheeled = true;
    }
  }

  void _padMove(PointerMoveEvent e) {
    final Offset? prev = _padPointers[e.pointer];
    if (prev == null) return;
    _padPointers[e.pointer] = e.localPosition;
    final Offset d = e.localPosition - prev;
    _glowOff?.cancel();
    // 关键：这里**不 setState**。原来每帧 setState 会把触控板 + 顶栏十几颗
    // chip 整屏重建，120Hz 移动直接占满 UI 线程，PC 上指针就明显滞后。
    // 现在只更新 ValueNotifier，荧光点 / 指尖光晕那一小块自己重建。
    _glowAtNotifier.value = e.localPosition;

    if (!_padPointer) {
      _dx += d.dx;
      _dy += d.dy;
      const double threshold = 22;
      if (_dx.abs() > threshold) {
        _tapNav(_dx > 0 ? 'right' : 'left');
        _dx = 0;
      }
      if (_dy.abs() > threshold) {
        _tapNav(_dy > 0 ? 'down' : 'up');
        _dy = 0;
      }
      return;
    }

    if (_padPointers.length > 1) {
      // 双指上下滑 = 滚轮。同一套节流：格数先累积，到点后按 ±4 格/帧分段发出。
      _padThrottle.add(0, 0, wheel: -d.dy / 26);
      _flushPadMove();
      return;
    }

    _padTravel += d.distance;
    final double gain = _pressGain(e.pressure, e.pressureMin, e.pressureMax);
    _padThrottle.add(d.dx * gain, d.dy * gain);
    // 荧光点只做视觉反馈：按板面像素归一化跟手移动，边到边钳住不越界。
    if (_padSize.width > 8 && _padSize.height > 8) {
      final Offset cur = _cursorPosNotifier.value;
      _cursorPosNotifier.value = Offset(
        (cur.dx + d.dx / _padSize.width).clamp(0.02, 0.98),
        (cur.dy + d.dy / _padSize.height).clamp(0.02, 0.98),
      );
    }
    _flushPadMove();
  }

  /// 把累积的亚像素位移凑成整数，按 16ms 一帧发出去（尾部会被补发，终态不丢）。
  /// 抬手路径不走这里，见 [_padUp] 与 [_padThrottle.flush]。
  void _flushPadMove() => _padThrottle.schedule();

  /// 一帧位移的出口：按钮位读当下最新的 [_padButtons]。
  void _emitPadMove(int dx, int dy, int wheel) {
    _send(
      kReportMouse,
      mouseReport(buttons: _padButtons, dx: dx, dy: dy, wheel: wheel),
    );
  }

  void _padUp(PointerEvent e) {
    _holdTimer?.cancel();
    final bool wasDragging = _padButtons != 0;
    final bool multi = _padPointers.length > 1;
    _padPointers.remove(e.pointer);
    // 抬手前先把节流里攒下的最后一截位移 / 滚轮落地，再掐掉尾部补发 Timer：
    // 顺序反了会让补发帧在点击上报之后才到，光标被拖走一格。这两步零延迟直发、
    // 不受节流影响。
    _padThrottle.cancel();
    _padThrottle.flush();
    if (_padPointer) {
      if (wasDragging) {
        _padButtons = 0;
        _send(kReportMouse, mouseReport());
      } else if (!multi &&
          !_padWheeled &&
          _padTravel < 9 &&
          DateTime.now().difference(_padDownAt) <
              const Duration(milliseconds: 340)) {
        _send(kReportMouse, mouseReport(buttons: kMouseLeft));
        _send(kReportMouse, mouseReport());
      }
    }
    _dx = 0;
    _dy = 0;
    _glowOff?.cancel();
    _glowOff = Timer(const Duration(milliseconds: 200), () {
      if (mounted) setState(() => _glowOn = false);
    });
  }

  /// 方向键模式的指尖光晕：位置来自 [_glowAtNotifier]（每帧只重建这一小块），
  /// 显隐仍由 [_glowOn] 的 setState 驱动 —— 抬手 200ms 后淡出（160ms）。
  /// 视觉与原实现一致，只是整块从「整屏 setState 才动」变成「自己跟手」。
  Widget _glowDot() {
    return Positioned.fill(
      child: IgnorePointer(
        child: ValueListenableBuilder<Offset?>(
          valueListenable: _glowAtNotifier,
          builder: (BuildContext ctx, Offset? p, Widget? _) {
            if (p == null) return const SizedBox.shrink();
            return Stack(
              children: <Widget>[
                Positioned(
                  left: p.dx - 26,
                  top: p.dy - 26,
                  child: AnimatedOpacity(
                    opacity: _glowOn ? 1 : 0,
                    duration: const Duration(milliseconds: 160),
                    child: RepaintBoundary(
                      child: Container(
                        width: 52,
                        height: 52,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          gradient: RadialGradient(
                            colors: <Color>[
                              _accent.withValues(alpha: 0.47),
                              _accent.withValues(alpha: 0.13),
                              _accent.withValues(alpha: 0.0),
                            ],
                          ),
                        ),
                        child: Container(
                          width: 10,
                          height: 10,
                          decoration: BoxDecoration(
                            color: _capTop,
                            shape: BoxShape.circle,
                            boxShadow: <BoxShadow>[
                              BoxShadow(
                                color: _accent.withValues(alpha: 0.6),
                                blurRadius: 10,
                                spreadRadius: 2,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  // ---------------- 配对 / 调试 ----------------

  // ---------------- 主机位：链路图标 + 就地小卡排（1.30.0 计划 ②③⑦） ----------------

  /// 面板是否双链路（只有手柄：蓝牙 + WSS 都能走，弹两档滑块）。
  /// TV 键盘 = 只有蓝牙（遥控语义只在蓝牙 HID 上）；
  /// PC 键盘 = 只有 WSS（2026-11-25 用户定稿：pc 只有 WSS 模式）；
  /// 飞行手柄 = 只有 WSS（2026-11-16 用户定稿：飞行是桥接语义，不走蓝牙）。
  bool get _dualLink => _mode == InputMode.gamepad;

  bool get _wssOnly =>
      _mode == InputMode.flightStick || _mode == InputMode.pcKeyboard;

  IconData _linkIconForPanel() {
    if (_wssOnly) return Icons.lan_outlined;
    if (!_dualLink) return Icons.bluetooth;
    // 手柄双链路：已连上时以**实际链路**为准（蓝牙连上 = 蓝牙图标）。
    final bool btConnected = _state['state'] == 'connected';
    if (_link == LinkKind.wss) return Icons.lan_outlined;
    return btConnected || _link == LinkKind.bt ? Icons.bluetooth : Icons.lan_outlined;
  }

  /// 写入当前面板的链路档位（只有手柄可切：setPad），并刷新本地值。
  Future<void> _applyLink(LinkKind k) async {
    if (_mode == InputMode.gamepad) {
      await LinkModeStore.setPad(k);
    }
    if (!mounted) return;
    setState(() => _link = k);
  }

  /// 滑块回调（0 = 蓝牙，1 = WSS）。
  Future<void> _onLinkPicked(int i) =>
      _applyLink(i == 1 ? LinkKind.wss : LinkKind.bt);

  /// 设置面板里的「连接链路」标题行（两个抽屉共用同一份样式）。
  Widget _linkTile(String title, String sub) => ListTile(
        dense: true,
        title: Text(
          title,
          style: const TextStyle(color: Color(0xFFE7EBEF), fontSize: 14),
        ),
        subtitle: Text(
          sub,
          style: const TextStyle(color: Color(0xFF6F7A83), fontSize: 11),
        ),
      );

  /// 主机兼容三档滑块（手柄抽屉 / 键盘抽屉共用）。
  /// 2026-11-25 用户定稿：切换就是三档切换，不再用长按藏入口。
  Widget _legacyModeBlock() {
    final int index =
        legacyModeIndexOf(legacyHost: _legacyHost, source: _legacySource);
    final String value = '${_legacyHost ? 'Compat' : 'Std'}·'
        '${_legacySource == HostOverride.kSourceManual ? '手动' : '自动'}';
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              const Text('主机兼容',
                  style: TextStyle(color: Color(0xFFE7EBEF), fontSize: 14)),
              const Spacer(),
              Text(value, style: TextStyle(color: _accent, fontSize: 13)),
            ],
          ),
          const SizedBox(height: 6),
          TriSwitch(
            labels: const <String>['自动', 'Std', 'Compat'],
            index: index,
            onIndexChanged: _setLegacyMode,
          ),
          const SizedBox(height: 6),
          const Text(
            '按电视/蓝牙主机的蓝牙地址记忆，换主机各自独立；Compat 会把报文改成 2 字节，PC 上打不出字就切回 Std',
            style: TextStyle(color: Color(0xFF6F7A83), fontSize: 11),
          ),
        ],
      ),
    );
  }

  /// 主机位点击：一律就地弹小卡排（2026-11-16 用户要求——自动档的
  /// 「零点击直连」在进页面时做，点主机位就是切档/换设备的入口）。
  void _onHostChipTap() {
    _showHostCards();
  }

  /// 一排横向小卡：蓝牙卡（已配对设备）/ WSS 卡（PC 桥接）/ 自动档混列。
  void _showHostCards() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF1B2229),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (BuildContext ctx) {
        return StatefulBuilder(
          builder: (BuildContext ctx, StateSetter setSheet) {
            final LinkKind mode = _link;
            // TV=只蓝牙；PC/飞行=只 WSS；手柄=按档位。
            final bool showBt = _mode == InputMode.tvKeyboard ||
                (_dualLink && mode != LinkKind.wss);
            final bool showWss =
                _wssOnly || (_dualLink && mode == LinkKind.wss);
            final List<Widget> cards = <Widget>[
              if (showWss) _hostCardWss(ctx),
              if (showBt) ..._devices.map((Map<String, String> d) => _hostCardBt(ctx, d)),
            ];
            return SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        Text(
                          _dualLink
                              ? '连接主机 · ${mode.label}'
                              : _wssOnly
                                  ? '连接主机 · WSS'
                                  : '连接主机 · 蓝牙',
                          style: const TextStyle(
                            color: Color(0xFFE7EBEF),
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const Spacer(),
                        TextButton(
                          onPressed: () {
                            Navigator.of(ctx).pop();
                            _showPairing();
                          },
                          child: const Text('完整列表',
                              style: TextStyle(fontSize: 12)),
                        ),
                      ],
                    ),
                    // 双链路面板：两档滑块（2026-11-16 定稿：没有「自动」）。
                    if (_dualLink) ...<Widget>[
                      TriSwitch(
                        labels: const <String>['蓝牙', 'WSS'],
                        index: mode.index,
                        onIndexChanged: (int i) async {
                          final LinkKind next =
                              i == 1 ? LinkKind.wss : LinkKind.bt;
                          await _applyLink(next);
                          setSheet(() {});
                        },
                      ),
                      const SizedBox(height: 10),
                    ],
                    if (cards.isEmpty)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 22),
                        child: Text(
                          '没有可选的设备：先去系统蓝牙配对，或点右上「完整列表」。',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: Color(0xFF6F7A83), fontSize: 12),
                        ),
                      )
                    else
                      SizedBox(
                        height: 92,
                        child: ListView(
                          scrollDirection: Axis.horizontal,
                          children: cards,
                        ),
                      ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  /// 蓝牙设备小卡：名字 + 地址；上次用过的高亮。
  Widget _hostCardBt(BuildContext sheetCtx, Map<String, String> d) {
    final String addr = d['address'] ?? '';
    final String name = d['name'] ?? '未知设备';
    final bool last = addr.isNotEmpty &&
        addr.toUpperCase() == _lastAddress.toUpperCase();
    return _smallHostCard(
      sheetCtx,
      icon: Icons.bluetooth,
      title: name,
      subtitle: last ? '上次使用' : addr,
      highlight: last,
      onTap: () {
        Navigator.of(sheetCtx).pop();
        if (addr.isEmpty) return;
        _connectCardHost(addr, name);
      },
    );
  }

  /// WSS / PC 桥接小卡：显示 PC 链路在线态，点它触发桥接重连。
  Widget _hostCardWss(BuildContext sheetCtx) {
    final bool online = PadBridge.I.connected;
    return _smallHostCard(
      sheetCtx,
      icon: Icons.lan_outlined,
      title: 'MoVo PC',
      subtitle: online ? '桥接在线 · 点按刷新' : '未在线 · 点按重连',
      highlight: online,
      onTap: () {
        Navigator.of(sheetCtx).pop();
        // PC / 飞行只有 WSS 链路（2146 起 PC 固定 WSS）：只刷桥接，
        // 不碰蓝牙 _reconnect——PC 模式没有蓝牙地址，会误跳完整配对页。
        if (_wssOnly) {
          _toast('正在重连 MoVo PC…');
          PadBridge.I.onReconnectRequest?.call();
          // 握手是异步的，1.5s 后按桥接实际状态给结果；顺手 setState
          // 让顶栏的连接态/标签立刻跟着刷新。
          Future<void>.delayed(const Duration(milliseconds: 1500), () {
            if (!mounted) return;
            final bool nowOnline = PadBridge.I.connected;
            _toast(nowOnline
                ? '已连接 MoVo PC'
                : 'MoVo PC 未在线：先在电脑上启动 MoVo PC');
            setState(() {});
          });
          return;
        }
        // 手柄双链路一起刷：蓝牙 _reconnect + WSS 桥接重连（原主机位语义）。
        _reconnect();
        PadBridge.I.onReconnectRequest?.call();
        if (!online) {
          _toast('MoVo PC 未在线：先在电脑上启动 MoVo PC');
        }
      },
    );
  }

  /// 小卡点选后的蓝牙连接（与整页列表的 _enter 同语义，但不跳页）。
  Future<void> _connectCardHost(String addr, String name) async {
    setState(() => _message = '正在连接 $name…');
    try {
      final bool ok = await _hid.reconnect(addr);
      if (!ok && mounted) {
        setState(() => _message = '连不上 $name。可到电视蓝牙列表里点一下本设备。');
      }
    } catch (_) {}
  }

  Widget _smallHostCard(
    BuildContext sheetCtx, {
    required IconData icon,
    required String title,
    required String subtitle,
    required bool highlight,
    required VoidCallback onTap,
  }) {
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: Material(
        color: const Color(0xFF222B33),
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: Container(
            width: 104,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: highlight ? _accent : Colors.transparent,
                width: 0.8,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Icon(icon, size: 16, color: highlight ? _accent : const Color(0xFF6F7A83)),
                const SizedBox(height: 4),
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Color(0xFFE7EBEF), fontSize: 12),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: highlight ? _accent : const Color(0xFF6F7A83),
                    fontSize: 9,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ---------------- 机型适配档案：导入 / 管理（TV 抽屉入口，1.30.0 计划 ⑤） ----------------

  /// 机型适配面板（2026-11-16 用户定稿）：**卡片式**，不是列表 + 导入按钮。
  ///
  /// 第一张固定是「自动适配」（按蓝牙名/型号别名自动命中），后面依次是
  /// 已导入的档案卡；点卡 = 手动套用（含「强制指定同品牌」的兜底用法）。
  /// 导入入口收在标题栏右侧。
  void _showProfileCards() {
    final String device = _state['device']?.toString() ?? '';
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF1B2229),
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (BuildContext ctx) {
        return StatefulBuilder(
          builder: (BuildContext ctx, StateSetter setSheet) {
            return SafeArea(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.of(ctx).size.height * 0.78,
                ),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
                  child: FutureBuilder<List<DeviceProfile>>(
                    future: _profileStore.loadAll(),
                    builder: (BuildContext c,
                        AsyncSnapshot<List<DeviceProfile>> snap) {
                      final List<DeviceProfile> all =
                          snap.data ?? const <DeviceProfile>[];
                      return Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: <Widget>[
                          Row(
                            children: <Widget>[
                              const Text(
                                '机型适配',
                                style: TextStyle(
                                  color: Color(0xFFE7EBEF),
                                  fontSize: 15,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const Spacer(),
                              TextButton.icon(
                                style: TextButton.styleFrom(
                                  foregroundColor: _accent,
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 8),
                                ),
                                onPressed: () async {
                                  await _importProfileFile();
                                  setSheet(() {});
                                },
                                icon: const Icon(Icons.file_open, size: 15),
                                label: const Text('导入',
                                    style: TextStyle(fontSize: 12)),
                              ),
                              IconButton(
                                icon: const Icon(Icons.close,
                                    size: 18, color: Color(0xFF9AA4AD)),
                                onPressed: () => Navigator.of(ctx).pop(),
                              ),
                            ],
                          ),
                          Text(
                            device.isEmpty
                                ? '当前未连接主机：可以先手动指定档案'
                                : '当前主机：$device',
                            style: const TextStyle(
                                color: Color(0xFF6F7A83), fontSize: 11),
                          ),
                          const SizedBox(height: 8),
                          Flexible(
                            child: ListView(
                              shrinkWrap: true,
                              children: <Widget>[
                                // 第一张：自动适配
                                _profileCard(
                                  title: '自动适配',
                                  subtitle: _profile == null
                                      ? '按蓝牙名 / 型号别名自动匹配 · 当前未命中'
                                      : '按蓝牙名自动匹配 · 当前：${_profile!.displayName}',
                                  badge: 'AUTO',
                                  highlight: _profile != null,
                                  onTap: () async {
                                    Navigator.of(ctx).pop();
                                    await _autoMatchProfile();
                                  },
                                ),
                                const SizedBox(height: 8),
                                for (final DeviceProfile p in all) ...<Widget>[
                                  _profileCard(
                                    title: p.displayName,
                                    subtitle:
                                        '${p.brand} · ${p.os.isEmpty ? '未知系统' : p.os}'
                                        '${p.modelAliases.isEmpty ? '' : ' · 别名 ${p.modelAliases.join(' / ')}'}',
                                    badge: (p.brand.isNotEmpty &&
                                            device.isNotEmpty &&
                                            device.contains(p.brand))
                                        ? '同品牌'
                                        : '',
                                    highlight: _profile?.displayName ==
                                        p.displayName,
                                    onTap: () {
                                      Navigator.of(ctx).pop();
                                      _applyProfileToCurrent(p);
                                    },
                                  ),
                                  const SizedBox(height: 8),
                                ],
                              ],
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  /// 卡片外壳：圆角面板 + 标题 + 说明 + 角标（同品牌 / AUTO）。
  Widget _profileCard({
    required String title,
    required String subtitle,
    required String badge,
    required bool highlight,
    required VoidCallback onTap,
  }) {
    return Material(
      color: const Color(0xFF222B33),
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: highlight ? _accent : Colors.transparent,
              width: 0.9,
            ),
          ),
          child: Row(
            children: <Widget>[
              Icon(Icons.fact_check,
                  size: 16, color: highlight ? _accent : const Color(0xFF6F7A83)),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            color: Color(0xFFE7EBEF), fontSize: 13)),
                    const SizedBox(height: 2),
                    Text(subtitle,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            color: Color(0xFF6F7A83), fontSize: 10)),
                  ],
                ),
              ),
              if (badge.isNotEmpty)
                Container(
                  margin: const EdgeInsets.only(left: 8),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: const Color(0xFF2E3B47),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(badge,
                      style: TextStyle(color: _accent, fontSize: 9)),
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// 「自动适配」卡：按当前主机名重新匹配档案；命中就套用，未命中提示
  /// 可以手动指定同品牌档案（2026-11-16 用户要求的兜底）。
  Future<void> _autoMatchProfile() async {
    final String device = _state['device']?.toString() ?? '';
    if (device.isEmpty) {
      _toast('还没连主机：先连上，或手动指定一份档案');
      return;
    }
    try {
      final DeviceProfile? hit = await _profileStore.matchFor(device);
      if (!mounted) return;
      if (hit == null) {
        _toast('没匹配到「$device」的档案：可手动指定同品牌档案');
        return;
      }
      setState(() => _profile = hit);
      _applyQuirks(hit);
      _toast('已自动适配：${hit.displayName}');
    } catch (e) {
      _toast('自动适配失败：$e');
    }
  }

  /// 选文件导入（file_picker），成功后就地刷新清单。
  Future<void> _importProfileFile() async {
    try {
      final FilePickerResult? result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: <String>['md', 'markdown'],
      );
      final String? path = result?.files.single.path;
      if (path == null) return;
      final String content = await File(path).readAsString();
      final DeviceProfile p = await _profileStore.importFromText(content);
      if (!mounted) return;
      setState(() => _toast('已导入机型档案：${p.displayName}'));
    } catch (e) {
      if (!mounted) return;
      setState(() => _toast('导入失败：$e'));
    }
  }

  /// 手动套用某份档案到当前宿主（弹层里点「套用」）。
  void _applyProfileToCurrent(DeviceProfile p) {
    setState(() {
      _profile = p;
      _applyQuirks(p);
      if (p.keyboard.navScheme == 'remote' && _layout.id == 'pc75') {
        _layout = kLayoutFull;
      }
    });
    _toast('已套用机型档案：${p.displayName}');
  }

  void _showPairing() {
    if (_addrCtrl.text.isEmpty && _lastAddress.isNotEmpty) {
      _addrCtrl.text = _lastAddress;
    }
    // 当前已连接的宿主地址（只在 connected 态才高亮；断开后 _state.address
    // 仍保留上一台，用来标「上次用的那台」会误导，所以按 connected 判定）。
    final String curAddr = _state['state'] == 'connected'
        ? (_state['address']?.toString() ?? '')
        : '';
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF1B2229),
      isScrollControlled: true,
      builder:
          (BuildContext ctx) => SafeArea(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.of(ctx).size.height * 0.72,
              ),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    const Text(
                      '蓝牙配对',
                      style: TextStyle(color: Colors.white, fontSize: 15),
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      '电视上若显示已配对但没反应：两端都「忘记此设备」，再从这里重新连一次（主机会缓存旧 SDP）。',
                      style: TextStyle(color: Color(0xFF9AA4AD), fontSize: 12),
                    ),
                    const SizedBox(height: 12),
                    if (_devices.isEmpty)
                      const Text(
                        '没有已配对设备，请先到系统蓝牙设置里配对。',
                        style: TextStyle(
                          color: Color(0xFF9AA4AD),
                          fontSize: 12,
                        ),
                      )
                    else
                      Flexible(
                        child: ListView(
                          shrinkWrap: true,
                          children: <Widget>[
                            for (final Map<String, String> d in _devices)
                              Builder(
                                builder: (BuildContext _) {
                                  final bool current =
                                      curAddr.isNotEmpty &&
                                      (d['address'] ?? '').toUpperCase() ==
                                          curAddr.toUpperCase();
                                  return ListTile(
                                    dense: true,
                                    title: Text(
                                      d['name'] ?? '',
                                      style: TextStyle(
                                        color: current
                                            ? _ok
                                            : Colors.white,
                                        fontSize: 13,
                                      ),
                                    ),
                                    subtitle: Text(
                                      d['address'] ?? '',
                                      style: const TextStyle(
                                        color: Color(0xFF7C858E),
                                        fontSize: 11,
                                      ),
                                    ),
                                    // 当前已连接的宿主打勾高亮，用户一眼知道「现在挂在哪台」。
                                    trailing: current
                                        ? Icon(
                                            Icons.check_circle,
                                            color: _ok,
                                            size: 18,
                                          )
                                        : null,
                                    onTap: () async {
                                      Navigator.of(ctx).pop();
                                      _lastAddress = d['address'] ?? '';
                                      // 走自愈式 reconnect：未注册会先重注册再连，
                                      // 直接点即连（用户预期：配完对点进来就能用）。
                                      final bool ok =
                                          await _hid.reconnect(_lastAddress);
                                      if (ok) {
                                        _hid.noteConnectAttempt(_lastAddress);
                                      } else {
                                        _hid.noteConnectFailure(_lastAddress);
                                      }
                                      await _loadDevices();
                                    },
                                  );
                                },
                              ),
                          ],
                        ),
                      ),
                    const SizedBox(height: 8),
                    Row(
                      children: <Widget>[
                        Expanded(
                          child: TextField(
                            controller: _addrCtrl,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 12,
                            ),
                            decoration: const InputDecoration(
                              isDense: true,
                              hintText: '主机 MAC（列表里没有时可手填）',
                              hintStyle: TextStyle(
                                color: Color(0xFF6E7A84),
                                fontSize: 12,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        TextButton(
                          onPressed: () async {
                            final String a =
                                _addrCtrl.text.trim().toUpperCase();
                            if (a.isEmpty) return;
                            Navigator.of(ctx).pop();
                            _lastAddress = a;
                            // 手填 MAC 同样走 reconnect：先保证注册有效再连。
                            final bool ok = await _hid.reconnect(a);
                            if (ok) {
                              _hid.noteConnectAttempt(a);
                            } else {
                              _hid.noteConnectFailure(a);
                            }
                            await _loadDevices();
                          },
                          child: const Text('直连'),
                        ),
                      ],
                    ),
                    OutlinedButton(
                      onPressed: () => _hid.openBluetoothSettings(),
                      child: const Text('打开系统蓝牙设置'),
                    ),
                    TextButton(
                      onPressed: () async {
                        Navigator.of(ctx).pop();
                        await _loadDevices();
                      },
                      child: const Text('刷新已配对列表'),
                    ),
                  ],
                ),
              ),
            ),
          ),
    );
  }

  /// 长按设备 chip：报文 / 状态 / 导航逻辑切换（现场排障用，不占主界面）。
  void _showDebug() {
    final String st = _state['state']?.toString() ?? 'idle';
    showDialog<void>(
      context: context,
      builder:
          (BuildContext ctx) => AlertDialog(
            backgroundColor: const Color(0xFF1B2229),
            title: const Text('连接诊断', style: TextStyle(fontSize: 15)),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  '状态：$st',
                  style: const TextStyle(
                    fontSize: 12,
                    color: Color(0xFF9AA4AD),
                  ),
                ),
                const SizedBox(height: 6),
                ValueListenableBuilder<String>(
                  valueListenable: _lastReportNotifier,
                  builder: (BuildContext _, String report, Widget? __) => Text(
                    report.isEmpty ? '报文：等待按键' : '报文：$report',
                    style: const TextStyle(
                      fontSize: 11,
                      fontFamily: 'monospace',
                      color: Color(0xFF7C858E),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                const Text(
                  '导航键能力表（预设包，按 MAC 记忆）',
                  style: TextStyle(fontSize: 12, color: Color(0xFF9AA4AD)),
                ),
                const SizedBox(height: 4),
                Wrap(
                  spacing: 8,
                  children: <Widget>[
                    for (final NavPreset s in kNavPresets)
                      ChoiceChip(
                        label: Text(
                          s.label,
                          style: const TextStyle(fontSize: 11),
                        ),
                        selected: _navPreset == s.id,
                        onSelected: (_) {
                          setState(() {
                            _capability = s.capability;
                            _navPreset = s.id;
                          });
                          _persistNavPreset(s.id);
                          Navigator.of(ctx).pop();
                        },
                      ),
                  ],
                ),
                if (_navPreset.isEmpty)
                  const Padding(
                    padding: EdgeInsets.only(top: 6),
                    child: Text(
                      '当前是机型档案的自定义能力表；选择预设包会覆盖它',
                      style: TextStyle(fontSize: 11, color: Color(0xFF59646D)),
                    ),
                  ),
              ],
            ),
            actions: <Widget>[
              TextButton(
                onPressed: () {
                  _drawerSetState = null;
                  Navigator.of(ctx).pop();
                },
                child: const Text('关闭'),
              ),
            ],
          ),
    );
  }
}
