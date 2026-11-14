import 'hid_codes.dart';

/// 数据驱动键位表：两套版式（带 F 行 / 无 F 行），16 列。
/// 版式来自设计稿 `键盘1-带F行版.html` / `键盘2-无F行版.html`；
/// 网格模型沿用 Bluke（`ui/KeyboardLayouts.kt`）的**全局单位坐标**：
/// 所有行共用同一个 u，因此列与列严格对齐、键帽恒为正方形。
///
/// 改键位只改本文件，渲染与报文都不写死任何键帽。

enum KeyVisual { normal, fn, accent }

class KeyDef {
  /// 全局网格坐标，单位是「一个字母键宽」。
  final double x;
  final double y;
  final double w;
  final double h;

  final String label;

  /// 键帽上档符号（`1 !` 里那个 `!`），仅显示，不发报文。
  final String sub;

  final KeyVisual visual;

  /// 普通键：直接发出的报文。
  final HidAction? action;

  /// 导航键角色：up / down / left / right / ok / back / home。
  /// 由当前 NavScheme 决定实际报文，界面上可在电视现场切换。
  final String? navRole;

  /// 粘性修饰键（Shift / Ctrl / Alt），按住时并入 modifier 字节。
  final int? modifier;

  /// 本地功能键（M）：不发任何报文，只切本机界面（触控板）。
  final bool local;

  const KeyDef({
    required this.x,
    required this.y,
    required this.w,
    required this.h,
    required this.label,
    this.sub = '',
    this.visual = KeyVisual.normal,
    this.action,
    this.navRole,
    this.modifier,
    this.local = false,
  });
}

class KeyLayout {
  final String id;

  /// 顶栏 chip 上的文案。
  final String label;
  final String description;
  final double cols;
  final double rows;
  final List<KeyDef> keys;

  const KeyLayout({
    required this.id,
    required this.label,
    required this.description,
    required this.cols,
    required this.rows,
    required this.keys,
  });
}

/// 键位表里的一格：[w] 是宽度（单位 u），[hid] 显式指定 HID 表中的键名
/// （用于 `Space`、`Caps Lock` 这类显示文案与键名不一致的键）。
class _C {
  final double w;
  final String label;
  final String sub;
  final KeyVisual visual;
  final String? nav;
  final int? mod;
  final String? hid;
  /// 直接指定 Consumer usage（0x00xx / 0x02xx）。有值时覆盖 [hid]。
  /// 电视只认 Consumer 页的那几个「遥控器键」，键盘页里同名键在 TV 上等于空键：
  /// Home(0x4A)→MOVE_HOME（光标到行首，不回桌面）、PgUp/PgDn/End 无人处理、
  /// PrtSc/Scroll 在 Android 侧连映射都没有。
  final int? ac;

  const _C(
    this.w,
    this.label, {
    this.sub = '',
    this.visual = KeyVisual.normal,
    this.nav,
    this.mod,
    this.hid,
    this.ac,
  });
}

HidAction? _kbFor(String name) {
  if (name.isEmpty) return null;
  final String key = name == 'Caps Lock' ? 'Caps' : name;
  final int? code = kHidKeyCodes[key] ?? kHidKeyCodes[key.toLowerCase()];
  return code == null ? null : HidAction.keyboard(code);
}

KeyLayout _layoutOf(
  String id,
  String label,
  String description,
  List<List<_C>> rows,
) {
  final List<KeyDef> out = <KeyDef>[];
  double cols = 0;
  for (int r = 0; r < rows.length; r++) {
    final List<_C> row = rows[r];
    double total = 0;
    for (final _C c in row) {
      total += c.w;
    }
    if (total > cols) cols = total;
    double x = 0;
    for (final _C c in row) {
      final bool plain = c.nav == null && c.mod == null;
      out.add(KeyDef(
        x: x,
        y: r.toDouble(),
        w: c.w,
        h: 1,
        label: c.label,
        sub: c.sub,
        visual: c.visual,
        action: c.ac != null
            ? HidAction.consumer(c.ac!)
            : (plain ? _kbFor(c.hid ?? c.label) : null),
        navRole: c.nav,
        modifier: c.mod,
        local: false,
      ));
      x += c.w;
    }
  }
  return KeyLayout(
    id: id,
    label: label,
    description: description,
    cols: cols,
    rows: rows.length.toDouble(),
    keys: out,
  );
}

/// 上档符号（仅显示，靠 Shift 粘滞出符号，和实体键盘一致）。
const List<String> _shiftDigits = <String>[
  '!', '@', '#', r'$', '%', '^', '&', '*', '(', ')',
];

/// 数字行：` / 1..0 / - = / Backspace，固定 16u（两种版式共用，列完全对齐）。
/// [esc] 为 false 时行首不再放 Esc（带 F 行版式里 Esc 已在 F 行首格，
/// 两处都写会得到「两个 Esc」，并把整表撑到 17u）；
/// [backspace] 用来把省下的 1u 补回去，保住 16u 的整齐右边界。
List<_C> _digitRow({bool esc = true, double backspace = 2}) => <_C>[
      if (esc) const _C(1, 'Esc', visual: KeyVisual.accent, nav: 'back'),
      const _C(1, '`', sub: '~'),
      for (int i = 1; i <= 9; i++) _C(1, '$i', sub: _shiftDigits[i - 1]),
      const _C(1, '0', sub: ')'),
      const _C(1, '-', sub: '\u2212'),
      const _C(1, '=', sub: '+'),
      _C(backspace, 'Backspace', visual: KeyVisual.fn),
    ];

List<_C> _letterRow2() => <_C>[
      const _C(1.5, 'Tab', visual: KeyVisual.fn),
      for (final String c in 'qwertyuiop'.split('')) _C(1, c),
      const _C(1, '[', sub: '{'),
      const _C(1, ']', sub: '}'),
      const _C(1.5, r'\', sub: '|'),
    ];

List<_C> _letterRow3() => <_C>[
      const _C(1.75, 'Caps Lock', visual: KeyVisual.fn, hid: 'Caps'),
      for (final String c in 'asdfghjkl'.split('')) _C(1, c),
      const _C(1, ';', sub: ':'),
      const _C(1, "'", sub: '"'),
      // 电视上回车无效：这个橙色大键发的是「遥控确认」（navRole: ok）。
      const _C(2.25, 'Enter', visual: KeyVisual.accent, nav: 'ok'),
    ];

List<_C> _letterRow4() => <_C>[
      const _C(2.25, 'Shift', visual: KeyVisual.fn, mod: kModLShift),
      for (final String c in 'zxcvbnm'.split('')) _C(1, c),
      const _C(1, ',', sub: '<'),
      const _C(1, '.', sub: '>'),
      const _C(1, '/', sub: '?'),
      const _C(1.75, 'Shift', visual: KeyVisual.fn, mod: kModRShift),
      const _C(1, '\u2191', visual: KeyVisual.accent, nav: 'up'),
    ];

List<_C> _bottomRow() => <_C>[
      const _C(1, 'Ctrl', visual: KeyVisual.fn, mod: kModLCtrl),
      // MoVo 的位置放电视菜单键：HID 0x65(Application) → Linux KEY_COMPOSE(127)
      // → Android KEYCODE_MENU。长按菜单 = 设置，是 TV 上真按得动的键。
      // 触控板入口改由左侧竖条「触控板」承担，不再占这一格。
      const _C(1, '菜单', visual: KeyVisual.accent, hid: 'Menu'),
      const _C(1, 'Alt', visual: KeyVisual.fn, mod: kModLAlt),
      const _C(7, '', hid: 'Space'),
      const _C(1, 'Alt', visual: KeyVisual.fn, mod: kModRAlt),
      const _C(1, 'Fn', visual: KeyVisual.fn),
      const _C(1, 'Ctrl', visual: KeyVisual.fn, mod: kModRCtrl),
      const _C(1, '\u2190', visual: KeyVisual.accent, nav: 'left'),
      const _C(1, '\u2193', visual: KeyVisual.accent, nav: 'down'),
      const _C(1, '\u2192', visual: KeyVisual.accent, nav: 'right'),
    ];

/// Fn 层：按住 Fn，F 行换成电视真正吃得下的 Consumer 键（Bluke 同款做法）。
/// 全部 usage ≤ 0x3FF，落在现有描述符的 Logical Maximum 之内，无需改描述符。
const Map<String, String> _fnLegends = <String, String>{
  'F1': '静音',
  'F2': '音量-',
  'F3': '音量+',
  'F4': '上一曲',
  'F5': '播放',
  'F6': '下一曲',
  'F7': '亮度-',
  'F8': '亮度+',
  'F12': '休眠',
};

const Map<String, HidAction> _fnActions = <String, HidAction>{
  'F1': HidAction.consumer(ConsumerUsage.mute),
  'F2': HidAction.consumer(ConsumerUsage.volumeDown),
  'F3': HidAction.consumer(ConsumerUsage.volumeUp),
  'F4': HidAction.consumer(ConsumerUsage.previousTrack),
  'F5': HidAction.consumer(ConsumerUsage.playPause),
  'F6': HidAction.consumer(ConsumerUsage.nextTrack),
  'F7': HidAction.consumer(ConsumerUsage.brightnessDown),
  'F8': HidAction.consumer(ConsumerUsage.brightnessUp),
  'F12': HidAction.consumer(ConsumerUsage.sleep),
};

/// 按住 Fn 时该键帽改显示的文案；null 表示不变。
String? fnLegendOf(String label) => _fnLegends[label];

/// 按住 Fn 时该键实际发什么；null 表示这一键没有 Fn 层。
HidAction? fnActionOf(String label) => _fnActions[label];

/// 版式一：带 F 行（6 行 × 16 列，每行严格对齐到 16u）。
/// 版式照设计稿：右列（第 16 列）Delete / Home / PgUp / PgDn / End 上下对齐。
/// 但设计稿这几个键在 TV 上全是空键（Home→MOVE_HOME 只把光标移到行首，
/// PgUp/PgDn/End 无人处理），所以保留格子、换成 Consumer 真键：
/// 桌面(AC Home) · 语音搜索(AC Search) · 静音 · 播放暂停。
final KeyLayout kLayoutFull = _layoutOf(
  'full',
  '带 F 行',
  '6 行 · F1–F12 + 右列遥控键',
  <List<_C>>[
    <_C>[
      const _C(1, 'Esc', visual: KeyVisual.accent, nav: 'back'),
      for (int i = 1; i <= 12; i++) _C(1, 'F$i', visual: KeyVisual.fn),
      const _C(1, 'PrtSc', visual: KeyVisual.fn),
      const _C(1, 'Scroll', visual: KeyVisual.fn),
      const _C(1, 'Delete', visual: KeyVisual.fn),
    ],
    <_C>[
      // Esc 已在 F 行首格，这里不能再来一个（否则整行 17u、Home 被挤到面板外）。
      ..._digitRow(esc: false),
      const _C(1, '桌面', visual: KeyVisual.fn, ac: ConsumerUsage.acHome),
    ],
    <_C>[
      ..._letterRow2(),
      const _C(1, '语音', visual: KeyVisual.fn, ac: ConsumerUsage.acSearch),
    ],
    <_C>[
      ..._letterRow3(),
      const _C(1, '静音', visual: KeyVisual.fn, ac: ConsumerUsage.mute),
    ],
    <_C>[
      ..._letterRow4(),
      const _C(1, '播放', visual: KeyVisual.fn, ac: ConsumerUsage.playPause),
    ],
    <_C>[..._bottomRow()],
  ],
);

/// 版式二：无 F 行（5 行 × 16 列）。Esc 留在数字行首格，
/// 右列 Delete / 语音 / 播放 三格补齐 16u，键帽更高更方。
final KeyLayout kLayoutSlim = _layoutOf(
  'slim',
  '无 F 行',
  '5 行 · 键帽更高更方',
  <List<_C>>[
    <_C>[..._digitRow()],
    <_C>[
      ..._letterRow2(),
      const _C(1, 'Delete', visual: KeyVisual.fn),
    ],
    <_C>[
      ..._letterRow3(),
      const _C(1, '语音', visual: KeyVisual.fn, ac: ConsumerUsage.acSearch),
    ],
    <_C>[
      ..._letterRow4(),
      const _C(1, '播放', visual: KeyVisual.fn, ac: ConsumerUsage.playPause),
    ],
    <_C>[..._bottomRow()],
  ],
);

final List<KeyLayout> kKeyLayouts = <KeyLayout>[kLayoutFull, kLayoutSlim];
