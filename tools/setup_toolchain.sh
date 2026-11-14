#!/usr/bin/env bash
# 一次性的 Flutter + JDK17 + Android SDK 安装脚本（本机，Windows / Git Bash）。
#
# 为什么不用 Android Studio：只需要出 APK，Studio 光下载就 1GB+ 且带 IDE。
# 这里装的是命令行最小集：
#   D:/tools/jdk17          Amazon Corretto 17（Gradle 8.10 上限 21；Adoptium 会 302 到
#                           GitHub release，本机对该域名有限制，故换 Corretto 的 CDN 直链）
#   D:/tools/flutter        Flutter stable（Dart 3.14，满足 pubspec 的 ^3.7.2）
#   D:/tools/android-sdk    只装 platform-tools / platforms;android-36 / build-tools;36.0.0
#
# 用法：bash tools/setup_toolchain.sh
# 已存在的目录会跳过；只补缺的组件，可重复执行。

set -uo pipefail

TOOLS=/d/tools
DL=$TOOLS/dl
JDK=$TOOLS/jdk17
FLUTTER=$TOOLS/flutter329
SDK=$TOOLS/android-sdk

# 走当前会话代理（Git Bash 里 http_proxy/https_proxy 已由宿主注入）
PROXY_ARGS=()
if [ -n "${https_proxy:-}" ]; then
  PROXY_ARGS=(--proxy "$https_proxy")
  echo "proxy = $https_proxy"
fi

step() { printf '\n\033[1;36m== %s\033[0m\n' "$*"; }

# ---------------- JDK 17 ----------------
if [ ! -x "$JDK/bin/java.exe" ]; then
  step "解压 JDK 17"
  mkdir -p "$JDK"
  rm -rf "$TOOLS/_jdk_tmp"
  mkdir -p "$TOOLS/_jdk_tmp"
  unzip -q "$DL/amazon-corretto-17-windows-x64-jdk.zip" -d "$TOOLS/_jdk_tmp"
  inner=$(find "$TOOLS/_jdk_tmp" -maxdepth 1 -mindepth 1 -type d | head -1)
  cp -r "$inner"/. "$JDK"/
  rm -rf "$TOOLS/_jdk_tmp"
else
  step "JDK 已存在，跳过"
fi
"$JDK/bin/java.exe" -version 2>&1 | head -1

# ---------------- Flutter ----------------
if [ ! -x "$FLUTTER/bin/flutter" ]; then
  step "解压 Flutter（1.8GB，约 3-6 分钟）"
  unzip -q "$DL/flutter_windows_3.50.0-stable.zip" -d "$TOOLS"
else
  step "Flutter 已存在，跳过"
fi

export JAVA_HOME="$(cygpath -w "$JDK")"
export PATH="$FLUTTER/bin:$JDK/bin:$PATH"

step "Flutter 首次初始化（下载 Dart SDK / 引擎产物）"
git config --global --add safe.directory "$(cygpath -w "$FLUTTER")" 2>/dev/null
flutter --version || exit 1
flutter config --no-analytics >/dev/null 2>&1

# ---------------- Android SDK ----------------
if [ ! -x "$SDK/cmdline-tools/latest/bin/sdkmanager.bat" ]; then
  step "安装 cmdline-tools"
  mkdir -p "$SDK/cmdline-tools"
  rm -rf "$SDK/cmdline-tools/latest" "$SDK/cmdline-tools/_tmp"
  mkdir -p "$SDK/cmdline-tools/_tmp"
  unzip -q "$DL/commandlinetools-win.zip" -d "$SDK/cmdline-tools/_tmp"
  mv "$SDK/cmdline-tools/_tmp/cmdline-tools" "$SDK/cmdline-tools/latest"
  rmdir "$SDK/cmdline-tools/_tmp"
else
  step "cmdline-tools 已存在，跳过"
fi

export ANDROID_HOME="$(cygpath -w "$SDK")"
export ANDROID_SDK_ROOT="$ANDROID_HOME"

step "接受 licenses"
yes 2>/dev/null | "$SDK/cmdline-tools/latest/bin/sdkmanager.bat" --licenses "${PROXY_ARGS[@]}" >/dev/null 2>&1

step "安装 platform-tools / android-36 / build-tools 36.0.0"
"$SDK/cmdline-tools/latest/bin/sdkmanager.bat" "${PROXY_ARGS[@]}" \
  "platform-tools" "platforms;android-36" "build-tools;36.0.0"

# 复用已有的 adb（如果 platform-tools 已经在 %LOCALAPPDATA%\Android 下）
OLD_PT="$(cygpath -w "$LOCALAPPDATA/Android/platform-tools" 2>/dev/null || true)"
if [ -n "$OLD_PT" ] && [ -d "$OLD_PT" ] && [ ! -d "$SDK/platform-tools" ]; then
  cp -r "$OLD_PT" "$SDK/platform-tools"
fi

step "写 local.properties"
printf 'sdk.dir=%s\nflutter.sdk=%s\n' \
  "$(cygpath -w "$SDK" | sed 's/\\/\\\\/g')" \
  "$(cygpath -w "$FLUTTER" | sed 's/\\/\\\\/g')" > "$(dirname "$0")/../android/local.properties"

step "doctor"
flutter doctor -v || true

cat <<EOF

完成。每次开新终端用下面三行：
  export JAVA_HOME=$(cygpath -w "$JDK")
  export ANDROID_HOME=$(cygpath -w "$SDK")
  export PATH="$FLUTTER/bin:\$JAVA_HOME/bin:\$PATH"
EOF
