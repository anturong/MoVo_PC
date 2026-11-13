import 'hid_codes.dart';

/// 数据驱动键位表：只此一套布局（弹出式触控板那版）。
/// 用户明确「后期键盘可能会改」，所以这里只放数据，
/// 渲染与报文都不写死任何键帽；改键位只改本文件。
///
/// 导航键放在右下角（用户截图圈出的原右 Shift / 右 Win / 右 Alt / Fn 那一块），
/// 倒 T 排布；它们发什么字节由当前 NavScheme（逻辑方案）决定，不是另一套布局。

enum KeyVisual { normal, fn, accent }

class KeyDef {
  /// 网格坐标与尺寸，单位是「列宽 u」。
  final double x;
  final double y;
  final double w;
  final double h;
  final String label;
  final KeyVisual visual;

  /// 普通键：直接发出的报文。
  final HidAction? action;

  /// 导航键角色：up / down / left / right / ok / back / home。
  /// 由当前 NavScheme 决定实际报文，界面上可在电视现场切换。
  final String? navRole;

  /// 粘性修饰键（Shift / Ctrl / Alt / Win），按住时并入 modifier 字节。
  final int? modifier;

  const KeyDef({
    required this.x,
    required this.y,
    required this.label,
    this.w = 1,
    this.h = 1,
    this.visual = KeyVisual.normal,
    this.action,
    this.navRole,
    this.modifier,
  });
}

class KeyLayout {
  final String id;
  final String label;
  final double cols;
  final double rows;
  final List<KeyDef> keys;

  const KeyLayout({
    required this.id,
    required this.label,
    required this.cols,
    required this.rows,
    required this.keys,
  });
}

HidAction _kb(String label, {int modifier = 0}) {
  final int? code = kHidKeyCodes[label];
  if (code == null) throw ArgumentError('未登记的键码: $label');
  return HidAction.keyboard(code, modifier: modifier);
}

KeyDef _k(
  double x,
  double y,
  double w,
  String label, {
  KeyVisual visual = KeyVisual.normal,
  String? navRole,
  int? modifier,
  int? consumer,
}) {
  return KeyDef(
    x: x,
    y: y,
    w: w,
    label: label,
    visual: visual,
    action: consumer != null
        ? HidAction.consumer(consumer)
        : (modifier == null && navRole == null ? _kb(label) : null),
    navRole: navRole,
    modifier: modifier,
  );
}

/// 弹出式触控板版：Bluke 极简 5 行 15 列，右下角换成方向键。
KeyLayout _popupLayout() {
  final List<KeyDef> k = <KeyDef>[];

  // 行 0：Esc + 1–0 + - = \ `
  // 用户要求：Esc 键改发「控制器的返回」，不再是键盘 ESCAPE。
  // 跟随当前 NavScheme 的 back：默认遥控器方案发 Consumer 0x0224(AC Back)，
  // 纯键盘方案发键盘 0x29(Esc)。键帽保留 Esc，布局不变。
  k.add(_k(0, 0, 1, 'Esc', navRole: 'back', visual: KeyVisual.accent));
  const String digits = '1234567890';
  for (int i = 0; i < digits.length; i++) {
    k.add(_k(1 + i.toDouble(), 0, 1, digits[i]));
  }
  k.add(_k(11, 0, 1, '-'));
  k.add(_k(12, 0, 1, '='));
  k.add(_k(13, 0, 1, '\\'));
  k.add(_k(14, 0, 1, '`'));

  // 行 1：Tab + q..p + [ ] + Backspace
  k.add(_k(0, 1, 1.5, 'Tab', visual: KeyVisual.fn));
  const String q = 'qwertyuiop';
  for (int i = 0; i < q.length; i++) {
    k.add(_k(1.5 + i, 1, 1, q[i]));
  }
  k.add(_k(11.5, 1, 1, '['));
  k.add(_k(12.5, 1, 1, ']'));
  k.add(_k(13.5, 1, 1.5, 'Backspace', visual: KeyVisual.fn));

  // 行 2：Ctrl + a..l + ; ' + Enter
  // 电视上回车无效，这个橙色大键改成「遥控确认」语义（navRole: ok）。
  k.add(_k(0, 2, 1.5, 'Ctrl', modifier: kModLCtrl, visual: KeyVisual.fn));
  const String a = 'asdfghjkl';
  for (int i = 0; i < a.length; i++) {
    k.add(_k(1.5 + i, 2, 1, a[i]));
  }
  k.add(_k(10.5, 2, 1, ';'));
  k.add(_k(11.5, 2, 1, "'"));
  k.add(_k(12.5, 2, 2.5, 'Enter', navRole: 'ok', visual: KeyVisual.accent));

  // 行 3：左 Shift + z..m + , . / + 【右下角：↑ / 返回】
  k.add(_k(0, 3, 2.25, 'Shift', modifier: kModLShift, visual: KeyVisual.fn));
  const String z = 'zxcvbnm';
  for (int i = 0; i < z.length; i++) {
    k.add(_k(2.25 + i, 3, 1, z[i]));
  }
  k.add(_k(9.25, 3, 1, ','));
  k.add(_k(10.25, 3, 1, '.'));
  k.add(_k(11.25, 3, 1, '/'));
  k.add(_k(12.25, 3, 1.75, '↑', navRole: 'up', visual: KeyVisual.fn));
  k.add(_k(14, 3, 1, '返回', navRole: 'back', visual: KeyVisual.fn));

  // 行 4：Alt Win Space + 【右下角：← ↓ →】倒 T 方向键簇
  k.add(_k(1.25, 4, 1.5, 'Alt', modifier: kModLAlt, visual: KeyVisual.fn));
  k.add(_k(2.75, 4, 1.5, 'Win', modifier: kModLWin, visual: KeyVisual.fn));
  k.add(_k(4.25, 4, 6.5, 'Space'));
  k.add(_k(10.75, 4, 1.5, '←', navRole: 'left', visual: KeyVisual.fn));
  k.add(_k(12.25, 4, 1.5, '↓', navRole: 'down', visual: KeyVisual.fn));
  k.add(_k(13.75, 4, 1.25, '→', navRole: 'right', visual: KeyVisual.fn));

  return KeyLayout(
    id: 'popup',
    label: '弹出式',
    cols: 15,
    rows: 5,
    keys: k,
  );
}

/// 唯一的键位布局。
final KeyLayout kPopupLayout = _popupLayout();
