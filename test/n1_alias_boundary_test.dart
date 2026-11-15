// N1 核心验收：机型档案别名拆分（model_aliases / brand_aliases）+ 词边界匹配。
//
// 对应路线图计划 3 的 N1 条目：
//   * schema 拆分：`model_aliases:`（参与自动匹配）/ `brand_aliases:`（仅提示），
//     旧键 `bt_name` 保留兼容（缺 model_aliases 时回读）。
//   * 词边界：含 ASCII 字母数字的别名要求命中段左右紧邻字符不是字母数字，
//     修复 v1.29.2 子串匹配的 `H70` 误命中 `OPPO H700`。
//
// 真实档案文件用硬编码字面量路径读取（不复用 kBundledAssets），与 QA 测试
// 同样的独立校验思路：档案 front-matter 写错时这里会直接失败。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:movo_input/services/device_profile.dart';

const String _kHuaweiKey = 'profiles/华为-KANT-350C.md';
const String _kJmgoKey = 'profiles/坚果-H70.md';

DeviceProfile _parseReal(String key) =>
    DeviceProfileStore().parse(File(key).readAsStringSync());

void main() {
  group('N1 词边界：H70 档案（真实文件）', () {
    final DeviceProfile jmgo = _parseReal(_kJmgoKey);

    test('含 ASCII 别名不得命中更长/更短的串（QA-I 修复回归）', () {
      expect(jmgo.matchesDeviceName('OPPO H700'), isFalse,
          reason: '命中处右侧紧贴数字 0，不是 token 边界');
      expect(jmgo.matchesDeviceName('H7'), isFalse,
          reason: '反向短名匹配已删除，且 H7 里根本没有 H70');
      expect(jmgo.matchesDeviceName('OPPO Reno10'), isFalse,
          reason: '不含任何别名');
    });

    test('合法 token 边界命中', () {
      expect(jmgo.matchesDeviceName('JMGO H70'), isTrue,
          reason: '左侧空格、右侧串尾');
      expect(jmgo.matchesDeviceName('H70'), isTrue, reason: '整名即别名');
      expect(jmgo.matchesDeviceName('h70-projection'), isTrue,
          reason: '边界是 `-`，不是字母数字');
      expect(jmgo.matchesDeviceName('JMGO H70 PRO'), isTrue,
          reason: '左侧空格、右侧空格');
    });

    test('纯 CJK 别名「坚果投影」走子串命中', () {
      expect(jmgo.matchesDeviceName('卧室的坚果投影'), isTrue,
          reason: '中文没有机器可判的词边界，子串即命中');
      expect(jmgo.matchesDeviceName('坚果投影'), isTrue);
    });

    test('PC 设备名负例不命中', () {
      expect(jmgo.matchesDeviceName('DESKTOP-SSR2G7F'), isFalse,
          reason: 'PC 主机名不含任何别名');
    });
  });

  group('N1 词边界：KANT-350C 档案（真实文件）', () {
    final DeviceProfile huawei = _parseReal(_kHuaweiKey);

    test('右侧紧贴字母不得命中', () {
      expect(huawei.matchesDeviceName('KANT-350CX'), isFalse,
          reason: '命中处右侧紧贴字母 X');
    });

    test('合法 token 边界命中', () {
      expect(huawei.matchesDeviceName('HUAWEI KANT-350C'), isTrue,
          reason: '左侧空格、右侧串尾');
      expect(huawei.matchesDeviceName('KANT-350C'), isTrue);
      expect(huawei.matchesDeviceName('主卧的智慧屏'), isTrue,
          reason: '纯 CJK 别名子串命中');
    });

    test('PC 设备名负例不命中', () {
      expect(huawei.matchesDeviceName('DESKTOP-SSR2G7F'), isFalse,
          reason: 'PC 主机名不含任何别名');
    });
  });

  group('N1 schema：model_aliases / brand_aliases 拆分', () {
    test('brand_aliases 绝不参与自动匹配', () {
      final DeviceProfile p = DeviceProfileStore().parse(
        '---\nbrand: 坚果\nmodel: H70\nbrand_aliases: [坚果]\n---\n正文',
      );
      expect(p.brandAliases, <String>['坚果']);
      expect(p.modelAliases, isEmpty);
      expect(p.matchesDeviceName('坚果投影'), isFalse,
          reason: '品牌词只在 brand_aliases 时绝不命中');
    });

    test('旧键兼容：只有 bt_name 的 front-matter 仍解析出 modelAliases 并正常匹配', () {
      final DeviceProfile p = DeviceProfileStore().parse(
        '---\nbrand: 坚果\nmodel: H70\nbt_name: [JMGO, H70]\n---\n正文',
      );
      expect(p.modelAliases, <String>['JMGO', 'H70']);
      expect(p.matchesDeviceName('JMGO H70'), isTrue);
      expect(p.matchesDeviceName('OPPO H700'), isFalse,
          reason: '兼容旧键也要走同样的词边界规则');
    });

    test('model_aliases 优先：两键同时出现时只读 model_aliases', () {
      final DeviceProfile p = DeviceProfileStore().parse(
        '---\nbrand: 坚果\nmodel: H70\n'
        'model_aliases: [NEW-1]\nbt_name: [OLD-1]\n---\n正文',
      );
      expect(p.modelAliases, <String>['NEW-1']);
    });

    test('brand_aliases 与 model_aliases 均支持缩进列表写法', () {
      final DeviceProfile p = DeviceProfileStore().parse(
        '---\nbrand: 华为\nmodel: KANT-350C\n'
        'model_aliases:\n  - 主卧的智慧屏\n  - KANT-350C\n'
        'brand_aliases:\n  - 华为\n---\n正文',
      );
      expect(p.modelAliases, <String>['主卧的智慧屏', 'KANT-350C']);
      expect(p.brandAliases, <String>['华为']);
    });
  });

  group('N1 JSON：toJson/fromJson 三键往返', () {
    test('toJson 同时写出 model_aliases / brand_aliases / bt_name 镜像', () {
      const DeviceProfile p = DeviceProfile(
        brand: '坚果',
        model: 'H70',
        modelAliases: <String>['JMGO', 'H70'],
        brandAliases: <String>['坚果'],
      );
      final Map<String, dynamic> json = p.toJson();
      expect(json['model_aliases'], <String>['JMGO', 'H70']);
      expect(json['brand_aliases'], <String>['坚果']);
      expect(json['bt_name'], <String>['JMGO', 'H70'],
          reason: 'bt_name 镜像：旧版 App 读用户层 prefs 时不丢匹配');
    });

    test('fromJson 优先 model_aliases；旧 JSON（只有 bt_name）回读 bt_name', () {
      const DeviceProfile p = DeviceProfile(
        brand: '坚果',
        model: 'H70',
        modelAliases: <String>['JMGO'],
        brandAliases: <String>['坚果'],
      );
      final DeviceProfile back =
          DeviceProfile.fromJson(Map<String, dynamic>.from(p.toJson()));
      expect(back.modelAliases, <String>['JMGO']);
      expect(back.brandAliases, <String>['坚果']);

      // 模拟旧版 App 落盘的 JSON：只有 bt_name，没有 model_aliases。
      final Map<String, dynamic> legacy = Map<String, dynamic>.from(
        DeviceProfile(brand: '坚果', model: 'H70', modelAliases: <String>['JMGO'])
            .toJson(),
      )..remove('model_aliases')..remove('brand_aliases');
      final DeviceProfile old = DeviceProfile.fromJson(legacy);
      expect(old.modelAliases, <String>['JMGO'], reason: '回读 bt_name 镜像');
      expect(old.brandAliases, isEmpty);
      expect(old.matchesDeviceName('JMGO H70'), isTrue);
    });
  });
}
