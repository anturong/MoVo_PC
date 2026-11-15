import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../bt/keyboard_theme.dart';

/// 键盘主题的选择 / 编辑 UI。
///
/// 键盘屏顶栏的「主题 chip」和设置页「键盘外观」分组共用这里的两个
/// bottom sheet，都走 [KeyboardThemeController] 单例：选中即持久化并广播，
/// 两处行为完全一致，不需要层层回调传主题。
///
/// 不引第三方颜色选择器：自定义配色用 [kThemeSwatches] 的一组预设色值网格。
///
/// 有意保留：本文件的**选择器外壳**（sheet 底色 `0xFF1B2229`、卡片 `0xFF232B33`、
/// 分隔线灰阶）以及所有琥珀色 `0xFFE0A463` 的选中/按钮高亮都是固定的系统层配色，
/// 不随当前键盘主题变化。理由：bottom sheet 属于 App 的设置 UI 而非键盘板面，
/// 固定深色底 + 固定琥珀强调色能保证在任意皮肤（含 Dracula / Laser 等暗色主题）
/// 下文字与控件都有稳定对比度，也不会出现「在浅色主题上琥珀按钮看不清」的问题。
/// 随主题变化的是列表卡片的横幅色带预览、选中态描边/勾选（用主题 accent）
/// 与编辑器的键帽实时预览；卡片外壳与常规按钮高亮仍是固定系统色。

/// 色板里的一格：名字 + 色值。
class ThemeSwatch {
  const ThemeSwatch(this.name, this.color);

  final String name;
  final Color color;
}

/// 预设色板（覆盖木色 / 奶油 / 灰阶 / 糖果 / 暗色 / 荧光），
/// 每个色层都可以从这 26 个值里挑一个。
const List<ThemeSwatch> kThemeSwatches = <ThemeSwatch>[
  ThemeSwatch('奶油白', Color(0xFFF6EEE1)),
  ThemeSwatch('米灰', Color(0xFFE8DECF)),
  ThemeSwatch('纯白', Color(0xFFF8F8F2)),
  ThemeSwatch('浅灰', Color(0xFFD7D6D2)),
  ThemeSwatch('银灰', Color(0xFFB7C0C7)),
  ThemeSwatch('中灰', Color(0xFF4D4D4D)),
  ThemeSwatch('深灰', Color(0xFF2E2F32)),
  ThemeSwatch('炭黑', Color(0xFF1E1E1E)),
  ThemeSwatch('纯黑', Color(0xFF0B1015)),
  ThemeSwatch('墨褐', Color(0xFF3A2D21)),
  ThemeSwatch('胡桃木', Color(0xFF4F3B2B)),
  ThemeSwatch('深木', Color(0xFF42301F)),
  ThemeSwatch('木边', Color(0xFF7B5F47)),
  ThemeSwatch('咖啡', Color(0xFF574338)),
  ThemeSwatch('焦糖', Color(0xFFCD9E70)),
  ThemeSwatch('琥珀', Color(0xFFE0A463)),
  ThemeSwatch('橙红', Color(0xFFD64827)),
  ThemeSwatch('正红', Color(0xFFD11A2A)),
  ThemeSwatch('藕粉', Color(0xFFE5C4B4)),
  ThemeSwatch('玫红', Color(0xFFFF79C6)),
  ThemeSwatch('暗紫', Color(0xFF282A36)),
  ThemeSwatch('紫罗兰', Color(0xFFBD93F9)),
  ThemeSwatch('靛蓝', Color(0xFF1B263B)),
  ThemeSwatch('冰蓝', Color(0xFFB7D8EB)),
  ThemeSwatch('青', Color(0xFF00E5FF)),
  ThemeSwatch('荧光绿', Color(0xFF3FD07C)),
];

/// 主题配色预览。
///
/// * 默认（非 compact）= **横幅式**：4 段主色（外壳 / 定位板 / 字母键 /
///   强调键）用 `Expanded` 铺满卡片整行、高 44dp，段间 2px 缝，就是用户
///   参考图里「四个大方块横向排满一整行」的效果；
/// * `compact` = 设置页的紧凑预览条：5 段（4 主色 + 高亮色）、高 16dp；
/// * `height` 可覆盖色带高度：横屏网格卡片传 34dp，其余不变。
class ThemeSwatchPreview extends StatelessWidget {
  const ThemeSwatchPreview({
    super.key,
    required this.theme,
    this.compact = false,
    this.height,
  });

  final KeyboardTheme theme;
  final bool compact;

  /// 色带高度覆盖值；不传时横幅 44dp、compact 16dp。
  /// 横屏单行横排卡片传 32dp，4 段主色仍铺满卡宽。
  final double? height;

  @override
  Widget build(BuildContext context) {
    final bool banner = !compact;
    final List<Color> colors = banner ? theme.bannerColors : theme.previewColors;
    final double bandHeight = height ?? (banner ? 44 : 16);
    return Row(
      mainAxisSize: MainAxisSize.max,
      children: <Widget>[
        for (int i = 0; i < colors.length; i++) ...<Widget>[
          if (banner && i > 0) const SizedBox(width: 2),
          Expanded(
            child: Container(
              height: bandHeight,
              decoration: BoxDecoration(
                color: colors[i],
                border: Border.all(
                  color: const Color(0x33FFFFFF),
                  width: 0.5,
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

/// 选择面板高度：至少 300dp（能同时看到 2 张横幅卡片），但**严格不超过**
/// `screenH - 24`（留给 SafeArea / 状态栏），极矮屏也不会撑出屏幕。
/// 早期版本用 `min(wanted, max(240, H-24))` 兜底，H < 264dp 时下限 240
/// 反而会大于 `H-24` 造成溢出；这里改成单向上限，不再设硬下限。
/// 抽成纯函数便于回归测试（见 test/theme_picker_widget_test.dart）。
double themePickerSheetHeight(double screenH) {
  final double available = math.max(0.0, screenH - 24);
  return math.min(math.max(300.0, screenH * 0.78), available);
}

/// 是否走横屏单行横排：宽 >= 600dp（横屏手机逻辑宽一般 640~800dp）。
/// 竖屏 360~430dp 返回 false，保持已真机验证过的单列横幅卡片不变。
bool themePickerIsWide(double width) => width >= 600;

/// 一行同时可见的卡片数：用户示意 `1|2|3|4|5卡片排列`，即 5 张并排。
const int kThemeRowVisibleCards = 5;

/// 横排左右留白与卡片间距。
const double kThemeRowPadding = 12;
const double kThemeRowSpacing = 6;

/// 横排卡片高度：名字行 + 细彩带(12) + 底注行 + 上下内边距，约 79dp 内容、
/// 留一点余量给系统字号放大。
const double kThemeRowCardHeight = 84;

/// 横排卡片行的总高：卡片 [kThemeRowCardHeight] + 横向 ListView 的上下
/// padding（8+8）。`_themeRow` 的 `SizedBox` 就是这个高度。
const double kThemeRowTotalHeight = kThemeRowCardHeight + 16;

/// sheet 顶栏高度：`Padding(16,10,8,6)` 里包一个默认 48dp 的 `IconButton`
/// （10+48+6 = 64）+ 1dp `Divider` = **65dp**。横排分支要减掉它才是可用高度。
const double kThemePickerHeaderHeight = 65;

/// 横排卡片宽度：让一行正好铺满 [kThemeRowVisibleCards] 张。
/// `W - 2*padding` 是列表内容宽，减去 4 个间距后 5 等分；下限 96dp 防止
/// 窄宽屏上卡片被压得连主题名都放不下（>=600 时算出来最小也有 110dp）。
double themePickerRowCardWidth(double width) => math.max(
      96.0,
      (width -
              2 * kThemeRowPadding -
              (kThemeRowVisibleCards - 1) * kThemeRowSpacing) /
          kThemeRowVisibleCards,
    );

/// 宽屏单行横排时的 sheet 高度上限 = **170dp**。
///
/// 必须容得下「顶栏 + 一整行卡片」：
/// `kThemePickerHeaderHeight(65) + kThemeRowTotalHeight(100) = 165`，取 170 留 5dp 余量。
///
/// 早期这里写 150（想少遮键盘），结果在**真实 showThemePicker 路径**下溢出：
/// 横屏 360dp 高屏 → `min(150, themePickerSheetHeight(360)=300) = 150`，
/// 扣掉顶栏 65 后 `Expanded` 只剩 85 → `Center > SizedBox(100)` 被夹到 85 →
/// ListView 的纵向 padding 再吃掉 16 → 卡片被压到 **69dp**（设计 84dp），
/// 卡内 Column 需要 ~55dp 而可用只有 49/51.4dp → 卡片 Column
/// RenderFlex overflow 3.6~6.0px（QA 实测 6 处异常）。
/// 单元测试当时 pump 在 180dp 高，所以 45/45 全绿是**假绿**，已同步改成真实值。
///
/// 170 比 150 多遮 20dp 键盘，但横屏 360dp 高下键盘板仍有 190dp，且换肤面板
/// 是模态、选完即关，不影响按键盘。仍严格受 [themePickerSheetHeight] 的
/// 极矮屏钳制（绝不超过 `screenH - 24`）；屏高 < ~189dp 的极端窗口会被压扁
/// （QA 实测 H=180 → sheet 156 → cardH 75，无异常只是变小），不在支持范围。
double themePickerRowSheetHeight(double screenH) =>
    math.min(170.0, themePickerSheetHeight(screenH));

/// 弹出主题选择面板（内置 + 自定义，带颜色预览）。
Future<void> showThemePicker(BuildContext context) async {
  await showModalBottomSheet<void>(
    context: context,
    backgroundColor: const Color(0xFF1B2229),
    isScrollControlled: true,
    builder: (BuildContext ctx) {
      // 竖屏单列仍需 ~300dp 才能同时看到 2 张；横屏单行横排要「顶栏 65 +
      // 整行卡片 100 = 165dp」才能不压扁卡片（见 [themePickerRowSheetHeight]）。
      // 两者都严格受极矮屏钳制（<= screenH - 24）。
      //
      // 注意 M3 的 showModalBottomSheet 默认把 sheet 宽钳到 640dp
      // （bottom_sheet.dart 的 defaults.constraints），所以 800dp 宽屏上
      // ThemePickerSheet 里 LayoutBuilder 实际看到的是 640 而不是 800。
      // 两个判定都 >= 600（横屏），分支一致；卡宽由 LayoutBuilder 的真实宽度
      // 算（640 → 118.4dp/张，5 张 + 4×6 间距 = 616 = 640-24，仍正好一行 5 张）。
      // 若将来要平板铺满整宽，给 showModalBottomSheet 传 constraints 即可。
      final double screenH = MediaQuery.of(ctx).size.height;
      final double screenW = MediaQuery.of(ctx).size.width;
      final double sheetH = themePickerIsWide(screenW)
          ? themePickerRowSheetHeight(screenH)
          : themePickerSheetHeight(screenH);
      return SafeArea(
        child: SizedBox(
          height: sheetH,
          child: const ThemePickerSheet(),
        ),
      );
    },
  );
}

/// 弹出自定义配色编辑器。[base] 为基准主题（传内置主题时新建一份自定义）。
Future<void> showThemeEditor(
  BuildContext context, {
  KeyboardTheme? base,
}) async {
  final KeyboardTheme b = base ?? KeyboardThemeController.instance.value;
  await showModalBottomSheet<void>(
    context: context,
    backgroundColor: const Color(0xFF1B2229),
    isScrollControlled: true,
    builder: (BuildContext ctx) => Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(ctx).viewInsets.bottom),
      child: SafeArea(
        child: SizedBox(
          height: MediaQuery.of(ctx).size.height * 0.76,
          child: ThemeEditorSheet(base: b),
        ),
      ),
    ),
  );
}

Future<bool?> _confirmDelete(BuildContext context, String name) =>
    showDialog<bool>(
      context: context,
      builder: (BuildContext ctx) => AlertDialog(
        backgroundColor: const Color(0xFF232B33),
        title: const Text(
          '删除自定义主题？',
          style: TextStyle(fontSize: 15, color: Colors.white),
        ),
        content: Text(
          '「$name」将被删除；如果它正在使用，会自动切回默认主题。',
          style: const TextStyle(fontSize: 12, color: Color(0xFFB7C0C7)),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text(
              '删除',
              style: TextStyle(color: Color(0xFFFF9800)),
            ),
          ),
        ],
      ),
    );

/// 主题选择面板：选中即生效并关闭；自定义主题可就地编辑 / 删除。
class ThemePickerSheet extends StatefulWidget {
  const ThemePickerSheet({super.key});

  @override
  State<ThemePickerSheet> createState() => _ThemePickerSheetState();
}

class _ThemePickerSheetState extends State<ThemePickerSheet> {
  final KeyboardThemeController _ctl = KeyboardThemeController.instance;
  List<KeyboardTheme> _themes = <KeyboardTheme>[];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    // 先同步一次磁盘上的选中项（可能刚在别的页面改过）。
    await _ctl.load();
    final List<KeyboardTheme> all = await _ctl.themes();
    if (!mounted) return;
    setState(() {
      _themes = all;
      _loading = false;
    });
  }

  Future<void> _pick(KeyboardTheme t) async {
    await _ctl.select(t.id);
    if (mounted) Navigator.of(context).pop();
  }

  Future<void> _create() async {
    await showThemeEditor(context, base: _ctl.value);
    await _reload();
  }

  Future<void> _edit(KeyboardTheme t) async {
    await showThemeEditor(context, base: t);
    await _reload();
  }

  Future<void> _delete(KeyboardTheme t) async {
    final bool? ok = await _confirmDelete(context, t.name);
    if (ok != true) return;
    await _ctl.delete(t.id);
    await _reload();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 8, 6),
          child: Row(
            children: <Widget>[
              const Expanded(
                child: Text(
                  '键盘外观 · 选择主题',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              IconButton(
                tooltip: '基于当前主题新建自定义',
                icon: const Icon(Icons.add, color: Color(0xFFE0A463)),
                onPressed: _create,
              ),
            ],
          ),
        ),
        const Divider(height: 1, color: Color(0xFF2A333B)),
        Expanded(
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : ValueListenableBuilder<KeyboardTheme>(
                  valueListenable: _ctl,
                  builder:
                      (BuildContext ctx, KeyboardTheme current, Widget? _) =>
                          LayoutBuilder(
                    builder: (BuildContext _, BoxConstraints constraints) {
                      // 横屏 / 宽屏：一行 5 张横向并排；竖屏：单列横幅卡片。
                      return themePickerIsWide(constraints.maxWidth)
                          ? _themeRow(current, constraints.maxWidth)
                          : _themeList(current);
                    },
                  ),
                ),
        ),
      ],
    );
  }

  /// 竖屏：单列横幅卡片（已真机验证，保持原样）。
  Widget _themeList(KeyboardTheme current) => ListView.separated(
        // 卡片自带圆角描边、不再包 Padding，所以左右留白放在列表上。
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 16),
        itemCount: _themes.length,
        separatorBuilder: (BuildContext _, int __) =>
            const SizedBox(height: 4),
        itemBuilder: (BuildContext ctx, int i) {
          final KeyboardTheme t = _themes[i];
          return _themeCard(t, t.id == current.id);
        },
      );

  /// 横屏 / 宽屏：**单行横向列表**，一行同时铺满 5 张卡片（`1|2|3|4|5`），
  /// 8 个内置预设 + 自定义主题靠横向滚动全部可达。竖屏不走这里。
  Widget _themeRow(KeyboardTheme current, double width) {
    final double cardWidth = themePickerRowCardWidth(width);
    return Center(
      child: SizedBox(
        height: kThemeRowTotalHeight,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(
            horizontal: kThemeRowPadding,
            vertical: 8,
          ),
          itemCount: _themes.length,
          separatorBuilder: (BuildContext _, int __) =>
              const SizedBox(width: kThemeRowSpacing),
          itemBuilder: (BuildContext ctx, int i) {
            final KeyboardTheme t = _themes[i];
            return SizedBox(
              width: cardWidth,
              height: kThemeRowCardHeight,
              child: _themeCard(t, t.id == current.id, dense: true),
            );
          },
        ),
      ),
    );
  }

  /// 终端配色风格的皮肤卡片（照用户给的参考图重做）：
  ///   ① 顶部主题名（13px / w600，选中时随 accent 变色，单行 ellipsis）
  ///      + 名字右侧的选中勾（不挡彩带）；
  ///   ② 中间一条细彩带：4 段主色等分、高 12~14dp、圆角 4、段间 2px；
  ///   ③ 底部一行 10px 灰字 `>_`（自定义主题显示「>_ 自定义」）
  ///      + 自定义主题的编辑 / 删除按钮。
  /// 卡底色 `0xFF2A2F36`（比 sheet 底稍亮）、圆角 14；选中 2dp accent 描边，
  /// 未选中 0.8dp、8% 白光。
  /// [dense] = 横屏单行横排分支：整卡固定 [kThemeRowCardHeight]、内边距更紧。
  Widget _themeCard(KeyboardTheme t, bool selected, {bool dense = false}) {
    final Color highlight = t.selectionColor;
    final double bandH = dense ? 12 : 14;
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: const Color(0xFF2A2F36),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: selected ? highlight : Colors.white.withValues(alpha: 0.08),
          width: selected ? 2 : 0.8,
        ),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: () => _pick(t),
          child: Padding(
            padding: EdgeInsets.all(dense ? 8 : 12),
            child: Column(
              mainAxisSize: dense ? MainAxisSize.max : MainAxisSize.min,
              // 横排固定高度下用 spaceBetween 把「名字 / 彩带 / 底注」均匀撑开，
              // 不依赖写死的间距，换字号也不会溢出错位。
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                // ① 主题名 + 选中勾
                Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        t.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: selected ? highlight : Colors.white,
                          fontSize: dense ? 12 : 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    if (selected) ...<Widget>[
                      const SizedBox(width: 4),
                      Icon(
                        Icons.check,
                        size: dense ? 15 : 16,
                        color: highlight,
                      ),
                    ],
                  ],
                ),
                // ② 细彩带（4 段主色等分，圆角 4）
                Padding(
                  padding: EdgeInsets.symmetric(vertical: dense ? 6 : 8),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: SizedBox(
                      height: bandH,
                      child: ThemeSwatchPreview(theme: t, height: bandH),
                    ),
                  ),
                ),
                // ③ 底注（终端提示符）+ 自定义的编辑 / 删除
                Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        t.builtIn ? '>_' : '>_ 自定义',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 10,
                          color: Color(0xFF8B959D),
                        ),
                      ),
                    ),
                    if (!t.builtIn) ...<Widget>[
                      _cardAction(
                        icon: Icons.edit_outlined,
                        tooltip: '编辑',
                        dense: dense,
                        onPressed: () => _edit(t),
                      ),
                      _cardAction(
                        icon: Icons.delete_outline,
                        tooltip: '删除',
                        dense: dense,
                        onPressed: () => _delete(t),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 卡片底注行的编辑 / 删除按钮：横排窄卡 24dp，单列 28dp。
  /// 行为不变（仍走 `_edit` / `_delete` 的确认与持久化链路）。
  Widget _cardAction({
    required IconData icon,
    required String tooltip,
    required bool dense,
    required VoidCallback onPressed,
  }) {
    final double size = dense ? 24 : 28;
    // 用 InkResponse + 固定 SizedBox 而不是 IconButton：IconButton 的
    // 最小点击区域（48dp）会把 24/28dp 的小按钮顶大，在 84dp 横排卡里必然溢出。
    // 这里是次级操作按钮，24/28dp 命中区可接受，尺寸完全可控。
    return Tooltip(
      message: tooltip,
      child: InkResponse(
        onTap: onPressed,
        radius: size / 2,
        containedInkWell: true,
        child: SizedBox(
          width: size,
          height: size,
          child: Icon(
            icon,
            size: dense ? 14 : 17,
            color: const Color(0xFF9AA4AD),
          ),
        ),
      ),
    );
  }
}

/// 自定义配色编辑器：选色层 → 点色板 → 保存。
class ThemeEditorSheet extends StatefulWidget {
  const ThemeEditorSheet({super.key, required this.base});

  /// 基准主题：内置主题 → 新建一份自定义；自定义主题 → 就地编辑。
  final KeyboardTheme base;

  @override
  State<ThemeEditorSheet> createState() => _ThemeEditorSheetState();
}

class _ThemeEditorSheetState extends State<ThemeEditorSheet> {
  final KeyboardThemeController _ctl = KeyboardThemeController.instance;
  late final TextEditingController _nameCtrl;
  late final String _id;
  late final bool _isNew;
  late KeyboardTheme _draft;
  late ThemeColorSlot _slot;

  @override
  void initState() {
    super.initState();
    _isNew = !widget.base.id.startsWith(kCustomThemePrefix);
    final DateTime now = DateTime.now();
    _id = _isNew
        ? '$kCustomThemePrefix${now.microsecondsSinceEpoch}'
        : widget.base.id;
    _nameCtrl = TextEditingController(
      text: _isNew ? '自定义 ${now.month}/${now.day}' : widget.base.name,
    );
    _draft = _isNew
        ? widget.base.rebrand(
            id: _id,
            name: _nameCtrl.text,
            builtIn: false,
          )
        : widget.base;
    _slot = kThemeColorSlots.first;
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    super.dispose();
  }

  void _apply(ThemeSwatch s) {
    setState(() => _draft = _draft.withColor(_slot.key, s.color));
  }

  Future<void> _save() async {
    final String name =
        _nameCtrl.text.trim().isEmpty ? '自定义主题' : _nameCtrl.text.trim();
    await _ctl.saveCustom(
      _draft.rebrand(id: _id, name: name, builtIn: false),
    );
    if (mounted) Navigator.of(context).pop();
  }

  Future<void> _delete() async {
    final bool? ok = await _confirmDelete(context, _nameCtrl.text.trim());
    if (ok != true) return;
    await _ctl.delete(_id);
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final Color current = _draft.colorOf(_slot.key);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 8, 4),
          child: Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  _isNew ? '新建自定义配色' : '编辑自定义配色',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              IconButton(
                icon: const Icon(Icons.close, color: Color(0xFF9AA4AD)),
                onPressed: () => Navigator.of(context).pop(),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: TextField(
            controller: _nameCtrl,
            style: const TextStyle(color: Colors.white, fontSize: 13),
            decoration: const InputDecoration(
              isDense: true,
              labelText: '主题名称',
              labelStyle: TextStyle(color: Color(0xFF8B959D), fontSize: 12),
              enabledBorder: UnderlineInputBorder(
                borderSide: BorderSide(color: Color(0xFF3A454F)),
              ),
              focusedBorder: UnderlineInputBorder(
                borderSide: BorderSide(color: Color(0xFFE0A463)),
              ),
            ),
          ),
        ),
        const SizedBox(height: 10),
        // 实时预览：定位板 + 三颗示例键帽，改任一层马上看得见。
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: _KeycapPreview(theme: _draft),
        ),
        const SizedBox(height: 12),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            children: <Widget>[
              const Text(
                '色层',
                style: TextStyle(color: Color(0xFF9AA4AD), fontSize: 12),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: DropdownButton<ThemeColorSlot>(
                  value: _slot,
                  isExpanded: true,
                  dropdownColor: const Color(0xFF232B33),
                  style: const TextStyle(color: Colors.white, fontSize: 12),
                  iconEnabledColor: const Color(0xFFE0A463),
                  underline: const SizedBox.shrink(),
                  items: <DropdownMenuItem<ThemeColorSlot>>[
                    for (final ThemeColorSlot s in kThemeColorSlots)
                      DropdownMenuItem<ThemeColorSlot>(
                        value: s,
                        child: Text('${s.group} · ${s.label}'),
                      ),
                  ],
                  onChanged: (ThemeColorSlot? s) {
                    if (s != null) setState(() => _slot = s);
                  },
                ),
              ),
              const SizedBox(width: 8),
              Container(
                width: 26,
                height: 26,
                decoration: BoxDecoration(
                  color: current,
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: const Color(0x66FFFFFF)),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                for (final ThemeSwatch s in kThemeSwatches)
                  _SwatchButton(
                    swatch: s,
                    selected: s.color == current,
                    onTap: () => _apply(s),
                  ),
              ],
            ),
          ),
        ),
        const Divider(height: 1, color: Color(0xFF2A333B)),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
          child: Row(
            children: <Widget>[
              if (!_isNew)
                TextButton(
                  onPressed: _delete,
                  child: const Text(
                    '删除',
                    style: TextStyle(color: Color(0xFFFF9800)),
                  ),
                ),
              const Spacer(),
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('取消'),
              ),
              const SizedBox(width: 8),
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: const Color(0xFFE0A463),
                  foregroundColor: const Color(0xFF232B33),
                ),
                onPressed: _save,
                child: const Text('保存并应用'),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// 一颗示例键帽（顶 / 底渐变 + 文字），用于编辑器的实时预览。
class _KeycapPreview extends StatelessWidget {
  const _KeycapPreview({required this.theme});

  final KeyboardTheme theme;

  Widget _cap(String label, Color top, Color bottom, Color ink) => Expanded(
        child: Container(
          height: 34,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: <Color>[top, bottom],
            ),
            borderRadius: BorderRadius.circular(6),
            border: Border.all(
              color: theme.capEdge.withValues(alpha: 0.7),
              width: 0.8,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              color: ink,
              fontSize: 12,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: <Color>[theme.plateTop, theme.plateBottom],
          ),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: theme.plateEdge, width: 1),
        ),
        child: Row(
          children: <Widget>[
            _cap('A', theme.capTop, theme.capBottom, theme.capInk),
            const SizedBox(width: 6),
            _cap('Fn', theme.fnTop, theme.fnBottom, theme.fnInk),
            const SizedBox(width: 6),
            _cap('↵', theme.acTop, theme.acBottom, theme.acInk),
          ],
        ),
      );
}

/// 色板里的一格：选中时加一圈琥珀描边与对勾。
class _SwatchButton extends StatelessWidget {
  const _SwatchButton({
    required this.swatch,
    required this.selected,
    required this.onTap,
  });

  final ThemeSwatch swatch;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: swatch.name,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          width: 34,
          height: 34,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: swatch.color,
            borderRadius: BorderRadius.circular(7),
            border: Border.all(
              color: selected
                  ? const Color(0xFFE0A463)
                  : const Color(0x55FFFFFF),
              width: selected ? 2 : 0.8,
            ),
          ),
          child: selected
              ? const Icon(Icons.check, size: 16, color: Color(0xFFE0A463))
              : null,
        ),
      ),
    );
  }
}
