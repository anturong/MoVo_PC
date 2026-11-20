import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'app_log.dart';

/// 运行日志系统安装器（2142）。
///
/// 职责：
/// 1. 把 [AppLog] 的每条日志通过 movo/log 通道镜像到原生落盘文件（10 天滚动）；
/// 2. 捕获 Flutter framework 异常与 Dart zone 未捕获异常，一律入日志；
/// 3. 暴露读取/清除/导出给 Debug 页。
///
/// 全部调用都吞异常——日志系统绝不能让 App 崩，也不能在主线程拖慢功能。
class RuntimeLog {
  static const MethodChannel _ch = MethodChannel('movo/log');
  static bool _installed = false;

  static Future<void> install() async {
    if (_installed) return;
    _installed = true;

    // 1. 落盘 sink：fire-and-forget，不 await（日志不阻塞调用方）。
    AppLog.installDiskSink((level, tag, msg) {
      _ch.invokeMethod<void>('append', <String, dynamic>{
        'level': level,
        'tag': tag,
        'msg': msg,
      }).catchError((_) {});
    });

    // 2. 读取器：Debug 页拉落盘全文。
    AppLog.installDiskReader(({int maxLines = 2000}) async {
      final String? text = await _ch.invokeMethod<String>('read', <String, dynamic>{
        'maxLines': maxLines,
      });
      return text ?? '(无落盘日志)';
    });

    // 3. Flutter framework 异常（build/layout/render 抛错）。
    FlutterError.onError = (FlutterErrorDetails details) {
      AppLog.error('FlutterError', details.exception, details.stack);
      // 保留默认行为：release 下仍交给 framework 决定呈现。
      FlutterError.presentError(details);
    };

    // 4. Dart zone / 平台通道回调里的未捕获异常。
    PlatformDispatcher.instance.onError = (Object error, StackTrace stack) {
      AppLog.error('ZoneError', error, stack);
      return true; // 已处理，不再向上抛。
    };

    AppLog.log('I', 'RuntimeLog', '日志系统已安装（落盘 10 天滚动 + 全局异常捕获）');
  }

  static Future<void> clearDisk() async {
    try {
      await _ch.invokeMethod<void>('clear');
    } catch (_) {}
  }

  static Future<String?> exportPath() async {
    try {
      return await _ch.invokeMethod<String>('exportPath');
    } catch (_) {
      return null;
    }
  }
}
