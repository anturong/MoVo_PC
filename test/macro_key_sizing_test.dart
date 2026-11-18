import 'package:flutter_test/flutter_test.dart';
import 'package:movo_input/macro/macro_visual.dart';

/// 回归：同一页里的键帽必须一样大（用户 2026-11-19 截图「大小不一样？」）。
///
/// 尺寸差异的唯一来源是底部「文字带」：带文字的键要给文字让位，纯图标键
/// 若不让位就会吃满整格高度，图标被画大一圈。所以带高必须由「本页是否有
/// 文字键」统一决定，而不是各键自己判断。
void main() {
  const double labelSize = 14;

  test('本页有文字键时，纯图标键也让同一份文字带', () {
    final double bandWithLabel = keyLabelBand(
      hasLabel: true,
      pageReserve: true,
      labelSize: labelSize,
    );
    final double bandIconOnly = keyLabelBand(
      hasLabel: false,
      pageReserve: true,
      labelSize: labelSize,
    );
    expect(bandIconOnly, bandWithLabel, reason: '同页两种键必须同样高');
    expect(bandIconOnly, greaterThan(0));
  });

  test('整页都没有文字时不预留文字带，图标可用满整格', () {
    expect(
      keyLabelBand(hasLabel: false, pageReserve: false, labelSize: labelSize),
      0,
    );
  });

  test('本键自己有文字时始终预留（即使页面判定为无文字）', () {
    expect(
      keyLabelBand(hasLabel: true, pageReserve: false, labelSize: labelSize),
      labelSize + 2,
    );
  });

  test('文字带随字号线性变化，最小 9 号也不会出现 0 带高', () {
    expect(
      keyLabelBand(hasLabel: false, pageReserve: true, labelSize: 9),
      11,
    );
  });
}
