import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:movo_input/services/device_profile.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('front-matter 解析：缩进列表 + 点号嵌套 + Windows 行尾', () {
    const String md = '---\r\n'
        'brand: 华为\r\n'
        'model: KANT-350C\r\n'
        'os: Android 10 / EMUI 12\r\n'
        'model_aliases:\r\n'
        '  - 主卧的智慧屏\r\n'
        '  - KANT-350C\r\n'
        'tested_by: anturong\r\n'
        'date: 2026-11-13\r\n'
        'quirks.keyboard.legacy_host: false\r\n'
        'quirks.keyboard.nav_scheme: remote\r\n'
        'quirks.keyboard.consumer_keys: partial\r\n'
        'quirks.touchpad.pointer: true\r\n'
        'quirks.touchpad.sensitivity: 1.25\r\n'
        'quirks.gamepad.dpad_mode: native\r\n'
        'quirks.gamepad.axes_supported: true\r\n'
        '---\r\n'
        '\r\n'
        '# 华为 KANT-350C\r\n'
        '正文证据。\r\n';
    final DeviceProfile p = DeviceProfileStore().parse(md);
    expect(p.brand, '华为');
    expect(p.model, 'KANT-350C');
    expect(p.modelAliases, <String>['主卧的智慧屏', 'KANT-350C']);
    expect(p.keyboard.legacyHost, isFalse);
    expect(p.keyboard.navScheme, 'remote');
    expect(p.keyboard.consumerKeys, isTrue); // partial → fallback true
    expect(p.touchpad.sensitivity, 1.25);
    expect(p.gamepad.dpadMode, 'native');
    expect(p.evidence, contains('正文证据'));
  });

  test('front-matter 解析：内联数组 + 缺字段报错', () {
    final DeviceProfile p = DeviceProfileStore().parse(
      '---\nbrand: 坚果\nmodel: H70\nmodel_aliases: [JMGO, 坚果投影]\n---\n正文',
    );
    expect(p.modelAliases, <String>['JMGO', '坚果投影']);
    expect(p.matchesDeviceName('JMGO H70'), isTrue);
    expect(p.matchesDeviceName('OPPO Reno10'), isFalse);

    expect(
      () => DeviceProfileStore().parse('---\nbrand: x\n---\n'),
      throwsA(isA<DeviceProfileParseException>()),
    );
    expect(
      () => DeviceProfileStore().parse('没有 front matter'),
      throwsA(isA<DeviceProfileParseException>()),
    );
  });

  test('JSON 往返', () {
    const DeviceProfile p = DeviceProfile(
      brand: '小米',
      model: 'MiTV2-49',
      os: 'Android 6',
      modelAliases: <String>['小米电视'],
      keyboard: KeyboardQuirks(legacyHost: true, navScheme: 'hybrid'),
    );
    final DeviceProfile back =
        DeviceProfile.fromJson(Map<String, dynamic>.from(p.toJson()));
    expect(back.displayName, '小米-MiTV2-49');
    expect(back.keyboard.legacyHost, isTrue);
    expect(back.keyboard.navScheme, 'hybrid');
    expect(back.modelAliases, <String>['小米电视']);
  });

  test('值含冒号：取第一个冒号之后整段（os / evidence 类字段不被截断）', () {
    final DeviceProfile p = DeviceProfileStore().parse(
      '---\nbrand: 小米\nmodel: MiTV2-49\nos: Android 6: MIUI TV 版\n---\n正文',
    );
    expect(p.os, 'Android 6: MIUI TV 版');
  });

  test('空 quirks：只给 brand/model，所有字段安全回落默认值', () {
    final DeviceProfile p = DeviceProfileStore().parse('---\nbrand: X\nmodel: Y\n---\n');
    expect(p.keyboard.legacyHost, isFalse);
    expect(p.keyboard.navScheme, 'remote');
    expect(p.keyboard.consumerKeys, isTrue);
    expect(p.touchpad.pointer, isTrue);
    expect(p.touchpad.sensitivity, 1.0);
    expect(p.gamepad.dpadMode, 'native');
    expect(p.gamepad.axesSupported, isTrue);
    expect(p.modelAliases, isEmpty);
  });

  test('非法 nav_scheme / dpad_mode 回落默认（native / remote）', () {
    final DeviceProfile p = DeviceProfileStore().parse(
      '---\nbrand: X\nmodel: Y\n'
      'quirks.keyboard.nav_scheme: turbo\n'
      'quirks.gamepad.dpad_mode: arcade\n---\n',
    );
    expect(p.keyboard.navScheme, 'remote');
    expect(p.gamepad.dpadMode, 'native');
  });

  test('空设备名 / 空前缀匹配不崩且不命中', () {
    const DeviceProfile p = DeviceProfile(
      brand: 'A',
      model: 'B',
      modelAliases: <String>['', '  '],
    );
    expect(p.matchesDeviceName(''), isFalse);
    expect(p.matchesDeviceName('   '), isFalse);
    expect(p.matchesDeviceName('任意设备'), isFalse);
  });

  test('重复导入同 brand+model 覆盖旧档', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final DeviceProfileStore store = DeviceProfileStore();
    await store.importFromText(
      '---\nbrand: 坚果\nmodel: H70\nquirks.keyboard.legacy_host: false\n---\n',
    );
    final DeviceProfile second = await store.importFromText(
      '---\nbrand: 坚果\nmodel: H70\nquirks.keyboard.legacy_host: true\n---\n',
    );
    final List<DeviceProfile> all = await store.loadAll();
    // loadAll() 现在还会叠加随包内置档案，按 brand+model 过滤后仍只应有一份 H70，
    // 且必须是用户新导入的那份（内置同型号被去重）。
    final List<DeviceProfile> h70 = all
        .where((DeviceProfile p) => p.brand == '坚果' && p.model == 'H70')
        .toList();
    expect(h70.length, 1, reason: '同 brand+model 只保留一份');
    expect(h70.single.keyboard.legacyHost, isTrue, reason: '新档覆盖旧档');
    expect(second.keyboard.legacyHost, isTrue);

    // ① 契约真正落在持久化层：直接读 prefs 原始值
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    final List<dynamic> raw =
        jsonDecode(prefs.getString(DeviceProfileStore.kProfilesKey)!) as List<dynamic>;
    expect(raw.length, 1, reason: '重复导入后用户层只保留一份');
    final Map<String, dynamic> item = Map<String, dynamic>.from(raw.single as Map);
    final Map<String, dynamic> kb = Map<String, dynamic>.from(
        (Map<String, dynamic>.from(item['quirks'] as Map))['keyboard'] as Map);
    expect(kb['legacy_host'], isTrue, reason: '新档覆盖旧档');

    // ② 补回「总数不膨胀 / 无重复型号」这一维度
    expect(
      all.map((DeviceProfile p) => '${p.brand}::${p.model}').toSet().length,
      all.length,
      reason: 'loadAll 结果不允许出现重复 brand+model',
    );
  });

  test('matchFor：按 model_aliases 别名命中已导入档案，未命中返回 null', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final DeviceProfileStore store = DeviceProfileStore();
    // 旧键 bt_name 兼容路径：缺 model_aliases 时回读 bt_name。
    await store.importFromText(
      '---\nbrand: 坚果\nmodel: H70\nbt_name: [JMGO]\n---\n',
    );
    expect(await store.matchFor('JMGO H70'), isNotNull);
    expect(await store.matchFor('OPPO TV'), isNull);
    expect(await store.matchFor(''), isNull);
  });
}
