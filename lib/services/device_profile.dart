import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../bt/host_capability.dart';
import 'app_log.dart';

/// 蓝牙机型适配档案（开源社区共建）。
///
/// 每台机型一份 `.md`：头部 YAML front-matter（机器可读）+ 正文证据（人可读）。
/// front-matter 用手写轻量解析器读取（不引 YAML 三方包），支持：
///   * `key: value` 单行键值
///   * 点号嵌套：`quirks.keyboard.legacy_host: true`
///   * 数组两种写法：`model_aliases:` + `  - item` 缩进列表，或 `model_aliases: [a, b]`
///     （`brand_aliases:` 同理；旧键 `bt_name` 仍被兼容读取，见 [DeviceProfileStore.parse]）
/// 解析对 Windows 行尾（\r\n）不敏感：统一先归一成 \n。
///
/// quirks 落地情况：
///   * `quirks.keyboard.legacy_host` → 原生 legacyHost 开关（2 字节键盘报文兜底）
///   * `quirks.keyboard.nav_scheme`  → 导航预设包（remote / hybrid / keyboard，
///                                     N2 起映射到 host_capability.dart 的
///                                     [NavPreset]，旧档案键继续生效）
///   * `quirks.gamepad.dpad_mode`    → 手柄面板 GamepadDpadMode（native / android / web）
///   * 其余字段（consumer_keys / touchpad.* / axes_supported）先存档不生效，字段留好。
///
/// 宿主能力表（N2，front-matter 任一 `cap.*` / `keys.*` 键出现即启用）：
///   * `cap.keyboard: standard | none | [0x4F, keyboard.0x52, Enter]`
///     键盘集合实测有效键码（允许清单，not-listed = 不认）
///   * `cap.consumer: none | [0x0223, consumer.ac_home, ac_back]`
///     Consumer 集合实测有效 usage；未声明 = 保守默认（只认返回/主页）
///   * `cap.mouse: true | false`    REL_X/Y 是否被认（默认 false，不假设）
///   * `keys.<界面键>: [keyboard.0x52, consumer.menu_up]`
///     每键兜底顺序；整值 `none` = 该键在这台宿主上不可用（UI 置灰）
///   * 未指定的部分回落保守安全默认；未知 token 跳过并记日志，不抛异常
class DeviceProfile {
  /// 品牌（打头，如「华为」「坚果」）。
  final String brand;

  /// 型号（如「KANT-350C」「H70」）。
  final String model;

  /// 宿主系统/版本（如「Android 10 / EMUI 12」）。
  final String os;

  /// 型号类别名列表（front-matter `model_aliases:`），用于连接时自动匹配。
  ///
  /// 匹配规则见 [matchesDeviceName]：纯 CJK 别名走子串，含 ASCII 字母数字的
  /// 别名要求词边界（型号前后不能紧贴字母数字），避免 `H70` 误命中 `OPPO H700`。
  final List<String> modelAliases;

  /// 品牌类别名列表（front-matter `brand_aliases:`），**仅用于展示提示**。
  ///
  /// 品牌词（如「坚果」）字数少、误命中面大，绝不参与 [matchesDeviceName]。
  final List<String> brandAliases;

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

  /// 宿主能力表（N2：三集合 + 每键兜底顺序）。null = 档案没写 `cap.*` /
  /// `keys.*`，键盘屏按 `quirks.keyboard.nav_scheme` 映射的预设包处理。
  final HostCapability? capability;

  /// 正文证据（front-matter 之后的部分），原样保存供查看。
  final String evidence;

  const DeviceProfile({
    required this.brand,
    required this.model,
    this.os = '',
    this.modelAliases = const <String>[],
    this.brandAliases = const <String>[],
    this.testedBy = '',
    this.date = '',
    this.keyboard = const KeyboardQuirks(),
    this.touchpad = const TouchpadQuirks(),
    this.gamepad = const GamepadQuirks(),
    this.capability,
    this.evidence = '',
  });

  String get displayName => '$brand-$model';

  /// 旧字段名兼容 getter：等价于 [modelAliases]。
  @Deprecated('改用 modelAliases')
  List<String> get btName => modelAliases;

  /// 蓝牙名匹配：对 [modelAliases] 逐个别名尝试命中（忽略大小写与首尾空白，
  /// 空别名跳过）。[brandAliases] 永不参与匹配。
  ///
  /// 命中规则按别名类型二分（N1 词边界，路线图计划 3）：
  ///   * **纯 CJK 别名**（不含 ASCII 字母数字，如「坚果投影」「主卧的智慧屏」）：
  ///     子串命中即可。中文没有机器可判的词边界——「卧室的坚果投影」里
  ///     「坚果投影」左右都是中文字符，属用户有意起的名字，应当命中。
  ///   * **含 ASCII 字母数字的别名**（如 `H70`、`KANT-350C`、`JMGO H70`）：
  ///     要求 token 边界——找到子串出现位置后，命中段左右紧邻字符都不得是
  ///     ASCII 字母数字，否则继续找下一个出现位置。这样 `H70` 不命中
  ///     `OPPO H700`（命中处右侧紧贴 `0`），但命中 `JMGO H70`（左侧空格、
  ///     右侧串尾）和 `h70-projection`（边界是 `-`）。
  bool matchesDeviceName(String deviceName) {
    final String name = deviceName.trim().toLowerCase();
    if (name.isEmpty) return false;
    for (final String alias in modelAliases) {
      final String p = alias.trim().toLowerCase();
      if (p.isEmpty) continue;
      // contains 已覆盖 startsWith 情形，不需要重复分支；
      // 不再做反向 p.startsWith(name)：短设备名（'H7'）会误命中型号（'H70'）。
      if (!name.contains(p)) continue;
      if (!_hasAsciiAlnum(p) || _hitAtTokenBoundary(name, p)) return true;
    }
    return false;
  }

  /// 单个 codeUnit 是否为 ASCII 字母数字（`[0-9A-Za-z]`）。
  ///
  /// 只认 ASCII：CJK 字符（含全角数字）不算词字符，中文别名不需要边界判断。
  static bool _isAsciiAlnum(int codeUnit) {
    return (codeUnit >= 0x30 && codeUnit <= 0x39) || // 0-9
        (codeUnit >= 0x41 && codeUnit <= 0x5A) || // A-Z
        (codeUnit >= 0x61 && codeUnit <= 0x7A); // a-z
  }

  /// 字符串是否含 ASCII 字母数字（用于区分型号别名与纯 CJK 别名）。
  static bool _hasAsciiAlnum(String s) {
    for (int i = 0; i < s.length; i++) {
      if (_isAsciiAlnum(s.codeUnitAt(i))) return true;
    }
    return false;
  }

  /// 在 [name] 中寻找 [pattern] 的出现位置，要求命中段**左右紧邻字符都不是
  /// ASCII 字母数字**（串首/串尾视为无字符，天然满足）；一个位置不合格就
  /// 继续找下一个出现位置。手写逐 codeUnit 判断，不引 regex，与本文件
  /// 其余手写解析器风格一致。
  static bool _hitAtTokenBoundary(String name, String pattern) {
    int start = 0;
    while (true) {
      final int idx = name.indexOf(pattern, start);
      if (idx < 0) return false;
      final bool leftOk = idx == 0 || !_isAsciiAlnum(name.codeUnitAt(idx - 1));
      final int end = idx + pattern.length;
      final bool rightOk =
          end == name.length || !_isAsciiAlnum(name.codeUnitAt(end));
      if (leftOk && rightOk) return true;
      start = idx + 1;
    }
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'brand': brand,
        'model': model,
        'os': os,
        // 新键（N1 schema）；bt_name 镜像保留：旧版 App 读用户层 prefs 时
        // 回读 bt_name，不至于丢匹配。
        'model_aliases': modelAliases,
        'brand_aliases': brandAliases,
        'bt_name': modelAliases,
        'tested_by': testedBy,
        'date': date,
        'capability': capability?.toJson(),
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
      // 优先新键 model_aliases；旧 JSON（只有 bt_name）回读 bt_name。
      modelAliases: json.containsKey('model_aliases')
          ? _readStringList(json['model_aliases'])
          : _readStringList(json['bt_name']),
      brandAliases: _readStringList(json['brand_aliases']),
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
      capability: HostCapability.fromJson(json['capability']),
      evidence: json['evidence']?.toString() ?? '',
    );
  }

  /// 把 JSON 里的数组字段（`List dynamic`）安全转成 `List<String>`；null 回空表。
  static List<String> _readStringList(dynamic raw) =>
      ((raw as List<dynamic>?) ?? const <dynamic>[])
          .map((dynamic e) => e.toString())
          .toList();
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
/// 存储分两层，对外只暴露合并后的 [loadAll]：
///   * 用户导入层：`shared_preferences`，key = [kProfilesKey]，值为 jsonEncode 的档案数组。
///   * 内置发布层：随 APK 打包的 `.md` asset（清单见 [kBundledAssets]），只读。
///
/// 内置档案**绝不写回** prefs：否则 App 升级换内置档案时，旧副本会被固化在用户层
/// 且永远优先，以后改不动。写入路径（[importFromText]）只走 [_loadStored]。
class DeviceProfileStore {
  static const String kProfilesKey = 'movo_device_profiles';

  /// 随 APK 发布的内置机型档案 asset 键清单。
  ///
  /// Flutter 运行时不能枚举 asset 目录，故此处与 `pubspec.yaml` 的
  /// `flutter.assets` 一一硬编码；新增档案时两处同步改即可，无需自动发现。
  /// 只收录实测过的两份真实档案，不含 `profiles/TEMPLATE.md`
  /// （社区空白模板，缺 brand/model，[parse] 会抛异常）。
  ///
  /// `profiles/` 既是社区共建源、也是发布快照本身：这里的路径就是仓库里的档案文件，
  /// 不存在两份需要人工同步的副本。
  static const List<String> kBundledAssets = <String>[
    'profiles/华为-KANT-350C.md',
    'profiles/坚果-H70.md',
  ];

  /// [bundle] / [bundledAssets] 供单元测试注入假 asset 与清单；默认走真实 App 的
  /// [rootBundle] 与 [kBundledAssets]，真机可用。
  DeviceProfileStore({
    AssetBundle? bundle,
    List<String>? bundledAssets,
  })  : _bundle = bundle,
        _bundledAssets = bundledAssets ?? kBundledAssets;

  /// 外部注入的 asset 加载器；null = 使用 [rootBundle]。
  final AssetBundle? _bundle;

  /// 内置档案 asset 键清单。
  final List<String> _bundledAssets;

  /// 同实例内缓存内置档案解析结果，避免每次 [matchFor] 重复读 asset。
  /// 不跨实例共享，测试注入不同 bundle 时互不影响；进程重启自然失效，
  /// 因此 App 升级带新内置档案时无需迁移脚本或版本号标记。
  Future<List<DeviceProfile>>? _bundledProfiles;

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
    // N2 宿主能力表：任一 cap.* / keys.* 键出现才解析成 [HostCapability]；
    // 一个都没写 → null（调用方走 nav_scheme 预设包 / 保守默认）。
    final bool hasCapabilityKeys = kv.keys.any(
      (String k) => k.startsWith('cap.') || k.startsWith('keys.'),
    );
    return DeviceProfile(
      brand: brand.trim(),
      model: model.trim(),
      os: (kv['os'] ?? '').trim(),
      // N1 schema：model_aliases 参与自动匹配，brand_aliases 仅提示。
      // 旧键 bt_name 保留兼容：没有 model_aliases 时回读 bt_name，
      // 让旧档案/旧导出文本不丢匹配能力。
      modelAliases: kv.containsKey('model_aliases')
          ? _parseList(kv['model_aliases'])
          : _parseList(kv['bt_name']),
      brandAliases: _parseList(kv['brand_aliases']),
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
      capability:
          hasCapabilityKeys ? _parseCapability(kv) : null,
      evidence: evidence,
    );
  }

  /// 解析 front-matter 里的宿主能力表（`cap.*` / `keys.*`）。
  ///
  /// 未指定的部分回落**保守安全默认**：键盘集合 = 标准 usage、Consumer =
  /// 只认返回/主页、鼠标 = 不认。未知 token 经 [parseCandidateToken] 等函数
  /// 跳过并记入 AppLog，绝不抛异常（坏档案最多回到保守默认）。
  HostCapability _parseCapability(Map<String, String> kv) {
    Set<int> keyboard = HostCapability.standardKeyboard.toSet();
    Set<int> consumer = Set<int>.of(kSafeConsumerUsages);
    bool mouseAxes = false;
    final Map<String, List<HidAction>> keys = <String, List<HidAction>>{};

    final String? kbRaw = kv['cap.keyboard'];
    if (kbRaw != null) keyboard = parseKeyboardSet(kbRaw, onWarning: _warnCapToken);
    final String? acRaw = kv['cap.consumer'];
    if (acRaw != null) consumer = parseConsumerSet(acRaw, onWarning: _warnCapToken);
    final String? mouseRaw = kv['cap.mouse'];
    if (mouseRaw != null) mouseAxes = parseMouseCapability(mouseRaw);

    for (final String key in kv.keys) {
      if (!key.startsWith('keys.')) continue;
      final String id = key.substring('keys.'.length).trim().toLowerCase();
      if (id.isEmpty) continue;
      // 整值 `none` 会解析成空列表 = 该键显式不可用（区别于「未写」）。
      keys[id] = parseCandidateList(kv[key] ?? '', onWarning: _warnCapToken);
    }
    return HostCapability(
      keyboard: keyboard,
      consumer: consumer,
      mouseAxes: mouseAxes,
      keys: keys,
    );
  }

  /// 能力表 token 解析警告的唯一出口：进 AppLog（调试页可见），不上抛。
  void _warnCapToken(String message) => AppLog.add('机型档案: $message');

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
    // 值为空（如 `model_aliases:` / 旧键 `bt_name:`）表示接下来是缩进列表；遇到普通键值则结束挂载，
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

  /// 只从 prefs 读「用户导入」档案；读取/解码失败一律返回空表。
  ///
  /// 内置档案不在这里出现，保证写入路径不会把发布快照固化进用户层。
  Future<List<DeviceProfile>> _loadStored() async {
    try {
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      final String raw = prefs.getString(kProfilesKey) ?? '';
      if (raw.isEmpty) return <DeviceProfile>[];
      final List<dynamic> list = jsonDecode(raw) as List<dynamic>;
      return list
          .whereType<Map>()
          .map((Map e) => DeviceProfile.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    } catch (_) {
      return <DeviceProfile>[];
    }
  }

  /// 读内置 asset 并解析；单份缺失 / 内容损坏静默跳过，绝不抛异常影响键盘主功能。
  Future<List<DeviceProfile>> _loadBundled() {
    return _bundledProfiles ??= _readBundled();
  }

  Future<List<DeviceProfile>> _readBundled() async {
    final AssetBundle bundle = _bundle ?? rootBundle;
    final List<DeviceProfile> result = <DeviceProfile>[];
    for (final String key in _bundledAssets) {
      try {
        // 直接读字节再 UTF-8 解码：绕开 CachingAssetBundle 的全局字符串缓存，
        // 避免某些环境（如 flutter_test 的 fake-async widget test）里缓存的
        // pending future 永不完成，把 matchFor 卡死在 asset I/O 上。
        final ByteData data = await bundle.load(key);
        final String content = utf8.decode(
          data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
        );
        result.add(parse(content));
      } catch (_) {
        // asset 缺失、编码损坏、front-matter 非法：跳过这一份即可。
      }
    }
    return result;
  }

  /// 合并「用户导入 + 内置」：用户在前，同 brand+model 的内置档不重复添加。
  /// 用户改过的那份胜出；内置档只在运行时叠加，不落盘。
  Future<List<DeviceProfile>> loadAll() async {
    final List<DeviceProfile> stored = await _loadStored();
    final List<DeviceProfile> bundled = await _loadBundled();
    final List<DeviceProfile> merged = List<DeviceProfile>.from(stored);
    final Set<String> seen = stored.map(_profileKey).toSet();
    for (final DeviceProfile p in bundled) {
      if (seen.add(_profileKey(p))) merged.add(p);
    }
    return merged;
  }

  /// 同型号判定键：brand + model 完全一致才算同一份。
  ///
  /// 两段各自转义（N5 整洁项）：brand/model 本身含 `::` 时裸拼接会碰撞
  /// （('a::b', 'c') 与 ('a', 'b::c') 都是 `a::b::c`，去重会误删一份档案）。
  /// 转义规则：`\` → `\\`、`:` → `\:`，因此转义后的段内不可能出现裸 `::`，
  /// 分隔符唯一，映射可逆。
  static String _profileKey(DeviceProfile p) =>
      '${_escapeKeyPart(p.brand)}::${_escapeKeyPart(p.model)}';

  static String _escapeKeyPart(String part) =>
      part.replaceAll('\\', '\\\\').replaceAll(':', '\\:');

  /// 写用户层 prefs（N5 收口为私有）。外部写路径只走 [importFromText]：
  /// 防止把 [loadAll] 的合并结果（含内置档）固化进 prefs —— 内置档一旦
  /// 落盘，升级换内置档案时旧副本会永远优先、改不动。
  Future<void> _saveAll(List<DeviceProfile> profiles) async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      kProfilesKey,
      jsonEncode(profiles.map((DeviceProfile p) => p.toJson()).toList()),
    );
  }

  /// 导入一份档案：同 brand+model 覆盖旧档，其余追加。返回导入后的档案。
  ///
  /// 写入只作用于用户层（[_loadStored]），内置档案不会被固化进 prefs。
  Future<DeviceProfile> importFromText(String content) async {
    final DeviceProfile profile = parse(content);
    final List<DeviceProfile> stored = await _loadStored();
    stored.removeWhere((DeviceProfile p) =>
        p.brand == profile.brand && p.model == profile.model);
    stored.add(profile);
    await _saveAll(stored);
    return profile;
  }

  /// 按蓝牙名别名匹配档案（用户导入优先、内置兜底）；没有命中返回 null。
  Future<DeviceProfile?> matchFor(String deviceName) async {
    final List<DeviceProfile> all = await loadAll();
    for (final DeviceProfile p in all) {
      if (p.matchesDeviceName(deviceName)) return p;
    }
    return null;
  }
}
