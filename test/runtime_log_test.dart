// 运行日志契约测试（2142）：
// - AppLog 默认纯内存（单测无 MethodChannel，不能因落盘改动崩掉现有测试）；
// - 安装 sink 后每条 add/log 都镜像到 sink，且 sink 抛异常时主流程不受影响；
// - error() 带异常对象与堆栈首行；readDisk 未安装 reader 时回退内存日志。
import 'package:flutter_test/flutter_test.dart';

import 'package:movo_input/services/app_log.dart';

void main() {
  setUp(() {
    AppLog.clear();
    AppLog.uninstallDiskSink();
  });

  tearDown(() {
    AppLog.clear();
    AppLog.uninstallDiskSink();
  });

  test('默认无 sink：add 只写内存，行为与旧版一致', () {
    AppLog.add('hello');
    expect(AppLog.text, contains('hello'));
    expect(AppLog.text, contains('I/Dart hello'));
  });

  test('安装 sink 后：add 镜像一条，级别与标签正确', () {
    final records = <List<String>>[];
    AppLog.installDiskSink((level, tag, msg) => records.add([level, tag, msg]));

    AppLog.add('plain');
    AppLog.log('W', 'Zip', 'fallback used');

    expect(records, hasLength(2));
    expect(records[0], ['I', 'Dart', 'plain']);
    expect(records[1], ['W', 'Zip', 'fallback used']);
    expect(AppLog.text, contains('W/Zip fallback used'));
  });

  test('sink 抛异常时 add 不抛（日志绝不拖垮主流程）', () {
    AppLog.installDiskSink((_, __, ___) => throw StateError('disk fail'));
    expect(() => AppLog.add('still ok'), returnsNormally);
    expect(AppLog.text, contains('still ok'));
  });

  test('error() 记录异常类型与堆栈', () {
    final records = <List<String>>[];
    AppLog.installDiskSink((level, tag, msg) => records.add([level, tag, msg]));
    AppLog.error('Zone', StateError('boom'), StackTrace.fromString('#0 main\n#1 f'));

    expect(records, hasLength(1));
    expect(records[0][0], 'E');
    expect(records[0][1], 'Zone');
    expect(records[0][2], contains('boom'));
    expect(records[0][2], contains('#0 main'));
  });

  test('readDisk 未安装 reader 时回退内存日志', () async {
    AppLog.add('mem only');
    expect(await AppLog.readDisk(), contains('mem only'));
  });
}
