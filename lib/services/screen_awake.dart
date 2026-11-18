import 'package:flutter/services.dart';

/// 面板/键盘页开着时保持屏幕常亮。
///
/// 背景：用户 2026-11-18 反馈「刚才是自动熄屏断开的」——手机自动熄屏后
/// WSS 连接被系统挂起/半开，回到面板时状态仍是「已连接」但按键全丢。
/// 面板是当遥控器用的，只要它在最前台就不该熄屏。
///
/// 走 Android 的 FLAG_KEEP_SCREEN_ON（不申请 WAKE_LOCK 权限，系统按
/// 「窗口可见」自动放行，退到后台即失效），由 MainActivity 的
/// `movo/screen` 通道实现。测试环境没有该通道，异常一律吞掉。
class ScreenAwake {
  const ScreenAwake._();

  static const MethodChannel _channel = MethodChannel('movo/screen');

  static Future<void> keepOn(bool on) async {
    try {
      await _channel.invokeMethod<void>('keepAwake', <String, dynamic>{'on': on});
    } catch (_) {
      // 桌面/单测环境无原生实现：忽略即可，不影响页面功能。
    }
  }
}
