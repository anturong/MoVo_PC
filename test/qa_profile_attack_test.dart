// QA 独立验收：机型档案内置打包（A/B/C/D）攻击边界测试。
//
// 本文件由 QA 独立编写，不引用实现者测试里的任何辅助函数，且 asset 路径
// 全部用硬编码字面量（不用 kBundledAssets[0/1] 自我引用），以便真正抓住
// 「常量写错 / pubspec 声明不一致 / 清单顺序错」这类契约回归。
//
// 覆盖：默认构造走 rootBundle、prefs 原始值核对、非法 UTF-8/空字节、
// 同 brand 不同 model 去重边界、双层同时命中优先级、实例级缓存不串味、
// 别名词边界误命中修复（原 QA-I 遗留已翻正）、App 升级换内置档不固化、反复写入循环不固化内置档。
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:movo_input/services/device_profile.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 硬编码的中文逻辑键（故意不复用 kBundledAssets，构成独立校验）。
const String _kHuaweiKey = 'profiles/华为-KANT-350C.md';
const String _kJmgoKey = 'profiles/坚果-H70.md';

/// 按 key 返回**原始字节**的假 asset bundle；未登记的 key 抛异常模拟缺失。
/// 用 ByteData 逐字节构造，避免依赖 CachingAssetBundle 的字符串缓存层。
class _RawAssetBundle extends CachingAssetBundle {
  _RawAssetBundle(this._bytes);

  final Map<String, List<int>> _bytes;

  @override
  Future<ByteData> load(String key) async {
    final List<int>? bytes = _bytes[key];
    if (bytes == null) {
      throw StateError('Unable to load asset: $key');
    }
    final ByteData data = ByteData(bytes.length);
    for (int i = 0; i < bytes.length; i++) {
      data.setUint8(i, bytes[i]);
    }
    return data;
  }
}

/// 用**磁盘上的真实档案文件**当 asset 内容，尽量贴近发布快照。
Map<String, List<int>> _realAssets() => <String, List<int>>{
      _kHuaweiKey: utf8.encode(File(_kHuaweiKey).readAsStringSync()),
      _kJmgoKey: utf8.encode(File(_kJmgoKey).readAsStringSync()),
    };

DeviceProfileStore _storeWith(Map<String, List<int>> bytes) => DeviceProfileStore(
      bundle: _RawAssetBundle(bytes),
      bundledAssets: <String>[_kHuaweiKey, _kJmgoKey],
    );

void _resetPrefs() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues(<String, Object>{});
}

void main() {
  test('QA-A 契约：pubspec assets ↔ 常量 ↔ 磁盘 逐字对齐（含中文/顺序）', () {
    final String pubspec = File('pubspec.yaml').readAsStringSync();
    // 只取非注释的 `- xxx` 声明行，含 profiles/ 的才是档案条目。
    final List<String> declared = pubspec
        .split('\n')
        .map((String l) => l.trim())
        .where((String l) => l.startsWith('- ') && l.contains('profiles/'))
        .map((String l) => l.substring(2).trim())
        .toList();
    const List<String> expected = <String>[_kHuaweiKey, _kJmgoKey];

    expect(declared, expected,
        reason: 'pubspec.yaml 的 assets 声明必须逐字、按序等于期望清单');
    expect(DeviceProfileStore.kBundledAssets, expected,
        reason: 'kBundledAssets 必须逐字、按序等于期望清单');
    for (final String key in expected) {
      expect(File(key).existsSync(), isTrue, reason: '$key 必须真实存在');
    }
    expect(declared.any((String k) => k.toUpperCase().contains('TEMPLATE')),
        isFalse, reason: 'TEMPLATE.md 不得进 pubspec');
    expect(
        DeviceProfileStore.kBundledAssets
            .any((String k) => k.toUpperCase().contains('TEMPLATE')),
        isFalse,
        reason: 'TEMPLATE.md 不得进常量');
    // 不打包的理由必须成立：模板缺 brand/model，parse 会抛。
    expect(
      () => DeviceProfileStore().parse(File('profiles/TEMPLATE.md').readAsStringSync()),
      throwsA(isA<DeviceProfileParseException>()),
    );
  });

  test('QA-B B4：默认构造（零注入）确实经 rootBundle 读到 2 份内置档', () async {
    _resetPrefs();
    final DeviceProfileStore store = DeviceProfileStore();
    final List<DeviceProfile> all = await store.loadAll();
    expect(all.length, 2, reason: '默认构造必须走 rootBundle，读不到 asset 会返回 0');
    expect(all.map((DeviceProfile p) => p.displayName).toSet(),
        <String>{'华为-KANT-350C', '坚果-H70'});
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(DeviceProfileStore.kProfilesKey), isNull,
        reason: '只读内置档不得写 prefs');
  });

  test('QA-C 改断言裁决：原 all.length==1 已过时；新断言仍能抓住覆盖回归', () async {
    _resetPrefs();
    final DeviceProfileStore store = DeviceProfileStore();
    await store.importFromText(
      '---\nbrand: 坚果\nmodel: H70\nquirks.keyboard.legacy_host: false\n---\n',
    );
    final DeviceProfile second = await store.importFromText(
      '---\nbrand: 坚果\nmodel: H70\nquirks.keyboard.legacy_host: true\n---\n',
    );
    final List<DeviceProfile> all = await store.loadAll();
    expect(all.length, 2, reason: '新契约：用户 H70 + 内置华为 KANT-350C');
    expect(all.length, isNot(1),
        reason: '证明原断言 all.length==1 在新实现下必然失败，改动是必要的');

    final List<DeviceProfile> h70 = all
        .where((DeviceProfile p) => p.brand == '坚果' && p.model == 'H70')
        .toList();
    expect(h70.length, 1, reason: '同 brand+model 只保留一份');
    expect(h70.single.keyboard.legacyHost, isTrue, reason: '新档覆盖旧档');
    expect(second.keyboard.legacyHost, isTrue);

    // 直接读 prefs 原始值，确认落盘的就是新档且只有一份。
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    final String raw = prefs.getString(DeviceProfileStore.kProfilesKey) ?? '[]';
    final List<dynamic> list = jsonDecode(raw) as List<dynamic>;
    expect(list.length, 1, reason: '用户层只应有一份');
    final Map<String, dynamic> item =
        Map<String, dynamic>.from(list.single as Map);
    expect(item['brand'], '坚果');
    expect(item['model'], 'H70');
    expect(
      (item['quirks'] as Map)['keyboard']['legacy_host'],
      isTrue,
      reason: 'prefs 里必须是新档值 legacy_host=true',
    );
  });

  test('QA-D 优先级：用户档与内置档同时命中同一设备名时 matchFor 返回用户档', () async {
    _resetPrefs();
    final DeviceProfileStore store = _storeWith(_realAssets());
    // 故意用不同 brand+model，避免被去重删掉 —— 两份都真实存在于列表里。
    await store.importFromText(
      '---\nbrand: 自定义\nmodel: USER-1\nbt_name: [坚果, JMGO]\n'
      'quirks.keyboard.legacy_host: true\n'
      'quirks.keyboard.nav_scheme: keyboard\n---\n用户档',
    );
    final List<DeviceProfile> all = await store.loadAll();
    expect(all.length, 3, reason: '用户档 + 内置坚果H70 + 内置华为');
    final int hits = all
        .where((DeviceProfile p) => p.matchesDeviceName('卧室的坚果投影'))
        .length;
    expect(hits, 2, reason: '必须两份都能命中，才真正检验了优先级而不是去重');

    final DeviceProfile? hit = await store.matchFor('卧室的坚果投影');
    expect(hit, isNotNull);
    expect(hit!.brand, '自定义', reason: '用户层必须胜出，而不是靠去重侥幸');
    expect(hit.model, 'USER-1');
    expect(hit.keyboard.legacyHost, isTrue);
    expect(hit.keyboard.navScheme, 'keyboard');
  });

  test('QA-E B2：直接读 prefs 原始 JSON，一个内置 brand/model/内容都没有', () async {
    _resetPrefs();
    final DeviceProfileStore store = _storeWith(_realAssets());
    await store.loadAll(); // 先触发内置解析，模拟「用完 App 再导入」
    await store.importFromText(
      '---\nbrand: 小米\nmodel: MiTV2-49\nbt_name: [小米电视]\n---\n',
    );

    final SharedPreferences prefs = await SharedPreferences.getInstance();
    final String raw = prefs.getString(DeviceProfileStore.kProfilesKey) ?? '[]';
    final List<dynamic> list = jsonDecode(raw) as List<dynamic>;
    expect(list.length, 1, reason: 'prefs 里只能有用户导入的那一份');
    for (final dynamic e in list) {
      final Map<String, dynamic> m = Map<String, dynamic>.from(e as Map);
      expect(<String>['华为', '坚果'].contains(m['brand']?.toString()), isFalse,
          reason: '内置 brand 不得落盘：${m['brand']}');
      expect(<String>['KANT-350C', 'H70'].contains(m['model']?.toString()),
          isFalse, reason: '内置 model 不得落盘：${m['model']}');
    }
    // 内容级：内置档案的别名、证据正文片段都不许出现。
    for (final String forbidden in <String>[
      'JMGO',
      '主卧的智慧屏',
      'KANT-350C',
      'H70',
      '坚果',
      '华为',
      '描述符缓存',
      'ADB_KEYCODE_PROBE',
    ]) {
      expect(raw, isNot(contains(forbidden)),
          reason: 'prefs 不应含内置内容片段：$forbidden');
    }
  });

  test('QA-F B3：非法 UTF-8 / 空字节 / 单份损坏 → 静默跳过，正常份仍可用不抛', () async {
    _resetPrefs();
    final List<int> good = utf8.encode(File(_kJmgoKey).readAsStringSync());

    // 1) 非法 UTF-8 字节 + 正常份
    final DeviceProfileStore invalid = _storeWith(<String, List<int>>{
      _kHuaweiKey: <int>[0xFF, 0xFE, 0x00, 0x80],
      _kJmgoKey: good,
    });
    final List<DeviceProfile> r1 = await invalid.loadAll(); // 若不抛即通过
    expect(r1.length, 1, reason: '非法字节那份被跳过，正常份仍可用');
    expect(r1.single.model, 'H70');
    expect(await invalid.matchFor('卧室的坚果投影'), isNotNull);

    // 2) 两份都是空字节
    final DeviceProfileStore empty = _storeWith(<String, List<int>>{
      _kHuaweiKey: <int>[],
      _kJmgoKey: <int>[],
    });
    expect(await empty.loadAll(), isEmpty);

    // 3) 0xC3 0x28 是经典非法序列；两份都坏时用户档照常返回
    final DeviceProfileStore bothBad = _storeWith(<String, List<int>>{
      _kHuaweiKey: <int>[0xC3, 0x28],
      _kJmgoKey: <int>[0xFF],
    });
    await bothBad.importFromText('---\nbrand: 小米\nmodel: MiTV2-49\n---\n');
    final List<DeviceProfile> r3 = await bothBad.loadAll();
    expect(r3.length, 1);
    expect(r3.single.brand, '小米');
  });

  test('QA-G 去重边界：同 brand 不同 model 的内置档与用户档都不许被误删', () async {
    _resetPrefs();
    final DeviceProfileStore store = _storeWith(_realAssets());
    await store.importFromText(
      '---\nbrand: 坚果\nmodel: H70-SE\nbt_name: [坚果SE]\n---\n',
    );
    final List<DeviceProfile> all = await store.loadAll();
    expect(all.length, 3, reason: '用户 H70-SE + 内置 H70 + 内置 KANT-350C');
    expect(
      all.map((DeviceProfile p) => '${p.brand}::${p.model}').toSet(),
      <String>{'坚果::H70-SE', '坚果::H70', '华为::KANT-350C'},
    );
  });

  test('QA-H C：大小写混写 / 首尾空白 / 空别名 / 纯空白设备名', () {
    const DeviceProfile p = DeviceProfile(
      brand: 'X',
      model: 'Y',
      modelAliases: <String>['  JmGo  ', '  坚果  ', ''],
    );
    expect(p.matchesDeviceName('  JMGO H70  '), isTrue);
    expect(p.matchesDeviceName('卧室的坚果投影'), isTrue);
    expect(p.matchesDeviceName('jmgo'), isTrue);
    expect(p.matchesDeviceName('OpPo ReNo10'), isFalse);
    expect(p.matchesDeviceName('   '), isFalse);
    expect(p.matchesDeviceName(''), isFalse);

    const DeviceProfile noAlias =
        DeviceProfile(brand: 'X', model: 'Y', modelAliases: <String>[]);
    expect(noAlias.matchesDeviceName('JMGO H70'), isFalse);

    const DeviceProfile blankAlias =
        DeviceProfile(brand: 'X', model: 'Y', modelAliases: <String>['', '   ']);
    expect(blankAlias.matchesDeviceName('任意设备'), isFalse);
  });

  test('QA-I 已修复：词边界让 H70 不再误命中 OPPO H700；裸品牌词移出 model_aliases', () {
    const DeviceProfile h70 =
        DeviceProfile(brand: '坚果', model: 'H70', modelAliases: <String>['H70']);
    expect(h70.matchesDeviceName('OPPO H700'), isFalse,
        reason: 'N1 词边界已修复：命中处右侧紧贴数字 0，不是 token 边界');
    expect(h70.matchesDeviceName('H7'), isFalse,
        reason: '短名反向匹配早已删除，此处不应命中');
    expect(h70.matchesDeviceName('OPPO Reno10'), isFalse);
    expect(h70.matchesDeviceName('JMGO H70'), isTrue, reason: '左侧空格、右侧串尾');
    expect(h70.matchesDeviceName('H70'), isTrue, reason: '整名即别名');

    // 评估误命中面：真实档案里最短别名与裸品牌词分布。
    final DeviceProfile jmgo =
        DeviceProfileStore().parse(File(_kJmgoKey).readAsStringSync());
    final DeviceProfile hw =
        DeviceProfileStore().parse(File(_kHuaweiKey).readAsStringSync());
    expect(jmgo.modelAliases, <String>['JMGO', 'H70', '坚果投影'],
        reason: '坚果档 N1 迁移：裸品牌词「坚果」移出参与匹配的别名');
    expect(jmgo.brandAliases, <String>['坚果'], reason: '品牌词降级为仅提示');
    expect(hw.modelAliases, <String>['主卧的智慧屏', 'KANT-350C', '智慧屏']);
    expect(hw.brandAliases, <String>['华为']);
    expect(jmgo.modelAliases.contains('坚果'), isFalse,
        reason: '最短误命中源「坚果」（2 字符）不再参与自动匹配');
    expect(jmgo.matchesDeviceName('卧室的坚果投影'), isTrue,
        reason: '改由「坚果投影」纯 CJK 子串命中');
  });

  test('QA-J 缓存实例级：多个 store 注入不同 fake asset 不串味', () async {
    _resetPrefs();
    final List<int> fakeMd = utf8.encode(
      '---\nbrand: 假\nmodel: FAKE-1\nbt_name: [FAKE]\n---\n',
    );
    final DeviceProfileStore a = DeviceProfileStore(
      bundle: _RawAssetBundle(<String, List<int>>{_kHuaweiKey: fakeMd}),
      bundledAssets: <String>[_kHuaweiKey],
    );
    final DeviceProfileStore b = _storeWith(_realAssets());
    final DeviceProfileStore c = DeviceProfileStore(); // 默认 rootBundle

    expect((await a.loadAll()).single.brand, '假');
    final List<DeviceProfile> rb = await b.loadAll();
    expect(rb.length, 2, reason: 'B 不应拿到 A 的假档');
    expect(rb.any((DeviceProfile p) => p.brand == '假'), isFalse);
    expect(rb.map((DeviceProfile p) => p.displayName).toSet(),
        <String>{'华为-KANT-350C', '坚果-H70'});

    final List<DeviceProfile> rc = await c.loadAll();
    expect(rc.length, 2, reason: 'C 走 rootBundle，也不应拿到假档');
    expect(rc.any((DeviceProfile p) => p.brand == '假'), isFalse);

    expect((await a.loadAll()).single.brand, '假', reason: '自身缓存命中仍是假档');
    expect(await a.matchFor('FAKE DEVICE'), isNotNull);
    expect(await b.matchFor('FAKE DEVICE'), isNull);
    expect(await c.matchFor('FAKE DEVICE'), isNull);
  });

  test('QA-K B2 升级：换内置档案时旧副本不会压住新档', () async {
    _resetPrefs();
    final List<int> oldJmgo = utf8.encode(
      '---\nbrand: 坚果\nmodel: H70\nbt_name: [JMGO]\n'
      'quirks.keyboard.nav_scheme: remote\n---\n旧版内置',
    );
    final List<int> newJmgo = utf8.encode(
      '---\nbrand: 坚果\nmodel: H70\nbt_name: [JMGO]\n'
      'quirks.keyboard.nav_scheme: hybrid\n---\n新版内置',
    );
    final List<int> huaweiMd =
        utf8.encode('---\nbrand: 华为\nmodel: KANT-350C\n---\n');

    // v1（旧版 App）：读旧内置 + 用户导入一份别的机型
    final DeviceProfileStore v1 = _storeWith(<String, List<int>>{
      _kHuaweiKey: huaweiMd,
      _kJmgoKey: oldJmgo,
    });
    await v1.loadAll();
    await v1.importFromText('---\nbrand: 小米\nmodel: MiTV2-49\n---\n');
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    final String raw = prefs.getString(DeviceProfileStore.kProfilesKey)!;
    expect(raw, isNot(contains('坚果')), reason: '旧内置档绝不能固化进 prefs');
    expect(raw, isNot(contains('华为')));

    // v2（升级后新进程/新实例）：内置档内容已换
    final DeviceProfileStore v2 = _storeWith(<String, List<int>>{
      _kHuaweiKey: huaweiMd,
      _kJmgoKey: newJmgo,
    });
    final List<DeviceProfile> all = await v2.loadAll();
    final DeviceProfile h70 =
        all.firstWhere((DeviceProfile p) => p.model == 'H70');
    expect(h70.keyboard.navScheme, 'hybrid', reason: '升级后必须读到新内置档');
    expect(h70.evidence, contains('新版内置'));
    expect(all.length, 3, reason: '用户小米档 + 2 份新内置');
  });

  test('QA-L B3 补充：prefs 值损坏（非法 JSON）静默回落，内置层仍可用', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues(<String, Object>{
      DeviceProfileStore.kProfilesKey: '{not json',
    });
    final DeviceProfileStore store = _storeWith(_realAssets());
    final List<DeviceProfile> all = await store.loadAll();
    expect(all.length, 2, reason: '用户层损坏不影响内置层');
    expect(all.map((DeviceProfile p) => p.displayName).toSet(),
        <String>{'华为-KANT-350C', '坚果-H70'});
  });

  test('QA-M B1：空 prefs 恰好 2 份内置；导入后用户档排在最前', () async {
    _resetPrefs();
    final DeviceProfileStore store = _storeWith(_realAssets());
    final List<DeviceProfile> empty = await store.loadAll();
    expect(empty.length, 2);
    expect(empty.map((DeviceProfile p) => p.displayName).toList(),
        <String>['华为-KANT-350C', '坚果-H70']);

    await store.importFromText('---\nbrand: 小米\nmodel: MiTV2-49\n---\n');
    final List<DeviceProfile> all = await store.loadAll();
    expect(all.length, 3);
    expect(all[0].brand, '小米', reason: '用户层必须排在最前');
    expect(all[1].brand, '华为');
    expect(all[2].brand, '坚果');
  });

  test('QA-N B2 不变量：反复写入循环绝不把内置档固化进 prefs', () async {
    // 不直接调用 saveAll()：该写入 API 既可能保持 public、也可能收口成私有
    // _saveStored()、或改成「内部过滤内置档」的安全写入。本用例只走公开写入路径
    // importFromText()，因此对三种实现都成立；同时仍能抓住「有人把 loadAll() 的
    // 合并结果传进写入路径」这个回归（prefs 里一旦出现内置内容即失败）。
    _resetPrefs();
    final DeviceProfileStore store = _storeWith(_realAssets());
    expect((await store.loadAll()).length, 2, reason: '先触发内置层解析');

    for (int i = 0; i < 3; i++) {
      await store.loadAll(); // 每轮都先读合并结果，模拟用户长期使用
      await store.importFromText(
        '---\nbrand: 小米\nmodel: MiTV2-49\nbt_name: [小米电视]\n'
        '---\n用户档 第 $i 轮',
      );
    }

    final SharedPreferences prefs = await SharedPreferences.getInstance();
    final String raw = prefs.getString(DeviceProfileStore.kProfilesKey)!;
    final List<dynamic> list = jsonDecode(raw) as List<dynamic>;
    expect(list.length, 1, reason: '写入只作用于用户层；内置档一份都不许落盘');
    final Map<String, dynamic> item =
        Map<String, dynamic>.from(list.single as Map);
    expect(item['brand'], '小米');
    expect(item['model'], 'MiTV2-49');
    expect(item['evidence'], contains('第 2 轮'), reason: '同型号覆盖，最后一轮胜出');
    for (final String forbidden in <String>[
      'KANT-350C',
      'H70',
      'JMGO',
      '坚果',
      '华为',
      '主卧的智慧屏',
    ]) {
      expect(raw, isNot(contains(forbidden)),
          reason: 'prefs 出现内置内容即代表合并结果被写进了写入路径：$forbidden');
    }
    expect((await store.loadAll()).length, 3,
        reason: '合并结果不随写入轮数增长：1 用户 + 2 内置，内置仍只在运行时叠加');
  });

  test('QA-O 默认构造 matchFor 命中真实内置档案（无注入、无用户导入）', () async {
    _resetPrefs();
    final DeviceProfileStore store = DeviceProfileStore();
    expect((await store.matchFor('卧室的坚果投影'))?.displayName, '坚果-H70');
    expect((await store.matchFor('主卧的智慧屏'))?.displayName,
        '华为-KANT-350C');
    expect(await store.matchFor('OPPO Reno10'), isNull);
    expect(await store.matchFor('H7'), isNull);
    expect(await store.matchFor(''), isNull);
  });
}
