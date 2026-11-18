class AppVersion {
  /// 版本号跟 pubspec.yaml 的 `version:` 对齐，发版时两处一起改。
  /// 契约由 test/version_contract_test.dart 守护：只改一边测试立刻红。
  static const String version = '1.30.4+2107';
  static const String shortVersion = '1.30';
  static const String buildName = '';
  static const String revision = 'r11';
  static const String display = '1.30.4';
}
