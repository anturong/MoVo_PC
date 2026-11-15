// 设备级记忆（HostOverride / HostOverrides）的**攻击性**回归 —— QA 独立编写。
//
// 与 test/host_override_test.dart 的区别：那边跑 happy path，这里专门喂坏数据、
// 喂边界值、喂跨设备交叉写入，验收这几条硬约束：
//
//   * 坏 JSON / 空串 / 非 Map / 缺字段 / 字段类型错 → **退化不崩**（读失败最多
//     回到默认值，不能让键盘页因为一份坏数据起不来）；
//   * 两台设备各写各读，互不污染；清一台不影响另一台；
//   * 地址大小写混写视为同一台（B2）；
//   * `legacy` 的 null（没记忆）与 false（显式 Std）不能混同；
//   * 表为空时查任意地址 = 没记忆（null），不抛异常；
//   * Dart 发出去的方法名 / 参数名与 BluetoothHidController.kt 的 `call.method` /
//     `call.argument(...)` 逐一对应（契约漂移会让原生静默走 else 分支）；
//   * nav / dpad 的取值域与 _loadOverrideFor / _persistDpadMode 的映射一致
//     （否则 firstWhere 的 orElse 会静默回退，记忆等于没恢复）。
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:movo_input/bt/gamepad_panel.dart';
import 'package:movo_input/bt/hid_channel.dart';
import 'package:movo_input/bt/host_capability.dart';
import 'package:movo_input/bt/host_override.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const String kNuts = 'AA:BB:CC:DD:EE:FF';
  const String kPc = '11:22:33:44:55:66';

  // ---------------------------------------------------------------- 坏数据攻击
  group('坏数据一律退化，不抛异常', () {
    const List<String> kGarbage = <String>[
      '',
      '   ',
      '{',
      '{oops',
      'null',
      'true',
      '42',
      '"just a string"',
      '[]',
      '[1,2,3]',
      '[{"AA:BB:CC:DD:EE:FF":{"legacy":true}}]', // 外层是数组
      '{"AA:BB:CC:DD:EE:FF":null}',
      '{"AA:BB:CC:DD:EE:FF":"true"}',
      '{"AA:BB:CC:DD:EE:FF":[]}',
      '{"AA:BB:CC:DD:EE:FF":42}',
      '{"AA:BB:CC:DD:EE:FF":{"legacy":{"nested":true}}}',
      '{"  ":{"legacy":true}}', // 全空白的 key
      '{"":{}}',
      '\u0000{"legacy":true}',
    ];

    for (final String raw in kGarbage) {
      test('decode(${jsonEncode(raw)}) 不抛，且查表安全', () {
        late HostOverrides table;
        expect(
          () => table = HostOverrides.decode(raw),
          returnsNormally,
          reason: '坏数据必须退化成空表，不能把键盘页带崩',
        );
        // 退化后的表查任何地址都只是「没记忆」。
        expect(table[kNuts], isNull);
        expect(table.length >= 0, isTrue);
      });
    }

    test('坏数据退化成空表而不是「半个表」（可继续写入，表是增量生长的）', () {
      final HostOverrides table = HostOverrides.decode('{oops')
          .withEntry(const HostOverride(address: kNuts, legacy: true));
      expect(table[kNuts]!.legacy, isTrue);
      expect(HostOverrides.decode(table.encode())[kNuts]!.legacy, isTrue);
    });

    test('超长 / 深层嵌套不崩', () {
      final String deep = '{"$kNuts":{"legacy":${'[' * 200}true${']' * 200}}}';
      expect(() => HostOverrides.decode(deep), returnsNormally);
      final String longKey = '${'F' * 4096}:00';
      expect(
        () => HostOverrides.decode('{"$longKey":{"legacy":true}}'),
        returnsNormally,
      );
    });
  });

  // ------------------------------------------------------------ null ≠ false
  group('legacy：null（没记忆）≠ false（显式 Std）', () {
    test('legacy 显式为 null = 没记忆，整条被丢弃', () {
      expect(
        HostOverride.fromJson(kNuts, <String, dynamic>{
          'legacy': null,
          'source': 'manual',
        }),
        isNull,
        reason: 'null 是「没记忆」，不能猜成 false',
      );
      final HostOverrides table = HostOverrides.decode(
        '{"$kNuts":{"legacy":null,"source":"manual"}}',
      );
      expect(table.isEmpty, isTrue);
      expect(table[kNuts], isNull);
    });

    test('legacy 显式 false = 有记忆（Std 是用户/档案选定的值）', () {
      final HostOverride? e = HostOverride.fromJson(kNuts, <String, dynamic>{
        'legacy': false,
      });
      expect(e, isNotNull);
      expect(e!.legacy, isFalse);
      expect(e.isEmpty, isFalse);
      final HostOverrides table = HostOverrides.decode(
        '{"$kNuts":{"legacy":false}}',
      );
      expect(table.contains(kNuts), isTrue);
      expect(table[kNuts]!.legacy, isFalse);
    });

    test('字符串 / 数字 / 布尔混写都能落到 bool，无法识别的留 null', () {
      // 整条被丢弃（isEmpty）与「字段是 null」等价，都是「没记忆」。
      bool? parse(Object? v) =>
          HostOverride.fromJson(kNuts, <String, dynamic>{'legacy': v})?.legacy;

      expect(parse(true), isTrue);
      expect(parse('true'), isTrue);
      expect(parse('TRUE'), isTrue);
      expect(parse('1'), isTrue);
      expect(parse('yes'), isTrue);
      expect(parse(false), isFalse);
      expect(parse('false'), isFalse);
      expect(parse('0'), isFalse);
      expect(parse('no'), isFalse);
      // 不认识的字符串既不猜 true 也不猜 false。
      expect(parse('maybe'), isNull);
      expect(parse(''), isNull);
      expect(parse(2), isNull);
      expect(parse('-1'), isNull);
    });

    test('mix 表：null 条目被丢掉、false 条目留下、其它条目不受影响', () {
      final HostOverrides table = HostOverrides.decode(
        '{' 
        '"$kNuts":{"legacy":null},' 
        '"$kPc":{"legacy":false,"source":"manual"}'
        '}',
      );
      expect(table.length, 1);
      expect(table.contains(kNuts), isFalse);
      expect(table[kPc]!.legacy, isFalse);
      expect(table[kPc]!.isEmpty, isFalse);
    });
  });

  // ---------------------------------------------------------- 多设备交叉写入
  group('多设备隔离（B2 核心）', () {
    test('写两台设备后各自读自己的；交叉读不串味', () {
      final HostOverrides table = HostOverrides.empty()
          .withEntry(const HostOverride(
            address: kNuts,
            legacy: true,
            nav: 'remote',
            source: HostOverride.kSourceManual,
          ))
          .withEntry(const HostOverride(
            address: kPc,
            legacy: false,
            nav: 'keyboard',
            dpad: 'web',
            source: HostOverride.kSourceManual,
          ));
      expect(table.length, 2);
      expect(table[kNuts]!.legacy, isTrue);
      expect(table[kNuts]!.nav, 'remote');
      expect(table[kNuts]!.dpad, isNull, reason: 'A 没记 dpad，不许借 B 的');
      expect(table[kPc]!.legacy, isFalse);
      expect(table[kPc]!.nav, 'keyboard');
      expect(table[kPc]!.dpad, 'web');
    });

    test('改一台设备的字段不覆盖另一台（同字段各自独立）', () {
      HostOverrides table = HostOverrides.empty()
          .withEntry(const HostOverride(address: kNuts, legacy: true))
          .withEntry(const HostOverride(address: kPc, legacy: true));
      table = table.withEntry(const HostOverride(address: kPc, legacy: false));
      expect(table[kNuts]!.legacy, isTrue, reason: '改 B 不许动 A');
      expect(table[kPc]!.legacy, isFalse);
      expect(table.length, 2);
    });

    test('清除 A 不影响 B；清不存在的地址是幂等空操作', () {
      final HostOverrides table = HostOverrides.empty()
          .withEntry(const HostOverride(address: kNuts, legacy: true))
          .withEntry(const HostOverride(address: kPc, nav: 'hybrid'));
      final HostOverrides afterClear = table.without(kNuts);
      expect(afterClear.contains(kNuts), isFalse);
      expect(afterClear[kPc]!.nav, 'hybrid');
      expect(afterClear.length, 1);
      // 再清一次 / 清未知地址：不抛、其余原样。
      final HostOverrides twice = afterClear
          .without(kNuts)
          .without('FF:FF:FF:FF:FF:FF')
          .without('');
      expect(twice.length, 1);
      expect(twice[kPc]!.nav, 'hybrid');
    });

    test('清除后按安全默认回落：查不到 = 没记忆（调用方走 Std）', () {
      final HostOverrides table =
          HostOverrides.empty().withEntry(const HostOverride(address: kNuts, legacy: true));
      expect(table[kNuts]!.legacy, isTrue);
      final HostOverrides cleared = table.without(kNuts);
      expect(cleared[kNuts], isNull, reason: 'B4：清除后必须是「没记忆」，不是记住 false');
      expect(cleared.isEmpty, isTrue);
      expect(cleared.encode(), '', reason: '空表编码成空串，原生当成「没有表」');
    });
  });

  // ---------------------------------------------------------- 地址大小写规范化
  group('地址大小写视为同一台（B2）', () {
    test('decode 出来的 key 一定是规范化大写（原生写小写也能读回）', () {
      final HostOverrides table = HostOverrides.decode(
        '{"${kNuts.toLowerCase()}":{"legacy":true,"source":"manual"}}',
      );
      expect(table.length, 1);
      expect(table.contains(kNuts), isTrue);
      expect(table[kNuts]!.legacy, isTrue);
      expect(table[kNuts.toLowerCase()]!.legacy, isTrue);
      expect(table[' ${kNuts.toLowerCase()} ']!.legacy, isTrue);
      // 编码回原生时 key 已经是规范化的，不会和新写入的条目分裂成两条。
      expect((jsonDecode(table.encode()) as Map<String, dynamic>).keys, <String>[kNuts]);
    });

    test('同一台设备用不同大小写清除，能清掉', () {
      final HostOverrides table = HostOverrides.decode(
        '{"$kNuts":{"legacy":true},"$kPc":{"nav":"web"}}',
      );
      final HostOverrides cleared = table.without(kNuts.toLowerCase());
      expect(cleared.contains(kNuts), isFalse);
      expect(cleared.length, 1);
      expect(cleared[kPc]!.nav, 'web');
    });

    test('两台设备大小写混写时不会被合并成一条', () {
      final HostOverrides table = HostOverrides.decode(
        '{"${kNuts.toUpperCase()}":{"legacy":true},'
        '"${kPc.toLowerCase()}":{"legacy":false}}',
      );
      expect(table.length, 2);
      expect(table[kNuts]!.legacy, isTrue);
      expect(table[kPc]!.legacy, isFalse);
    });

    test('空地址不落表；空白的 decode key 也跳过（原生写不进来这种 key）', () {
      final HostOverrides table = HostOverrides.empty()
          .withEntry(const HostOverride(address: '', legacy: true));
      expect(table.isEmpty, isTrue);
      expect(HostOverrides.decode('{"":{"legacy":true}}').isEmpty, isTrue);
      expect(HostOverrides.decode('{"   ":{"legacy":true}}').isEmpty, isTrue);
    });

    // P3-1 回归（原「幽灵条目」缺陷，已修）：withEntry / of 现在先 canonicalAddress
    // 再判空，key 与条目内 address 都用规范值。全空白地址彻底进不了表，也不再
    // 出现「operator[] 读不到、without 删不掉、encode 还写回原生」的条目。
    for (final String blank in <String>['', '   ', '\t', ' \n ']) {
      test('空白地址 ${jsonEncode(blank)} 经 withEntry 进不了表（P3-1 回归）', () {
        final HostOverrides table = HostOverrides.empty()
            .withEntry(HostOverride(address: blank, legacy: true));
        expect(table.isEmpty, isTrue);
        expect(table.length, 0);
        expect(table[''], isNull);
        expect(table['   '], isNull);
        expect(table[kNuts], isNull, reason: '不许误伤真设备');
        // 真实危害路径：encode() 是「写回原生」的唯一出口，不能带出空 key 条目。
        expect(table.encode(), isEmpty);
        // without 幂等：删不到东西也不能抛、不能凭空长出条目。
        expect(table.without(blank).isEmpty, isTrue);
        expect(table.without('').isEmpty, isTrue);
      });
    }

    test('表里混入空白地址后，encode 出的 JSON 只有真设备（P3-1 危害路径）', () {
      final HostOverrides table = HostOverrides.empty()
          .withEntry(const HostOverride(address: '   ', legacy: true))
          .withEntry(const HostOverride(address: '', nav: 'remote'))
          .withEntry(const HostOverride(address: kNuts, legacy: true));
      expect(table.length, 1);
      final Map<String, dynamic> json =
          jsonDecode(table.encode()) as Map<String, dynamic>;
      expect(json.keys.toList(), <String>[kNuts], reason: '原生不该收到空 key');
      expect(json.containsKey(''), isFalse);
      expect(json.containsKey('   '), isFalse);
      expect(table.without('   ')[kNuts]!.legacy, isTrue, reason: '清空白地址不能碰到真设备');
    });

    test('全空白地址经 of() 也被过滤（P3-1 回归）', () {
      final HostOverrides table = HostOverrides.of(<HostOverride>[
        const HostOverride(address: '   ', legacy: true),
        const HostOverride(address: '\t\n', nav: 'remote'),
        const HostOverride(address: kNuts, legacy: true),
      ]);
      expect(table.length, 1, reason: '只留那台真有地址的设备');
      expect(table[kNuts]!.legacy, isTrue);
    });

    test('小写地址写入后按大写查得到，且 encode 出来的 key 是规范值（P3-1 回归）', () {
      final HostOverrides table = HostOverrides.empty().withEntry(
        const HostOverride(address: 'aa:bb:cc:dd:ee:ff', legacy: true),
      );
      expect(table.length, 1);
      expect(table[kNuts]!.legacy, isTrue);
      expect(table.entries.single.address, kNuts, reason: '条目内地址也要规范化');
      expect(
        (jsonDecode(table.encode()) as Map<String, dynamic>).keys,
        <String>[kNuts],
      );
      expect(HostOverrides.of(<HostOverride>[
        const HostOverride(address: 'aa:bb:cc:dd:ee:ff', legacy: true),
      ])[kNuts]!.legacy, isTrue);
    });

    test('同地址大小写混写只留一条，后写的赢（不会分裂成两份记忆）', () {
      final HostOverrides table = HostOverrides.empty()
          .withEntry(
            const HostOverride(address: 'aa:bb:cc:dd:ee:ff', legacy: true),
          )
          .withEntry(const HostOverride(address: kNuts, legacy: false));
      expect(table.length, 1, reason: '同一台设备只能有一条');
      expect(table[kNuts]!.legacy, isFalse, reason: '后写的覆盖先写的');
    });

    test('空条目 withEntry 等价于清除该地址（单条清空的语义）', () {
      final HostOverrides table = HostOverrides.empty()
          .withEntry(const HostOverride(address: kNuts, legacy: true))
          .withEntry(const HostOverride(address: kNuts));
      expect(table.isEmpty, isTrue);
    });
  });

  // -------------------------------------------------------------- 空表 / 未知
  group('空表与未知设备', () {
    test('空表查任意地址返回 null，不抛', () {
      final HostOverrides table = HostOverrides.empty();
      expect(table.isEmpty, isTrue);
      expect(table[kNuts], isNull);
      expect(table.contains(kNuts), isFalse);
      expect(table.entries.isEmpty, isTrue);
      expect(table.length, 0);
    });

    test('表里只有 A 时查 B = 没记忆（未知设备走安全默认 Std）', () {
      final HostOverrides table =
          HostOverrides.decode('{"$kNuts":{"legacy":true}}');
      expect(table[kPc], isNull);
      expect(table.contains(kPc), isFalse);
    });
  });

  // ------------------------------------------------------- 原生通道契约（Dart 侧）
  group('通道契约：方法名与参数名对得上 Kotlin', () {
    final TestDefaultBinaryMessenger messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const MethodChannel channel = MethodChannel('movo/bt_hid');
    final List<MethodCall> calls = <MethodCall>[];
    Object? getOverridesReply = '{}';

    setUp(() {
      calls.clear();
      getOverridesReply = '{}';
      messenger.setMockMethodCallHandler(channel, (MethodCall call) async {
        calls.add(call);
        if (call.method == 'getOverrides') return getOverridesReply;
        if (call.method == 'clearOverride') return true;
        if (call.method == 'setOverrideField') return true;
        if (call.method == 'setLegacy') return call.arguments['on'];
        return null;
      });
    });

    tearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
    });

    test('setLegacy: method=setLegacy, args={on,source}，两种 source 都发得出去', () async {
      final BtHidChannel hid = BtHidChannel.instance;
      expect(await hid.setLegacy(true), isTrue);
      expect(await hid.setLegacy(false, source: HostOverride.kSourceAuto), isFalse);

      expect(calls.map((MethodCall c) => c.method).toList(),
          <String>['setLegacy', 'setLegacy']);
      final Map<Object?, Object?> first =
          calls[0].arguments as Map<Object?, Object?>;
      expect(first['on'], isTrue);
      expect(first['source'], 'manual', reason: '默认来源必须是 manual');
      final Map<Object?, Object?> second =
          calls[1].arguments as Map<Object?, Object?>;
      expect(second['on'], isFalse);
      expect(second['source'], 'auto', reason: '档案下发必须是 auto，否则清除后回不到档案值');
    });

    test('getOverrides: 解析原生字符串；null / 非 Map / 坏 JSON 都退化成空表', () async {
      final BtHidChannel hid = BtHidChannel.instance;

      getOverridesReply = '{"$kNuts":{"legacy":true,"source":"manual"}}';
      final HostOverrides ok = await hid.getOverrides();
      expect(ok.length, 1);
      expect(ok[kNuts]!.legacy, isTrue);
      expect(ok[kNuts]!.isManual, isTrue);

      getOverridesReply = null; // 老原生没有这个方法时 invokeMethod 返回 null
      expect((await hid.getOverrides()).isEmpty, isTrue);

      getOverridesReply = 42; // 类型不对
      expect((await hid.getOverrides()).isEmpty, isTrue);

      getOverridesReply = 'not json';
      expect((await hid.getOverrides()).isEmpty, isTrue);
    });

    test('clearOverride: method=clearOverride, args={address}', () async {
      expect(await BtHidChannel.instance.clearOverride(kNuts.toLowerCase()), isTrue);
      expect(calls.single.method, 'clearOverride');
      expect((calls.single.arguments as Map<Object?, Object?>)['address'],
          kNuts.toLowerCase());
    });

    test('setOverrideField: method=setOverrideField, args={address,field,value}', () async {
      expect(
        await BtHidChannel.instance.setOverrideField(kNuts, 'dpad', 'web'),
        isTrue,
      );
      expect(calls.single.method, 'setOverrideField');
      final Map<Object?, Object?> args =
          calls.single.arguments as Map<Object?, Object?>;
      expect(args['address'], kNuts);
      expect(args['field'], 'dpad');
      expect(args['value'], 'web');
    });
  });

  // ------------------------------------------- nav / dpad 取值域必须能对上档案
  group('nav / dpad 取值域（记忆恢复不能静默落空）', () {
    test('nav id 必须能在 kNavPresets 里找到（否则 _loadOverrideFor 静默回退）', () {
      final Set<String> ids =
          kNavPresets.map((NavPreset s) => s.id).toSet();
      for (final String id in <String>['remote', 'hybrid', 'keyboard']) {
        expect(ids.contains(id), isTrue, reason: '记忆里的 nav=$id 必须有对应预设包');
      }
    });

    test('dpad 记忆值与 GamepadDpadMode 的 label 小写一一对应', () {
      for (final GamepadDpadMode m in GamepadDpadMode.values) {
        expect(
          <String>['native', 'android', 'web'].contains(m.label.toLowerCase()),
          isTrue,
          reason: '${m.label} 的小写必须落在档案/记忆允许的取值域内',
        );
      }
    });

    test('记忆里的 nav/dpad 能驱动出预期枚举（模拟 _loadOverrideFor 的映射）', () {
      final HostOverride? e = HostOverride.fromJson(kNuts, <String, dynamic>{
        'nav': 'hybrid',
        'dpad': 'web',
      });
      expect(e, isNotNull);
      final String navId = e!.nav ?? '';
      expect(
        navPresetById(navId)!.id,
        'hybrid',
      );
      expect(
        GamepadDpadMode.values
            .firstWhere((GamepadDpadMode m) => m.label.toLowerCase() == e.dpad),
        GamepadDpadMode.web,
      );
    });
  });
}
