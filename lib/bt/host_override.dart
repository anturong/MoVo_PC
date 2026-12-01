import 'dart:convert';

/// 设备级配置记忆：按**蓝牙地址**记住「这台主机该怎么发报文」。
///
/// 存储：原生 SharedPreferences 的单个 JSON key `device_overrides`，
/// 结构（与 BluetoothHidController.kt 的 kOverridesKey 逐字段对齐）：
///
/// ```json
/// {
///   "AA:BB:CC:DD:EE:FF": {
///     "legacy": true,
///     "nav": "remote",
///     "dpad": "native",
///     "source": "manual"
///   }
/// }
/// ```
///
/// 设计要点（都是踩过坑换来的）：
///
/// * **键是蓝牙地址，不是设备名**。同品牌不同型号（坚果 M4 要 Std / G9 要
///   Compat）各自一份记忆；旧版是全局单布尔 `legacy_host`，在坚果 H70 上开过
///   Compat 之后换到 Windows PC 依然带着 —— Compat 模式把键盘报文改写成
///   `id=2` 的 2 字节，标准主机会当 Consumer 解析，PC 上一个字都打不出来。
/// * **表是增量生长的**：没有某台设备的条目 = 「没记忆」，走保守安全默认
///   （legacy = false 即 Std）。不需要凑齐所有机型数据才能工作，可随时新增
///   条目、可单独清除一台，不需要任何迁移脚本。
/// * **字段为 null ≠ false**。null 表示「这个字段没有记忆」，交给档案/默认值；
///   只有显式写过才有值。
/// * `source` 描述这条记忆的来历：`manual` = 用户手动改过（优先级高于机型
///   档案），`auto` = 档案匹配或默认值。顶栏 chip 据此区分「手动 / 自动」。
///
/// 本类**不依赖 Flutter**（只用 dart:convert），便于纯逻辑单测。
class HostOverride {
  /// 来源：档案匹配 / 默认值。
  static const String kSourceAuto = 'auto';

  /// 来源：用户手动改过。
  static const String kSourceManual = 'manual';

  /// 规范化后的蓝牙地址（大写，形如 `AA:BB:CC:DD:EE:FF`）。
  final String address;

  /// 旧主机兼容（2 字节键盘报文）。null = 没记忆。
  final bool? legacy;

  /// 导航预设包 id（与 `host_capability.dart` 的 `NavPreset.id` 对齐）。
  /// null = 没记忆。
  final String? nav;

  /// 手柄 D-pad 档位（`native` / `android` / `web`）。null = 没记忆。
  final String? dpad;

  /// 来源：[kSourceAuto] 或 [kSourceManual]。
  final String source;

  const HostOverride({
    required this.address,
    this.legacy,
    this.nav,
    this.dpad,
    this.source = kSourceAuto,
  });

  /// 地址规范化：Android 侧 `BluetoothDevice.address` 本来就大写冒号分隔，
  /// 这里统一一次，避免 Dart 写小写、原生读大写造成「两份记忆」。
  static String canonicalAddress(String address) => address.trim().toUpperCase();

  /// 是否为用户手动设置（优先于机型档案）。
  bool get isManual => source == kSourceManual;

  /// 三个字段全空 = 没有有效记忆，等同于「没这条」。
  bool get isEmpty => legacy == null && nav == null && dpad == null;

  /// 拷贝并覆盖部分字段。[legacy] 为 null 时保留原值（无法显式清空单个字段，
  /// 需要清空整条请用 `HostOverrides.without`）。
  HostOverride copyWith({
    bool? legacy,
    String? nav,
    String? dpad,
    String? source,
  }) =>
      HostOverride(
        address: address,
        legacy: legacy ?? this.legacy,
        nav: nav ?? this.nav,
        dpad: dpad ?? this.dpad,
        source: source ?? this.source,
      );

  /// 换一个规范化地址返回新条目。
  ///
  /// 入表时统一用「规范化地址」做 key **和**条目内地址：`withEntry` / `of` 里
  /// 若只判断原始 `address.isEmpty`，全空白地址（`'   '`）会绕过判空被当成 key
  /// 存进去，而 `operator[]` / `without` 都先规范化 → 那是一条既读不到也删不掉、
  /// `encode()` 还会写回原生的幽灵条目。
  HostOverride withCanonicalAddress() => HostOverride(
        address: canonicalAddress(address),
        legacy: legacy,
        nav: nav,
        dpad: dpad,
        source: source,
      );

  /// 编码成 JSON 片段（不含地址，地址是外层 map 的 key）。
  Map<String, dynamic> toJson() {
    final Map<String, dynamic> out = <String, dynamic>{'source': source};
    if (legacy != null) out['legacy'] = legacy;
    if (nav != null) out['nav'] = nav;
    if (dpad != null) out['dpad'] = dpad;
    return out;
  }

  /// 解码一条记忆。非法/空条目返回 null（= 没记忆），不抛异常。
  static HostOverride? fromJson(String address, Object? json) {
    final String addr = canonicalAddress(address);
    if (addr.isEmpty || json is! Map) return null;
    final Object? rawLegacy = json['legacy'];
    final String nav = _asString(json['nav']);
    final String dpad = _asString(json['dpad']);
    final HostOverride entry = HostOverride(
      address: addr,
      legacy: rawLegacy is bool ? rawLegacy : _asBool(rawLegacy),
      nav: nav.isEmpty ? null : nav,
      dpad: dpad.isEmpty ? null : dpad,
      source: _asString(json['source']) == kSourceManual
          ? kSourceManual
          : kSourceAuto,
    );
    return entry.isEmpty ? null : entry;
  }

  static String _asString(Object? v) {
    if (v == null) return '';
    final String s = v.toString().trim();
    return s == 'null' ? '' : s;
  }

  /// 宽松布尔：`true` / `1` / `yes` → true，`false` / `0` / `no` → false，
  /// 其它（含 null）→ null（= 没记忆，不要瞎猜成 false）。
  static bool? _asBool(Object? v) {
    if (v is bool) return v;
    final String s = _asString(v).toLowerCase();
    if (s == 'true' || s == '1' || s == 'yes') return true;
    if (s == 'false' || s == '0' || s == 'no') return false;
    return null;
  }

  @override
  String toString() =>
      'HostOverride($address legacy=$legacy nav=$nav dpad=$dpad source=$source)';

  @override
  bool operator ==(Object other) =>
      other is HostOverride &&
      other.address == address &&
      other.legacy == legacy &&
      other.nav == nav &&
      other.dpad == dpad &&
      other.source == source;

  @override
  int get hashCode => Object.hash(address, legacy, nav, dpad, source);
}

/// 主机兼容三档滑块的档位映射（纯函数，单测覆盖）。
///
/// 0 = 自动（没有手动记忆：有档案按档案，没档案 Std）
/// 1 = Std 手动
/// 2 = Compat 手动
///
/// 手动档的来历统一记 [HostOverride.kSourceManual]，靠 legacy 值区分 1/2。
int legacyModeIndexOf({required bool legacyHost, required String source}) {
  if (source != HostOverride.kSourceManual) return 0;
  return legacyHost ? 2 : 1;
}

/// 三档滑块档位 → 要写入的（legacy, manual）组合。
///
/// 0（自动）表示「清除手动记忆」，由调用方走 clearOverride，不在这里写值；
/// 返回的组合仅为让档位语义单点可测。
({bool legacy, bool manual}) legacyModeForIndex(int index) {
  switch (index) {
    case 0:
      return (legacy: false, manual: false);
    case 1:
      return (legacy: false, manual: true);
    default:
      return (legacy: true, manual: true);
  }
}

/// 整张设备级记忆表（地址 → [HostOverride]），对应原生 `device_overrides`。
///
/// 是不可变值对象：所有「修改」都返回新实例，避免共享可变 map 被就地改坏。
class HostOverrides {
  final Map<String, HostOverride> _byAddress;

  const HostOverrides._(this._byAddress);

  /// 空表 = 谁都没记忆（首次安装 / 老版本升级上来的正常状态）。
  factory HostOverrides.empty() =>
      HostOverrides._(const <String, HostOverride>{});

  factory HostOverrides.of(Iterable<HostOverride> entries) {
    final Map<String, HostOverride> map = <String, HostOverride>{};
    for (final HostOverride raw in entries) {
      // 先规范化再判空：`'   '` trim 之后就是空地址，必须丢掉，
      // 否则会在表里留一条 operator[] / without 都够不着的幽灵条目。
      final HostOverride e = raw.withCanonicalAddress();
      if (e.address.isEmpty || e.isEmpty) continue;
      map[e.address] = e;
    }
    return HostOverrides._(map);
  }

  /// 解析原生返回的 JSON 文本。
  ///
  /// 任何异常/非法结构都退化成空表：读记忆失败最多是「回到默认值」，
  /// 绝不能让键盘页因为一份坏 JSON 崩掉。
  factory HostOverrides.decode(String raw) {
    final String text = raw.trim();
    if (text.isEmpty) return HostOverrides.empty();
    try {
      final Object? data = jsonDecode(text);
      if (data is! Map) return HostOverrides.empty();
      final Map<String, HostOverride> map = <String, HostOverride>{};
      data.forEach((dynamic k, dynamic v) {
        final HostOverride? entry = HostOverride.fromJson(k.toString(), v);
        if (entry != null) map[entry.address] = entry;
      });
      return HostOverrides._(map);
    } catch (_) {
      return HostOverrides.empty();
    }
  }

  /// 编码回 JSON 文本（空表返回空串，原生侧会当成「没有表」）。
  String encode() {
    if (_byAddress.isEmpty) return '';
    final Map<String, dynamic> out = <String, dynamic>{};
    _byAddress.forEach((String address, HostOverride entry) {
      out[address] = entry.toJson();
    });
    return jsonEncode(out);
  }

  /// 按地址取记忆（地址大小写不敏感）。没记忆返回 null。
  HostOverride? operator [](String address) =>
      _byAddress[HostOverride.canonicalAddress(address)];

  /// 是否记住了这台设备。
  bool contains(String address) =>
      _byAddress.containsKey(HostOverride.canonicalAddress(address));

  /// 写入/覆盖一条记忆。
  HostOverrides withEntry(HostOverride entry) {
    final Map<String, HostOverride> map = Map<String, HostOverride>.from(_byAddress);
    // key 与条目内地址都用规范化值，判空也基于规范化值 —— 与 `without` /
    // `operator[]` 的半边保持一致，否则全空白地址会变成删不掉的幽灵条目。
    final HostOverride e = entry.withCanonicalAddress();
    if (e.address.isEmpty || e.isEmpty) {
      map.remove(e.address);
    } else {
      map[e.address] = e;
    }
    return HostOverrides._(map);
  }

  /// 清除一台设备的记忆（不影响其它设备）。
  HostOverrides without(String address) {
    final Map<String, HostOverride> map = Map<String, HostOverride>.from(_byAddress);
    map.remove(HostOverride.canonicalAddress(address));
    return HostOverrides._(map);
  }

  /// 所有记忆条目（顺序不保证，仅用于展示/诊断）。
  Iterable<HostOverride> get entries => _byAddress.values;

  /// 记住了几台设备。
  int get length => _byAddress.length;

  bool get isEmpty => _byAddress.isEmpty;

  bool get isNotEmpty => _byAddress.isNotEmpty;

  @override
  String toString() => 'HostOverrides($_byAddress)';
}
