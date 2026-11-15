import 'dart:async';

import 'package:flutter/services.dart';

import 'host_override.dart';

/// 软件 B 的原生通道。对应 Android 侧 BluetoothHidController.kt。
/// 不依赖软件 A 的任何 WS / 端口 / 设置。
class BtHidChannel {
  BtHidChannel._();

  static final BtHidChannel instance = BtHidChannel._();

  static const MethodChannel _method = MethodChannel('movo/bt_hid');
  static const EventChannel _events = EventChannel('movo/bt_hid_state');

  Stream<Map<String, dynamic>>? _states;

  /// 状态事件：{state, device, address, message, caps, num, scroll, legacy,
  /// legacySource}
  /// state: idle | registering | registered | connecting | connected | error
  ///        （以 BluetoothHidController.kt 实际赋值为准；原生**不会**发
  ///        `disconnected`，断开是回到 `registered`）
  /// device: 当前主机蓝牙名（未连接时为空串）
  /// address: 当前主机蓝牙地址（未连接时为空串），设备级配置记忆以它为主键
  /// legacySource: manual（用户手动改过）/ auto（档案匹配或默认值）
  Stream<Map<String, dynamic>> get states {
    Stream<Map<String, dynamic>>? s = _states;
    if (s == null) {
      s = _events.receiveBroadcastStream().map<Map<String, dynamic>>(
            (dynamic e) => Map<String, dynamic>.from(e as Map),
          );
      _states = s;
    }
    return s;
  }

  /// 请求权限 + 绑定 HID Device profile + registerApp。
  Future<String> start() async {
    final dynamic r = await _method.invokeMethod<dynamic>('start');
    return r?.toString() ?? 'started';
  }

  /// unregisterApp + 释放 profile proxy，退出软件 B 时必须调用。
  Future<void> stop() async {
    await _method.invokeMethod<void>('stop');
  }

  Future<bool> sendReport(int reportId, List<int> bytes) async {
    final dynamic ok = await _method.invokeMethod<dynamic>('sendReport', <String, dynamic>{
      'id': reportId,
      'bytes': bytes,
    });
    return ok == true;
  }

  /// 旧主机兼容开关：把键盘报文改写成旧电视能认的 2 字节形式。
  /// 详见 BluetoothHidController.legacyHost 的注释。
  ///
  /// 语义（B1/B2 起）：**按当前已连接主机的蓝牙地址**记进设备级记忆表，
  /// 换一台设备互不影响。原生侧在连上新主机时会自己按地址查表恢复，
  /// 所以冷启动 / 后台重连也不会串味。
  ///
  /// [source] 只有两种：[HostOverride.kSourceManual]（用户在顶栏手动切的，
  /// 优先级高于机型档案）和 [HostOverride.kSourceAuto]（档案自动套用的）。
  /// 档案下发必须用 auto，否则会在记忆表里把档案值伪装成「用户手动设置」，
  /// 之后清除手动设置就恢复不到档案值了。
  Future<bool> setLegacy(
    bool on, {
    String source = HostOverride.kSourceManual,
  }) async {
    final dynamic ok = await _method.invokeMethod<dynamic>(
      'setLegacy',
      <String, dynamic>{'on': on, 'source': source},
    );
    return ok == true;
  }

  /// 读取整张设备级记忆表（地址 → 兼容/nav/dpad/来源）。
  /// 原生返回 JSON 文本，这里解析成强类型；读失败退化成空表（= 都没记忆）。
  Future<HostOverrides> getOverrides() async {
    final dynamic r = await _method.invokeMethod<dynamic>('getOverrides');
    return HostOverrides.decode(r?.toString() ?? '');
  }

  /// 清除某台主机的手动设置（恢复自动匹配）。
  ///
  /// 原生侧动作：删掉该地址的条目；若它正好是当前主机，同时把内存里的
  /// legacy 复位成 Std（安全默认）并 emit 一次状态。返回是否真的删掉了条目。
  Future<bool> clearOverride(String address) async {
    final dynamic ok = await _method.invokeMethod<dynamic>(
      'clearOverride',
      <String, dynamic>{'address': address},
    );
    return ok == true;
  }

  /// 写设备级记忆的单个字段。[field] 取 `legacy` / `nav` / `dpad`，
  /// [value] 统一走字符串（legacy 用 `'true'` / `'false'`）。
  /// 来源固定记成 manual —— 能走到这里的都是用户在界面上的显式选择。
  Future<bool> setOverrideField(
    String address,
    String field,
    String value,
  ) async {
    final dynamic ok = await _method.invokeMethod<dynamic>(
      'setOverrideField',
      <String, dynamic>{
        'address': address,
        'field': field,
        'value': value,
      },
    );
    return ok == true;
  }

  /// 已配对的蓝牙设备（用于「连到哪台」与自检）。
  Future<List<Map<String, String>>> pairedDevices() async {
    final dynamic r = await _method.invokeMethod<dynamic>('pairedDevices');
    if (r is! List) return <Map<String, String>>[];
    return r
        .whereType<Map>()
        .map((Map e) => <String, String>{
              'name': e['name']?.toString() ?? '未知设备',
              'address': e['address']?.toString() ?? '',
            })
        .toList();
  }

  /// 主动连到一台已配对的主机。
  Future<bool> connect(String address) async {
    final dynamic ok = await _method.invokeMethod<dynamic>(
      'connect',
      <String, dynamic>{'address': address},
    );
    return ok == true;
  }

  /// 上次成功连上的主机地址（原生 Side 存 SharedPreferences）。
  Future<String> lastHost() async {
    final dynamic r = await _method.invokeMethod<dynamic>('lastHost');
    return r?.toString() ?? '';
  }

  /// 连接历史，最近连成功的在队首（原生 Side 存 SharedPreferences）。
  Future<List<String>> hostHistory() async {
    final dynamic r = await _method.invokeMethod<dynamic>('hostHistory');
    if (r is! List) return <String>[];
    return r.map((dynamic e) => e.toString()).where((String s) => s.isNotEmpty).toList();
  }

  Future<void> disconnect() async {
    await _method.invokeMethod<void>('disconnect');
  }

  /// 打开系统蓝牙设置，供「忘记设备后重新配对」引导使用。
  Future<void> openBluetoothSettings() async {
    await _method.invokeMethod<void>('openBluetoothSettings');
  }
}
