#!/usr/bin/env bash
# 一次性的 Flutter + JDK17 + Android SDK 安装脚本（本机，Windows / Git Bash）。
#
# 为什么不用 Android Studio：只需要出 APK，Studio 光下载就 1GB+ 且带 IDE。
# 这里装的是命令行最小集：
#   D:/tools/jdk17          Amazon Corretto 17（Gradle 8.10 上限 21；Adoptium 会 302 到
#                           GitHub release，本机对该域名有限制，故换 Corretto 的 CDN 直链）
#   D:/tools/flutter329     Flutter 3.29.3 stable（Dart 3.7.2，满足 pubspec 的 ^3.7.2）
#   D:/tools/android-sdk    只装 platform-tools / platforms;android-36 / build-tools;36.0.0
#
# 版本锁定：本机另有 D:/tools/flutter = Flutter 3.50.0，**不要用它构建本项目**。
#    pubspec 的 sdk: ^3.7.2 与 3.29.3 配套，3.50 的 Dart 版本会直接编译失败。
#    脚本只认 $DL/flutter_windows_3.29.3-stable.zip，解压到 $TOOLS/flutter329，
#    并在 flutter --version 之后做 3.29 版本守卫，避免「验证用 3.50、构建用 3.29」的错配。
#
# 用法：bash tools/setup_toolchain.sh
# 已存在的目录会跳过；只补缺的组件，可重复执行。

set -uo pipefail

TOOLS=/d/tools
DL=$TOOLS/dl
JDK=$TOOLS/jdk17
FLUTTER=$TOOLS/flutter329
FLUTTER_ZIP=$DL/flutter_windows_3.29.3-stable.zip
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

# ---------------- Flutter 3.29.3 ----------------
if [ ! -x "$FLUTTER/bin/flutter" ]; then
  step "解压 Flutter 3.29.3 到 $FLUTTER（1.8GB，约 3-6 分钟）"
  if [ ! -f "$FLUTTER_ZIP" ]; then
    cat >&2 <<EOF
ERROR: 找不到 Flutter 3.29.3 的安装包：
  $FLUTTER_ZIP
请把官方 Flutter 3.29.3 stable 的 Windows zip 放到 $DL/ 下，
文件名必须严格为 flutter_windows_3.29.3-stable.zip，然后重跑本脚本。
（脚本不自动下载：本机代理/域名策略每会话不同，避免误下成 3.50.0。）
EOF
    exit 1
  fi
  # 不能直接 unzip 到 $TOOLS：官方 zip 的顶层目录叫 flutter/，
  # 会生成 /d/tools/flutter（3.50.0 那套），而 PATH 指向的是 flutter329。
  rm -rf "$TOOLS/_flutter_tmp"
  mkdir -p "$TOOLS/_flutter_tmp"
  unzip -q "$FLUTTER_ZIP" -d "$TOOLS/_flutter_tmp"
  if [ -f "$TOOLS/_flutter_tmp/flutter/bin/flutter" ]; then
    inner="$TOOLS/_flutter_tmp/flutter"
  elif [ -f "$TOOLS/_flutter_tmp/flutter329/bin/flutter" ]; then
    inner="$TOOLS/_flutter_tmp/flutter329"
  else
    found=$(find "$TOOLS/_flutter_tmp" -maxdepth 3 -type f -path '*/bin/flutter' | head -1)
    inner=""
    if [ -n "$found" ]; then
      inner=$(dirname "$(dirname "$found")")
    fi
  fi
  if [ -z "$inner" ] || [ ! -f "$inner/bin/flutter" ]; then
    echo "ERROR: $FLUTTER_ZIP 里找不到 flutter/bin/flutter，zip 可能损坏或版本不符" >&2
    exit 1
  fi
  rm -rf "$FLUTTER"
  mv "$inner" "$FLUTTER" || exit 1
  rm -rf "$TOOLS/_flutter_tmp"
  echo "已安装到 $FLUTTER（顶层目录 flutter/ 已改名）"
else
  step "Flutter 3.29.3 已存在于 $FLUTTER，跳过解压"
fi

export JAVA_HOME="$(cygpath -w "$JDK")"
export PATH="$FLUTTER/bin:$JDK/bin:$PATH"

step "Flutter 首次初始化（下载 Dart SDK / 引擎产物）"
git config --global --add safe.directory "$(cygpath -w "$FLUTTER")" 2>/dev/null
if ! FLUTTER_VERSION="$(flutter --version 2>&1)"; then
  printf '%s\n' "$FLUTTER_VERSION"
  echo "ERROR: flutter --version 执行失败，检查 $FLUTTER/bin/flutter 是否完整" >&2
  exit 1
fi
printf '%s\n' "$FLUTTER_VERSION"

# 版本守卫：必须真的是 3.29.x。守卫放在 flutter --version 之后，
# 用 PATH 里实际被调用的那份 SDK 的输出判定，避免 PATH 指错/目录残留导致错配。
# 只匹配首行 "Flutter 3.29.x"：整段输出里可能顺带出现 3.29 字样（引擎 hash、
# 路径、Dart 版本说明），子串匹配会误放行；首行是 flutter --version 的固定格式。
FLUTTER_FIRST_LINE="$(printf '%s\n' "$FLUTTER_VERSION" | head -1)"
case "$FLUTTER_FIRST_LINE" in
  "Flutter 3.29"*)
    echo "版本守卫通过：$FLUTTER_FIRST_LINE"
    ;;
  *)
    cat >&2 <<EOF
ERROR: PATH 里的 flutter 首行不是 Flutter 3.29.x（实际输出见上，首行：$FLUTTER_FIRST_LINE）。
常见原因：$FLUTTER 目录残留了别的版本，或 PATH 里混进了 /d/tools/flutter（3.50.0）。
处理：删除 $FLUTTER 后重跑本脚本；构建时请用：
  export PATH="/d/tools/flutter329/bin:/d/tools/jdk17/bin:\$PATH"
EOF
    exit 1
    ;;
esac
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

step "写 local.properties（flutter.sdk 指向 $FLUTTER）"
printf 'sdk.dir=%s\nflutter.sdk=%s\n' \
  "$(cygpath -w "$SDK" | sed 's/\\/\\\\/g')" \
  "$(cygpath -w "$FLUTTER" | sed 's/\\/\\\\/g')" > "$(dirname "$0")/../android/local.properties"

step "doctor"
flutter doctor -v || true

cat <<EOF

完成。锁定版本：Flutter 3.29.3 / Dart 3.7.2，SDK 目录 $FLUTTER。
每次开新终端用下面三行：
  export JAVA_HOME=$(cygpath -w "$JDK")
  export ANDROID_HOME=$(cygpath -w "$SDK")
  export PATH="$FLUTTER/bin:\$JAVA_HOME/bin:\$PATH"
注意：本机 /d/tools/flutter 是 3.50.0，构建务必用 $FLUTTER/bin（3.29.3）。
EOF
