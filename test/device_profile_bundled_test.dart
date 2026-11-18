import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:movo_input/services/device_profile.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 期望的内置档案清单：**硬编码字面量**，不用 [DeviceProfileStore.kBundledAssets]
/// 自我引用，否则常量写错时断言也会跟着写错、全过而毫无保护力。
/// 顺序即 loadAll() 里内置层的叠加顺序；新增档案要同步改 pubspec、常量和这里。
const List<String> _kExpectedBundledAssets = <String>[
  'profiles/华为-KANT-350C.md',
  'profiles/坚果-H70.md',
];

/// 假 asset bundle：按 key 返回内存里的 .md 文本；未登记的 key 抛异常，
/// 用来模拟「asset 缺失」这类退化路径。
class _FakeAssetBundle extends CachingAssetBundle {
  _FakeAssetBundle(this._files);

  final Map<String, String> _files;

  @override
  Future<ByteData> load(String key) async {
    final String? content = _files[key];
    if (content == null) {
      throw StateError('Unable to load asset: $key');
    }
    return ByteData.sublistView(utf8.encode(content));
  }
}

/// 与真实档案同构的内置快照。坚果这份故意把 nav_scheme 写成 hybrid，
/// 用来证明字段确实被解析、而不是回落到默认值 remote。
const String _huaweiMd = '''---
brand: 华为
model: KANT-350C
os: Android 10 / EMUI 12
model_aliases:
  - 主卧的智慧屏
  - KANT-350C
  - 智慧屏
brand_aliases:
  - 华为
tested_by: anturong
date: 2026-11-13
quirks.keyboard.legacy_host: false
quirks.keyboard.nav_scheme: remote
---

# 华为 KANT-350C
正文证据
''';

const String _jmgoMd = '''---
brand: 坚果
model: H70
os: Android 5.1 / Realtek 栈
model_aliases:
  - JMGO
  - H70
  - 坚果投影
brand_aliases:
  - 坚果
tested_by: anturong
date: 2026-11-14
quirks.keyboard.legacy_host: false
quirks.keyboard.nav_scheme: hybrid
---

# 坚果 H70
正文证据
''';

Map<String, String> _bundledFiles() => <String, String>{
      _kExpectedBundledAssets[0]: _huaweiMd,
      _kExpectedBundledAssets[1]: _jmgoMd,
    };

DeviceProfileStore _storeWith(Map<String, String> files) => DeviceProfileStore(
      bundle: _FakeAssetBundle(files),
      bundledAssets: DeviceProfileStore.kBundledAssets,
    );

void _resetPrefs() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues(<String, Object>{});
}

void main() {
  final String huaweiKey = _kExpectedBundledAssets[0];
  final String jmgoKey = _kExpectedBundledAssets[1];

  test('pubspec assets ↔ 代码常量 ↔ 实际文件 三方对齐', () {
    final String pubspec = File('pubspec.yaml').readAsStringSync();

    // 只解析 `flutter.assets` 段里的 `- xxx` 声明行：先丢掉所有 `#` 注释行，
    // 再按缩进界定 assets 段边界（遇到同级或更外层的键就停止）。
    // 这样注释里出现 "TEMPLATE" 之类字样也不会误报。
    final List<String> declared = <String>[];
    int assetsIndent = -1;
    for (final String rawLine in pubspec.split('\n')) {
      final String line = rawLine.trim();
      if (line.isEmpty || line.startsWith('#')) continue;
      final int indent = rawLine.length - rawLine.trimLeft().length;
      if (assetsIndent < 0) {
        if (line == 'assets:') assetsIndent = indent;
        continue;
      }
      if (line.startsWith('- ') && indent > assetsIndent) {
        declared.add(line.substring(2).trim());
      } else if (indent <= assetsIndent) {
        break;
      }
    }

    // 档案断言只看 profiles/ 前缀：assets 段还含 UI 缩略图等非档案资源
    // （如 assets/images/macrodeck_thumb.jpg），不能把整段当成档案列表。
    final List<String> declaredProfiles = declared
        .where((String k) => k.startsWith('profiles/'))
        .toList(growable: false);

    // 有序比对：pubspec 档案声明 == 硬编码期望 == 代码常量，顺序也必须一致。
    expect(declaredProfiles, _kExpectedBundledAssets,
        reason: 'pubspec 的 profiles/ 声明必须有序且恰好是两份真实档案');
    expect(declaredProfiles.where((String k) => k.contains('TEMPLATE')), isEmpty,
        reason: '空白社区模板不打包');
    expect(DeviceProfileStore.kBundledAssets, _kExpectedBundledAssets,
        reason: '代码常量必须与 pubspec 声明、真实文件一致且顺序相同');
    // UI 缩略图资源也要随 APK 发布，否则「连接主机」页第五卡预览空白。
    expect(declared, contains('assets/images/macrodeck_thumb.jpg'),
        reason: 'MacroDeck 入口卡缩略图必须打包');
    expect(File('assets/images/macrodeck_thumb.jpg').existsSync(), isTrue,
        reason: 'MacroDeck 缩略图文件必须真实存在');
    for (final String key in _kExpectedBundledAssets) {
      expect(File(key).existsSync(), isTrue, reason: '$key 必须真实存在');
      expect(File(key).readAsStringSync(), contains('brand:'),
          reason: '$key 必须是可解析的机型档案');
    }
  });

  test('真实内置 md 文件可被解析（发布快照内容有效）', () {
    final DeviceProfileStore store = DeviceProfileStore();
    for (final String key in DeviceProfileStore.kBundledAssets) {
      final DeviceProfile p = store.parse(File(key).readAsStringSync());
      expect(p.brand, isNotEmpty);
      expect(p.model, isNotEmpty);
      expect(p.modelAliases, isNotEmpty);
    }
  });

  test('rootBundle 能按 pubspec 声明的键读到内置档案', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    for (final String key in DeviceProfileStore.kBundledAssets) {
      final String content = await rootBundle.loadString(key);
      expect(content, contains('brand:'));
      expect(content, contains('model:'));
    }
  });

  test('空 prefs + 正常 asset：loadAll 返回 2 份内置档案且字段解析正确', () async {
    _resetPrefs();
    final DeviceProfileStore store = _storeWith(_bundledFiles());
    final List<DeviceProfile> all = await store.loadAll();

    expect(all.length, 2);
    final DeviceProfile huawei =
        all.firstWhere((DeviceProfile p) => p.model == 'KANT-350C');
    expect(huawei.brand, '华为');
    expect(huawei.modelAliases, <String>['主卧的智慧屏', 'KANT-350C', '智慧屏']);
    expect(huawei.brandAliases, <String>['华为']);
    expect(huawei.keyboard.navScheme, 'remote');
    final DeviceProfile jmgo =
        all.firstWhere((DeviceProfile p) => p.model == 'H70');
    expect(jmgo.brand, '坚果');
    expect(jmgo.modelAliases, <String>['JMGO', 'H70', '坚果投影']);
    expect(jmgo.brandAliases, <String>['坚果']);
    expect(jmgo.keyboard.navScheme, 'hybrid');

    // 读内置档案本身不能写 prefs。
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(DeviceProfileStore.kProfilesKey), isNull);
  });

  test('用户导入同 brand+model：只保留用户版，matchFor 命中用户版', () async {
    _resetPrefs();
    final DeviceProfileStore store = _storeWith(_bundledFiles());
    await store.importFromText(
      '---\nbrand: 坚果\nmodel: H70\nbt_name: [坚果, CUSTOM]\n'
      'quirks.keyboard.legacy_host: true\n'
      'quirks.keyboard.nav_scheme: keyboard\n---\n用户自定义档',
    );

    final List<DeviceProfile> all = await store.loadAll();
    expect(all.length, 2, reason: '内置 H70 被去重，只剩用户版 + 华为内置');
    final List<DeviceProfile> h70 = all
        .where((DeviceProfile p) => p.brand == '坚果' && p.model == 'H70')
        .toList();
    expect(h70.length, 1, reason: '同 brand+model 只保留一份');
    expect(h70.single.keyboard.legacyHost, isTrue, reason: '用户版胜出');
    expect(h70.single.keyboard.navScheme, 'keyboard');

    final DeviceProfile? hit = await store.matchFor('CUSTOM PROJECTOR');
    expect(hit, isNotNull);
    expect(hit!.keyboard.legacyHost, isTrue, reason: 'matchFor 命中用户版');

    // 两个层都能命中时，用户层排在内置层之前。
    final DeviceProfile? hit2 = await store.matchFor('卧室的坚果投影');
    expect(hit2, isNotNull);
    expect(hit2!.keyboard.legacyHost, isTrue, reason: '用户层优先于内置层');
  });

  test('importFromText 不把内置档案写进 prefs（不固化）', () async {
    _resetPrefs();
    final DeviceProfileStore store = _storeWith(_bundledFiles());
    await store.loadAll(); // 先触发内置解析，模拟用户用完 App 再导入
    await store.importFromText(
      '---\nbrand: 小米\nmodel: MiTV2-49\nbt_name: [小米电视]\n---\n',
    );

    final SharedPreferences prefs = await SharedPreferences.getInstance();
    final String raw = prefs.getString(DeviceProfileStore.kProfilesKey) ?? '[]';
    final List<dynamic> list = jsonDecode(raw) as List<dynamic>;
    expect(list.length, 1, reason: 'prefs 里只能有用户导入的那一份');
    final Map<String, dynamic> item =
        Map<String, dynamic>.from(list.single as Map);
    expect(item['brand'], '小米');
    expect(item['model'], 'MiTV2-49');
    expect(raw, isNot(contains('KANT-350C')));
    expect(raw, isNot(contains('JMGO')));
    expect(raw, isNot(contains('坚果')));
  });

  test('asset 缺失 / 内容损坏：静默跳过，不抛异常', () async {
    _resetPrefs();

    // 两份 asset 全部缺失。
    final DeviceProfileStore missing = _storeWith(<String, String>{});
    expect(await missing.loadAll(), isEmpty);
    expect(await missing.matchFor('JMGO H70'), isNull);

    // 无 front-matter + 缺 model。
    final DeviceProfileStore broken = _storeWith(<String, String>{
      huaweiKey: '没有任何 front matter',
      jmgoKey: '---\nbrand: 坚果\n---\n',
    });
    expect(await broken.loadAll(), isEmpty);

    // 部分损坏：合法那份仍可用。
    final DeviceProfileStore partial = _storeWith(<String, String>{
      huaweiKey: _huaweiMd,
      jmgoKey: '---\nmodel: H70\n---\n', // 缺 brand
    });
    final List<DeviceProfile> all = await partial.loadAll();
    expect(all.length, 1);
    expect(all.single.model, 'KANT-350C');

    // 全损坏时用户档案照常返回。
    final DeviceProfileStore withUser = _storeWith(<String, String>{
      huaweiKey: 'garbage',
      jmgoKey: '',
    });
    await withUser.importFromText('---\nbrand: 小米\nmodel: MiTV2-49\n---\n');
    expect((await withUser.loadAll()).single.brand, '小米');
  });

  test('matchesDeviceName：别名命中自定义设备名，短名反向/长串都不误命中', () {
    final DeviceProfile jmgo = DeviceProfileStore().parse(_jmgoMd);
    expect(jmgo.matchesDeviceName('卧室的坚果投影'), isTrue);
    expect(jmgo.matchesDeviceName('  JMGO H70  '), isTrue);
    expect(jmgo.matchesDeviceName('OPPO Reno10'), isFalse);
    expect(jmgo.matchesDeviceName('任意设备'), isFalse);
    expect(jmgo.matchesDeviceName(''), isFalse);
    expect(jmgo.matchesDeviceName('   '), isFalse);

    const DeviceProfile h70Only = DeviceProfile(
      brand: 'X',
      model: 'Y',
      modelAliases: <String>['H70'],
    );
    expect(h70Only.matchesDeviceName('H7'), isFalse,
        reason: '反向 p.startsWith(name) 已删除，短名不再误命中型号');
    expect(h70Only.matchesDeviceName('H70'), isTrue);
    expect(h70Only.matchesDeviceName('我的 H70 投影'), isTrue);

    const DeviceProfile miTv = DeviceProfile(
      brand: '小米',
      model: 'MiTV2-49',
      modelAliases: <String>['小米电视'],
    );
    expect(miTv.matchesDeviceName('任意设备'), isFalse);
  });

  test('内置档案不累积：多次 loadAll / 多个 store 实例都只返回 2 份', () async {
    _resetPrefs();
    final DeviceProfileStore a = _storeWith(_bundledFiles());
    expect((await a.loadAll()).length, 2);
    expect((await a.loadAll()).length, 2);
    expect((await a.loadAll()).length, 2);
    final DeviceProfileStore b = _storeWith(_bundledFiles());
    expect((await b.loadAll()).length, 2);
    final DeviceProfileStore c = _storeWith(_bundledFiles());
    expect((await c.loadAll()).length, 2);

    final SharedPreferences prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(DeviceProfileStore.kProfilesKey), isNull);
  });

  test('matchFor 无需用户导入即可命中内置档案', () async {
    _resetPrefs();
    final DeviceProfileStore store = _storeWith(_bundledFiles());

    final DeviceProfile? hit = await store.matchFor('卧室的坚果投影');
    expect(hit, isNotNull);
    expect(hit!.brand, '坚果');
    expect(hit.model, 'H70');
    expect(await store.matchFor('主卧的智慧屏'), isNotNull);
    expect(await store.matchFor('OPPO TV'), isNull);
    expect(await store.matchFor(''), isNull);
  });
}
