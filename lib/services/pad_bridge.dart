import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

/// 手柄 → PC 桥接（计划 1）单例。
///
/// 为什么是单例：WSS 通道在 HomeScreen 手里，而手柄报文从 BtKeyboardScreen
/// 发出（跨两级页面）。构造参数逐层穿线要动 openBtKeyboard → BtConnectScreen
/// → BtKeyboardScreen 三层签名；单例一处注册、一处消费，改动面最小。
///
/// 数据流：手柄页 `kReportGamepad` 报文 → [sendReport4] → WSS
/// `{"type":"pad_state","b":[14 字节]}` → PC `virtual_pad.py` → ViGEm 虚拟
/// Xbox 360 手柄。
class PadBridge {
  PadBridge._();
  static final PadBridge I = PadBridge._();

  /// 设置页「手柄走 PC 桥接」开关（HomeScreen 随设置同步）。
  bool enabled = false;

  WebSocketChannel? _channel;

  /// HomeScreen 在连接建立/断开时更新；连接断开时桥接自然失效。
  /// 调试日志：连接生命周期（enable/attach/detach）全量进 logcat（Flutter 标签）。
  void attach(WebSocketChannel? channel) {
    _channel = channel;
    debugPrint('[PadBridge] attach => ${channel == null ? "DETACHED" : "ATTACHED"}'
        ' enabled=$enabled ready=$_ready');
  }

  /// WSS 通道是否在线（顶栏「连接方式」指示用）。
  bool get connected => _channel != null;

  /// 主页注册的"WSS 重连"入口：键盘屏主机位点击时触发（2026-11-16 用户要求：
  /// 点主机位=两条链路都刷新，蓝牙由键盘屏自己处理，WSS 走这里）。
  VoidCallback? onReconnectRequest;


  /// 当前手柄形态（1.30.0-③）：'gamepad' / 'flight'。随 pad_state 一起
  /// 发给 PC——PC 端识别 flight 后把第 5 轴槽映射右扳机、右摇杆 Y 归零。
  /// GamepadController 载入/切换形态时同步到这里。
  String form = 'gamepad';

  bool get _ready => enabled && _channel != null;

  /// 键盘出口（2148）：PC 键盘固定 WSS 后没有蓝牙 HID，按键必须走这条。
  ///
  /// 复用同一条 WSS 通道，发 PC 端 server.py 的 `key` 协议：
  /// `{"type":"key","key":"a","mods":["ctrl"]}` → input_ops.combo_for +
  /// send_combo。**不看 [enabled]**——那个开关是手柄桥接语义，键盘始终可用。
  /// 未 attach 通道时返回 false，调用方据此提示用户连 PC。
  bool sendKey(String key, List<String> mods) {
    final WebSocketChannel? ch = _channel;
    if (ch == null || key.isEmpty) return false;
    try {
      ch.sink.add(jsonEncode(<String, dynamic>{
        'type': 'key',
        'key': key,
        'mods': mods,
      }));
      return true;
    } catch (e) {
      debugPrint('PadBridge sendKey 失败: $e');
      return false;
    }
  }

  /// 鼠标出口（2148）：PC 模式没有蓝牙 HID，触控板/滚轮/按键必须走 WSS。
  ///
  /// PC 端 server.py `mouse` 协议：`{"type":"mouse","dx":float,"dy":float,
  /// "wheel":int,"buttons":int}`（buttons 位 1=左 2=右 4=中）。
  /// 未 attach 通道时返回 false，调用方据此提示用户连 PC。
  bool sendMouse({
    double dx = 0,
    double dy = 0,
    int wheel = 0,
    int buttons = 0,
  }) {
    final WebSocketChannel? ch = _channel;
    if (ch == null) return false;
    try {
      ch.sink.add(jsonEncode(<String, dynamic>{
        'type': 'mouse',
        'dx': dx,
        'dy': dy,
        'wheel': wheel,
        'buttons': buttons,
      }));
      return true;
    } catch (e) {
      debugPrint('PadBridge sendMouse 失败: $e');
      return false;
    }
  }

  /// 手柄面板 Report 4（14 字节）出口。
  /// 未启用/未连接时静默丢弃（返回 false，调用方自行走蓝牙原生路径）。
  bool sendReport4(List<int> bytes) {
    if (!_ready) {
      debugPrint('[PadBridge] send skip: enabled=$enabled channel=${_channel != null}');
      return false;
    }
    try {
      _channel!.sink.add(_encode(bytes));
      return true;
    } catch (e) {
      debugPrint('PadBridge send 失败: $e');
      return false;
    }
  }

  String _encode(List<int> bytes) =>
      '{"type":"pad_state","b":[${bytes.join(',')}],"form":"$form"}';
}
