// QA 对抗测试（N2 宿主能力表 + N5 档案库整洁项）—— QA 独立编写，不复用工程师断言。
//
// 覆盖工程师自报实现里最容易被糊弄过去的点：
//   N2 逻辑层：
//     * 「键存在但列表为空（显式不可用）」vs「键不存在（默认顺序）」必须区分；
//     * keys.up: none 之后 actionFor('up') 必须 null（键盘集合再有效也不许回落）；
//     * 非法 token（keyboard.0xFFFF / consumer.bogus / 超范围 usage）跳过记日志不抛；
//     * 混合列表里非法项被剔除后**剩余候选的顺序必须保留**（兜底语义的前提）。
//   N2 优先级链（widget 级，走真实状态事件 → getOverrides → 档案匹配链路）：
//     * 第 4 层 保守默认：无档案时 Esc 发 Consumer 0x0224；
//     * 第 3 层 nav_scheme 映射预设 > 默认：nav_scheme=keyboard 时 Esc 发键盘 0x29；
//     * 第 2 层 档案能力表 > nav_scheme：档案 keys.back: none 时 Esc 什么都不发
//       （若 nav_scheme 赢了会发键盘 0x29 —— 两种失败形态都能被这条用例抓住）；
//     * 第 1 层 手动 device_overrides.nav > 档案能力表：nav=keyboard 记忆盖过
//       keys.back: none，Esc 恢复发键盘 0x29。
//   N5：
//     * 旧 prefs 数据（未转义 key 时代的存量 JSON）读取兼容 + 导入覆盖不膨胀；
//     * 转义可逆性加强版：('a\', 'b::c') 与 ('a\::b', 'c') 裸拼接**逐字相同**
//       （都是 `a\::b::c`），转义后必须还是两份。
//
// 已知缺陷探针（QA-BUG-1，已修复转正）：同一屏内切换主机时，A 机档案自定义能力表
// 曾残留到 B 机 —— bt_keyboard_screen._applyQuirks 里 `if (_navPreset.isNotEmpty)`
// 这层守卫挡住了「档案 A 自定义表 → 档案 B 自定义表」的换装。守卫已删除，探针转正。
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:movo_input/bt/bt_keyboard_screen.dart';
import 'package:movo_input/bt/hid_codes.dart';
import 'package:movo_input/bt/host_capability.dart';
import 'package:movo_input/services/app_log.dart';
import 'package:movo_input/services/device_profile.dart';
import 'package:shared_preferences/shared_preferences.dart';

// ---------------------------------------------------------------------------
// N2 逻辑层
// ---------------------------------------------------------------------------

/// 原生通道被拦下来的报文：id + 字节。
class _Sent {
  _Sent(this.id, this.bytes);
  final int id;
  final List<int> bytes;
}

void main() {
  group('N2 对抗：显式不可用 vs 键不存在', () {
    test('键存在但列表为空 = 显式不可用，不回落默认顺序', () {
      final HostCapability cap = HostCapability(
        keyboard: HostCapability.standardKeyboard,
        consumer: <int>{ConsumerUsage.acBack},
        keys: <String, List<HidAction>>{
          'back': <HidAction>[], // 显式空，尽管默认顺序本可解析出 acBack
        },
      );
      expect(cap.actionFor('back'), isNull,
          reason: '空列表必须盖过默认顺序（档案写了 keys.back 就是最终裁决）');
    });

    test('键不存在 = 走默认顺序', () {
      final HostCapability cap = HostCapability(
        keyboard: HostCapability.standardKeyboard,
        consumer: <int>{ConsumerUsage.acBack},
        // keys 留空：back 没有覆盖 → 默认顺序里的 Consumer acBack 命中。
      );
      final HidAction? back = cap.actionFor('back');
      expect(back, isNotNull);
      expect(back!.report, kReportConsumer);
      expect(back.code, ConsumerUsage.acBack);
    });

    test('keys.up: none 之后 actionFor(up) 返回 null（键盘集合再有效也不回落）', () {
      final HostCapability cap = HostCapability(
        keyboard: HostCapability.standardKeyboard,
        keys: <String, List<HidAction>>{'up': <HidAction>[]},
      );
      expect(cap.actionFor('up'), isNull,
          reason: '显式 none 不许被「键盘方向是默认第一候选」绕过');
      // 显式 none 只作用于写过的键。
      expect(cap.actionFor('down'), isNotNull,
          reason: '没写的键照常走默认顺序');
    });

    test('档案 front-matter 写 keys.up: none 同样不可用', () {
      final DeviceProfile p = DeviceProfileStore().parse(
        '---\nbrand: X\nmodel: Y\n'
        'cap.keyboard: standard\n'
        'cap.consumer: none\n'
        'keys.up: none\n'
        '---\n',
      );
      expect(p.capability!.actionFor('up'), isNull);
    });
  });

  group('N2 对抗：非法 token 容错', () {
    void collect(String m) => AppLog.add(m);

    test('keyboard.0xFFFF / consumer.bogus 跳过不抛，剩余候选顺序保留', () {
      AppLog.clear();
      final List<HidAction> list = parseCandidateList(
        '[keyboard.0xFFFF, consumer.bogus, keyboard.0x52, consumer.ac_back]',
        onWarning: collect,
      );
      expect(list.length, 2, reason: '两个非法 token 被剔除');
      expect(list[0].report, kReportKeyboard);
      expect(list[0].code, 0x52, reason: '剩余候选必须保持原顺序');
      expect(list[1].report, kReportConsumer);
      expect(list[1].code, ConsumerUsage.acBack);
      expect(AppLog.text, contains('keyboard.0xFFFF'));
      expect(AppLog.text, contains('consumer.bogus'));
    });

    test('超范围 usage 在集合解析里同样被跳过', () {
      expect(parseKeyboardSet('[0x1FFFF, 0x52]'), <int>{0x52});
      expect(parseConsumerSet('[0x1FFFF, ac_back]'),
          <int>{ConsumerUsage.acBack});
    });

    test('整列表全非法 → 空顺序（= 显式不可用），不抛异常', () {
      final DeviceProfile p = DeviceProfileStore().parse(
        '---\nbrand: X\nmodel: Y\n'
        'cap.consumer: [0x0224]\n'
        'keys.home: [consumer.bogus, keyboard.0xFFFF]\n'
        '---\n',
      );
      expect(p.capability!.actionFor('home'), isNull,
          reason: '全非法候选 = 空顺序 = 该键不可用，而不是回落默认顺序');
      expect(parseCandidateList('bogus', onWarning: collect), isEmpty);
    });
  });

  // -------------------------------------------------------------------------
  // N2 优先级链（widget 级）
  // -------------------------------------------------------------------------
  group('N2 对抗：优先级链四层', () {
    TestWidgetsFlutterBinding.ensureInitialized();

    final TestDefaultBinaryMessenger messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const MethodChannel kMethod = MethodChannel('movo/bt_hid');
    const String kAddr = 'AA:BB:CC:DD:EE:FF';
    const String kAddrB = '11:22:33:44:55:66';

    final List<_Sent> sent = <_Sent>[];
    String overridesJson = '{}';

    /// 用真实档案解析器构造 prefs 里的用户层档案（保证 JSON 形状与 App 一致）。
    Future<void> seedProfiles(List<String> mdList) async {
      final DeviceProfileStore builder = DeviceProfileStore();
      final List<Map<String, dynamic>> jsons = <Map<String, dynamic>>[];
      for (final String md in mdList) {
        jsons.add(builder.parse(md).toJson());
      }
      SharedPreferences.setMockInitialValues(<String, Object>{
        DeviceProfileStore.kProfilesKey: jsonEncode(jsons),
      });
    }

    setUp(() {
      AppLog.clear();
      sent.clear();
      overridesJson = '{}';
      SharedPreferences.setMockInitialValues(<String, Object>{});
      messenger.setMockMethodCallHandler(kMethod, (MethodCall call) async {
        switch (call.method) {
          case 'sendReport':
            final Map<Object?, Object?> args =
                call.arguments as Map<Object?, Object?>;
            sent.add(_Sent(
              args['id']! as int,
              List<int>.from(args['bytes']! as List<Object?>),
            ));
            return true;
          case 'getOverrides':
            return overridesJson;
          case 'setLegacy':
            return call.arguments['on'];
          case 'setOverrideField':
          case 'clearOverride':
            return true;
          case 'lastHost':
            return '';
          case 'pairedDevices':
            return <Map<String, String>>[];
          default:
            return null;
        }
      });
      messenger.setMockMethodCallHandler(
          const MethodChannel('movo/bt_hid_state'),
          (MethodCall call) async => null);
      messenger.setMockMethodCallHandler(
          SystemChannels.platform, (MethodCall call) async => null);
    });

    tearDown(() {
      messenger.setMockMethodCallHandler(kMethod, null);
      messenger.setMockMethodCallHandler(
          const MethodChannel('movo/bt_hid_state'), null);
      messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    });

    Future<void> pushState(
      WidgetTester tester,
      Map<String, dynamic> event,
    ) async {
      messenger.handlePlatformMessage(
        'movo/bt_hid_state',
        const StandardMethodCodec().encodeSuccessEnvelope(event),
        (ByteData? _) {},
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 50));
    }

    Map<String, dynamic> stateEvent({
      String device = 'TV-QA-A',
      String address = kAddr,
    }) =>
        <String, dynamic>{
          'state': 'connected',
          'device': device,
          'address': address,
          'caps': false,
          'num': false,
          'scroll': false,
          'legacy': false,
          'legacySource': 'auto',
          'message': '',
        };

    Future<void> pumpScreen(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1600, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        const MaterialApp(
          home: BtKeyboardScreen(initialPadOpen: false, alreadyStarted: true),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
      expect(tester.takeException(), isNull);
    }

    /// 按一下 Esc 键帽（navRole: back），返回这段时间发出的报文。
    Future<List<_Sent>> tapBackKey(WidgetTester tester) async {
      sent.clear();
      await tester.tap(find.text('Esc'));
      await tester.pump(const Duration(milliseconds: 120));
      return List<_Sent>.of(sent);
    }

    bool sentConsumerBack(List<_Sent> reports) => reports.any((_Sent r) =>
        r.id == kReportConsumer && r.bytes[0] == 0x24 && r.bytes[1] == 0x02);

    bool sentKeyboardEsc(List<_Sent> reports) => reports
        .any((_Sent r) => r.id == kReportKeyboard && r.bytes.contains(0x29));

    testWidgets('第 4 层：无档案无记忆 → Esc 发 Consumer 0x0224（保守默认）',
        (WidgetTester tester) async {
      await pumpScreen(tester);
      await pushState(tester, stateEvent());
      final List<_Sent> reports = await tapBackKey(tester);
      expect(sentConsumerBack(reports), isTrue,
          reason: '默认能力表下 back 的唯一候选是 Consumer AC Back');
      expect(sentKeyboardEsc(reports), isFalse,
          reason: '键盘 Esc(0x29) 在电视上是 ESCAPE 不是 BACK，不许默认发出');
    });

    testWidgets('第 3 层：档案 nav_scheme=keyboard 映射预设 > 保守默认',
        (WidgetTester tester) async {
      await seedProfiles(<String>[
        '---\nbrand: 测试\nmodel: QA-A\nbt_name: [TV-QA-A]\n'
            'quirks.keyboard.nav_scheme: keyboard\n---\n',
      ]);
      await pumpScreen(tester);
      await pushState(tester, stateEvent());
      final List<_Sent> reports = await tapBackKey(tester);
      expect(sentKeyboardEsc(reports), isTrue,
          reason: '纯键盘预设里 back = 键盘 0x29');
      expect(sentConsumerBack(reports), isFalse);
    });

    testWidgets('第 2 层：档案自定义能力表 > nav_scheme（keys.back: none 必须置灰不发）',
        (WidgetTester tester) async {
      await seedProfiles(<String>[
        '---\nbrand: 测试\nmodel: QA-A\nbt_name: [TV-QA-A]\n'
            'quirks.keyboard.nav_scheme: keyboard\n'
            'cap.keyboard: standard\n'
            'keys.back: none\n---\n',
      ]);
      await pumpScreen(tester);
      await pushState(tester, stateEvent());
      final List<_Sent> reports = await tapBackKey(tester);
      expect(reports.where((_Sent r) =>
          r.id == kReportKeyboard || r.id == kReportConsumer), isEmpty,
          reason: '档案能力表（显式 none）必须盖过 nav_scheme=keyboard '
              '—— 若发键盘 0x29 说明优先级反了，若发 0x0224 说明 keys.back 没生效');
    });

    testWidgets('第 1 层：手动 device_overrides.nav > 档案能力表',
        (WidgetTester tester) async {
      overridesJson =
          '{"$kAddr":{"nav":"keyboard","source":"manual"}}';
      await seedProfiles(<String>[
        '---\nbrand: 测试\nmodel: QA-A\nbt_name: [TV-QA-A]\n'
            'cap.keyboard: standard\n'
            'keys.back: none\n---\n',
      ]);
      await pumpScreen(tester);
      await pushState(tester, stateEvent());
      final List<_Sent> reports = await tapBackKey(tester);
      expect(sentKeyboardEsc(reports), isTrue,
          reason: '用户手动选的预设包必须盖过档案的 keys.back: none');
    });

    // QA-BUG-1 回归（已修复）：_applyQuirks 里的 `if (_navPreset.isNotEmpty)`
    // 守卫曾挡住「档案A自定义表 → 档案B自定义表」的换装（A 的 keys.back: none
    // 残留到 B）。修复方式：删掉守卫，_override?.nav == null 分支里直接整体
    // 替换档案能力表（同档案重放本来就是等值替换，幂等无害）。
    testWidgets(
        'QA-BUG-1 回归：屏内换主机时上一台的档案能力表不得残留',
        (WidgetTester tester) async {
      await seedProfiles(<String>[
        // A 机：back 显式不可用。
        '---\nbrand: 测试\nmodel: QA-A\nbt_name: [TV-QA-A]\n'
            'cap.keyboard: standard\n'
            'keys.back: none\n---\n',
        // B 机：back 走 Consumer AC Back。
        '---\nbrand: 测试\nmodel: QA-B\nbt_name: [TV-QA-B]\n'
            'cap.keyboard: standard\n'
            'cap.consumer: [0x0224]\n---\n',
      ]);
      await pumpScreen(tester);
      await pushState(tester, stateEvent(device: 'TV-QA-A', address: kAddr));
      expect(await tapBackKey(tester), isEmpty, reason: 'A 机：back 不可用');

      // 不离开本屏直接连 B 机（真机路径：配对面板 connect → 原生推新状态）。
      await pushState(
          tester, stateEvent(device: 'TV-QA-B', address: kAddrB));
      final List<_Sent> reports = await tapBackKey(tester);
      expect(sentConsumerBack(reports), isTrue,
          reason: '切到 B 机后必须换装 B 的档案能力表，back 应发 0x0224 '
              '（现状：残留 A 的 keys.back: none，什么都不发）');
    });
  });

  // -------------------------------------------------------------------------
  // N5
  // -------------------------------------------------------------------------
  group('N5 对抗：旧数据兼容与转义可逆性', () {
    test('旧 prefs 存量数据（未转义时代写入的 JSON）读取兼容，导入同型号覆盖不膨胀',
        () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      // 旧版本写出的存量：无 capability 字段、无任何转义概念的普通档案。
      final String legacyJson = jsonEncode(<Map<String, dynamic>>[
        <String, dynamic>{
          'brand': '华为',
          'model': 'KANT-350C',
          'os': 'Android 10',
          'bt_name': <String>['华为 KANT-350C'],
          'tested_by': 'legacy',
          'date': '2026-11-01',
          'quirks': <String, dynamic>{
            'keyboard': <String, dynamic>{'nav_scheme': 'remote'},
            'touchpad': <String, dynamic>{'pointer': true},
            'gamepad': <String, dynamic>{'dpad_mode': 'native'},
          },
          'evidence': '旧版存量',
        },
      ]);
      SharedPreferences.setMockInitialValues(<String, Object>{
        DeviceProfileStore.kProfilesKey: legacyJson,
      });

      final DeviceProfileStore store = DeviceProfileStore();
      final List<DeviceProfile> all = await store.loadAll();
      expect(all, isNotEmpty, reason: '旧数据必须能读出来');
      expect(all.first.brand, '华为');
      expect(all.first.model, 'KANT-350C');

      // 同 brand+model 导入新版档案：覆盖而非追加；loadAll 不膨胀。
      final DeviceProfile imported = await store.importFromText(
        '---\nbrand: 华为\nmodel: KANT-350C\nbt_name: [华为 KANT-350C]\n'
        'cap.keyboard: standard\n---\n新版证据',
      );
      expect(imported.capability, isNotNull);
      final List<DeviceProfile> after = await store.loadAll();
      expect(after.length, all.length, reason: '覆盖语义，不许多出一条');
      expect(after.first.evidence, '新版证据');

      final SharedPreferences prefs = await SharedPreferences.getInstance();
      final List<dynamic> raw =
          jsonDecode(prefs.getString(DeviceProfileStore.kProfilesKey)!)
              as List<dynamic>;
      expect(raw.length, 1, reason: 'prefs 里只留一份');
    });

    test('转义可逆性加强版：裸拼接逐字相同的两份档案不得碰撞', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final DeviceProfileStore store =
          DeviceProfileStore(bundledAssets: const <String>[]);

      // ('a\', 'b::c') 与 ('a\::b', 'c') 裸拼接都是 `a\::b::c` ——
      // 旧实现会误判同型号。转义后必须各自保留。
      await store.importFromText(
        '---\nbrand: a\\\nmodel: b::c\nbt_name: [其一]\n---\n',
      );
      await store.importFromText(
        '---\nbrand: a\\::b\nmodel: c\nbt_name: [其二]\n---\n',
      );
      final List<DeviceProfile> all = await store.loadAll();
      expect(all.length, 2, reason: '两份都必须保留（裸拼接键逐字相同，'
          '不加转义第二份会把第一份顶掉）');
      expect(await store.matchFor('其一'), isNotNull);
      expect((await store.matchFor('其一'))!.model, 'b::c');
      expect((await store.matchFor('其二'))!.brand, 'a\\::b');
    });
  });
}
