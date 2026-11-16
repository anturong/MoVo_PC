import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// 液晶面板与发送行为设置。
class LcdSettings {
  /// 点阵圆点大小（逻辑像素，0.4 ~ 1.0）。
  final double dotRadius;

  /// 点阵间距（每个点占用的格子边长，逻辑像素，1.5 ~ 4.0）。
  final double dotSpacing;

  /// 面板文字整体放缩比（0.8 ~ 1.6）。
  final double textScale;

  /// 停止输入后自动发送的延时（毫秒，500 ~ 2500）。
  final int autoSendMs;

  /// 电脑剪贴板自动同步：PC 复制的内容自动推送到手机并写入剪贴板。
  final bool clipboardSync;

  /// 工作模式：false=文字转发（默认），true=麦克风模式（手机当电脑麦克风）。
  final bool micMode;

  /// 调试模式：日志通过 WS 发到 PC。
  /// 原主界面右上角「小虫子」图标已按用户要求收进设置页，用 Switch 开启。
  final bool debugMode;

  /// 手柄走 PC 桥接：开启后手柄页的 Report 4 报文经 WSS 发给 PC，
  /// 由 PC 的 ViGEm 虚拟 Xbox 360 手柄注入（计划 1）；关闭走蓝牙原生。
  final bool padBridge;

  const LcdSettings({
    this.dotRadius = 0.78,
    this.dotSpacing = 2.0,
    this.textScale = 1.0,
    this.autoSendMs = 2000,
    this.clipboardSync = false,
    this.micMode = false,
    this.debugMode = false,
    this.padBridge = false,
  });

  LcdSettings copyWith({
    double? dotRadius,
    double? dotSpacing,
    double? textScale,
    int? autoSendMs,
    bool? clipboardSync,
    bool? micMode,
    bool? debugMode,
    bool? padBridge,
  }) {
    return LcdSettings(
      dotRadius: dotRadius ?? this.dotRadius,
      dotSpacing: dotSpacing ?? this.dotSpacing,
      textScale: textScale ?? this.textScale,
      autoSendMs: autoSendMs ?? this.autoSendMs,
      clipboardSync: clipboardSync ?? this.clipboardSync,
      micMode: micMode ?? this.micMode,
      debugMode: debugMode ?? this.debugMode,
      padBridge: padBridge ?? this.padBridge,
    );
  }

  Map<String, dynamic> toJson() => {
        'dotRadius': dotRadius,
        'dotSpacing': dotSpacing,
        'textScale': textScale,
        'autoSendMs': autoSendMs,
        'clipboardSync': clipboardSync,
        'micMode': micMode,
        'debugMode': debugMode,
        'padBridge': padBridge,
      };

  factory LcdSettings.fromJson(Map<String, dynamic> j) => LcdSettings(
        dotRadius: (j['dotRadius'] as num?)?.toDouble() ?? 0.78,
        dotSpacing: (j['dotSpacing'] as num?)?.toDouble() ?? 2.0,
        textScale: (j['textScale'] as num?)?.toDouble() ?? 1.0,
        autoSendMs: (j['autoSendMs'] as num?)?.toInt() ?? 2000,
        clipboardSync: j['clipboardSync'] as bool? ?? false,
        micMode: j['micMode'] as bool? ?? false,
        debugMode: j['debugMode'] as bool? ?? false,
        padBridge: j['padBridge'] as bool? ?? false,
      );

  static const Map<String, double> limits = {
    'dotRadiusMin': 0.4,
    'dotRadiusMax': 1.0,
    'dotSpacingMin': 1.5,
    'dotSpacingMax': 4.0,
    'textScaleMin': 0.8,
    'textScaleMax': 1.6,
    'autoSendMin': 500,
    'autoSendMax': 2500,
  };
}

class SettingsStorage {
  static const _key = 'lcd_settings';

  Future<LcdSettings> load() async {
    final prefs = await SharedPreferences.getInstance();
    final data = prefs.getString(_key);
    if (data == null || data.isEmpty) return const LcdSettings();
    try {
      return LcdSettings.fromJson(jsonDecode(data) as Map<String, dynamic>);
    } catch (_) {
      return const LcdSettings();
    }
  }

  Future<void> save(LcdSettings s) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, jsonEncode(s.toJson()));
  }
}
