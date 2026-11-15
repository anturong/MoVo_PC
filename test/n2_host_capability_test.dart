// 计划 3 N2：宿主能力表 + 每键兜底顺序 的逻辑层回归。
//
// 覆盖：
//   * 三档预设包 → 能力表的映射等价（遥控器档在华为上解析出键盘方向而非
//     Consumer 方向；三档报文语义与旧 kNavRemote/Hybrid/Keyboard 逐一对应）；
//   * 每键兜底顺序：解析、首个「该宿主认」候选命中、候选全空 = 不可用（null）；
//   * 能力表解析（cap.* / keys.*）：none 语义、部分指定回落保守默认、
//     非法 token 容错（跳过 + 记日志，不抛异常）；
//   * 未知设备保守安全默认；
//   * 能力表 JSON 往返 + 坏数据退化；
//   * 内置两份真实档案携带实测能力表。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:movo_input/bt/hid_codes.dart';
import 'package:movo_input/bt/host_capability.dart';
import 'package:movo_input/services/app_log.dart';
import 'package:movo_input/services/device_profile.dart';

HidAction? resolve(HostCapability cap, String key) => cap.actionFor(key);

void main() {
  group('三档预设包 → 能力表（与旧 NavScheme 报文语义等价）', () {
    test('遥控器档：键盘方向 + Enter，返回/主页走 Consumer', () {
      final HostCapability cap = kPresetRemote.capability;
      final HidAction? up = resolve(cap, 'up');
      expect(up!.report, kReportKeyboard);
      expect(up.code, 0x52);
      expect(resolve(cap, 'down')!.code, 0x51);
      expect(resolve(cap, 'left')!.code, 0x50);
      expect(resolve(cap, 'right')!.code, 0x4F);
      expect(resolve(cap, 'ok')!.code, 0x28);
      final HidAction? back = resolve(cap, 'back');
      expect(back!.report, kReportConsumer);
      expect(back.code, ConsumerUsage.acBack);
      final HidAction? home = resolve(cap, 'home');
      expect(home!.report, kReportConsumer);
      expect(home.code, ConsumerUsage.acHome);
    });

    test('遥控器档在华为上解析出键盘方向而非 Consumer 方向（N2 核心等价判据）', () {
      final HostCapability cap = kPresetRemote.capability;
      // 华为实测：Consumer 0x042–0x045 不认；能力表（允许清单）里没有它们。
      expect(cap.recognizes(HidAction.consumer(ConsumerUsage.menuUp)), isFalse,
          reason: '遥控器档的 Consumer 允许清单不含方向 usage');
      // 解析结果必须是键盘方向（与原装遥控器同通道）。
      expect(resolve(cap, 'up')!.report, kReportKeyboard,
          reason: '遥控器档方向键必须走键盘集合');
    });

    test('Consumer 档：方向/确认走 Consumer usage，键盘码只是第二候选', () {
      final HostCapability cap = kPresetHybrid.capability;
      final HidAction? up = resolve(cap, 'up');
      expect(up!.report, kReportConsumer);
      expect(up.code, ConsumerUsage.menuUp);
      expect(resolve(cap, 'ok')!.code, ConsumerUsage.menuSelect);
      expect(resolve(cap, 'back')!.code, ConsumerUsage.acBack);
      // 兜底：Consumer usage 不被认时退回键盘码（第一候选优先，不认才轮到）。
      final HostCapability broken = HostCapability(
        keyboard: cap.keyboard,
        consumer: cap.consumer.difference(<int>{ConsumerUsage.menuUp}),
        keys: cap.keys,
      );
      expect(broken.actionFor('up')!.report, kReportKeyboard,
          reason: 'menuUp 不认时兜底到键盘 0x52');
    });

    test('纯键盘档：Esc 才是返回语义，主页仍走 Consumer', () {
      final HostCapability cap = kPresetKeyboard.capability;
      expect(resolve(cap, 'back')!.report, kReportKeyboard);
      expect(resolve(cap, 'back')!.code, 0x29);
      expect(resolve(cap, 'home')!.report, kReportConsumer);
      expect(resolve(cap, 'home')!.code, ConsumerUsage.acHome);
      expect(resolve(cap, 'up')!.code, 0x52);
    });

    test('三个预设包 id 与 device_overrides nav 取值域逐字对齐', () {
      expect(
        kNavPresets.map((NavPreset s) => s.id).toList(),
        <String>['remote', 'hybrid', 'keyboard'],
      );
      expect(navPresetById('remote')!.label, '遥控器');
      expect(navPresetById('nope'), isNull);
      expect(navPresetById(''), isNull, reason: '空 id / 未知 id 都返回 null，调用方保持当前配置');
    });

    test('默认兜底顺序覆盖键盘屏全部 7 个导航角色', () {
      for (final String role in <String>[
        'up', 'down', 'left', 'right', 'ok', 'back', 'home',
      ]) {
        expect(kDefaultKeyOrders.containsKey(role), isTrue,
            reason: 'key_layouts 的 navRole=$role 必须有默认兜底顺序');
        expect(kDefaultKeyOrders[role], isNotEmpty);
      }
    });
  });

  group('未知设备保守安全默认', () {
    test('kCapDefault = 遥控器档能力表 + 不假设鼠标集合', () {
      expect(kCapDefault.mouseAxes, isFalse,
          reason: '未知设备不假设宿主有鼠标集合（触控板默认方向键降级）');
      expect(kCapDefault.keyboard.contains(0x52), isTrue);
      expect(kCapDefault.keyboard.contains(0x04), isTrue,
          reason: '键盘集合敢假设标准可用（字母 a）');
      expect(kCapDefault.keyboard.contains(0x28), isTrue);
      expect(
        kCapDefault.consumer,
        <int>{ConsumerUsage.acBack, ConsumerUsage.acHome},
        reason: 'Consumer 只发已知安全的返回/主页',
      );
      expect(kCapDefault.recognizes(HidAction.consumer(ConsumerUsage.menuUp)),
          isFalse);
      expect(resolve(kCapDefault, 'up')!.report, kReportKeyboard);
      expect(resolve(kCapDefault, 'back')!.code, ConsumerUsage.acBack);
    });
  });

  group('token 解析（容错：跳过 + 记日志，不抛异常）', () {
    void noWarn(String _) => fail('不应产生解析警告: ');
    void collect(String m) => AppLog.add(m);

    test('合法 token', () {
      final HidAction? kb = parseCandidateToken('keyboard.0x4A', onWarning: noWarn);
      expect(kb!.report, kReportKeyboard);
      expect(kb.code, 0x4A);
      final HidAction? named = parseCandidateToken('consumer.ac_home', onWarning: noWarn);
      expect(named!.report, kReportConsumer);
      expect(named.code, 0x0223);
      final HidAction? hex = parseCandidateToken('consumer.0x0224', onWarning: noWarn);
      expect(hex!.code, 0x0224);
      final HidAction? keyName =
          parseCandidateToken('keyboard.Enter', onWarning: noWarn);
      expect(keyName!.code, 0x28, reason: '键盘 token 支持键名（大小写不敏感）');
    });

    test('none / 空 token → null（跳过）', () {
      expect(parseCandidateToken('none', onWarning: noWarn), isNull);
      expect(parseCandidateToken('NONE', onWarning: noWarn), isNull);
      expect(parseCandidateToken('', onWarning: noWarn), isNull);
      expect(parseCandidateToken('  ', onWarning: noWarn), isNull);
    });

    test('未知 / 超范围 token：跳过并记日志，绝不抛异常', () {
      AppLog.clear();
      expect(parseCandidateToken('keyboard.0xFFFF', onWarning: collect), isNull,
          reason: '键盘键码超 0x00–0xFF（且报文里只有一字节）→ 跳过');
      expect(parseCandidateToken('consumer.bogus', onWarning: collect), isNull);
      expect(parseCandidateToken('midi.0x01', onWarning: collect), isNull,
          reason: '未知 usage 页 → 跳过');
      expect(parseCandidateToken('keyboard.', onWarning: collect), isNull);
      expect(parseCandidateToken('没有前缀', onWarning: collect), isNull);
      expect(AppLog.text, contains('keyboard.0xFFFF'),
          reason: '跳过的 token 要记日志');
    });

    test('候选列表：内联 / 逗号分隔 / none 整值', () {
      final List<HidAction> list = parseCandidateList(
        '[keyboard.0x52, consumer.menu_up]',
        onWarning: noWarn,
      );
      expect(list.length, 2);
      expect(list.first.code, 0x52);
      expect(list.last.code, ConsumerUsage.menuUp);

      expect(parseCandidateList('none', onWarning: noWarn), isEmpty,
          reason: '整值 none = 空顺序 = 该键不可用');
      // 列表里的非法项被跳过，合法项保留。
      final List<HidAction> mixed = parseCandidateList(
        '[keyboard.0xFFFF, keyboard.0x52, consumer.bogus]',
        onWarning: collect,
      );
      expect(mixed.length, 1);
      expect(mixed.single.code, 0x52);
    });

    test('cap.keyboard / cap.consumer / cap.mouse 集合解析', () {
      expect(parseKeyboardSet('standard', onWarning: noWarn),
          HostCapability.standardKeyboard);
      expect(parseKeyboardSet('none', onWarning: noWarn), isEmpty);
      expect(parseKeyboardSet('[0x4F, keyboard.0x52]', onWarning: noWarn),
          <int>{0x4F, 0x52});
      expect(parseConsumerSet('none', onWarning: noWarn), isEmpty);
      expect(parseConsumerSet('', onWarning: noWarn),
          <int>{ConsumerUsage.acBack, ConsumerUsage.acHome},
          reason: '未声明 = 保守默认（返回/主页）');
      expect(parseConsumerSet('[0x0223, consumer.ac_back]', onWarning: noWarn),
          <int>{0x0223, 0x0224});
      expect(parseConsumerSet('[0x042]', onWarning: noWarn), <int>{0x042});
      expect(parseMouseCapability('true'), isTrue);
      expect(parseMouseCapability('false'), isFalse);
      expect(parseMouseCapability('none'), isFalse,
          reason: 'none = 不假设鼠标集合');
    });
  });

  group('档案 front-matter → 能力表', () {
    DeviceProfile parse(String md) => DeviceProfileStore().parse(md);

    test('任一 cap.* / keys.* 都没写 → capability 为 null（走预设包）', () {
      final DeviceProfile p = parse('---\nbrand: X\nmodel: Y\n---\n');
      expect(p.capability, isNull);
    });

    test('华为式能力表：键盘 standard、Consumer 只认返回/主页', () {
      final DeviceProfile p = parse(
        '---\nbrand: X\nmodel: Y\n'
        'cap.keyboard: standard\n'
        'cap.consumer: [0x0223, 0x0224]\n'
        '---\n',
      );
      final HostCapability cap = p.capability!;
      expect(resolve(cap, 'up')!.report, kReportKeyboard,
          reason: '遥控器语义在华为上必须解析出键盘方向，不是 Consumer 方向');
      expect(resolve(cap, 'back')!.code, ConsumerUsage.acBack);
      expect(cap.recognizes(HidAction.consumer(ConsumerUsage.menuUp)), isFalse,
          reason: 'Consumer 方向 null：允许清单不声明即不认');
      expect(cap.mouseAxes, isFalse);
    });

    test('每键兜底顺序：第一个「该宿主认」的候选命中', () {
      final DeviceProfile consumerUp = parse(
        '---\nbrand: X\nmodel: Y\n'
        'cap.consumer: [0x0042]\n'
        'keys.up: [consumer.menu_up, keyboard.0x52]\n'
        '---\n',
      );
      expect(consumerUp.capability!.actionFor('up')!.report, kReportConsumer,
          reason: '第一候选被认 → 命中 Consumer 方向');

      final DeviceProfile kbOnly = parse(
        '---\nbrand: X\nmodel: Y\n'
        'cap.consumer: none\n'
        'keys.up: [consumer.menu_up, keyboard.0x52]\n'
        '---\n',
      );
      expect(kbOnly.capability!.actionFor('up')!.report, kReportKeyboard,
          reason: '第一候选不认 → 轮到第二候选');
    });

    test('候选全空 / 全不认 → null（该键不可用，不静默发无效码）', () {
      final DeviceProfile noBack = parse(
        '---\nbrand: X\nmodel: Y\n'
        'cap.consumer: none\n'
        '---\n',
      );
      expect(noBack.capability!.actionFor('back'), isNull,
          reason: '默认顺序里 back 只有 Consumer 一个候选，不认 → 不可用');

      final DeviceProfile explicitNone = parse(
        '---\nbrand: X\nmodel: Y\n'
        'cap.consumer: [0x0224]\n'
        'keys.back: none\n'
        '---\n',
      );
      expect(explicitNone.capability!.actionFor('back'), isNull,
          reason: 'keys.back: none 是显式不可用，不许回落默认顺序');
      // 显式覆盖只影响写过的键，其它键不受牵连。
      expect(explicitNone.capability!.actionFor('up'), isNotNull);
    });

    test('部分指定：未声明的集合回落保守默认', () {
      final DeviceProfile p = parse(
        '---\nbrand: X\nmodel: Y\n'
        'cap.mouse: true\n'
        '---\n',
      );
      final HostCapability cap = p.capability!;
      expect(cap.mouseAxes, isTrue);
      expect(cap.keyboard.contains(0x28), isTrue, reason: '键盘默认 standard');
      expect(cap.consumer, <int>{ConsumerUsage.acBack, ConsumerUsage.acHome},
          reason: 'Consumer 默认只认返回/主页');
    });

    test('未知键 id 存档可查；非法 token 整列表全跳过 = 显式不可用', () {
      final DeviceProfile p = parse(
        '---\nbrand: X\nmodel: Y\n'
        'cap.consumer: [0x0224]\n'
        'keys.tab: [keyboard.0x2B]\n'
        'keys.menu: [consumer.bogus]\n'
        '---\n',
      );
      final HostCapability cap = p.capability!;
      expect(cap.keys.containsKey('tab'), isTrue,
          reason: 'keys.<id> 的 id 不限于 7 个导航角色，先存档');
      expect(cap.actionFor('tab')!.code, 0x2B);
      expect(cap.actionFor('menu'), isNull,
          reason: '候选 token 全部非法 → 空顺序 → 不可用（不抛异常）');
    });

    test('dash 缩进列表写法与内联等价', () {
      final DeviceProfile p = parse(
        '---\nbrand: X\nmodel: Y\n'
        'cap.consumer:\n'
        '  - 0x0223\n'
        '  - 0x0224\n'
        'keys.up:\n'
        '  - keyboard.0x52\n'
        '  - consumer.menu_up\n'
        '---\n',
      );
      final HostCapability cap = p.capability!;
      expect(cap.consumer, <int>{0x0223, 0x0224});
      expect(cap.actionFor('up')!.code, 0x52);
    });

    test('内置两份真实档案都携带实测能力表', () {
      final DeviceProfileStore store = DeviceProfileStore();
      final DeviceProfile huawei =
          store.parse(File('profiles/华为-KANT-350C.md').readAsStringSync());
      final DeviceProfile jmgo =
          store.parse(File('profiles/坚果-H70.md').readAsStringSync());

      expect(huawei.capability, isNotNull, reason: '华为档必须携带实测能力表');
      expect(huawei.capability!.actionFor('up')!.report, kReportKeyboard,
          reason: '华为实测：方向必须解析成键盘 usage');
      expect(huawei.capability!.actionFor('ok')!.code, 0x28,
          reason: '华为实测：确认是键盘 Enter');
      expect(huawei.capability!.actionFor('back')!.code, 0x0224,
          reason: '华为实测：返回走 Consumer AC Back');
      expect(
        huawei.capability!.recognizes(HidAction.consumer(ConsumerUsage.menuUp)),
        isFalse,
        reason: '华为实测：Consumer 方向不认',
      );

      expect(jmgo.capability, isNotNull, reason: '坚果档必须携带实测能力表');
      expect(jmgo.capability!.keyboard.contains(0x04), isTrue,
          reason: '坚果实测：键盘集合有效（搜索框真实打字）');
      // Consumer / 鼠标未逐键实测 → 保守默认，不在档案里声明能力。
      expect(jmgo.capability!.consumer,
          <int>{ConsumerUsage.acBack, ConsumerUsage.acHome});
      expect(jmgo.capability!.mouseAxes, isFalse);
    });
  });

  group('能力表 JSON 往返与坏数据', () {
    test('toJson → fromJson 往返等价（解析结果一致）', () {
      const HostCapability cap = HostCapability(
        keyboard: <int>{0x52, 0x51, 0x28},
        consumer: <int>{0x0223, 0x0224, 0x0042},
        mouseAxes: true,
        keys: <String, List<HidAction>>{
          'up': <HidAction>[
            HidAction.consumer(ConsumerUsage.menuUp),
            HidAction.keyboard(0x52),
          ],
          'back': <HidAction>[],
        },
      );
      final HostCapability back =
          HostCapability.fromJson(cap.toJson())!;
      expect(back.keyboard, cap.keyboard);
      expect(back.consumer, cap.consumer);
      expect(back.mouseAxes, isTrue);
      expect(back.actionFor('up')!.report, kReportConsumer);
      expect(back.actionFor('back'), isNull, reason: '空候选列表（显式不可用）保留');
    });

    test('坏 JSON：退化成 null，不抛异常', () {
      expect(HostCapability.fromJson(null), isNull);
      expect(HostCapability.fromJson(42), isNull);
      expect(HostCapability.fromJson('x'), isNull);
      expect(HostCapability.fromJson(<dynamic>[]), isNull);
      expect(HostCapability.fromJson(<String, dynamic>{'keyboard': 'oops'}),
          isNotNull,
          reason: '部分字段坏 → 只丢坏字段，其余照常（键盘退化成空集合）');
      expect(
        HostCapability.fromJson(<String, dynamic>{'keyboard': 'oops'})!
            .keyboard,
        isEmpty,
      );
    });
  });
}
