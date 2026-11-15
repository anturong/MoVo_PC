import 'dart:async';

import 'package:flutter/services.dart';

/// 软件 B 的原生通道。对应 Android 侧 BluetoothHidController.kt。
/// 不依赖软件 A 的任何 WS / 端口 / 设置。
class BtHidChannel {
  BtHidChannel._();

  static final BtHidChannel instance = BtHidChannel._();

  static const MethodChannel _method = MethodChannel('movo/bt_hid');
  static const EventChannel _events = EventChannel('movo/bt_hid_state');

  Stream<Map<String, dynamic>>? _states;

  /// 状态事件：{state, device, message, caps, num, scroll, legacy}
  /// state: idle | registering | registered | connecting | connected | disconnected | error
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
  Future<bool> setLegacy(bool on) async {
    final dynamic ok =
        await _method.invokeMethod<dynamic>('setLegacy', <String, dynamic>{'on': on});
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
