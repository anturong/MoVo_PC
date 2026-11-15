// 横幅式换肤卡片的渲染冒烟测试：analyze 抓不到 Row/Expanded/Stack 的布局溢出，
// 这里直接 pump 一次，保证卡片与色带在给定约束下能画出来。
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:movo_input/bt/keyboard_theme.dart';
import 'package:movo_input/widgets/theme_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  /// 终端风卡片外壳（底色 0xFF2A2F36 的 Container）。
  Finder terminalCards() => find.byWidgetPredicate(
        (Widget w) =>
            w is Container &&
            w.decoration is BoxDecoration &&
            (w.decoration! as BoxDecoration).color == const Color(0xFF2A2F36),
      );

  testWidgets('ThemeSwatchPreview 横幅：4 段主色铺满给定宽度、不溢出',
      (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 320,
            height: 44,
            child: ThemeSwatchPreview(
              theme: KeyboardThemeCatalog.defaultTheme,
            ),
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    expect(find.byType(ThemeSwatchPreview), findsOneWidget);
    final RenderBox row = tester.renderObject<RenderBox>(
      find.descendant(
        of: find.byType(ThemeSwatchPreview),
        matching: find.byType(Row),
      ),
    );
    expect(row.size.width, closeTo(320, 1e-6));
    expect(row.size.height, closeTo(44, 1e-6));
    // 4 段色块 + 3 条 2px 缝，共 7 个 Row 子节点。
    final Row rowWidget = tester.widget<Row>(
      find.descendant(
        of: find.byType(ThemeSwatchPreview),
        matching: find.byType(Row),
      ),
    );
    expect(rowWidget.children.length, 7);
  });

  testWidgets('竖屏单列：ThemePickerSheet 走纵向 ListView、至少 2 张卡片',
      (WidgetTester tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          // 宽 400dp < 600 → 单列分支（真机竖屏已验证的版式）。
          body: SizedBox(height: 400, width: 400, child: ThemePickerSheet()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('键盘外观 · 选择主题'), findsOneWidget);
    expect(find.text('胡桃木'), findsOneWidget);
    final ListView list = tester.widget<ListView>(find.byType(ListView));
    expect(list.scrollDirection, Axis.vertical,
        reason: '竖屏必须是单列竖排，不能变成横向');
    expect(
      find.byType(ThemeSwatchPreview).evaluate().length,
      greaterThanOrEqualTo(2),
    );
    // 终端风格卡片结构：主题名 + 细彩带（单列 14dp）+ 底注 `>_`。
    expect(find.text('胡桃木'), findsOneWidget);
    expect(find.text('>_'), findsWidgets);
    expect(tester.getSize(find.byType(ThemeSwatchPreview).first).height,
        closeTo(14, 1e-9));
  });

  testWidgets('横屏宽屏：1|2|3|4|5 单行横向并排、可横向滚动、无异常',
      (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          // 宽 800dp >= 600 → 单行横排；高度直接用**真实**函数的返回值
          // （themePickerRowSheetHeight(360) = 170），不再手写 180 ——
          // 之前写死 180 导致真实路径 150/170 下的卡片溢出没被测到。
          body: SizedBox(
            height: themePickerRowSheetHeight(360),
            width: 800,
            child: const ThemePickerSheet(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final ListView row = tester.widget<ListView>(find.byType(ListView));
    expect(row.scrollDirection, Axis.horizontal,
        reason: '横屏必须是一行横向列表，不是竖排也不是多行网格');
    expect(find.text('胡桃木'), findsOneWidget);
    // 一行同时可见至少 5 张卡片（用户示意 1|2|3|4|5）。
    expect(
      find.byType(ThemeSwatchPreview).evaluate().length,
      greaterThanOrEqualTo(5),
      reason: '一行要能同时看到 5 张横幅卡片',
    );
    // 卡片宽度按可用宽除以 5 算，5 张 + 4 个间距不超过内容宽。
    final double cardWidth = themePickerRowCardWidth(800);
    expect(cardWidth * kThemeRowVisibleCards +
            (kThemeRowVisibleCards - 1) * kThemeRowSpacing,
        lessThanOrEqualTo(800 - 2 * kThemeRowPadding + 1e-9));
    // 终端风格卡片：细彩带 12dp（横排）、底注 `>_`、卡底色 0xFF2A2F36。
    expect(tester.getSize(find.byType(ThemeSwatchPreview).first).height,
        closeTo(12, 1e-9));
    expect(find.text('>_'), findsWidgets);
    final Iterable<Container> cards = tester.widgetList<Container>(
      find.byWidgetPredicate(
        (Widget w) =>
            w is Container &&
            w.decoration is BoxDecoration &&
            (w.decoration! as BoxDecoration).color == const Color(0xFF2A2F36),
      ),
    );
    expect(cards.length, greaterThanOrEqualTo(5),
        reason: '每张卡片都应是 0xFF2A2F36 的终端风卡片');
    // 卡片必须拿到设计高度 84dp —— 被压扁就说明 sheet 高度不够，
    // 卡内 Column 会 overflow（历史 Bug：150dp sheet 时被压到 69dp）。
    for (final Element e in terminalCards().evaluate()) {
      expect(
        (e.renderObject! as RenderBox).size.height,
        closeTo(kThemeRowCardHeight, 1e-9),
        reason: '横排卡片不能被 sheet 高度压扁',
      );
    }
    // 选中态：恰好一张卡片是 2dp accent 描边，其余 0.8dp。
    int thick = 0;
    Color? thickColor;
    for (final Container c in cards) {
      final BoxBorder? b = (c.decoration! as BoxDecoration).border;
      if (b is Border && b.top.width == 2) {
        thick++;
        thickColor = b.top.color;
      }
    }
    expect(thick, 1, reason: '只有选中的那张卡有 2dp 描边');
    expect(thickColor, KeyboardThemeCatalog.defaultTheme.selectionColor);
    expect(find.byIcon(Icons.check), findsOneWidget);
    // 8 个内置预设 + 自定义都靠横向滚动可达（最后是 Laser 霓虹）。
    await tester.drag(find.byType(ListView), const Offset(-600, 0));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Laser 霓虹'), findsWidgets,
        reason: '横向列表必须可滚动，末项预设要能滚到');
  });

  testWidgets('真实 sheet 宽 640dp（M3 钳制）：仍是一行 5 张、无异常',
      (WidgetTester tester) async {
    // M3 showModalBottomSheet 默认 maxWidth=640dp，即使屏幕逻辑宽 800/1200，
    // ThemePickerSheet 的 LayoutBuilder 也只会看到 640。这里按真实宽度回归。
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            height: themePickerRowSheetHeight(360),
            width: 640,
            child: const ThemePickerSheet(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final ListView row = tester.widget<ListView>(find.byType(ListView));
    expect(row.scrollDirection, Axis.horizontal);
    expect(
      find.byType(ThemeSwatchPreview).evaluate().length,
      greaterThanOrEqualTo(5),
      reason: '640dp 真实 sheet 宽下仍要一行 5 张',
    );
  });

  testWidgets('真实 showThemePicker（横屏 804×360）：卡片 84dp、无 overflow',
      (WidgetTester tester) async {
    // 这一条走**生产路径**：真机横屏逻辑尺寸 2412×1080 px / dpr 3 = 804×360 dp，
    // 点按钮 → showThemePicker → showModalBottomSheet → SafeArea+SizedBox(sheetH)。
    // 之前的用例全是手 pump SizedBox 高度，跟真实 sheetH 脱节，
    // 于是 150dp 下卡片被压到 69dp、卡内 Column overflow 3.6~6px 没被测出来。
    tester.view.physicalSize = const Size(2412, 1080);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    expect(themePickerRowSheetHeight(360), 170,
        reason: '横屏 360dp 高 → 横排 sheet 必须是 170（顶栏 65 + 行 100 + 余量）');

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (BuildContext ctx) => Center(
              child: TextButton(
                onPressed: () => showThemePicker(ctx),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull,
        reason: '真实 showThemePicker 路径不得有 RenderFlex overflow');

    // sheet 顶栏 + 一行横排
    expect(find.text('键盘外观 · 选择主题'), findsOneWidget);
    final ListView row = tester.widget<ListView>(find.byType(ListView));
    expect(row.scrollDirection, Axis.horizontal);
    expect(
      find.byType(ThemeSwatchPreview).evaluate().length,
      greaterThanOrEqualTo(5),
      reason: '一行要能同时看到 5 张卡片',
    );
    // 卡片拿到设计高度 84dp（被压扁就会 overflow）
    final Finder cards = terminalCards();
    expect(cards, findsWidgets);
    for (final Element e in cards.evaluate()) {
      expect(
        (e.renderObject! as RenderBox).size.height,
        closeTo(kThemeRowCardHeight, 1e-9),
      );
    }
    expect(tester.getSize(find.byType(ThemeSwatchPreview).first).height,
        closeTo(12, 1e-9));
  });

  testWidgets('横屏窄卡含自定义主题：24dp 编辑/删除按钮不撑破卡片',
      (WidgetTester tester) async {
    // 塞一份自定义主题，逼横排卡片渲染编辑/删除两个按钮。
    // 用 M3 真实 sheet 宽 640dp（卡宽 118.4dp）——最窄的生产场景。
    final KeyboardTheme custom = KeyboardTheme(
      id: 'custom:row_probe',
      name: '我的自定义',
      colors: KeyboardThemeCatalog.defaultTheme.colorMap,
    );
    SharedPreferences.setMockInitialValues(<String, Object>{
      KeyboardThemeStore.customThemesKey: jsonEncode(<Object>[custom.toJson()]),
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            height: themePickerRowSheetHeight(360),
            width: 640,
            child: const ThemePickerSheet(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    // 自定义主题排在第 9 位，横向滚动到位后 26dp 按钮也必须不撑破
    // 118.4dp 的真实窄卡（此前只在 150.4dp 的 800dp 宽下测过）。
    await tester.drag(find.byType(ListView), const Offset(-650, 0));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('我的自定义'), findsWidgets);
    expect(find.byIcon(Icons.edit_outlined), findsWidgets);
    expect(find.byIcon(Icons.delete_outline), findsWidgets);
  });

  test('宽屏判定与横排卡片宽度 / 矮 sheet 高度', () {
    expect(themePickerIsWide(360), isFalse);
    expect(themePickerIsWide(599), isFalse);
    expect(themePickerIsWide(600), isTrue);
    expect(themePickerIsWide(800), isTrue);
    expect(kThemeRowVisibleCards, 5);
    // W=800 → (800 - 24 - 24) / 5 = 150.4dp，一行正好 5 张。
    expect(themePickerRowCardWidth(800), closeTo(150.4, 1e-9));
    expect(themePickerRowCardWidth(600), closeTo(110.4, 1e-9));
    // M3 sheet 实际宽 640 → 118.4dp/张，5 张 + 4×6 间距正好 = 616 = 640-24。
    expect(themePickerRowCardWidth(640), closeTo(118.4, 1e-9));
    expect(
      themePickerRowCardWidth(640) * 5 + 4 * kThemeRowSpacing,
      lessThanOrEqualTo(640 - 2 * kThemeRowPadding + 1e-9),
    );
    expect(kThemeRowCardHeight, 84);
    // 横排 sheet = min(170, 极矮屏钳制值)，仍严格不超过 H-24。
    // 170 = 顶栏 65 + 整行卡片 100 + 5dp 余量：低于 165 就会把卡片压扁并 overflow。
    expect(themePickerRowSheetHeight(360), 170);
    expect(themePickerRowSheetHeight(800), 170);
    expect(themePickerRowSheetHeight(200), 170); // min(170, 176)
    expect(themePickerRowSheetHeight(190), 166); // 极矮屏跟随 H-24 收缩
    expect(themePickerRowSheetHeight(100), 76); // min(170, 76)
    expect(kThemeRowTotalHeight, kThemeRowCardHeight + 16);
    expect(
      kThemePickerHeaderHeight + kThemeRowTotalHeight,
      lessThanOrEqualTo(170),
      reason: '顶栏 + 整行卡片必须装得进横排 sheet 高度',
    );
    for (double h = 100; h <= 1000; h += 7) {
      expect(themePickerRowSheetHeight(h),
          lessThanOrEqualTo(h - 24 + 1e-9));
    }
  });

  test('极矮屏：sheet 高度严格不超过屏高−24，不溢出', () {
    // 正常横屏 360dp → 300dp（至少能同时看到 2 张卡片）；
    // 竖屏 800dp → 624dp；H<264dp 时必须跟随 H 收缩，不能被 240 下限撑爆。
    expect(themePickerSheetHeight(360), 300);
    expect(themePickerSheetHeight(800), closeTo(624, 1e-9));
    expect(themePickerSheetHeight(200), 176);
    expect(themePickerSheetHeight(100), 76);
    for (double h = 100; h <= 1000; h += 7) {
      expect(
        themePickerSheetHeight(h),
        lessThanOrEqualTo(h - 24 + 1e-9),
        reason: 'H=$h 时 sheet 撑出屏幕',
      );
      expect(themePickerSheetHeight(h), greaterThanOrEqualTo(0));
    }
  });

  testWidgets('ThemeSwatchPreview compact：设置页紧凑预览条仍是 5 段',
      (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 320,
            height: 16,
            child: ThemeSwatchPreview(
              theme: KeyboardThemeCatalog.defaultTheme,
              compact: true,
            ),
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    final Row rowWidget = tester.widget<Row>(
      find.descendant(
        of: find.byType(ThemeSwatchPreview),
        matching: find.byType(Row),
      ),
    );
    expect(rowWidget.children.length, 5);
  });
}
