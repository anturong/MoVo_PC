// Fn 层键帽文案的回归测试。
//
// 真机报的问题：按住 Fn 后 F 行显示 `Esc | 空白×8 | F9 | F10 | F11 | …`，
// 8 个空白键正好是 F1–F8（有中文 Fn 图例的那 8 个）。
//
// 根因（两处叠加）：
//   1. 估宽公式 `legend.length * 0.62em` 对中文严重低估——中文是全角，
//      实际 1em/字，公式却按 0.62em 算，于是字号被算大；
//   2. `fontSize: math.max(8.0, …)` 的硬下限又在矮屏上把字号抬高，
//      结果 1u 宽的键帽里整串文案连省略号都排不下 → 整键空白。
//
// 现在字号按 `legendEmWidth`（全角 1em / 拉丁 0.62em）算「装得下」的值，
// 且装不下时退回原键名（F5 的「播放」放不下就显示「F5」），绝不出现空白键。
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:movo_input/bt/bt_keyboard_screen.dart';
import 'package:movo_input/bt/key_layouts.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 真横屏（2412×1080 / dpr 3 → 804×360）下板内 1u 的像素值。
/// 由 `_buildBoard` 的 `min(usableW/(cols+edge), usableH/(rows+edge)) * 0.985`
/// 在「带 F 行」版式（16u × 6 行 → 7.25u 高）下的实际值（与真机日志一致）。
const double kRealU = 38.1;

/// 键位间距：`gap = max(2, u*0.055)`（见 `_buildBoard`）。
double _gapOf(double u) => math.max(2.0, u * 0.055);

/// 某颗键的键帽实际宽度：`Positioned` 给的是 `k.w*u - gap`。
double _keyWidth(KeyDef k, double u) => math.max(1.0, k.w * u - _gapOf(u));

/// 1u 键帽的实际宽度。
double _capWidth(double u) => math.max(1.0, u - _gapOf(u));

/// 键帽里能用来排字的宽度（扣掉 0.8 描边×2 与字距，与 keycapFontSize 一致）。
double _textWidth(double u, [double? keyW]) =>
    (keyW ?? _capWidth(u)) - math.max(2.0, u * 0.07);

/// 按真实排版引擎量一次：这段文案在这个字号下会不会被省略号截断。
TextPainter _measure(String text, double fontSize, double maxWidth) {
  final TextPainter tp = TextPainter(
    text: TextSpan(
      text: text,
      style: TextStyle(
        fontSize: fontSize,
        height: 1,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.1,
      ),
    ),
    textDirection: TextDirection.ltr,
    maxLines: 1,
    ellipsis: '…',
  )..layout(maxWidth: maxWidth);
  return tp;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  test('中文图例按全角 1em 估宽（老实现按 0.62em 低估了近 40%）', () {
    // 两个中文字 = 2em；老公式算成 1.24em。
    expect(legendEmWidth('静音'), closeTo(2.0, 1e-9));
    expect(legendEmWidth('上一曲'), closeTo(3.0, 1e-9));
    // 中文 + ASCII 混排：2em + 0.66em（拉丁按 0.66em 估）。
    expect(legendEmWidth('音量-'), closeTo(2.66, 1e-9));
    // 纯拉丁按 0.66em/字（大写更宽，给 Home/PgUp 留余量）。
    expect(legendEmWidth('PrtSc'), closeTo(3.30, 1e-9));
    expect(legendEmWidth(''), 0);
  });

  test('全角判定覆盖中日韩常用区', () {
    expect(isWideRune('静'.runes.first), isTrue);
    expect(isWideRune('あ'.runes.first), isTrue); // 平假名
    expect(isWideRune('한'.runes.first), isTrue); // 谚文
    expect(isWideRune('。'.runes.first), isTrue); // 中文句号
    expect(isWideRune('F'.runes.first), isFalse);
    expect(isWideRune('5'.runes.first), isFalse);
  });

  test('Fn 层每个图例在真实 1u 键帽里都能整串排下（不被省略、不为空）', () {
    // 真横屏 2412×1080 / dpr 3 → 逻辑 804×360，板内 u ≈ 38.1dp（由板高 7.25u
    // 决定，见 _buildBoard 的 `min(usableW/(cols+edge), usableH/(rows+edge))`）；
    // 再往小取到 22dp，覆盖更窄的键帽与系统字号放大这类压力场景。
    const List<double> us = <double>[38.1, 36.0, 34.0, 30.0, 26.0, 22.0];
    const List<String> labels = <String>[
      'F1', 'F2', 'F3', 'F4', 'F5', 'F6', 'F7', 'F8', 'F9', 'F10', 'F11', 'F12',
    ];

    for (final double u in us) {
      for (final String label in labels) {
        final String? legend = fnLegendOf(label);
        if (legend == null) continue;

        final KeycapLegend cap = resolveKeycapLegend(
          label: label,
          fnLegend: legend,
          u: u,
          keyW: _capWidth(u),
        );

        // ① 任何情况下都不能是空白文案。
        expect(cap.text, isNotEmpty,
            reason: '$label 在 u=$u 时键帽文案为空 → 就是用户看到的空白键');
        // ② 字号必须是能看清的量级（低于下限就该退回键名）。
        expect(cap.fontSize, greaterThanOrEqualTo(kKeycapMinFontSize),
            reason: '$label「${cap.text}」在 u=$u 时字号 '
                '${cap.fontSize.toStringAsFixed(2)} 太小');
        // ③ 整串文案必须排得下。
        //
        // 注意：flutter_test 的测试字体把**每个字符**都画成 1em 方块，对全角
        // 字符（真机也是 1em）是准确的，对拉丁（真机约 0.55em）偏严。
        // 所以全角文案直接用真实排版引擎验；拉丁文案（含退回的 'F12' 这类键名）
        // 只用估宽公式的算术不变量核对，避免测试字体造成的假失败。
        final bool hasWide = cap.text.runes.any(isWideRune);
        if (hasWide) {
          final TextPainter tp =
              _measure(cap.text, cap.fontSize, _textWidth(u));
          expect(tp.didExceedMaxLines, isFalse,
              reason: '$label「${cap.text}」在 u=$u、字号 '
                  '${cap.fontSize.toStringAsFixed(2)} 下被截断');
          expect(tp.width, greaterThan(0));
          expect(tp.width, lessThanOrEqualTo(_textWidth(u) + 0.5));
          tp.dispose();
        } else {
          expect(legendEmWidth(cap.text) * cap.fontSize,
              lessThanOrEqualTo(_textWidth(u) + 0.5),
              reason: '$label「${cap.text}」按估宽公式溢出 1u 键帽');
        }
      }
    }
  });

  test('极矮屏兜底：图例放不下时退回原键名，而不是空白', () {
    // u=22dp（比任何真机横屏都小）时中文图例已装不进 1u，必须退回 'F4'。
    const double u = 22.0;
    final KeycapLegend cap = resolveKeycapLegend(
      label: 'F4',
      fnLegend: fnLegendOf('F4'),
      u: u,
      keyW: _capWidth(u),
    );
    expect(cap.text, 'F4', reason: '放不下 Fn 图例时必须退回键名');
    expect(cap.fnLayer, isFalse);
    expect(cap.fontSize, greaterThanOrEqualTo(kKeycapMinFontSize));
    expect(legendEmWidth(cap.text) * cap.fontSize,
        lessThanOrEqualTo(_textWidth(u) + 0.5));
  });

  test('核心键帽文案在真实横屏键帽宽度下都不被截断（拉丁压力项）', () {
    // 遍历**真实版式**的每一颗键，用它的真实键帽宽度算字号：
    // 用户截图里 F 行右侧出现过 `P…` `S…` `D…`，就是 1u 键塞 5~6 个字母
    // 又按槽位宽（多算了一个 gap）估字号的结果。
    // 拉丁按 0.62em 估宽偏保守（Roboto 实际平均约 0.55em），
    // 所以这里用「字号 × 等效宽度 ≤ 可用文字宽」的算术不变量核对。
    for (final KeyDef k in kLayoutFull.keys) {
      if (k.label.isEmpty) continue; // 空格键没有文案
      final double keyW = _keyWidth(k, kRealU);
      final double size = keycapFontSize(k.label, kRealU, keyW);
      expect(size, greaterThanOrEqualTo(kKeycapMinFontSize),
          reason: '「${k.label}」(${k.w}u) 字号被压得太小');
      expect(legendEmWidth(k.label) * size,
          lessThanOrEqualTo(_textWidth(kRealU, keyW) + 0.5),
          reason: '「${k.label}」(${k.w}u) 按估宽公式会溢出键帽');
    }
  });

  test('PC 75% 1u 长键名（Home/PgUp/PgDn/Delete/PrtSc/Scroll）估算不溢出',
      () {
    // 用户真机反馈「HOME 字没显示完整」：1u 键帽里 4–6 个大写字母，
    // 老公式按 0.62em 且没扣 letterSpacing，字号偏大被 ellipsis 裁掉。
    // 现在 0.66em + 扣 0.1/字字距，算术上必须装得下（渲染层另有 FittedBox 兜底）。
    for (final String label in <String>[
      'Home', 'PgUp', 'PgDn', 'Delete', 'PrtSc', 'Scroll',
    ]) {
      final double keyW = _capWidth(kRealU);
      final double size = keycapFontSize(label, kRealU, keyW);
      final double used = legendEmWidth(label) * size + 0.1 * label.length;
      expect(used, lessThanOrEqualTo(_textWidth(kRealU, keyW) + 0.01),
          reason: '「$label」在 1u 键帽里按估宽会超出可用宽度');
      expect(size, greaterThan(kKeycapMinFontSize),
          reason: '「$label」字号不应被压到看不清');
    }
  });

  testWidgets('真机横屏尺寸下按住 Fn：F 行每颗键帽都有可读文案（一字符都不少）',
      (WidgetTester tester) async {
    // 2412×1080 / dpr 3 = 804×360 逻辑尺寸，与 PHW110 横屏一致。
    tester.view.physicalSize = const Size(2412, 1080);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(const MaterialApp(home: BtKeyboardScreen()));
    await tester.pumpAndSettle();

    // 按住 Fn（点一下 = 粘滞打开 Fn 层）。
    await tester.tap(find.text('Fn'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    // F1–F12 里有 Fn 图例的键，文案必须整串画出来、不被省略号吃掉。
    const List<String> labels = <String>[
      'F1', 'F2', 'F3', 'F4', 'F5', 'F6', 'F7', 'F8', 'F9', 'F10', 'F11', 'F12',
    ];
    int checked = 0;
    for (final String label in labels) {
      final String? legend = fnLegendOf(label);
      if (legend == null) continue;
      final Finder f = find.text(legend);
      expect(f, findsWidgets, reason: '$label 的 Fn 图例「$legend」没有渲染出来');
      for (final Element e in f.evaluate()) {
        final RenderParagraph rp = e.renderObject! as RenderParagraph;
        expect(rp.didExceedMaxLines, isFalse,
            reason: '$label「$legend」在真机横屏尺寸下被省略号截断');
        expect(rp.size.width, greaterThan(0), reason: '键帽文案宽度为 0（空白键）');
        expect(rp.size.height, greaterThan(0));
      }
      checked++;
    }
    expect(checked, greaterThanOrEqualTo(8),
        reason: '至少 F1–F8 这 8 颗应有 Fn 图例');
  });
}
