import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// 蓝牙机型适配档案（开源社区共建）。
///
/// 每台机型一份 `.md`：头部 YAML front-matter（机器可读）+ 正文证据（人可读）。
/// front-matter 用手写轻量解析器读取（不引 YAML 三方包），支持：
///   * `key: value` 单行键值
///   * 点号嵌套：`quirks.keyboard.legacy_host: true`
///   * 数组两种写法：`bt_name:` + `  - item` 缩进列表，或 `bt_name: [a, b]`
/// 解析对 Windows 行尾（\r\n）不敏感：统一先归一成 \n。
///
/// quirks 落地情况：
///   * `quirks.keyboard.legacy_host` → 原生 legacyHost 开关（2 字节键盘报文兜底）
///   * `quirks.keyboard.nav_scheme`  → 键盘屏 NavScheme（remote / hybrid / keyboard）
///   * `quirks.gamepad.dpad_mode`    → 手柄面板 GamepadDpadMode（native / android / web）
///   * 其余字段（consumer_keys / touchpad.* / axes_supported）先存档不生效，字段留好。
class DeviceProfile {
  /// 品牌（打头，如「华为」「坚果」）。
  final String brand;

  /// 型号（如「KANT-350C」「H70」）。
  final String model;

  /// 宿主系统/版本（如「Android 10 / EMUI 12」）。
  final String os;

  /// 蓝牙名前缀列表，用于连接时自动匹配（前缀匹配，忽略大小写）。
  final List<String> btName;

  /// 实测人（社区共建署名）。
  final String testedBy;

  /// 实测日期（yyyy-MM-dd）。
  final String date;

  /// 键盘集合 quirks。
  final KeyboardQuirks keyboard;

  /// 触控板 quirks。
  final TouchpadQuirks touchpad;

  /// 手柄 quirks。
  final GamepadQuirks gamepad;

  /// 正文证据（front-matter 之后的部分），原样保存供查看。
  final String evidence;

  const DeviceProfile({
    required this.brand,
    required this.model,
    this.os = '',
    this.btName = const <String>[],
    this.testedBy = '',
    this.date = '',
    this.keyboard = const KeyboardQuirks(),
    this.touchpad = const TouchpadQuirks(),
    this.gamepad = const GamepadQuirks(),
    this.evidence = '',
  });

  String get displayName => '$brand-$model';

  /// 蓝牙名前缀匹配：宿主名以任一前缀开头即命中（忽略大小写与首尾空白）。
  bool matchesDeviceName(String deviceName) {
    final String name = deviceName.trim().toLowerCase();
    if (name.isEmpty) return false;
    for (final String prefix in btName) {
      final String p = prefix.trim().toLowerCase();
      if (p.isEmpty) continue;
      if (name.startsWith(p) || p.startsWith(name)) return true;
    }
    return false;
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'brand': brand,
        'model': model,
        'os': os,
        'bt_name': btName,
        'tested_by': testedBy,
        'date': date,
        'quirks': <String, dynamic>{
          'keyboard': <String, dynamic>{
            'legacy_host': keyboard.legacyHost,
            'nav_scheme': keyboard.navScheme,
            'consumer_keys': keyboard.consumerKeys,
          },
          'touchpad': <String, dynamic>{
            'pointer': touchpad.pointer,
            'scroll_wheel': touchpad.scrollWheel,
            'sensitivity': touchpad.sensitivity,
          },
          'gamepad': <String, dynamic>{
            'dpad_mode': gamepad.dpadMode,
            'axes_supported': gamepad.axesSupported,
          },
        },
        'evidence': evidence,
      };

  static DeviceProfile fromJson(Map<String, dynamic> json) {
    final Map<String, dynamic> quirks =
        (json['quirks'] as Map<String, dynamic>?) ?? const <String, dynamic>{};
    final Map<String, dynamic> kb =
        (quirks['keyboard'] as Map<String, dynamic>?) ?? const <String, dynamic>{};
    final Map<String, dynamic> tp =
        (quirks['touchpad'] as Map<String, dynamic>?) ?? const <String, dynamic>{};
    final Map<String, dynamic> gp =
        (quirks['gamepad'] as Map<String, dynamic>?) ?? const <String, dynamic>{};
    return DeviceProfile(
      brand: json['brand']?.toString() ?? '',
      model: json['model']?.toString() ?? '',
      os: json['os']?.toString() ?? '',
      btName: ((json['bt_name'] as List<dynamic>?) ?? const <dynamic>[])
          .map((dynamic e) => e.toString())
          .toList(),
      testedBy: json['tested_by']?.toString() ?? '',
      date: json['date']?.toString() ?? '',
      keyboard: KeyboardQuirks(
        legacyHost: kb['legacy_host'] == true,
        navScheme: kb['nav_scheme']?.toString() ?? 'remote',
        consumerKeys: kb['consumer_keys'] != false,
      ),
      touchpad: TouchpadQuirks(
        pointer: tp['pointer'] != false,
        scrollWheel: tp['scroll_wheel'] != false,
        sensitivity:
            double.tryParse(tp['sensitivity']?.toString() ?? '1') ?? 1.0,
      ),
      gamepad: GamepadQuirks(
        dpadMode: gp['dpad_mode']?.toString() ?? 'native',
        axesSupported: gp['axes_supported'] != false,
      ),
      evidence: json['evidence']?.toString() ?? '',
    );
  }
}

/// 键盘集合 quirks。
class KeyboardQuirks {
  /// 旧主机兼容：键盘报文改写成 2 字节（对应原生 legacyHost 开关）。
  final bool legacyHost;

  /// 导航键方案：remote（键盘方向+Enter）/ hybrid（全 Consumer）/ keyboard（纯键盘）。
  final String navScheme;

  /// 宿主是否认 Consumer 集合（存档字段，暂不生效）。
  final bool consumerKeys;

  const KeyboardQuirks({
    this.legacyHost = false,
    this.navScheme = 'remote',
    this.consumerKeys = true,
  });
}

/// 触控板 quirks（存档字段，暂不生效）。
class TouchpadQuirks {
  /// 宿主认鼠标集合（Report 3），指针模式可用。
  final bool pointer;

  /// 滚轮（REL_WHEEL）可用。
  final bool scrollWheel;

  /// 指针灵敏度建议倍率（1.0 = 默认）。
  final double sensitivity;

  const TouchpadQuirks({
    this.pointer = true,
    this.scrollWheel = true,
    this.sensitivity = 1.0,
  });
}

/// 手柄 quirks。
class GamepadQuirks {
  /// 十字键输出档位：native / android / web。
  final String dpadMode;

  /// 宿主认手柄五轴（存档字段，暂不生效）。
  final bool axesSupported;

  const GamepadQuirks({this.dpadMode = 'native', this.axesSupported = true});
}

/// 档案解析失败。
class DeviceProfileParseException implements Exception {
  DeviceProfileParseException(this.message);
  final String message;

  @override
  String toString() => '机型档案解析失败: $message';
}

/// 机型档案的解析与本地存储。
///
/// 存储：`shared_preferences`，key = [kProfilesKey]，值为 jsonEncode 的档案数组。
class DeviceProfileStore {
  static const String kProfilesKey = 'movo_device_profiles';

  /// 解析一份 .md 档案文本，返回 [DeviceProfile]。
  ///
  /// 只解析 front-matter（第一对 `---` 之间）；正文原样存进 evidence。
  /// 缺 brand/model 视为非法档案。
  DeviceProfile parse(String content) {
    _lastListKey = null;
    final String text = content.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    final List<String> lines = text.split('\n');
    int openIdx = -1;
    for (int i = 0; i < lines.length; i++) {
      if (lines[i].trim() == '---') {
        openIdx = i;
        break;
      }
    }
    if (openIdx < 0) {
      throw DeviceProfileParseException('找不到 front-matter 起始的 --- 分隔行');
    }
    int closeIdx = -1;
    final Map<String, String> kv = <String, String>{};
    for (int i = openIdx + 1; i < lines.length; i++) {
      final String line = lines[i];
      if (line.trim() == '---') {
        closeIdx = i;
        break;
      }
      _parseLine(line, kv);
    }
    if (closeIdx < 0) {
      throw DeviceProfileParseException('front-matter 没有闭合的 --- 分隔行');
    }
    final String evidence = lines.skip(closeIdx + 1).join('\n').trim();
    final String brand = kv['brand'] ?? '';
    final String model = kv['model'] ?? '';
    if (brand.isEmpty || model.isEmpty) {
      throw DeviceProfileParseException('front-matter 缺少 brand 或 model');
    }
    final String navScheme = (kv['quirks.keyboard.nav_scheme'] ?? 'remote')
        .trim()
        .toLowerCase();
    final String dpadMode =
        (kv['quirks.gamepad.dpad_mode'] ?? 'native').trim().toLowerCase();
    return DeviceProfile(
      brand: brand.trim(),
      model: model.trim(),
      os: (kv['os'] ?? '').trim(),
      btName: _parseList(kv['bt_name']),
      testedBy: (kv['tested_by'] ?? '').trim(),
      date: (kv['date'] ?? '').trim(),
      keyboard: KeyboardQuirks(
        legacyHost: _parseBool(kv['quirks.keyboard.legacy_host'], false),
        navScheme: <String>['remote', 'hybrid', 'keyboard'].contains(navScheme)
            ? navScheme
            : 'remote',
        consumerKeys: _parseBool(kv['quirks.keyboard.consumer_keys'], true),
      ),
      touchpad: TouchpadQuirks(
        pointer: _parseBool(kv['quirks.touchpad.pointer'], true),
        scrollWheel: _parseBool(kv['quirks.touchpad.scroll_wheel'], true),
        sensitivity: double.tryParse(
              (kv['quirks.touchpad.sensitivity'] ?? '').trim(),
            ) ??
            1.0,
      ),
      gamepad: GamepadQuirks(
        dpadMode: <String>['native', 'android', 'web'].contains(dpadMode)
            ? dpadMode
            : 'native',
        axesSupported:
            _parseBool(kv['quirks.gamepad.axes_supported'], true),
      ),
      evidence: evidence,
    );
  }

  /// 单行解析：`key: value`；缩进的 `  - item` 行挂到上一个数组键上。
  /// 注意 dash 行必须先于冒号判断处理（条目本身可能含冒号，也可能不含）。
  void _parseLine(String line, Map<String, String> kv) {
    final String trimmed = line.trim();
    if (trimmed.isEmpty || trimmed.startsWith('#')) return;
    if (trimmed.startsWith('- ') && _lastListKey != null) {
      final List<String> items = _parseList(kv[_lastListKey!]);
      items.add(trimmed.substring(2).trim().replaceAll("'", '').replaceAll('"', ''));
      kv[_lastListKey!] = '[${items.join(', ')}]';
      return;
    }
    final int idx = trimmed.indexOf(':');
    if (idx <= 0) return;
    final String key = trimmed.substring(0, idx).trim();
    final String value = trimmed.substring(idx + 1).trim();
    kv[key] = value;
    // 值为空（如 `bt_name:`）表示接下来是缩进列表；遇到普通键值则结束挂载，
    // 避免后面无关的 dash 行被误挂到前面的数组键上。
    _lastListKey = value.isEmpty ? key : null;
  }

  String? _lastListKey;

  /// 解析数组：支持 `[a, b]` 内联与 `key:` + `  - item` 缩进两种写法。
  List<String> _parseList(String? raw) {
    if (raw == null || raw.trim().isEmpty) return <String>[];
    String v = raw.trim();
    if (v.startsWith('[') && v.endsWith(']')) {
      v = v.substring(1, v.length - 1);
    }
    return v
        .split(',')
        .map((String e) => e.trim().replaceAll('\'', '').replaceAll('"', ''))
        .where((String e) => e.isNotEmpty)
        .toList();
  }

  bool _parseBool(String? raw, bool fallback) {
    final String v = (raw ?? '').trim().toLowerCase();
    if (v == 'true' || v == 'yes' || v == '1') return true;
    if (v == 'false' || v == 'no' || v == '0') return false;
    return fallback;
  }

  Future<List<DeviceProfile>> loadAll() async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    final String raw = prefs.getString(kProfilesKey) ?? '';
    if (raw.isEmpty) return <DeviceProfile>[];
    try {
      final List<dynamic> list = jsonDecode(raw) as List<dynamic>;
      return list
          .whereType<Map>()
          .map((Map e) => DeviceProfile.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    } catch (_) {
      return <DeviceProfile>[];
    }
  }

  Future<void> saveAll(List<DeviceProfile> profiles) async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      kProfilesKey,
      jsonEncode(profiles.map((DeviceProfile p) => p.toJson()).toList()),
    );
  }

  /// 导入一份档案：同 brand+model 覆盖旧档，其余追加。返回导入后的档案。
  Future<DeviceProfile> importFromText(String content) async {
    final DeviceProfile profile = parse(content);
    final List<DeviceProfile> all = await loadAll();
    all.removeWhere((DeviceProfile p) =>
        p.brand == profile.brand && p.model == profile.model);
    all.add(profile);
    await saveAll(all);
    return profile;
  }

  /// 按蓝牙名前缀匹配已导入档案；没有命中返回 null。
  Future<DeviceProfile?> matchFor(String deviceName) async {
    final List<DeviceProfile> all = await loadAll();
    for (final DeviceProfile p in all) {
      if (p.matchesDeviceName(deviceName)) return p;
    }
    return null;
  }
}
