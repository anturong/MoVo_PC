// 计划 3 N5 整洁项回归：
//   * DeviceProfileStore.saveAll() 私有化为 _saveAll —— 外部写路径只走
//     importFromText()，防止把 loadAll() 的合并结果（含内置档）固化进 prefs；
//   * _profileKey 对 brand/model 做转义 —— 含 `::` 的 brand/model 不再碰撞
//     （旧实现 ('a::b','c') 与 ('a','b::c') 都是 `a::b::c`，去重会误删一份）。
//
// 私有化是编译期契约（外部调用 saveAll 直接编译失败），运行期只能验证
// 「公开写路径仍工作 + 内置档绝不落盘」这条不变量（与 QA-N 同源）。
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:movo_input/services/device_profile.dart';
import 'package:shared_preferences/shared_preferences.dart';

void _resetPrefs() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues(<String, Object>{});
}

void main() {
  group('N5：saveAll 私有化后外部写路径仍工作', () {
    test('importFromText 是唯一公开写路径，反复写入不固化内置档', () async {
      _resetPrefs();
      // bundledAssets 清空：隔离内置层，只验证用户层写入本身。
      final DeviceProfileStore store =
          DeviceProfileStore(bundledAssets: const <String>[]);
      expect(await store.loadAll(), isEmpty);

      for (int i = 0; i < 3; i++) {
        final DeviceProfile p = await store.importFromText(
          '---\nbrand: 小米\nmodel: MiTV2-49\nbt_name: [小米电视]\n'
          '---\n第 $i 轮',
        );
        expect(p.model, 'MiTV2-49');
      }

      final SharedPreferences prefs = await SharedPreferences.getInstance();
      final String raw = prefs.getString(DeviceProfileStore.kProfilesKey)!;
      final List<dynamic> list = jsonDecode(raw) as List<dynamic>;
      expect(list.length, 1, reason: '同 brand+model 覆盖，不膨胀');
      final Map<String, dynamic> item =
          Map<String, dynamic>.from(list.single as Map);
      expect(item['evidence'], contains('第 2 轮'), reason: '最后一轮胜出');
    });

    test('写入路径与 loadAll 合并层解耦：合并结果不会被误写进 prefs', () async {
      _resetPrefs();
      final DeviceProfileStore store = DeviceProfileStore(
        bundledAssets: const <String>[
          'profiles/华为-KANT-350C.md',
        ],
      );
      // 先触发内置解析，再走公开写路径。
      expect((await store.loadAll()).length, 1);
      await store.importFromText('---\nbrand: 自定义\nmodel: USER-1\n---\n');

      final SharedPreferences prefs = await SharedPreferences.getInstance();
      final String raw =
          prefs.getString(DeviceProfileStore.kProfilesKey) ?? '[]';
      expect(raw, isNot(contains('KANT-350C')),
          reason: '内置档不得随写入路径固化进 prefs（saveAll 私有化的动机）');
      expect(jsonDecode(raw) as List<dynamic>, hasLength(1));
      expect((await store.loadAll()).length, 2,
          reason: '合并层仍按「用户 + 内置」叠加');
    });
  });

  group('N5：_profileKey 转义（brand/model 含 :: 不碰撞）', () {
    test("('a::b', 'c') 与 ('a', 'b::c') 不再被判成同一份", () async {
      _resetPrefs();
      final DeviceProfileStore store =
          DeviceProfileStore(bundledAssets: const <String>[]);
      await store.importFromText(
        '---\nbrand: a::b\nmodel: c\nbt_name: [第一份]\n---\n',
      );
      await store.importFromText(
        '---\nbrand: a\nmodel: b::c\nbt_name: [第二份]\n---\n',
      );

      final List<DeviceProfile> all = await store.loadAll();
      expect(all.length, 2, reason: '两份档案都必须保留，去重不许误删');
      expect(
        all.map((DeviceProfile p) => p.displayName).toSet(),
        <String>{'a::b-c', 'a-b::c'},
      );
      // 每份各自的别名都还能命中自己（不被另一份顶掉）。
      expect(await store.matchFor('第一份'), isNotNull);
      expect((await store.matchFor('第一份'))!.brand, 'a::b');
      expect((await store.matchFor('第二份'))!.model, 'b::c');
    });

    test('同 brand+model（含 ::）重复导入仍是覆盖，不是两条', () async {
      _resetPrefs();
      final DeviceProfileStore store =
          DeviceProfileStore(bundledAssets: const <String>[]);
      await store.importFromText(
        '---\nbrand: x::y\nmodel: z\nquirks.keyboard.legacy_host: false\n---\n',
      );
      await store.importFromText(
        '---\nbrand: x::y\nmodel: z\nquirks.keyboard.legacy_host: true\n---\n',
      );
      final List<DeviceProfile> all = await store.loadAll();
      expect(all.length, 1, reason: '同型号只保留一份');
      expect(all.single.keyboard.legacyHost, isTrue, reason: '新档覆盖旧档');
    });

    test('转义规则：反斜杠与冒号都被转义（可逆、无歧义）', () async {
      _resetPrefs();
      final DeviceProfileStore store =
          DeviceProfileStore(bundledAssets: const <String>[]);
      // 极端组合：brand 以 \ 结尾 + model 含 :: —— 转义后不得产生歧义键。
      await store.importFromText(
        '---\nbrand: a\\\nmodel: b::c\nbt_name: [其一]\n---\n',
      );
      await store.importFromText(
        '---\nbrand: a\\:\nmodel: c\nbt_name: [其二]\n---\n',
      );
      final List<DeviceProfile> all = await store.loadAll();
      expect(all.length, 2, reason: '转义必须覆盖 \\ 与 :，否则这两份会碰撞');
      expect(
        all.map((DeviceProfile p) => p.displayName).toSet(),
        <String>{'a\\-b::c', 'a\\:-c'},
      );
    });
  });
}
