// 设备级配置记忆（HostOverride / HostOverrides）的纯逻辑回归。
//
// 背景（这是 B1/B2 的根因，别再退化回去）：
// 旧版 `legacy_host` 是**全局单布尔**。给坚果 H70 这类老电视开过 Compat 后换到
// Windows PC 依然带着，而 Compat 把键盘报文改写成 `id=2` 的 2 字节，标准主机
// 会当 Consumer 解析 —— PC 上一个字都打不出来。现在按蓝牙地址存，换机器各自
// 独立；同品牌不同型号（M4 要 Std / G9 要 Compat）也不再互相覆盖。
//
// 这里只测不依赖平台通道的编解码与表操作：原生 Kotlin 侧用同一份 JSON 结构
// （SharedPreferences 单 key `device_overrides`），字段名逐一对齐。
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:movo_input/bt/host_override.dart';

void main() {
  const String kNuts = 'AA:BB:CC:DD:EE:FF';
  const String kPc = '11:22:33:44:55:66';

  group('HostOverride 单条记忆', () {
    test('地址规范化：去空白 + 大写', () {
      expect(HostOverride.canonicalAddress('  aa:bb:cc:dd:ee:ff '), kNuts);
      expect(HostOverride.canonicalAddress(''), '');
    });

    test('完整字段解析 + source/manual 判定', () {
      final HostOverride? e = HostOverride.fromJson(kNuts, <String, dynamic>{
        'legacy': true,
        'nav': 'remote',
        'dpad': 'native',
        'source': 'manual',
      });
      expect(e, isNotNull);
      expect(e!.address, kNuts);
      expect(e.legacy, isTrue);
      expect(e.nav, 'remote');
      expect(e.dpad, 'native');
      expect(e.isManual, isTrue);
      expect(e.isEmpty, isFalse);
    });

    test('没写过的字段是 null，不是 false（null = 没记忆）', () {
      final HostOverride? e = HostOverride.fromJson(kNuts, <String, dynamic>{
        'legacy': false,
      });
      expect(e, isNotNull);
      expect(e!.legacy, isFalse, reason: '显式 std 是记忆');
      expect(e.nav, isNull);
      expect(e.dpad, isNull);
      expect(e.source, HostOverride.kSourceAuto, reason: '缺 source 默认自动');
    });

    test('空条目 / 非法条目 = 没记忆（返回 null）', () {
      expect(HostOverride.fromJson(kNuts, <String, dynamic>{}), isNull);
      expect(HostOverride.fromJson(kNuts, <String, dynamic>{'source': 'manual'}),
          isNull);
      expect(HostOverride.fromJson(kNuts, 'not-a-map'), isNull);
      expect(HostOverride.fromJson('', <String, dynamic>{'legacy': true}), isNull);
    });

    test('宽松解析：字符串布尔 + 非法 source 归一成 auto', () {
      final HostOverride? e = HostOverride.fromJson(kNuts, <String, dynamic>{
        'legacy': 'true',
        'nav': '  hybrid  ',
        'source': 'MANUAL', // 大小写不匹配 → 归一成 auto，不瞎猜
      });
      expect(e!.legacy, isTrue);
      expect(e.nav, 'hybrid', reason: '值要 trim');
      expect(e.source, HostOverride.kSourceAuto);
    });

    test('无法识别的布尔值不猜成 false，保留 null', () {
      final HostOverride? e = HostOverride.fromJson(kNuts, <String, dynamic>{
        'legacy': 'maybe',
        'nav': 'remote',
      });
      expect(e!.legacy, isNull);
      expect(e.nav, 'remote');
    });

    test('copyWith 只改指定字段，保留其余', () {
      const HostOverride base = HostOverride(
        address: kNuts,
        legacy: true,
        nav: 'remote',
        dpad: 'web',
        source: HostOverride.kSourceAuto,
      );
      final HostOverride next = base.copyWith(
        legacy: false,
        source: HostOverride.kSourceManual,
      );
      expect(next.legacy, isFalse);
      expect(next.nav, 'remote');
      expect(next.dpad, 'web');
      expect(next.source, HostOverride.kSourceManual);
      expect(next.address, kNuts);
    });

    test('相等性按全部字段比较', () {
      const HostOverride a = HostOverride(address: kNuts, legacy: true);
      const HostOverride b = HostOverride(address: kNuts, legacy: true);
      const HostOverride c = HostOverride(address: kNuts, legacy: false);
      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect(a, isNot(c));
    });
  });

  group('HostOverrides 整表', () {
    test('两台设备各自的记忆互不覆盖（B2 核心验收点）', () {
      final HostOverrides table = HostOverrides.empty()
          .withEntry(
            const HostOverride(
              address: kNuts,
              legacy: true,
              source: HostOverride.kSourceManual,
            ),
          )
          .withEntry(
            const HostOverride(
              address: kPc,
              legacy: false,
              source: HostOverride.kSourceManual,
            ),
          );
      expect(table.length, 2);
      expect(table[kNuts]!.legacy, isTrue, reason: '老电视要 Compat');
      expect(table[kPc]!.legacy, isFalse, reason: '标准 PC 必须是 Std');
    });

    test('查表大小写不敏感，写入时用规范化地址', () {
      final HostOverrides table = HostOverrides.empty().withEntry(
        HostOverride.fromJson(kNuts.toLowerCase(), <String, dynamic>{
          'legacy': true,
        })!,
      );
      expect(table[kNuts]!.legacy, isTrue);
      expect(table[kNuts.toLowerCase()]!.legacy, isTrue);
      expect(table.contains(' aa:bb:cc:dd:ee:ff '), isTrue);
      expect(table['FF:FF:FF:FF:FF:FF'], isNull);
    });

    test('清除一台设备不影响另一台（B4 语义）', () {
      final HostOverrides table = HostOverrides.empty()
          .withEntry(const HostOverride(address: kNuts, legacy: true))
          .withEntry(const HostOverride(address: kPc, nav: 'keyboard'))
          .without(kNuts);
      expect(table[kNuts], isNull);
      expect(table[kPc]!.nav, 'keyboard');
      expect(table.length, 1);
    });

    test('encode → decode 往返一致', () {
      final HostOverrides table = HostOverrides.empty()
          .withEntry(
            const HostOverride(
              address: kNuts,
              legacy: true,
              nav: 'remote',
              dpad: 'native',
              source: HostOverride.kSourceManual,
            ),
          )
          .withEntry(const HostOverride(address: kPc, nav: 'keyboard'));
      final HostOverrides back = HostOverrides.decode(table.encode());
      expect(back.length, 2);
      expect(back[kNuts], table[kNuts]);
      expect(back[kPc], table[kPc]);
    });

    test('编码结果就是原生约定的结构：地址 → {legacy,nav,dpad,source}', () {
      final String raw = HostOverrides.empty()
          .withEntry(
            const HostOverride(
              address: kNuts,
              legacy: true,
              source: HostOverride.kSourceManual,
            ),
          )
          .encode();
      final Map<String, dynamic> json =
          jsonDecode(raw) as Map<String, dynamic>;
      expect(json.keys.toList(), <String>[kNuts]);
      final Map<String, dynamic> entry =
          json[kNuts] as Map<String, dynamic>;
      expect(entry['legacy'], isTrue);
      expect(entry['source'], 'manual');
      expect(entry.containsKey('nav'), isFalse, reason: '没记忆的字段不落盘');
    });

    test('空表编码成空串（原生侧当成「没有表」）', () {
      expect(HostOverrides.empty().encode(), '');
      expect(HostOverrides.decode('').isEmpty, isTrue);
    });

    test('坏 JSON / 非对象结构都退化成空表，不抛异常', () {
      expect(HostOverrides.decode('{oops').isEmpty, isTrue);
      expect(HostOverrides.decode('[1,2,3]').isEmpty, isTrue);
      expect(HostOverrides.decode('"text"').isEmpty, isTrue);
      expect(HostOverrides.decode('null').isEmpty, isTrue);
      expect(HostOverrides.decode('   ').isEmpty, isTrue);
    });

    test('表里混入非法条目时跳过坏的、保留好的（增量生长形态）', () {
      final HostOverrides table = HostOverrides.decode(
        '{ "$kNuts": {"legacy": true}, "": {"legacy": true},'
        ' "BAD:AD": {}, "BAD2:AD": 42 }',
      );
      expect(table.length, 1);
      expect(table[kNuts]!.legacy, isTrue);
    });

    test('未知设备 = 没记忆：查出来是 null，调用方走安全默认 Std', () {
      final HostOverrides table = HostOverrides.decode(
        '{ "$kNuts": {"legacy": true} }',
      );
      final HostOverride? unknown = table['99:99:99:99:99:99'];
      expect(unknown, isNull);
      // 「没记忆」不等于「记了 false」——两者在 chip 上都显示 Std，
      // 但只有记过的才会显示「手动」。
      expect(table[kNuts]!.legacy, isTrue);
    });

    test('of() 过滤空条目，只留有效记忆', () {
      final HostOverrides table = HostOverrides.of(<HostOverride>[
        const HostOverride(address: kNuts, legacy: true),
        const HostOverride(address: kPc), // 空条目
        const HostOverride(address: '', legacy: true), // 无地址
      ]);
      expect(table.length, 1);
      expect(table[kNuts]!.legacy, isTrue);
    });
  });

  group('主机兼容三档滑块映射（2147）', () {
    test('自动来源恒为 0 档（不论 legacy 值）', () {
      expect(
        legacyModeIndexOf(legacyHost: false, source: HostOverride.kSourceAuto),
        0,
      );
      expect(
        legacyModeIndexOf(legacyHost: true, source: HostOverride.kSourceAuto),
        0,
      );
    });

    test('手动 + Std = 1 档，手动 + Compat = 2 档', () {
      expect(
        legacyModeIndexOf(
            legacyHost: false, source: HostOverride.kSourceManual),
        1,
      );
      expect(
        legacyModeIndexOf(
            legacyHost: true, source: HostOverride.kSourceManual),
        2,
      );
    });

    test('档位 → 写入组合：0 自动不写值、1 Std 手动、2 Compat 手动', () {
      expect(legacyModeForIndex(0), (legacy: false, manual: false));
      expect(legacyModeForIndex(1), (legacy: false, manual: true));
      expect(legacyModeForIndex(2), (legacy: true, manual: true));
      // 越界按最右档处理，绝不能回落到「自动」把用户的 Compat 悄悄关掉。
      expect(legacyModeForIndex(3), (legacy: true, manual: true));
    });

    test('来回切换：档位映射与写值语义可逆', () {
      for (final int i in <int>[1, 2]) {
        final ({bool legacy, bool manual}) m = legacyModeForIndex(i);
        expect(
          legacyModeIndexOf(
              legacyHost: m.legacy, source: HostOverride.kSourceManual),
          i,
        );
      }
    });
  });
}
