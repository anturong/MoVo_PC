import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 键盘皮肤（主题）系统。
///
/// 设计参考 Bluke（AGPL-3.0）`ui/KeyboardThemes.kt` 的
/// `KeyboardThemeDefinition`（case / plate / alpha / modifier / accent 分层），
/// 以及 `data/KeyboardThemeRepository.kt`（自定义主题 + 选中 id 持久化）。
/// 配色取 `ui/KeyboardLayouts.kt` 的 `Colorways.PALETTES` 调性，**只借色感，
/// 不复制代码**。MoVo 的键帽绘制还需要「顶/底渐变、上档符、粘滞态、阴影、
/// 顶栏 chip、三灯」等色，所以这里把色层展开成扁平的 [kThemeColorSlots]。
///
/// 一份主题 = id + name + 是否内置 + 一张「色层 key → Color」表。
/// 用表而不是几十个 final 字段，是为了让自定义编辑器能按 key 改任意一层，
/// 且 JSON 往返与缺字段回落都只走一条路径（见 [KeyboardTheme.fromJson]）。
///
/// 持久化：`shared_preferences`，两个 key：
///   [KeyboardThemeStore.selectedIdKey] 当前选中的主题 id；
///   [KeyboardThemeStore.customThemesKey] jsonEncode 后的自定义主题数组。

/// 一个可编辑色层的元数据：key 同时是 JSON 字段名。
class ThemeColorSlot {
  const ThemeColorSlot(this.key, this.label, this.group);

  /// 色层 key，也是 `colorOf` / `withColor` / JSON 的键。
  final String key;

  /// 中文标签（编辑器下拉框显示）。
  final String label;

  /// 分组标签（编辑器按组归类）。
  final String group;
}

/// 全部可编辑色层。顺序即编辑器里的分组顺序，也是 JSON 序列化顺序。
const List<ThemeColorSlot> kThemeColorSlots = <ThemeColorSlot>[
  // 页面 / 顶栏
  ThemeColorSlot('page', '页面底色', '页面 / 顶栏'),
  ThemeColorSlot('app', '面板底色', '页面 / 顶栏'),
  ThemeColorSlot('chipBg', '顶栏 chip 底色', '页面 / 顶栏'),
  ThemeColorSlot('caseColor', '外壳 / 左侧竖条', '页面 / 顶栏'),
  ThemeColorSlot('ink', '顶栏文字', '页面 / 顶栏'),
  ThemeColorSlot('accent', '高亮 / 描边', '页面 / 顶栏'),
  ThemeColorSlot('ledOn', 'LED 亮色', '页面 / 顶栏'),
  ThemeColorSlot('ok', '已连接指示', '页面 / 顶栏'),
  ThemeColorSlot('warn', '未连接 / 告警', '页面 / 顶栏'),
  // 定位板
  ThemeColorSlot('plateTop', '定位板顶', '定位板'),
  ThemeColorSlot('plateBottom', '定位板底', '定位板'),
  ThemeColorSlot('plateEdge', '定位板边', '定位板'),
  ThemeColorSlot('plateShadow', '定位板投影', '定位板'),
  // 字母键
  ThemeColorSlot('capTop', '字母键顶', '字母键'),
  ThemeColorSlot('capBottom', '字母键底', '字母键'),
  ThemeColorSlot('capInk', '字母键字', '字母键'),
  ThemeColorSlot('capEdge', '字母键边', '字母键'),
  ThemeColorSlot('capSub', '字母键上档符', '字母键'),
  // Fn 修饰键
  ThemeColorSlot('fnTop', 'Fn 键顶', 'Fn 修饰键'),
  ThemeColorSlot('fnBottom', 'Fn 键底', 'Fn 修饰键'),
  ThemeColorSlot('fnInk', 'Fn 键字', 'Fn 修饰键'),
  ThemeColorSlot('fnSub', 'Fn 键上档符', 'Fn 修饰键'),
  // 强调键
  ThemeColorSlot('acTop', '强调键顶', '强调键'),
  ThemeColorSlot('acBottom', '强调键底', '强调键'),
  ThemeColorSlot('acInk', '强调键字', '强调键'),
  ThemeColorSlot('acSub', '强调键上档符', '强调键'),
  // 粘滞 / 按下态
  ThemeColorSlot('stickyTop', '粘滞态顶', '粘滞 / 按下态'),
  ThemeColorSlot('stickyBottom', '粘滞态底', '粘滞 / 按下态'),
  ThemeColorSlot('stickyInk', '粘滞态字', '粘滞 / 按下态'),
  // 阴影
  ThemeColorSlot('capShadow', '键帽硬阴影', '阴影'),
  ThemeColorSlot('capShadowSoft', '键帽软阴影', '阴影'),
];

/// 合法色层 key 集合，用于过滤 JSON 里的未知字段。
final Set<String> kThemeColorKeys =
    kThemeColorSlots.map((ThemeColorSlot s) => s.key).toSet();

/// 默认配色（胡桃木 / Walnut）：与上一版硬编码的 `static const Color` 逐值一致，
/// 保证不换主题时界面零变化。同时作为所有主题缺字段时的兜底。
const Map<String, Color> kDefaultThemeColors = <String, Color>{
  'page': Color(0xFF0B1015),
  'app': Color(0xFF1A2430),
  'chipBg': Color(0xFF2B3743),
  'caseColor': Color(0xFF2C3844),
  'ink': Color(0xFFE7EBEF),
  'accent': Color(0xFFE0A463),
  'ledOn': Color(0xFF3FD07C),
  'ok': Color(0xFF3FD07C),
  'warn': Color(0xFFFF9800),
  'plateTop': Color(0xFF4F3B2B),
  'plateBottom': Color(0xFF42301F),
  'plateEdge': Color(0xFF7B5F47),
  'plateShadow': Color(0x99000000),
  'capTop': Color(0xFFF6EEE1),
  'capBottom': Color(0xFFE7DED0),
  'capInk': Color(0xFF3A2D21),
  'capEdge': Color(0xFFCEC4B4),
  'capSub': Color(0xFF9D8E79),
  'fnTop': Color(0xFF5C4330),
  'fnBottom': Color(0xFF483222),
  'fnInk': Color(0xFFF1E6D6),
  'fnSub': Color(0x8CF1E6D6),
  'acTop': Color(0xFFE8B173),
  'acBottom': Color(0xFFD99A56),
  'acInk': Color(0xFF342619),
  'acSub': Color(0x99342619),
  'stickyTop': Color(0xFF8C6A3F),
  'stickyBottom': Color(0xFF74542F),
  'stickyInk': Color(0xFFF7EEDF),
  'capShadow': Color(0xBF1A120A),
  'capShadowSoft': Color(0x59000000),
};

/// 内置主题 id 前缀（与 Bluke 的 `BUILTIN_KEYBOARD_THEME_PREFIX` 同语义）。
const String kBuiltinThemePrefix = 'builtin:';

/// 自定义主题 id 前缀；只有这个前缀的主题允许写入 / 删除。
const String kCustomThemePrefix = 'custom:';

/// 默认主题 id。
const String kDefaultThemeId = 'builtin:walnut';

/// 一份键盘主题：不可变对象，改色通过 [KeyboardTheme.withColor] 生成新实例。
class KeyboardTheme {
  KeyboardTheme._(
    this.id,
    this.name,
    this.builtIn,
    Map<String, Color> colors,
  ) : _colors = Map<String, Color>.unmodifiable(colors);

  /// 构造一份主题。未提供的色层一律用 [kDefaultThemeColors] 补齐，
  /// 因此任何一份主题都保证 [isComplete] 为 true。
  factory KeyboardTheme({
    required String id,
    required String name,
    bool builtIn = false,
    Map<String, Color>? colors,
  }) {
    final Map<String, Color> merged = <String, Color>{...kDefaultThemeColors};
    if (colors != null) {
      for (final MapEntry<String, Color> e in colors.entries) {
        if (kThemeColorKeys.contains(e.key)) merged[e.key] = e.value;
      }
    }
    return KeyboardTheme._(id, name, builtIn, merged);
  }

  /// JSON 反序列化：缺字段 / 未知字段 / 类型异常都安全回落，
  /// 且持久化的主题一律 `builtIn = false`（内置主题不可被 JSON 伪造）。
  factory KeyboardTheme.fromJson(Map<String, dynamic> json) {
    final Map<String, Color> colors = <String, Color>{};
    final Object? raw = json['colors'];
    if (raw is Map) {
      raw.forEach((dynamic key, dynamic value) {
        final String k = key.toString();
        if (!kThemeColorKeys.contains(k)) return;
        if (value is int) {
          colors[k] = Color(value);
        } else if (value is num) {
          colors[k] = Color(value.toInt());
        }
      });
    }
    final String name = (json['name']?.toString() ?? '').trim();
    return KeyboardTheme(
      id: json['id']?.toString() ?? '',
      name: name.isEmpty ? '自定义主题' : name,
      builtIn: false,
      colors: colors,
    );
  }

  /// 唯一 id。内置为 `builtin:*`，自定义为 `custom:*`。
  final String id;

  /// 显示名（顶栏 chip / 选择面板用）。
  final String name;

  /// 是否内置预设（内置不可编辑、不可删除）。
  final bool builtIn;

  final Map<String, Color> _colors;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'name': name,
        'builtIn': builtIn,
        'colors': <String, int>{
          for (final ThemeColorSlot s in kThemeColorSlots)
            s.key: _get(s.key).toARGB32(),
        },
      };

  /// 所有色层是否齐全（构造时已补齐，正常恒为 true）。
  bool get isComplete =>
      kThemeColorSlots.every((ThemeColorSlot s) => _colors.containsKey(s.key));

  /// 按 key 取色；未知 key 回落到默认配色，绝不返回 null。
  Color colorOf(String key) => _get(key);

  /// 完整色层快照（测试 / 编辑器用）。
  Map<String, Color> get colorMap => <String, Color>{
        for (final ThemeColorSlot s in kThemeColorSlots) s.key: _get(s.key),
      };

  /// 改一层颜色，返回新实例（不改原对象，便于 ValueNotifier 比较）。
  KeyboardTheme withColor(String key, Color color) {
    if (!kThemeColorKeys.contains(key)) {
      throw ArgumentError('未知色层: $key');
    }
    final Map<String, Color> next = Map<String, Color>.from(_colors);
    next[key] = color;
    return KeyboardTheme._(id, name, builtIn, next);
  }

  /// 换 id / 名称 / 内置标记，配色原样保留（「基于当前预设新建自定义」用）。
  KeyboardTheme rebrand({String? id, String? name, bool? builtIn}) =>
      KeyboardTheme._(
        id ?? this.id,
        name ?? this.name,
        builtIn ?? this.builtIn,
        Map<String, Color>.from(_colors),
      );

  Color _get(String key) =>
      _colors[key] ?? kDefaultThemeColors[key] ?? Colors.transparent;

  // 下面是渲染层用的具名 getter：把原先的 static const Color 一一对上，
  // 调用点不用改名，见 bt_keyboard_screen.dart。
  Color get page => _get('page');
  Color get app => _get('app');
  Color get chipBg => _get('chipBg');
  Color get caseColor => _get('caseColor');
  Color get ink => _get('ink');
  Color get accent => _get('accent');
  Color get ledOn => _get('ledOn');
  Color get ok => _get('ok');
  Color get warn => _get('warn');
  Color get plateTop => _get('plateTop');
  Color get plateBottom => _get('plateBottom');
  Color get plateEdge => _get('plateEdge');
  Color get plateShadow => _get('plateShadow');
  Color get capTop => _get('capTop');
  Color get capBottom => _get('capBottom');
  Color get capInk => _get('capInk');
  Color get capEdge => _get('capEdge');
  Color get capSub => _get('capSub');
  Color get fnTop => _get('fnTop');
  Color get fnBottom => _get('fnBottom');
  Color get fnInk => _get('fnInk');
  Color get fnSub => _get('fnSub');
  Color get acTop => _get('acTop');
  Color get acBottom => _get('acBottom');
  Color get acInk => _get('acInk');
  Color get acSub => _get('acSub');
  Color get stickyTop => _get('stickyTop');
  Color get stickyBottom => _get('stickyBottom');
  Color get stickyInk => _get('stickyInk');
  Color get capShadow => _get('capShadow');
  Color get capShadowSoft => _get('capShadowSoft');

  /// 横幅式色带的 4 段主色：外壳 / 定位板 / 字母键 / 强调键。
  /// 用户参考图是四个大方块横向排满一整行，所以卡片预览只用这 4 段，
  /// 高亮色（[accent]）留给选中态描边，不占色带宽度。
  List<Color> get bannerColors => <Color>[
        caseColor,
        plateTop,
        capTop,
        acTop,
      ];

  /// 选中态高亮色（卡片描边 / 勾选底色）。
  Color get selectionColor => accent;

  /// 设置页紧凑预览条用：4 段主色 + 末尾高亮色，共 5 段。
  List<Color> get previewColors => <Color>[...bannerColors, accent];

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! KeyboardTheme) return false;
    if (other.id != id || other.name != name || other.builtIn != builtIn) {
      return false;
    }
    for (final ThemeColorSlot s in kThemeColorSlots) {
      if (_get(s.key) != other._get(s.key)) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(
        id,
        name,
        builtIn,
        Object.hashAll(<Object>[
          for (final ThemeColorSlot s in kThemeColorSlots) _get(s.key),
        ]),
      );

  @override
  String toString() => 'KeyboardTheme($id, $name)';
}

/// 由「紧凑覆盖表」构造一份内置主题：
/// 半透明上档符从本层文字色派生，粘滞态沿用强调键配色，避免每套主题都
/// 抄一遍 31 个色值；其余未列色层由 [KeyboardTheme] 构造时补齐。
KeyboardTheme _preset(String id, String name, Map<String, Color> overrides) {
  final Map<String, Color> c = <String, Color>{
    ...kDefaultThemeColors,
    ...overrides,
  };
  c['fnSub'] = c['fnInk']!.withValues(alpha: 0.55);
  c['acSub'] = c['acInk']!.withValues(alpha: 0.60);
  c['stickyTop'] = c['acTop']!;
  c['stickyBottom'] = c['acBottom']!;
  c['stickyInk'] = c['acInk']!;
  return KeyboardTheme(id: id, name: name, builtIn: true, colors: c);
}

/// 内置主题目录。默认主题 = 胡桃木（保留上一版木框 + 奶油键帽）。
class KeyboardThemeCatalog {
  const KeyboardThemeCatalog._();

  static const String builtinPrefix = kBuiltinThemePrefix;
  static const String customPrefix = kCustomThemePrefix;
  static const String defaultId = kDefaultThemeId;

  /// 内置主题列表只读，避免调用方误改目录；自定义主题另存于 [KeyboardThemeStore]。
  static final List<KeyboardTheme> builtIns =
      List<KeyboardTheme>.unmodifiable(_makeBuiltIns());

  static KeyboardTheme get defaultTheme => builtIns.firstWhere(
        (KeyboardTheme t) => t.id == defaultId,
        orElse: () => builtIns.first,
      );

  /// 只查内置主题；非法 id 返回 null（回落逻辑在 [KeyboardThemeStore.load]）。
  static KeyboardTheme? byId(String id) {
    for (final KeyboardTheme t in builtIns) {
      if (t.id == id) return t;
    }
    return null;
  }

  static List<KeyboardTheme> _makeBuiltIns() => <KeyboardTheme>[
        // 0. 默认：与旧版逐值一致。
        KeyboardTheme(
          id: kDefaultThemeId,
          name: '胡桃木',
          builtIn: true,
          colors: kDefaultThemeColors,
        ),
        // 1. Olivia：粉白 + 深灰外壳（Bluke OLIVIA_75 调性）。
        _preset('builtin:olivia', 'Olivia 粉白', <String, Color>{
          'page': Color(0xFF171417),
          'app': Color(0xFF242427),
          'chipBg': Color(0xFF353236),
          'caseColor': Color(0xFF3A3439),
          'ink': Color(0xFFF1E6E6),
          'accent': Color(0xFFE5C4B4),
          'plateTop': Color(0xFF2C282B),
          'plateBottom': Color(0xFF242427),
          'plateEdge': Color(0xFF6A585A),
          'capTop': Color(0xFFF3EDE6),
          'capBottom': Color(0xFFE5E1D8),
          'capInk': Color(0xFF8A5A4E),
          'capEdge': Color(0xFFD7CDC3),
          'capSub': Color(0xFFB08C7E),
          'fnTop': Color(0xFF1B1B1E),
          'fnBottom': Color(0xFF242427),
          'fnInk': Color(0xFFE5C4B4),
          'acTop': Color(0xFFE5C4B4),
          'acBottom': Color(0xFFD8A997),
          'acInk': Color(0xFF242427),
          'capShadow': Color(0xBF241A1A),
        }),
        // 2. Dracula：暗紫 + 玫红强调（DRACULA_75）。
        _preset('builtin:dracula', 'Dracula 暗紫', <String, Color>{
          'page': Color(0xFF0E0F13),
          'app': Color(0xFF1A1B22),
          'chipBg': Color(0xFF282A36),
          'caseColor': Color(0xFF2C2E3B),
          'ink': Color(0xFFF8F8F2),
          'accent': Color(0xFFBD93F9),
          'plateTop': Color(0xFF22232E),
          'plateBottom': Color(0xFF14151A),
          'plateEdge': Color(0xFF44475A),
          'capTop': Color(0xFF34364A),
          'capBottom': Color(0xFF282A36),
          'capInk': Color(0xFFF8F8F2),
          'capEdge': Color(0xFF44475A),
          'capSub': Color(0xFFA9B0C8),
          'fnTop': Color(0xFF1E1F29),
          'fnBottom': Color(0xFF191A22),
          'fnInk': Color(0xFFBD93F9),
          'acTop': Color(0xFFFF79C6),
          'acBottom': Color(0xFFD95FAE),
          'acInk': Color(0xFF14151A),
          'capShadow': Color(0xBF08080C),
        }),
        // 3. Cafe：米灰 + 咖啡木（CAFE_65）。
        _preset('builtin:cafe', 'Cafe 米灰', <String, Color>{
          'page': Color(0xFF171310),
          'app': Color(0xFF2A211A),
          'chipBg': Color(0xFF3F3229),
          'caseColor': Color(0xFF4A3A2E),
          'ink': Color(0xFFF0E6D8),
          'accent': Color(0xFFCD9E70),
          'plateTop': Color(0xFF4A3A2E),
          'plateBottom': Color(0xFF3F3229),
          'plateEdge': Color(0xFF7A6049),
          'capTop': Color(0xFFF1E9DC),
          'capBottom': Color(0xFFE8DECF),
          'capInk': Color(0xFF574338),
          'capEdge': Color(0xFFD2C4B2),
          'capSub': Color(0xFF9A8671),
          'fnTop': Color(0xFF574338),
          'fnBottom': Color(0xFF453329),
          'fnInk': Color(0xFFE8DECF),
          'acTop': Color(0xFFCD9E70),
          'acBottom': Color(0xFFB8855A),
          'acInk': Color(0xFF241C16),
          'capShadow': Color(0xBF2A1D12),
        }),
        // 4. HHKB：灰白键帽 + 一点红（HHKB_60）。
        _preset('builtin:hhkb', 'HHKB 灰白', <String, Color>{
          'page': Color(0xFF141517),
          'app': Color(0xFF232427),
          'chipBg': Color(0xFF33353A),
          'caseColor': Color(0xFF3A3C40),
          'ink': Color(0xFFE7EBEF),
          'accent': Color(0xFFD96A6A),
          'plateTop': Color(0xFF34363A),
          'plateBottom': Color(0xFF2E2F32),
          'plateEdge': Color(0xFF6C6E72),
          'capTop': Color(0xFFF7F8FA),
          'capBottom': Color(0xFFF0F1F4),
          'capInk': Color(0xFF1C1D1F),
          'capEdge': Color(0xFFCFD2D6),
          'capSub': Color(0xFF8B8E92),
          'fnTop': Color(0xFF4C4D50),
          'fnBottom': Color(0xFF3E3F42),
          'fnInk': Color(0xFFF0F1F4),
          'acTop': Color(0xFFD11A2A),
          'acBottom': Color(0xFFB31523),
          'acInk': Color(0xFFFFFFFF),
          'capShadow': Color(0xBF1A1A1C),
        }),
        // 5. Oblivion：深灰 + 橙（OBLIVION_75）。
        _preset('builtin:oblivion', 'Oblivion 深灰橙', <String, Color>{
          'page': Color(0xFF121212),
          'app': Color(0xFF1E1E1E),
          'chipBg': Color(0xFF2C2C2C),
          'caseColor': Color(0xFF333333),
          'ink': Color(0xFFE7EBEF),
          'accent': Color(0xFFD64827),
          'plateTop': Color(0xFF2A2A2A),
          'plateBottom': Color(0xFF1E1E1E),
          'plateEdge': Color(0xFF4D4D4D),
          'capTop': Color(0xFFE2E1DD),
          'capBottom': Color(0xFFD7D6D2),
          'capInk': Color(0xFF3A3A3A),
          'capEdge': Color(0xFFBDBCB7),
          'capSub': Color(0xFF7A7973),
          'fnTop': Color(0xFF4D4D4D),
          'fnBottom': Color(0xFF3D3D3D),
          'fnInk': Color(0xFFD7D6D2),
          'acTop': Color(0xFFD64827),
          'acBottom': Color(0xFFB93C20),
          'acInk': Color(0xFF2E2E2E),
          'capShadow': Color(0xBF111111),
        }),
        // 6. Mizu：靛蓝 + 冰蓝（MIZU_65）。
        _preset('builtin:mizu', 'Mizu 蓝白', <String, Color>{
          'page': Color(0xFF0F1622),
          'app': Color(0xFF1B263B),
          'chipBg': Color(0xFF243746),
          'caseColor': Color(0xFF2A4054),
          'ink': Color(0xFFE7EBEF),
          'accent': Color(0xFF7EC8E3),
          'plateTop': Color(0xFF243746),
          'plateBottom': Color(0xFF1B263B),
          'plateEdge': Color(0xFF4A6B82),
          'capTop': Color(0xFFCDE7F5),
          'capBottom': Color(0xFFB7D8EB),
          'capInk': Color(0xFF243746),
          'capEdge': Color(0xFF9CC0D6),
          'capSub': Color(0xFF5B7C92),
          'fnTop': Color(0xFF243746),
          'fnBottom': Color(0xFF1C2C3C),
          'fnInk': Color(0xFFF8F7F3),
          'acTop': Color(0xFFF8F7F3),
          'acBottom': Color(0xFFDFE4E3),
          'acInk': Color(0xFF243746),
          'capShadow': Color(0xBF0D1622),
        }),
        // 7. Laser：紫底 + 青字 + 品红强调（LASER_75）。
        _preset('builtin:laser', 'Laser 霓虹', <String, Color>{
          'page': Color(0xFF120B1E),
          'app': Color(0xFF1E1330),
          'chipBg': Color(0xFF26204B),
          'caseColor': Color(0xFF2F2260),
          'ink': Color(0xFFE7EBEF),
          'accent': Color(0xFF00E5FF),
          'plateTop': Color(0xFF26204B),
          'plateBottom': Color(0xFF1E1330),
          'plateEdge': Color(0xFF4A3C86),
          'capTop': Color(0xFF3A2488),
          'capBottom': Color(0xFF2F1C75),
          'capInk': Color(0xFF00E5FF),
          'capEdge': Color(0xFF5A48A8),
          'capSub': Color(0xFF8FA8D8),
          'fnTop': Color(0xFF26204B),
          'fnBottom': Color(0xFF1C1838),
          'fnInk': Color(0xFFE0A0C0),
          'acTop': Color(0xFFCE234E),
          'acBottom': Color(0xFFA81C40),
          'acInk': Color(0xFFFFFFFF),
          'capShadow': Color(0xBF0A0614),
        }),
      ];
}

/// 主题的本地持久化与查询。所有 API 都是异步的（shared_preferences）。
class KeyboardThemeStore {
  static const String selectedIdKey = 'movo_keyboard_theme_id';
  static const String customThemesKey = 'movo_keyboard_custom_themes';

  Future<SharedPreferences> _prefs() => SharedPreferences.getInstance();

  /// 已保存的自定义主题（按名称排序）；解析失败一律返回空列表，不影响主功能。
  Future<List<KeyboardTheme>> customThemes() async {
    final SharedPreferences prefs = await _prefs();
    final String raw = prefs.getString(customThemesKey) ?? '';
    if (raw.isEmpty) return <KeyboardTheme>[];
    try {
      final Object? decoded = jsonDecode(raw);
      if (decoded is! List) return <KeyboardTheme>[];
      final List<KeyboardTheme> out = <KeyboardTheme>[];
      for (final Object? item in decoded) {
        if (item is! Map) continue;
        final KeyboardTheme t =
            KeyboardTheme.fromJson(Map<String, dynamic>.from(item));
        if (!t.id.startsWith(kCustomThemePrefix)) continue;
        out.add(t);
      }
      out.sort((KeyboardTheme a, KeyboardTheme b) =>
          a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      return out;
    } catch (_) {
      return <KeyboardTheme>[];
    }
  }

  Future<void> _writeCustom(List<KeyboardTheme> themes) async {
    final SharedPreferences prefs = await _prefs();
    await prefs.setString(
      customThemesKey,
      jsonEncode(themes.map((KeyboardTheme t) => t.toJson()).toList()),
    );
  }

  /// 内置 + 自定义，选择面板与 byId 都走这里。
  Future<List<KeyboardTheme>> allThemes() async {
    final List<KeyboardTheme> customs = await customThemes();
    return <KeyboardTheme>[...KeyboardThemeCatalog.builtIns, ...customs];
  }

  /// 按 id 找主题（含自定义）；找不到返回 null，交给调用方回落。
  Future<KeyboardTheme?> byId(String id) async {
    if (id.isEmpty) return null;
    for (final KeyboardTheme t in await allThemes()) {
      if (t.id == id) return t;
    }
    return null;
  }

  /// 当前选中主题。非法 / 已被删除的 id 一律回落默认主题。
  Future<KeyboardTheme> load() async {
    final SharedPreferences prefs = await _prefs();
    final String id = prefs.getString(selectedIdKey) ?? kDefaultThemeId;
    return await byId(id) ?? KeyboardThemeCatalog.defaultTheme;
  }

  /// 持久化选中 id；非法 id 写回默认，避免下次启动又读到脏值。
  Future<void> select(String id) async {
    final KeyboardTheme t = await byId(id) ?? KeyboardThemeCatalog.defaultTheme;
    final SharedPreferences prefs = await _prefs();
    await prefs.setString(selectedIdKey, t.id);
  }

  /// 新增 / 覆盖一份自定义主题（同 id 覆盖）。内置主题不可写。
  Future<KeyboardTheme> save(KeyboardTheme theme) async {
    if (!theme.id.startsWith(kCustomThemePrefix)) {
      throw ArgumentError(
          '自定义主题 id 必须以 $kCustomThemePrefix 开头：${theme.id}');
    }
    final String clean =
        theme.name.trim().isEmpty ? '自定义主题' : theme.name.trim();
    final KeyboardTheme normalized = theme.rebrand(
      name: clean.length > 40 ? clean.substring(0, 40) : clean,
      builtIn: false,
    );
    final List<KeyboardTheme> all = await customThemes();
    all.removeWhere((KeyboardTheme t) => t.id == normalized.id);
    all.add(normalized);
    await _writeCustom(all);
    return normalized;
  }

  /// 删除自定义主题；内置主题不可删。若删的是当前选中项，自动回落默认。
  Future<void> delete(String id) async {
    if (!id.startsWith(kCustomThemePrefix)) return;
    final List<KeyboardTheme> all = await customThemes();
    all.removeWhere((KeyboardTheme t) => t.id == id);
    await _writeCustom(all);
    final SharedPreferences prefs = await _prefs();
    if (prefs.getString(selectedIdKey) == id) {
      await prefs.setString(selectedIdKey, kDefaultThemeId);
    }
  }
}

/// 全局主题状态：ValueNotifier 广播当前主题，键盘屏与设置页都监听同一个单例。
/// 只在真正换主题（或编辑当前主题）时通知，报文路径完全没有依赖。
class KeyboardThemeController extends ValueNotifier<KeyboardTheme> {
  KeyboardThemeController._() : super(KeyboardThemeCatalog.defaultTheme);

  static final KeyboardThemeController instance = KeyboardThemeController._();

  /// 暴露给选择面板做持久化查询。
  final KeyboardThemeStore store = KeyboardThemeStore();

  /// 平台通道未就绪 / 存储损坏时不能让键盘页起不来：所有读写都兜底，
  /// 最坏情况只是本次会话能换肤、重启后不记住，不影响发报文。
  Future<KeyboardTheme> _read() async {
    try {
      return await store.load();
    } catch (_) {
      return KeyboardThemeCatalog.defaultTheme;
    }
  }

  Future<List<KeyboardTheme>> _all() async {
    try {
      return await store.allThemes();
    } catch (_) {
      return KeyboardThemeCatalog.builtIns;
    }
  }

  /// 从磁盘读回选中主题（页面初始化时调一次即可）。
  Future<void> load() async {
    value = await _read();
  }

  /// 选中主题：先持久化再广播，保证「选完立即生效」且重启后保持。
  Future<void> select(String id) async {
    try {
      await store.select(id);
    } catch (_) {
      // 写盘失败不阻断本次会话换肤。
    }
    final List<KeyboardTheme> all = await _all();
    value = all.firstWhere(
      (KeyboardTheme t) => t.id == id,
      orElse: () => KeyboardThemeCatalog.defaultTheme,
    );
  }

  /// 保存自定义主题并立即应用（新建 / 编辑都走这里）。
  Future<void> saveCustom(KeyboardTheme theme) async {
    KeyboardTheme saved = theme;
    try {
      saved = await store.save(theme);
      await store.select(saved.id);
    } catch (_) {
      // 同上：内存里仍然生效。
    }
    value = saved;
  }

  /// 删除自定义主题并刷新当前主题。
  Future<void> delete(String id) async {
    try {
      await store.delete(id);
    } catch (_) {
      // 同上。
    }
    value = await _read();
  }

  Future<List<KeyboardTheme>> themes() => _all();
}
