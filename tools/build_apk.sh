#!/usr/bin/env bash
# 一键出 APK（Windows / Git Bash）。
#
# 跨机器出包：本项目在多台电脑上开发，工具链路径不同。全部支持环境变量覆盖，
# 不传参时用老机器（/d/tools）的默认值，老机器用法不变：
#
#   老机器（D:\tools\{jdk17,flutter329,android-sdk}）:
#     bash tools/build_apk.sh release
#   本机（D:\{jdk-17.0.20.1+1,flutter,Android\Sdk}）:
#     MOVO_JDK=D:/jdk-17.0.20.1+1 MOVO_FLUTTER=/d/flutter/bin \
#     MOVO_SDK=D:/Android/Sdk bash tools/build_apk.sh release
#
# 代理端口每个会话可能不同，所以这里从环境变量取，注入 GRADLE_OPTS 后调用 flutter，
# 不把端口写进 gradle.properties（写死过一次 10808，代理换端口后整个构建卡住）。
#
# 用法：
#   bash tools/build_apk.sh              # release
#   bash tools/build_apk.sh debug        # debug（装机和调试更快）
#   bash tools/build_apk.sh analyze      # 只做静态检查

set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"

# 工具链路径：环境变量优先（MOVO_JDK / MOVO_FLUTTER / MOVO_SDK），缺省老机器。
export JAVA_HOME="${MOVO_JDK:-$(cygpath -w /d/tools/jdk17)}"
export ANDROID_HOME="${MOVO_SDK:-$(cygpath -w /d/tools/android-sdk)}"
export ANDROID_SDK_ROOT="$ANDROID_HOME"
FLUTTER_BIN="${MOVO_FLUTTER:-/d/tools/flutter329/bin}"
export PATH="$FLUTTER_BIN:$JAVA_HOME/bin:$PATH"

# Gradle 只认 JVM 系统属性，不读 http_proxy 环境变量
if [ -n "${https_proxy:-}" ]; then
  hostport=${https_proxy#*://}
  export GRADLE_OPTS="-Dhttp.proxyHost=${hostport%%:*} -Dhttp.proxyPort=${hostport##*:} \
 -Dhttps.proxyHost=${hostport%%:*} -Dhttps.proxyPort=${hostport##*:}"
  echo "gradle proxy -> $hostport"
fi

cd "$ROOT" || exit 1

# 用 flutter.bat 而不是 bash 包装脚本 `flutter`：
# 后者在本机会拉起 wsl.exe（C:\Program Files\WSL\wsl.exe），撞上安全策略
# 的程序黑名单后直接失败——报 "PROGRAM BLOCKED BY SECURITY POLICY"，且
# 该拦截无法从命令行批准或绕过。flutter.bat 走的是同一条工具链，不踩这个坑。
if [ -f "$FLUTTER_BIN/flutter.bat" ]; then
  FLUTTER="$FLUTTER_BIN/flutter.bat"
else
  FLUTTER=flutter
fi

# flutter.bat 内部用 `where` 找 git，而 where.exe 在 System32。某些受限 shell
# 的 PATH 里没有 System32，会误报 "Unable to find git in your PATH"（git 其实是装了的）。
case ":$PATH:" in
  *":/c/Windows/System32:"*) ;;
  *) [ -d /c/Windows/System32 ] && export PATH="/c/Windows/System32:$PATH" ;;
esac

mode=${1:-release}
case "$mode" in
  analyze)
    "$FLUTTER" pub get && "$FLUTTER" analyze
    ;;
  debug|release)
    "$FLUTTER" pub get || exit 1
    "$FLUTTER" build apk --"$mode" --target-platform android-arm64 --android-skip-build-dependency-validation || exit 1
    ls -lh "build/app/outputs/flutter-apk/"*.apk
    ;;
  *)
    echo "usage: build_apk.sh [release|debug|analyze]" >&2
    exit 2
    ;;
esac
