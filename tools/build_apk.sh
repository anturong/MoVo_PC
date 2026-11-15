#!/usr/bin/env bash
# 一键出 APK（本机 Windows / Git Bash）。
#
# 前提：先跑过 tools/setup_toolchain.sh（D:/tools 下有 jdk17 / flutter329 / android-sdk）。
# 代理端口每个会话可能不同，所以这里从环境变量取，注入 GRADLE_OPTS 后调用 flutter，
# 不把端口写进 gradle.properties（写死过一次 10808，代理换端口后整个构建卡住）。
#
# 用法：
#   bash tools/build_apk.sh              # release
#   bash tools/build_apk.sh debug        # debug（装机和调试更快）
#   bash tools/build_apk.sh analyze      # 只做静态检查

set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TOOLS=/d/tools
export JAVA_HOME="$(cygpath -w "$TOOLS/jdk17")"
export ANDROID_HOME="$(cygpath -w "$TOOLS/android-sdk")"
export ANDROID_SDK_ROOT="$ANDROID_HOME"
export PATH="$TOOLS/flutter329/bin:$TOOLS/jdk17/bin:$PATH"

# Gradle 只认 JVM 系统属性，不读 http_proxy 环境变量
if [ -n "${https_proxy:-}" ]; then
  hostport=${https_proxy#*://}
  export GRADLE_OPTS="-Dhttp.proxyHost=${hostport%%:*} -Dhttp.proxyPort=${hostport##*:} \
 -Dhttps.proxyHost=${hostport%%:*} -Dhttps.proxyPort=${hostport##*:}"
  echo "gradle proxy -> $hostport"
fi

cd "$ROOT" || exit 1

mode=${1:-release}
case "$mode" in
  analyze)
    flutter pub get && flutter analyze
    ;;
  debug|release)
    flutter pub get || exit 1
    flutter build apk --"$mode" --target-platform android-arm64 --android-skip-build-dependency-validation || exit 1
    ls -lh "build/app/outputs/flutter-apk/"*.apk
    ;;
  *)
    echo "usage: build_apk.sh [release|debug|analyze]" >&2
    exit 2
    ;;
esac
