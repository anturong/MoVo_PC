// 宿主能力表（计划 3 N2）：三集合（keyboard / consumer / mouse）+ 每键兜底顺序。
//
// 把「按机型猜参数」升级为「按宿主能力选码」：
//   * 能力表回答「这台宿主认哪些 usage」（实测允许清单，not-listed = 不认）；
//   * 每键兜底顺序回答「某个界面键按什么顺序试哪些码」，发送时取第一个
//     「该宿主认」的候选；候选全空 = 该键在这台宿主上不可用（UI 置灰）。
//
// 三档用户可见切换（遥控器 / Consumer / 纯键盘）保留为同一能力表的三个
// **预设包**（[NavPreset]），不再是独立代码路径；未知设备走保守安全默认
// （[kCapDefault]）。本文件不依赖 Flutter，纯逻辑、可直接单测。
//
// 档案 front-matter 侧的解析入口（cap.* / keys.* 键）在 device_profile.dart，
// 它复用本文件暴露的 token 解析函数。
import 'hid_codes.dart';

// 能力表的候选 / 解析结果直接用 HidAction 表达，转出给 device_profile 与
// 调用方使用（避免各处重复 import 两个文件）。
export 'hid_codes.dart' show HidAction;

/// 保守安全默认下 Consumer 集合只认的键：返回 / 主页。
/// 这两个 usage 在华为 KANT-350C 上端到端实测有效，且与原装遥控器同通道，
/// 是「没见过的设备」唯一敢假设的 Consumer 能力。
const Set<int> kSafeConsumerUsages = <int>{
  ConsumerUsage.acBack,
  ConsumerUsage.acHome,
};

/// Consumer 候选 token 的名字 → usage 对照（档案里写 `consumer.ac_home`）。
/// 名字用 snake_case，与路线图能力表 YAML 示例一致。
const Map<String, int> kConsumerTokenNames = <String, int>{
  'power': ConsumerUsage.power,
  'sleep': ConsumerUsage.sleep,
  'menu': ConsumerUsage.menu,
  'menu_select': ConsumerUsage.menuSelect,
  'menu_up': ConsumerUsage.menuUp,
  'menu_down': ConsumerUsage.menuDown,
  'menu_left': ConsumerUsage.menuLeft,
  'menu_right': ConsumerUsage.menuRight,
  'mute': ConsumerUsage.mute,
  'volume_up': ConsumerUsage.volumeUp,
  'volume_down': ConsumerUsage.volumeDown,
  'play_pause': ConsumerUsage.playPause,
  'stop': ConsumerUsage.stop,
  'previous_track': ConsumerUsage.previousTrack,
  'next_track': ConsumerUsage.nextTrack,
  'ac_home': ConsumerUsage.acHome,
  'ac_back': ConsumerUsage.acBack,
  'ac_search': ConsumerUsage.acSearch,
  'brightness_up': ConsumerUsage.brightnessUp,
  'brightness_down': ConsumerUsage.brightnessDown,
};

/// 每个界面键的**默认兜底顺序**（档案没写 `keys.<id>` 时生效）。
///
/// 排序原则：先发已验证最广谱的通道，再退到备选 —— 方向/确认先键盘
/// （华为实测 Consumer 方向 0x042–0x045 无效，键盘方向是原装遥控器同款），
/// 返回/主页只走 Consumer（键盘 Esc 在电视上是 ESCAPE 不是 BACK，不能兜底）。
/// 顺序本身就是兜底语义：第一候选不被认时才轮到第二候选。
const Map<String, List<HidAction>> kDefaultKeyOrders = <String, List<HidAction>>{
  'up': <HidAction>[
    HidAction.keyboard(0x52),
    HidAction.consumer(ConsumerUsage.menuUp),
  ],
  'down': <HidAction>[
    HidAction.keyboard(0x51),
    HidAction.consumer(ConsumerUsage.menuDown),
  ],
  'left': <HidAction>[
    HidAction.keyboard(0x50),
    HidAction.consumer(ConsumerUsage.menuLeft),
  ],
  'right': <HidAction>[
    HidAction.keyboard(0x4F),
    HidAction.consumer(ConsumerUsage.menuRight),
  ],
  'ok': <HidAction>[
    HidAction.keyboard(0x28),
    HidAction.consumer(ConsumerUsage.menuSelect),
  ],
  'back': <HidAction>[HidAction.consumer(ConsumerUsage.acBack)],
  'home': <HidAction>[HidAction.consumer(ConsumerUsage.acHome)],
};

/// 一台宿主「认什么」的完整描述。
///
/// * [keyboard]：键盘集合（Usage Page 0x07）里实测有效的键码。这是个
///   **允许清单**：不在集合里 = 不认。特殊值 [standardKeyboard] 表示
///   「标准键盘集合整体可用」（键盘页字母数字不受能力表裁决，始终直发）。
/// * [consumer]：Consumer 集合（Page 0x0C）里实测有效的 16 位 usage。
/// * [mouseAxes]：REL_X/Y 是否被认（决定触控板默认指针还是方向键降级）。
/// * [keys]：每键兜底顺序覆盖。**键存在但列表为空 = 该键显式不可用**
///   （档案写 `keys.back: none`），不会回落到 [kDefaultKeyOrders]；
///   键不存在才用默认顺序。
class HostCapability {
  /// 键盘集合实测有效键码（允许清单）。
  final Set<int> keyboard;

  /// Consumer 集合实测有效 usage（允许清单）。
  final Set<int> consumer;

  /// 宿主认鼠标 REL 轴（REL_X/Y）。
  final bool mouseAxes;

  /// 每键兜底顺序覆盖（key id → 有序候选）。空 map = 全用默认顺序。
  final Map<String, List<HidAction>> keys;

  const HostCapability({
    this.keyboard = const <int>{},
    this.consumer = const <int>{},
    this.mouseAxes = false,
    this.keys = const <String, List<HidAction>>{},
  });

  /// 标准键盘集合 = kHidKeyCodes 全量（字母数字 / 方向 / Enter / Esc / …）。
  /// 不可变共享实例：能力表只读它，不会改写。
  static final Set<int> standardKeyboard =
      Set<int>.unmodifiable(kHidKeyCodes.values.toSet());

  /// 这个动作的 (report, code) 是否在这台宿主的允许清单里。
  /// 鼠标 / 手柄报文不在本表裁决范围，恒为 true。
  bool recognizes(HidAction action) {
    switch (action.report) {
      case kReportKeyboard:
        return keyboard.contains(action.code);
      case kReportConsumer:
        return consumer.contains(action.code);
      default:
        return true;
    }
  }

  /// 解析某个界面键最终要发的码：按兜底顺序取第一个「该宿主认」的候选。
  /// 候选全空 / 全不认 → null（UI 据此置灰，不静默发无效码）。
  HidAction? actionFor(String keyId) {
    final List<HidAction>? custom = keys[keyId];
    if (custom != null) return _firstRecognized(custom);
    return _firstRecognized(
      kDefaultKeyOrders[keyId] ?? const <HidAction>[],
    );
  }

  HidAction? _firstRecognized(List<HidAction> candidates) {
    for (final HidAction action in candidates) {
      if (recognizes(action)) return action;
    }
    return null;
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'keyboard': keyboard.toList(),
        'consumer': consumer.toList(),
        'mouse_axes': mouseAxes,
        'keys': keys.map(
          (String k, List<HidAction> v) => MapEntry<String, dynamic>(
            k,
            v.map(_actionToJson).toList(),
          ),
        ),
      };

  static Map<String, dynamic> _actionToJson(HidAction a) => <String, dynamic>{
        'r': a.report,
        'c': a.code,
        'm': a.modifier,
      };

  /// 从 JSON 回读。任何结构异常返回 null（= 没有可用能力表），不抛异常 ——
  /// 坏数据最多回到预设包 / 保守默认，不能把键盘页带崩。
  static HostCapability? fromJson(Object? raw) {
    if (raw is! Map) return null;
    try {
      final Map<Object?, Object?> rawKeys =
          raw['keys'] is Map ? (raw['keys'] as Map).cast<Object?, Object?>() : <Object?, Object?>{};
      final Map<String, List<HidAction>> keys = <String, List<HidAction>>{};
      rawKeys.forEach((Object? k, Object? v) {
        if (k is! String || v is! List) return;
        keys[k] = v
            .whereType<Map>()
            .map(_actionFromJson)
            .whereType<HidAction>()
            .toList();
      });
      return HostCapability(
        keyboard: _readIntSet(raw['keyboard']),
        consumer: _readIntSet(raw['consumer']),
        mouseAxes: raw['mouse_axes'] == true,
        keys: keys,
      );
    } catch (_) {
      return null;
    }
  }

  static HidAction? _actionFromJson(Map m) {
    final int? report = int.tryParse(m['r']?.toString() ?? '');
    final int? code = int.tryParse(m['c']?.toString() ?? '');
    if (report == null || code == null) return null;
    final int modifier = int.tryParse(m['m']?.toString() ?? '0') ?? 0;
    if (report == kReportConsumer) return HidAction.consumer(code);
    return HidAction.keyboard(code, modifier: modifier);
  }

  static Set<int> _readIntSet(Object? raw) {
    if (raw is! List) return <int>{};
    return raw
        .map((dynamic e) => int.tryParse(e.toString()) ?? -1)
        .where((int v) => v >= 0)
        .toSet();
  }
}

/// 三档用户可见切换的**预设包**：同一能力表体系下的三个整包配置。
/// id 与旧 `NavScheme.id`（以及 `device_overrides` 的 `nav` 字段、
/// 档案 `quirks.keyboard.nav_scheme` 旧键）逐字对齐，旧记忆直接可用。
class NavPreset {
  final String id;
  final String label;
  final String hint;
  final HostCapability capability;

  const NavPreset(this.id, this.label, this.hint, this.capability);
}

/// 遥控器档（默认，华为 KANT-350C 实测）：键盘方向 + Enter 确认 +
/// Consumer 返回/主页。keyboard = 标准集合 → 方向键永远可解析，
/// Consumer 只保留实测安全的返回/主页。
/// 兜底顺序不覆盖（用 [kDefaultKeyOrders]）：方向键第一候选就是键盘码。
final NavPreset kPresetRemote = NavPreset(
  'remote',
  '遥控器',
  '默认（实机可用）：键盘方向 + Enter 确认 + 遥控返回/主页',
  HostCapability(
    keyboard: HostCapability.standardKeyboard,
    consumer: kSafeConsumerUsages,
  ),
);

/// Consumer 档（备用）：全走 Consumer 遥控 usage。华为这台内核不认
/// 0x042–0x045，但别的电视（小米等）可能认，保留供现场切换验证。
/// 兜底顺序里键盘码作为第二候选：某个 Consumer usage 不被认时自动退回。
final NavPreset kPresetHybrid = NavPreset(
  'hybrid',
  'Consumer',
  '备用：全走 Consumer 遥控 usage（华为不认，留给其它电视试）',
  HostCapability(
    keyboard: HostCapability.standardKeyboard,
    consumer: const <int>{
      ConsumerUsage.menuUp,
      ConsumerUsage.menuDown,
      ConsumerUsage.menuLeft,
      ConsumerUsage.menuRight,
      ConsumerUsage.menuSelect,
      ConsumerUsage.acBack,
      ConsumerUsage.acHome,
    },
    keys: const <String, List<HidAction>>{
      'up': <HidAction>[
        HidAction.consumer(ConsumerUsage.menuUp),
        HidAction.keyboard(0x52),
      ],
      'down': <HidAction>[
        HidAction.consumer(ConsumerUsage.menuDown),
        HidAction.keyboard(0x51),
      ],
      'left': <HidAction>[
        HidAction.consumer(ConsumerUsage.menuLeft),
        HidAction.keyboard(0x50),
      ],
      'right': <HidAction>[
        HidAction.consumer(ConsumerUsage.menuRight),
        HidAction.keyboard(0x4F),
      ],
      'ok': <HidAction>[
        HidAction.consumer(ConsumerUsage.menuSelect),
        HidAction.keyboard(0x28),
      ],
      'back': <HidAction>[HidAction.consumer(ConsumerUsage.acBack)],
      'home': <HidAction>[HidAction.consumer(ConsumerUsage.acHome)],
    },
  ),
);

/// 纯键盘档（给 PC / 输入框）：方向与 Enter/Esc 都是标准键盘语义，
/// Esc 键在此档下才真的发 ESCAPE（电视上它是 ESCAPE 不是 BACK）。
final NavPreset kPresetKeyboard = NavPreset(
  'keyboard',
  '纯键盘',
  '仅 PC / 输入框：方向键与 Enter/Esc 都是标准键盘语义',
  HostCapability(
    keyboard: HostCapability.standardKeyboard,
    consumer: const <int>{ConsumerUsage.acHome},
    keys: const <String, List<HidAction>>{
      'up': <HidAction>[HidAction.keyboard(0x52)],
      'down': <HidAction>[HidAction.keyboard(0x51)],
      'left': <HidAction>[HidAction.keyboard(0x50)],
      'right': <HidAction>[HidAction.keyboard(0x4F)],
      'ok': <HidAction>[HidAction.keyboard(0x28)],
      'back': <HidAction>[HidAction.keyboard(0x29)],
      'home': <HidAction>[HidAction.consumer(ConsumerUsage.acHome)],
    },
  ),
);

/// 三档预设包（顺序 = 旧 `kNavSchemes`，诊断弹窗 chips 沿用）。
final List<NavPreset> kNavPresets = <NavPreset>[
  kPresetRemote,
  kPresetHybrid,
  kPresetKeyboard,
];

/// 未知设备的**保守安全默认**：键盘发标准 HID usage、Consumer 只发已知
/// 安全的返回/主页、不假设宿主有鼠标集合（触控板默认走方向键降级）。
/// 恰好等于遥控器预设包的能力表 —— 未知设备的默认行为与「遥控器档」一致。
final HostCapability kCapDefault = kPresetRemote.capability;

/// 按 id 找预设包；没有返回 null（调用方保持当前配置，不静默换档）。
NavPreset? navPresetById(String id) {
  for (final NavPreset preset in kNavPresets) {
    if (preset.id == id) return preset;
  }
  return null;
}

// ---------------------------------------------------------------------------
// 档案 token 解析（供 device_profile.dart 的 front-matter 解析器调用）。
// 全部容错：识别不了的 token 跳过并经 [onWarning] 记日志，绝不抛异常。
// ---------------------------------------------------------------------------

/// 解析 `0xNN` 十六进制或十进制数字；非法返回 null。
int? parseHidNumber(String raw) {
  final String v = raw.trim().toLowerCase();
  if (v.isEmpty) return null;
  if (v.startsWith('0x')) return int.tryParse(v.substring(2), radix: 16);
  return int.tryParse(v);
}

/// 解析「每键兜底顺序」里的单个候选 token：
///   * `keyboard.0x4A` / `keyboard.Enter` → 键盘集合动作
///   * `consumer.ac_home` / `consumer.0x0224` → Consumer 集合动作
///   * `none` / 空串 → null（跳过）
///   * 其它（未知页 / 超范围 usage / 不认识的键名）→ 跳过并记日志
HidAction? parseCandidateToken(
  String token, {
  void Function(String message)? onWarning,
}) {
  final String t = token.trim();
  if (t.isEmpty || t.toLowerCase() == 'none') return null;
  final int dot = t.indexOf('.');
  if (dot <= 0 || dot == t.length - 1) {
    _warn(onWarning, '忽略无法识别的键候选 token「$t」（应为 keyboard.* / consumer.*）');
    return null;
  }
  final String page = t.substring(0, dot).toLowerCase();
  final String value = t.substring(dot + 1).trim();
  if (page == 'keyboard') {
    final int? code = _keyboardCode(value, onWarning);
    return code == null ? null : HidAction.keyboard(code);
  }
  if (page == 'consumer') {
    final int? usage = _consumerUsage(value, onWarning);
    return usage == null ? null : HidAction.consumer(usage);
  }
  _warn(onWarning, '忽略未知 usage 页的键候选 token「$t」');
  return null;
}

/// 解析整个兜底顺序值：`[a, b]` 内联或逗号分隔均可；`none` 整值 = 空顺序
/// （调用方据此把该键标记为不可用）。
List<HidAction> parseCandidateList(
  String raw, {
  void Function(String message)? onWarning,
}) {
  final List<HidAction> out = <HidAction>[];
  for (final String token in _splitListTokens(raw)) {
    final HidAction? action = parseCandidateToken(token, onWarning: onWarning);
    if (action != null) out.add(action);
  }
  return out;
}

/// 解析 `cap.keyboard` 值：`standard` = 标准键盘集合；`none` = 全不认；
/// 列表 = 逐个键码（`0x4F` 或 `keyboard.0x4F` 或键名 `Enter` 均可）。
/// 未指定（空值）= 标准集合（保守默认：键盘集合敢假设整体可用）。
Set<int> parseKeyboardSet(
  String raw, {
  void Function(String message)? onWarning,
}) {
  final String t = raw.trim().toLowerCase();
  if (t == 'none') return <int>{};
  if (t.isEmpty || t == 'standard') {
    return HostCapability.standardKeyboard.toSet();
  }
  final Set<int> out = <int>{};
  for (final String token in _splitListTokens(raw)) {
    String v = token.trim();
    if (v.isEmpty || v.toLowerCase() == 'none') continue;
    if (v.toLowerCase().startsWith('keyboard.')) v = v.substring('keyboard.'.length);
    final int? code = _keyboardCode(v, onWarning);
    if (code != null) out.add(code);
  }
  return out;
}

/// 解析 `cap.consumer` 值：`none` = 全不认；列表 = 逐个 usage
/// （`0x0223` / `consumer.ac_home` / `ac_home` 均可）。
/// 未指定（空值）= 保守安全默认（只认返回/主页）。
Set<int> parseConsumerSet(
  String raw, {
  void Function(String message)? onWarning,
}) {
  final String t = raw.trim().toLowerCase();
  if (t == 'none') return <int>{};
  if (t.isEmpty) return Set<int>.of(kSafeConsumerUsages);
  final Set<int> out = <int>{};
  for (final String token in _splitListTokens(raw)) {
    String v = token.trim();
    if (v.isEmpty || v.toLowerCase() == 'none') continue;
    if (v.toLowerCase().startsWith('consumer.')) v = v.substring('consumer.'.length);
    final int? usage = _consumerUsage(v, onWarning);
    if (usage != null) out.add(usage);
  }
  return out;
}

/// 解析 `cap.mouse` 值：`true` / `yes` / `1` = 认 REL 轴；
/// `false` / `none` / 其它 = 不认（保守默认）。
bool parseMouseCapability(String raw) {
  final String t = raw.trim().toLowerCase();
  return t == 'true' || t == 'yes' || t == '1';
}

int? _keyboardCode(String value, void Function(String)? onWarning) {
  final int? hex = parseHidNumber(value);
  if (hex != null) {
    // 键盘键码是单字节（报文里也只有一字节），超范围声明属于写错，跳过。
    if (hex < 0 || hex > 0xFF) {
      _warn(onWarning, '忽略超范围键盘键码「keyboard.$value」（应为 0x00–0xFF）');
      return null;
    }
    return hex;
  }
  final String key = value.trim();
  if (kHidKeyCodes.containsKey(key)) return kHidKeyCodes[key];
  for (final MapEntry<String, int> e in kHidKeyCodes.entries) {
    if (e.key.toLowerCase() == key.toLowerCase()) return e.value;
  }
  _warn(onWarning, '忽略无法识别的键盘键码 token「keyboard.$value」');
  return null;
}

int? _consumerUsage(String value, void Function(String)? onWarning) {
  final int? hex = parseHidNumber(value);
  if (hex != null) {
    if (hex < 0 || hex > 0xFFFF) {
      _warn(onWarning, '忽略超范围 Consumer usage「consumer.$value」（应为 0x0000–0xFFFF）');
      return null;
    }
    return hex;
  }
  final int? named = kConsumerTokenNames[value.trim().toLowerCase()];
  if (named != null) return named;
  _warn(onWarning, '忽略无法识别的 Consumer usage token「consumer.$value」');
  return null;
}

/// `[a, b]` 内联或逗号分隔 → token 列表（不含括号，去首尾空白）。
List<String> _splitListTokens(String raw) {
  String v = raw.trim();
  if (v.startsWith('[') && v.endsWith(']')) {
    v = v.substring(1, v.length - 1);
  }
  return v.split(',');
}

void _warn(void Function(String message)? onWarning, String message) {
  if (onWarning != null) onWarning(message);
}
