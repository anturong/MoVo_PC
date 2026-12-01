import 'dart:math' as math;

import 'hid_codes.dart';

/// 数据驱动键位表：两套版式（带 F 行 / 无 F 行），16 列。
/// 版式来自设计稿 `键盘1-带F行版.html` / `键盘2-无F行版.html`；
/// 网格模型对齐 Bluke / KLE（`ui/KeyboardLayouts.kt`）的**全局单位坐标**：
/// 所有行共用同一个 u，因此列与列严格对齐、键帽恒为正方形；
/// **行与行之间有 [kRowGap] = 0.25 单位的垂直间隔**（KLE 的 `{y:0.25}`），
/// 整板高宽比与 Bluke 原版一致（带 F 行 16u × 7.25u，无 F 行 16u × 6u）。
///
/// 改键位只改本文件，渲染与报文都不写死任何键帽。

enum KeyVisual { normal, fn, accent }

/// 行间垂直间隔（KLE `{y:0.25}`），单位 = 一个字母键宽。
const double kRowGap = 0.25;

/// 板内四周「虚拟边距」总量，单位 = 一个字母键宽（每边各 [kBoardEdgeUnits]/2）。
/// 键帽的 0.8 描边、圆角与两层阴影需要这点余量，否则 `Stack` 硬裁剪会把
/// 右列 / 底行切掉一条边。放在这里供渲染层与回归测试共用同一个常量。
const double kBoardEdgeUnits = 0.16;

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
  /// 由当前宿主能力表（host_capability.dart）按兜底顺序解析实际报文，
  /// 诊断弹窗可现场切换预设包。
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

  /// 整板总高（含行间隔）：n 行 = n * (1 + kRowGap) - kRowGap。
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
    // 行坐标编入间隔（KLE {y:0.25}）：第 r 行的 y = r * (1 + kRowGap)，
    // 键帽仍是 1×1 正方形单位，渲染侧按包围盒算 u 即可，无需特殊处理。
    final double y = r * (1 + kRowGap);
    double x = 0;
    for (final _C c in row) {
      final bool plain = c.nav == null && c.mod == null;
      out.add(KeyDef(
        x: x,
        y: y,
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
    rows: rows.length * (1 + kRowGap) - kRowGap,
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

/// 键帽文案字号下限：比这还小就看不清了，宁可变短文案也不硬塞。
const double kKeycapMinFontSize = 7.0;

/// 是否「全角」字符（CJK 表意文字 / 假名 / 谚文 / 全角标点）。
///
/// 只用于字号估算，不追求 Unicode 全覆盖，但要把中日常用区全部算进去。
bool isWideRune(int rune) =>
    (rune >= 0x1100 && rune <= 0x115F) || // 谚文字母
    (rune >= 0x2E80 && rune <= 0x303E) || // CJK 部首 / 中文标点
    (rune >= 0x3041 && rune <= 0x33FF) || // 假名 / CJK 兼容
    (rune >= 0x3400 && rune <= 0x4DBF) || // CJK 扩展 A
    (rune >= 0x4E00 && rune <= 0x9FFF) || // CJK 基本区
    (rune >= 0xA000 && rune <= 0xA4CF) || // 彝文
    (rune >= 0xAC00 && rune <= 0xD7A3) || // 谚文音节
    (rune >= 0xF900 && rune <= 0xFAFF) || // CJK 兼容表意文字
    (rune >= 0xFE30 && rune <= 0xFE6F) || // CJK 兼容形式
    (rune >= 0xFF00 && rune <= 0xFF60) || // 全角 ASCII / 全角标点
    (rune >= 0xFFE0 && rune <= 0xFFE6) || // 全角符号
    (rune >= 0x20000 && rune <= 0x3FFFD); // CJK 扩展 B 及以后

/// 一段键帽文案的「等效 em 宽度」。
///
/// 老实现一律按 `0.62em/字` 估算，对中文**严重低估**（中文是全角，实际 1em/字），
/// 于是字号被算大：`maxLines: 1 + ellipsis` 在 1u 宽的键帽里装不下，
/// 真机上 Fn 层 F1–F8 的中文图例（静音 / 音量- / 上一曲 …）表现为
/// **整排键帽空白**（连省略号都排不下），而不是「被截断」。
///
/// 现在按字符类别分三类估：全角 1.0em、空格 0.35em、拉丁/数字/ASCII 0.66em
/// （0.66 取 Roboto 半粗体大写+小写平均推进的上界，给 Home/PgUp 这类
/// 大写混合键名留余量；字号仍由渲染层 FittedBox 兜底）。
double legendEmWidth(String text) {
  double em = 0;
  for (final int rune in text.runes) {
    if (isWideRune(rune)) {
      em += 1.0;
    } else if (rune == 0x20) {
      em += 0.35;
    } else {
      em += 0.66;
    }
  }
  return em;
}

/// 键帽文案字号：让整串 [legend] 在 [keyW] 宽的键帽里排成一行所需的字号，
/// 同时不超过 [u] 的比例上限（Fn 图例再小一档，因为两三个中文要挤进 1u）。
///
/// [keyW] 传**键帽实际宽度**（`k.w * u - gap`），不是槽位宽度 `k.w * u`：
/// 后者多算了 1 个 gap，会让字号偏大一档。返回值为「装得下」的字号，
/// 不再有 `max(8.0, ...)` 那种硬下限——那个下限正是老 Bug 的放大器：
/// 装不下的字号被抬到 8px，结果整串文案被 ellipsis 吃光。
double keycapFontSize(
  String legend,
  double u,
  double keyW, {
  bool fnLayer = false,
}) {
  // 边框 0.8×2 + letterSpacing 0.1/字 + 抗锯齿余量。
  final double textW = math.max(1.0, keyW - math.max(2.0, u * 0.07));
  final double em = legendEmWidth(legend);
  // letterSpacing 是固定 0.1 逻辑像素/字，与字号无关：先从可用宽度里扣掉，
  // 再按 em 折算字号，否则 4–6 字符的键名一开始就顶到上限、被裁最后一笔。
  final double spacing = 0.1 * legend.runes.length;
  final double usable = math.max(1.0, textW - spacing);
  final double fit = em <= 0 ? u * 0.34 : usable / em;
  final double ceiling = u * (fnLayer ? 0.26 : 0.34);
  return math.min(ceiling, fit);
}

/// 键帽上最终要画的文案 + 字号。由 [resolveKeycapLegend] 决定，渲染层直接用。
class KeycapLegend {
  const KeycapLegend(this.text, this.fontSize, {required this.fnLayer});

  /// 实际画出来的文案。
  final String text;

  /// 实际字号（已按「装得下」算好，调用方不要再抬下限）。
  final double fontSize;

  /// 是否显示的是 Fn 层图例（决定是否隐藏上档符号 `sub`）。
  final bool fnLayer;
}

/// 决定键帽文案：Fn 层图例装得下就用图例；装不下或小到看不清就**退回键名**
/// （例如 F5 的「播放」放不下就显示「F5」）。
///
/// 这条兜底是硬要求：任何情况下键帽都不允许空白——老实现字号被
/// `max(8.0, …)` 抬到装不下，整串文案被 ellipsis 吃光，真机就是整排空白键。
KeycapLegend resolveKeycapLegend({
  required String label,
  required String? fnLegend,
  required double u,
  required double keyW,
}) {
  if (fnLegend == null || fnLegend.isEmpty) {
    return KeycapLegend(
      label,
      keycapFontSize(label, u, keyW),
      fnLayer: false,
    );
  }
  final double size = keycapFontSize(fnLegend, u, keyW, fnLayer: true);
  if (size < kKeycapMinFontSize) {
    return KeycapLegend(label, keycapFontSize(label, u, keyW), fnLayer: false);
  }
  return KeycapLegend(fnLegend, size, fnLayer: true);
}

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


/// PC 专用 75% 布局（用户记忆中的 Bluke Inline 75% 排版，2026-11-16）。
///
/// 与 [kLayoutFull] **同一套 _layoutOf/KLE 网格与键帽样式**（排版系统零改动），
/// 差异只在"TV 适配时被换掉的那几键"：
///   - 右列：TV 版是遥控键（桌面/语音/静音/播放），PC 版还原
///     Home / PgUp / PgDn / End（键盘页真键码，PC 上即导航语义）；
///   - 底行：TV 版标题位是电视菜单键，PC 版还原 Win（GUI 修饰键 kModLWin）。
/// F 行 / 字母区 / 方向键与 TV 版完全一致（共用同一批行构造函数）。
final KeyLayout kLayoutPc75 = _layoutOf(
  'pc75',
  'PC 75%',
  '6 行 · F1–F12 + Home/PgUp/PgDn/End 导航列 + Win',
  <List<_C>>[
    <_C>[
      const _C(1, 'Esc', visual: KeyVisual.accent, nav: 'back'),
      for (int i = 1; i <= 12; i++) _C(1, 'F$i', visual: KeyVisual.fn),
      const _C(1, 'PrtSc', visual: KeyVisual.fn),
      const _C(1, 'Scroll', visual: KeyVisual.fn),
      const _C(1, 'Delete', visual: KeyVisual.fn),
    ],
    <_C>[
      ..._digitRow(esc: false),
      const _C(1, 'Home', visual: KeyVisual.fn),
    ],
    <_C>[
      ..._letterRow2(),
      const _C(1, 'PgUp', visual: KeyVisual.fn),
    ],
    <_C>[
      ..._letterRow3(),
      const _C(1, 'PgDn', visual: KeyVisual.fn),
    ],
    <_C>[
      ..._letterRow4(),
      const _C(1, 'End', visual: KeyVisual.fn),
    ],
    <_C>[
      const _C(1, 'Ctrl', visual: KeyVisual.fn, mod: kModLCtrl),
      const _C(1, 'Win', visual: KeyVisual.fn, mod: kModLWin),
      const _C(1, 'Alt', visual: KeyVisual.fn, mod: kModLAlt),
      const _C(7, '', hid: 'Space'),
      const _C(1, 'Alt', visual: KeyVisual.fn, mod: kModRAlt),
      const _C(1, 'Fn', visual: KeyVisual.fn),
      const _C(1, 'Ctrl', visual: KeyVisual.fn, mod: kModRCtrl),
      const _C(1, '\u2190', visual: KeyVisual.accent, nav: 'left'),
      const _C(1, '\u2193', visual: KeyVisual.accent, nav: 'down'),
      const _C(1, '\u2192', visual: KeyVisual.accent, nav: 'right'),
    ],
  ],
);

final List<KeyLayout> kKeyLayouts = <KeyLayout>[kLayoutFull, kLayoutPc75, kLayoutSlim];
