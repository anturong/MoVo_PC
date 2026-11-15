// 版本号单点契约测试（仿 qa_profile_attack_test.dart QA-A 的"文件↔常量对齐"手法）。
//
// 版本号历史上散落在 pubspec.yaml 与 lib/version.dart 两处，靠人肉同步，
// 谁只改一边就会漂移。本测试解析 pubspec.yaml 的顶层 version 行，断言与
// AppVersion.version **逐字一致**，并顺带校验 display 与短版本号的一致性：
// 今后谁只改了 pubspec 或只改了 version.dart，这条测试立刻红。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:movo_input/version.dart';

void main() {
  test('契约：pubspec.yaml version ↔ AppVersion.version 逐字一致', () {
    final String pubspec = File('pubspec.yaml').readAsStringSync();
    // 只匹配顶层的 version: 键（行首无缩进），不会误中注释里的说明文字。
    final RegExpMatch? match = RegExp(
      r'^version:\s*(\S+)\s*$',
      multiLine: true,
    ).firstMatch(pubspec);
    expect(match, isNotNull, reason: 'pubspec.yaml 必须有顶层 version: 行');
    final String pubspecVersion = match!.group(1)!;

    // 格式门禁：major.minor.patch+build，防止有人把版本行改成别的写法。
    expect(pubspecVersion, matches(RegExp(r'^\d+\.\d+\.\d+\+\d+$')),
        reason: 'pubspec.yaml 的 version 必须是 major.minor.patch+build 格式');

    expect(AppVersion.version, pubspecVersion,
        reason: 'AppVersion.version 必须与 pubspec.yaml 的 version 逐字一致，'
            '升版时两处一起改');

    // display 是 + 号前的短版本号，也要跟着对齐。
    final String shortFromPubspec = pubspecVersion.split('+').first;
    expect(AppVersion.display, shortFromPubspec,
        reason: 'AppVersion.display 必须等于 version 的 + 前短版本号');
  });
}
