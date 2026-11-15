// QA 对抗性回归测试（N1 独立验收）——由 QA 工程师独立编写，不复用实现方测试。
//
// 覆盖主管验收规格中容易踩坑的点：
//   1. 词边界的对抗样本：xH70x / KANT-350C-2 / 2KANT-350C / 多次出现位置遍历
//   2. 正则元字符别名（实现不得依赖 regex）
//   3. 大小写 / 空白归一化在 name 与 alias 两侧一致
//   4. 空别名 / 空设备名 / brand_aliases 绝不参与匹配
//   5. 真实档案 front-matter 精确值 + 正文证据不被改动 + CRLF 容错
//   6. 三方一致性（QA-A）：kBundledAssets ↔ pubspec assets ↔ 磁盘 profiles/
//   7. 旧 JSON（只含 bt_name）fromJson 后匹配行为不变；model_aliases 空表仍优先
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:movo_input/services/device_profile.dart';

const String _kHuaweiPath = 'profiles/华为-KANT-350C.md';
const String _kJmgoPath = 'profiles/坚果-H70.md';

DeviceProfile _parseReal(String path) =>
    DeviceProfileStore().parse(File(path).readAsStringSync());

/// 造一份最小档案（只用 front-matter，正文一行占位）。
DeviceProfile _parseFm(String frontMatterLines) => DeviceProfileStore()
    .parse('---\n$frontMatterLines\n---\n占位正文，不应参与匹配判断');

void main() {
  group('QA-A1 词边界对抗样本', () {
    test('别名 H70 对 xH70x（左右都是字母）不命中', () {
      final DeviceProfile p = _parseFm('brand: 坚果\nmodel: H70\n'
          "model_aliases: [H70]\n");
      expect(p.matchesDeviceName('xH70x'), isFalse,
          reason: '命中段左右紧邻字符都是 ASCII 字母，不符合 token 边界');
      expect(p.matchesDeviceName('xH70'), isFalse, reason: '左侧紧贴字母');
      expect(p.matchesDeviceName('H70x'), isFalse, reason: '右侧紧贴字母');
    });

    test('别名 KANT-350C 对 KANT-350C-2 命中（连字符不是字母数字，边界语义成立）', () {
      final DeviceProfile p = _parseReal(_kHuaweiPath);
      // 规格：命中段左右紧邻字符不得是 [0-9A-Za-z]。`-` 不在其中，
      // 所以 `KANT-350C-2` 在命中处左侧 `-`（别名首字符 K 前是串首？否——
      // 别名整体出现在名内，命中段左邻是串首 = 天然满足）、右邻 `-`，
      // 两侧都不是字母数字 → 按规格必须命中。
      expect(p.matchesDeviceName('KANT-350C-2'), isTrue,
          reason: '命中段左邻=串首、右邻=`-`，均非 [0-9A-Za-z]');
    });

    test('别名 KANT-350C 对 2KANT-350C 不命中（左邻是数字）', () {
      final DeviceProfile p = _parseReal(_kHuaweiPath);
      expect(p.matchesDeviceName('2KANT-350C'), isFalse,
          reason: '命中段左邻是数字 2，属于 [0-9A-Za-z]，不符合边界');
    });

    test('多出现位置遍历：首个位置不合规时应继续找下一个（不漏判重叠命中）', () {
      // 名内 AB 出现 3 次：idx1(左邻'1'✗)、idx4(左邻'y'✗)、idx7(左邻'-'✓)。
      // 若实现只看第一次 indexOf 的结果会漏判。
      final DeviceProfile p = _parseFm("brand: T\nmodel: AB\nmodel_aliases: [AB]\n");
      expect(p.matchesDeviceName('1ABAByAB-AB'), isTrue,
          reason: '第 3 处出现位置左邻 - 右邻串尾，是合法 token 边界');
    });

    test('多出现位置遍历：所有位置都不合规时不命中', () {
      final DeviceProfile p = _parseFm("brand: T\nmodel: AB\nmodel_aliases: [AB]\n");
      expect(p.matchesDeviceName('1ABAByABz'), isFalse,
          reason: '三处出现的紧邻字符均为字母数字，无合法边界');
    });
  });

  group('QA-A2 正则元字符与归一化', () {
    test('含正则元字符的别名按字面量匹配（实现不得走 regex）', () {
      final DeviceProfile p =
          _parseFm("brand: T\nmodel: M\nmodel_aliases: [H70.*, C++(X)?]\n");
      // 字面量命中：设备名确实包含这些字符序列。
      expect(p.matchesDeviceName('my H70.* box'), isTrue,
          reason: '字面量子串存在且边界合法（空格/空格）');
      expect(p.matchesDeviceName('C++(X)? dev'), isTrue);
      // 若实现误用 regex，`H70.*` 会当正则命中 `H70XX`——这里必须不命中。
      expect(p.matchesDeviceName('H70XX'), isFalse,
          reason: '`H70.*` 应作字面量，`H70XX` 不含该字面量；若命中说明实现走了 regex');
      expect(p.matchesDeviceName('C++X'), isFalse,
          reason: '同上，regex 语义会误命中');
    });

    test('大小写与首尾空白归一化在 name 与 alias 两侧一致', () {
      final DeviceProfile p =
          _parseFm("brand: 坚果\nmodel: H70\nmodel_aliases: [  H70  , JMGO ]\n");
      expect(p.matchesDeviceName('  jmgo h70  '), isTrue,
          reason: 'name 两侧空白 + 全小写，alias `JMGO` 大写 → 两侧归一后命中');
      expect(p.matchesDeviceName('JMGO H70'), isTrue);
      expect(p.matchesDeviceName('OPPO H700'), isFalse,
          reason: '归一化不得破坏词边界判定');
      expect(p.matchesDeviceName('OPPO  H70'), isTrue,
          reason: '连续空格不影响：contains 子串仍存在且边界合法');
    });

    test('全角数字不算 ASCII 字母数字（CJK 分支语义）', () {
      // 别名 `Ｈ70` 的 H 是全角（U+FF28），不含 ASCII 字母数字 → 走子串分支；
      // name 里的全角 H 也按字面量匹配。
      final DeviceProfile p = _parseFm('brand: T\nmodel: M\n'
          'model_aliases: [Ｈ70]\n');
      expect(p.matchesDeviceName('我的Ｈ70机'), isTrue, reason: '纯子串命中');
      expect(p.matchesDeviceName('H70'), isFalse,
          reason: '半角 H70 与全角 Ｈ70 字面量不同，不得命中');
    });
  });

  group('QA-A3 空别名 / 空名 / brand_aliases 隔离', () {
    test('空别名与空白别名被跳过，不抛异常不误命中', () {
      const DeviceProfile p = DeviceProfile(
        brand: 'T',
        model: 'M',
        modelAliases: <String>['', '   '],
      );
      expect(p.matchesDeviceName('anything'), isFalse);
      expect(p.matchesDeviceName(''), isFalse, reason: '空设备名直接 false');
      expect(p.matchesDeviceName('   '), isFalse, reason: '纯空白设备名归一后为空');
    });

    test('空别名混在正常别名中间不影响其余别名命中', () {
      const DeviceProfile p = DeviceProfile(
        brand: 'T',
        model: 'M',
        modelAliases: <String>['', 'H70', '   '],
      );
      expect(p.matchesDeviceName('H70'), isTrue);
    });

    test('brand_aliases 即使含强匹配词也绝不参与匹配', () {
      final DeviceProfile p = _parseFm(
          "brand: 坚果\nmodel: H70\nbrand_aliases: [JMGO, H70, 坚果投影]\n");
      expect(p.modelAliases, isEmpty);
      expect(p.matchesDeviceName('JMGO H70'), isFalse);
      expect(p.matchesDeviceName('坚果投影'), isFalse);
    });
  });

  group('QA-A4 真实档案磁盘直读（新 schema 精确断言）', () {
    test('坚果-H70.md：model_aliases/brand_aliases 精确匹配规格，裸「坚果」已移除', () {
      final DeviceProfile p = _parseReal(_kJmgoPath);
      expect(p.brand, '坚果');
      expect(p.model, 'H70');
      expect(p.modelAliases, <String>['JMGO', 'H70', '坚果投影']);
      expect(p.brandAliases, <String>['坚果']);
      expect(p.modelAliases.contains('坚果'), isFalse,
          reason: '裸「坚果」必须只存在于 brand_aliases，不得参与匹配');
    });

    test('华为-KANT-350C.md：model_aliases/brand_aliases 精确匹配规格', () {
      final DeviceProfile p = _parseReal(_kHuaweiPath);
      expect(p.brand, '华为');
      expect(p.model, 'KANT-350C');
      expect(p.modelAliases, <String>['主卧的智慧屏', 'KANT-350C', '智慧屏']);
      expect(p.brandAliases, <String>['华为']);
    });

    test('正文证据段不被 schema 改动侵蚀（关键锚点仍在）', () {
      final String jmgoRaw = File(_kJmgoPath).readAsStringSync();
      final DeviceProfile jmgo = DeviceProfileStore().parse(jmgoRaw);
      for (final String anchor in <String>[
        '## 关键结论',
        'report_descriptor',
        'bt_config.xml',
      ]) {
        expect(jmgo.evidence.contains(anchor), isTrue,
            reason: '坚果档案正文锚点 `$anchor` 必须保留');
        expect(jmgoRaw.contains(anchor), isTrue);
      }
      final String huaweiRaw = File(_kHuaweiPath).readAsStringSync();
      final DeviceProfile huawei = DeviceProfileStore().parse(huaweiRaw);
      for (final String anchor in <String>[
        'HidHostService',
        'Generic.kl',
        'nav_scheme: remote',
      ]) {
        expect(huawei.evidence.contains(anchor), isTrue,
            reason: '华为档案正文锚点 `$anchor` 必须保留');
      }
    });

    test('CRLF 行尾档案解析结果与 LF 一致（含新键）', () {
      // 磁盘文件可能已是 CRLF，先归一到 LF 再构造两种行尾的样本，
      // 避免把「CRLF 再套一层 CR」的伪问题测进去。
      final String lf =
          File(_kJmgoPath).readAsStringSync().replaceAll('\r\n', '\n');
      final String crlf = lf.replaceAll('\n', '\r\n');
      final DeviceProfile a = DeviceProfileStore().parse(lf);
      final DeviceProfile b = DeviceProfileStore().parse(crlf);
      expect(b.modelAliases, a.modelAliases);
      expect(b.brandAliases, a.brandAliases);
      expect(b.model, a.model);
      expect(b.evidence, a.evidence);
      expect(b.matchesDeviceName('JMGO H70'), isTrue);
    });
  });

  group('QA-A5 三方一致性（QA-A）：kBundledAssets ↔ pubspec ↔ 磁盘', () {
    test('kBundledAssets 与 pubspec.yaml assets 段一致', () {
      // pubspec 可能是 CRLF 行尾（Windows 检出），先归一再做行级正则。
      final String pubspec =
          File('pubspec.yaml').readAsStringSync().replaceAll('\r\n', '\n');
      // 提取 assets: 段下的 `- profiles/...` 条目（截到 fonts: 为止）。
      final RegExp section =
          RegExp(r'^  assets:\n((?:.*\n)*?)  fonts:', multiLine: true);
      final RegExpMatch? m = section.firstMatch(pubspec);
      expect(m, isNotNull, reason: 'pubspec.yaml 应有 assets: 段');
      final Set<String> pubspecProfiles = RegExp(r'-\s*(profiles/\S+)')
          .allMatches(m!.group(1)!)
          .map((RegExpMatch e) => e.group(1)!)
          .toSet();
      final Set<String> bundled = DeviceProfileStore.kBundledAssets.toSet();
      expect(pubspecProfiles, bundled,
          reason: 'pubspec assets 与 kBundledAssets 必须一一对应');
    });

    test('kBundledAssets 与磁盘真实档案（排除 TEMPLATE）一致，且全部可解析', () {
      final Set<String> diskReal = Directory('profiles')
          .listSync()
          .whereType<File>()
          .map((File f) => f.path.replaceAll('\\', '/'))
          .where((String p) => p.endsWith('.md') && !p.endsWith('TEMPLATE.md'))
          .toSet();
      expect(diskReal, DeviceProfileStore.kBundledAssets.toSet(),
          reason: '磁盘真实档案与内置清单必须一致；TEMPLATE.md 有意排除');
      for (final String key in DeviceProfileStore.kBundledAssets) {
        final DeviceProfile p = _parseReal(key);
        expect(p.brand.isNotEmpty, isTrue, reason: '$key 必须能解析出 brand');
        expect(p.model.isNotEmpty, isTrue, reason: '$key 必须能解析出 model');
        expect(p.modelAliases, isNotEmpty, reason: '$key 新 schema 必须有 model_aliases');
      }
    });
  });

  group('QA-A6 旧 JSON 兼容（fromJson 匹配行为不变）', () {
    test('只含 bt_name 的旧 JSON：fromJson 回读并保持词边界匹配行为', () {
      // 手工构造旧版落盘 JSON（当时还没有 model_aliases 键）。
      final Map<String, dynamic> legacy = <String, dynamic>{
        'brand': '坚果',
        'model': 'H70',
        'bt_name': <String>['JMGO', 'H70', '坚果投影'],
      };
      final DeviceProfile p = DeviceProfile.fromJson(legacy);
      expect(p.modelAliases, <String>['JMGO', 'H70', '坚果投影']);
      expect(p.matchesDeviceName('JMGO H70'), isTrue);
      expect(p.matchesDeviceName('OPPO H700'), isFalse,
          reason: '旧数据回读也必须走 N1 词边界');
      expect(p.matchesDeviceName('卧室的坚果投影'), isTrue);
    });

    test('model_aliases 键存在但为空表：仍优先用它，绝不回读 bt_name', () {
      final Map<String, dynamic> json = <String, dynamic>{
        'brand': '坚果',
        'model': 'H70',
        'model_aliases': <String>[],
        'bt_name': <String>['JMGO', 'H70'],
      };
      final DeviceProfile p = DeviceProfile.fromJson(json);
      expect(p.modelAliases, isEmpty,
          reason: 'key 存在即用（即使空表）：用户显式清空别名的语义要保住');
      expect(p.matchesDeviceName('JMGO H70'), isFalse);
    });

    test('toJson→fromJson 往返后匹配行为不变', () {
      final DeviceProfile p = DeviceProfileStore().parse(
        File(_kJmgoPath).readAsStringSync(),
      );
      final DeviceProfile back = DeviceProfile.fromJson(
        Map<String, dynamic>.from(p.toJson()),
      );
      expect(back.modelAliases, p.modelAliases);
      expect(back.brandAliases, p.brandAliases);
      expect(back.matchesDeviceName('JMGO H70'), isTrue);
      expect(back.matchesDeviceName('OPPO H700'), isFalse);
      expect(back.matchesDeviceName('卧室的坚果投影'), isTrue);
    });

    test('jsonEncode(jsonDecode) 字符串级往返无损耗', () {
      final DeviceProfile p = DeviceProfileStore().parse(
        File(_kJmgoPath).readAsStringSync(),
      );
      final String encoded = jsonEncode(p.toJson());
      final DeviceProfile back = DeviceProfile.fromJson(
        Map<String, dynamic>.from(jsonDecode(encoded) as Map<dynamic, dynamic>),
      );
      expect(back.modelAliases, <String>['JMGO', 'H70', '坚果投影']);
      expect(back.brandAliases, <String>['坚果']);
    });
  });
}
