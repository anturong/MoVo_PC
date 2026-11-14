import 'package:flutter/services.dart';

/// 按键音。
///
/// 音频采样由 Android 侧实时合成（`KeySoundPlayer.kt`：数学合成 → WAV → SoundPool），
/// 不带任何音频资源，也不引入第三方播放库。这里只负责开关、音色与节流。
class KeySound {
  static const MethodChannel _channel = MethodChannel('movo/key_sound');

  /// 是否开启按键音（顶栏喇叭 chip 控制）。
  static bool enabled = true;

  /// 当前音色 id：`buckling` | `balanced`。
  static String pack = 'buckling';

  /// chip 上显示的音色名。
  static const Map<String, String> packNames = <String, String>{
    'buckling': 'Buckling Spring',
    'balanced': 'MX Brown',
  };

  static const List<String> packs = <String>['buckling', 'balanced'];

  static String get packLabel => packNames[pack] ?? pack;

  static DateTime _last = DateTime.fromMillisecondsSinceEpoch(0);

  /// 一次按键：先给触感反馈，再出声。
  ///
  /// 连打时限流到 18ms 一次——既不丢手感，也不会把 MethodChannel 堆满。
  static Future<void> tap() async {
    if (!enabled) return;
    HapticFeedback.selectionClick();
    final DateTime now = DateTime.now();
    if (now.difference(_last) < const Duration(milliseconds: 18)) return;
    _last = now;
    try {
      await _channel.invokeMethod<void>('play', <String, Object>{
        'pack': pack,
        'down': true,
      });
    } on MissingPluginException {
      SystemSound.play(SystemSoundType.click);
    } on PlatformException {
      SystemSound.play(SystemSoundType.click);
    }
  }
}
