// 2148：PC（WSS）键盘键名映射纯函数回归。
//
// PC 键盘从 2146 起固定 WSS，按键不再走蓝牙 HID，必须翻成 PC 端
// server.py `key` 协议的键名。这里锁住映射规则：字母/数字/符号、命名键、
// 导航角色、空格（label 为空只能靠 action code 反查）、不可映射返回 null，
// 以及修饰键位 → mods 列表的顺序与去重。
import 'package:flutter_test/flutter_test.dart';
import 'package:movo_input/bt/hid_codes.dart';
import 'package:movo_input/bt/key_layouts.dart';
import 'package:movo_input/bt/pc_keys.dart';

KeyDef _key(
  String label, {
  String? navRole,
  HidAction? action,
  int? modifier,
}) =>
    KeyDef(
      x: 0,
      y: 0,
      w: 1,
      h: 1,
      label: label,
      navRole: navRole,
      action: action,
      modifier: modifier,
    );

void main() {
  group('pcKeyNameOf：字符键', () {
    test('字母统一小写（大写交给 combo_for 依 shift 补）', () {
      expect(pcKeyNameOf(_key('a')), 'a');
      expect(pcKeyNameOf(_key('z')), 'z');
      expect(pcKeyNameOf(_key('A')), 'a');
    });

    test('数字与可直传符号原样返回', () {
      for (final String s in <String>[
        '0', '1', '9', '-', '=', '[', ']', ';', "'", ',', '.', '/', '\\', '`',
      ]) {
        expect(pcKeyNameOf(_key(s)), s, reason: '符号 $s 应原样透传');
      }
    });

    test('上档符号不单独成键（键帽 sub 只是显示）', () {
      // '!' 不是键帽 label；若真出现，映射不到就返回 null，绝不误发。
      expect(pcKeyNameOf(_key('!')), isNull);
    });
  });

  group('pcKeyNameOf：命名键与导航', () {
    test('Enter/Backspace/Tab/Esc/Delete/Home/End/PgUp/PgDn', () {
      expect(pcKeyNameOf(_key('Enter')), 'enter');
      expect(pcKeyNameOf(_key('Backspace')), 'backspace');
      expect(pcKeyNameOf(_key('Tab')), 'tab');
      expect(pcKeyNameOf(_key('Esc')), 'esc');
      expect(pcKeyNameOf(_key('Delete')), 'delete');
      expect(pcKeyNameOf(_key('Home')), 'home');
      expect(pcKeyNameOf(_key('End')), 'end');
      expect(pcKeyNameOf(_key('PgUp')), 'page up');
      expect(pcKeyNameOf(_key('PgDn')), 'page down');
    });

    test('锁键：Caps/Num/Scroll → caps lock/num lock/scroll lock', () {
      expect(pcKeyNameOf(_key('Caps')), 'caps lock');
      expect(pcKeyNameOf(_key('Num')), 'num lock');
      expect(pcKeyNameOf(_key('Scroll')), 'scroll lock');
      expect(pcKeyNameOfLockCode(0x39), 'caps lock');
      expect(pcKeyNameOfLockCode(0x53), 'num lock');
      expect(pcKeyNameOfLockCode(0x47), 'scroll lock');
      expect(pcKeyNameOfLockCode(0x04), isNull);
      expect(lockStateKeyOf(0x39), 'caps');
      expect(lockStateKeyOf(0x53), 'num');
      expect(lockStateKeyOf(0x47), 'scroll');
      expect(lockStateKeyOf(0x04), isNull);
    });

    test('F1–F12 全量映射', () {
      for (int i = 1; i <= 12; i++) {
        expect(pcKeyNameOf(_key('F$i')), 'f$i');
      }
    });

    test('空格：label 为空，靠 HID action code 反查', () {
      final KeyDef space =
          _key('', action: const HidAction.keyboard(0x2C));
      expect(pcKeyNameOf(space), 'space');
    });

    test('方向键用箭头字符 + navRole 映射', () {
      expect(pcKeyNameOf(_key('\u2190', navRole: 'left')), 'left');
      expect(pcKeyNameOf(_key('\u2191', navRole: 'up')), 'up');
      expect(pcKeyNameOf(_key('\u2193', navRole: 'down')), 'down');
      expect(pcKeyNameOf(_key('\u2192', navRole: 'right')), 'right');
      expect(pcKeyNameOfRole('ok'), 'enter');
      expect(pcKeyNameOfRole('back'), 'esc');
      expect(pcKeyNameOfRole('unknown'), isNull);
    });
  });

  group('pcKeyNameOf：不可映射', () {
    test('PrtSc / Fn / 空标签都返回 null', () {
      expect(pcKeyNameOf(_key('PrtSc')), isNull);
      expect(pcKeyNameOf(_key('Fn')), isNull);
      expect(pcKeyNameOf(_key('')), isNull);
    });
  });

  group('Fn 媒体键（pcKeyNameOfAction）', () {
    test('Fn 开：Consumer 媒体键翻成 PC 媒体键名', () {
      expect(pcKeyNameOfAction(const HidAction.consumer(ConsumerUsage.mute)),
          'volume mute');
      expect(
          pcKeyNameOfAction(const HidAction.consumer(ConsumerUsage.volumeDown)),
          'volume down');
      expect(pcKeyNameOfAction(const HidAction.consumer(ConsumerUsage.volumeUp)),
          'volume up');
      expect(
          pcKeyNameOfAction(
              const HidAction.consumer(ConsumerUsage.previousTrack)),
          'previous track');
      expect(pcKeyNameOfAction(const HidAction.consumer(ConsumerUsage.playPause)),
          'play/pause');
      expect(
          pcKeyNameOfAction(const HidAction.consumer(ConsumerUsage.nextTrack)),
          'next track');
    });

    test('不可映射：亮度/睡眠/键盘动作都返回 null', () {
      expect(
          pcKeyNameOfAction(
              const HidAction.consumer(ConsumerUsage.brightnessUp)),
          isNull);
      expect(pcKeyNameOfAction(const HidAction.consumer(ConsumerUsage.sleep)),
          isNull);
      expect(pcKeyNameOfAction(const HidAction.keyboard(0x43)), isNull);
      expect(pcKeyNameOfAction(null), isNull);
    });

    test('Fn 关：F10 走普通 f10；Fn 开：同一个 F10 走 volume mute', () {
      // Fn 关（普通 F 行）
      expect(pcKeyNameOf(_key('F10')), 'f10');
      // Fn 开（_actionOf 会返回 consumer mute，由 pcKeyNameOfAction 接管）
      expect(pcKeyNameOfAction(const HidAction.consumer(ConsumerUsage.mute)),
          'volume mute');
    });
  });

  group('鼠标 int8 解码', () {
    test('0 / 127 / 128 / 255 / 129 的有符号值', () {
      expect(int8Of(0), 0);
      expect(int8Of(127), 127);
      expect(int8Of(128), -128);
      expect(int8Of(255), -1);
      expect(int8Of(129), -127);
    });
  });

  group('modsOf：HID 修饰位 → PC mods', () {
    test('无修饰 = 空列表', () {
      expect(modsOf(0), isEmpty);
    });

    test('左右修饰位归并到同一个名字', () {
      expect(modsOf(kModLCtrl), <String>['ctrl']);
      expect(modsOf(kModRCtrl), <String>['ctrl']);
      expect(modsOf(kModLShift), <String>['shift']);
      expect(modsOf(kModRShift), <String>['shift']);
      expect(modsOf(kModLAlt), <String>['alt']);
      expect(modsOf(kModRAlt), <String>['alt']);
      expect(modsOf(kModLWin), <String>['windows']);
      expect(modsOf(kModRWin), <String>['windows']);
    });

    test('多修饰按 ctrl→shift→alt→windows 顺序输出', () {
      expect(
        modsOf(kModLWin | kModLAlt | kModLShift | kModLCtrl),
        <String>['ctrl', 'shift', 'alt', 'windows'],
      );
      expect(
        modsOf(kModLShift | kModLCtrl),
        <String>['ctrl', 'shift'],
      );
    });
  });
}
