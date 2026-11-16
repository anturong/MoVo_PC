# 打包复现指南（Android APK + Windows 安装包）

> ⚠️ **本文的基准产物与工具链是 2026-11-13（v1.28.0 r1）的历史快照，不是当前出包方式。**
> 当前（**v1.29.3 / 2038**）出包有两种方式：
> 1. `bash tools/build_apk.sh release`——工具链路径**环境变量优先**：
>    本机（2026-11-15 起）传 `MOVO_JDK=D:/jdk-17.0.20.1+1 MOVO_FLUTTER=/d/flutter/bin MOVO_SDK=D:/Android/Sdk`；
>    不传时保持老机器默认 `/d/tools/*`。Flutter **3.29.2**（本机 `D:\flutter`）/ JDK `D:\jdk-17.0.20.1+1` / Android SDK `D:\Android\Sdk`。
> 2. 中文路径仓库会打挂 gen_snapshot/impellerc（AOT 阶段 exit 255），**出包必须用 ASCII 工作副本**
>    （现行做法：robocopy 仓库到 `D:\MoVoSrcBuild` 后在副本里构建），再回传 `build\MoVoPC-<版本>-arm64.apk`。
> `versionCode` 由 `pubspec.yaml`（当前 `1.29.3+2038`）直接给出，
> **不再需要 `--build-number=2028+修订号`**。release 用正式签名（见下「〇、正式签名 keystore 管理规程」）。
> Git Bash 的 `flutter` 包装脚本会拉起被禁的 `wsl.exe`，别直接敲 `flutter build apk`。详见
> [`HANDOFF_2026-11-15.md`](HANDOFF_2026-11-15.md) 第五、九、十节。
> 以下正文保留为「当时如何从零复现」的完整记录，勿按其中的版本号 / 路径操作。

> 目标：在一台干净的 Windows 10/11 上，从本仓库复现出与下面基准产物**功能、版本、结构一致**的包。
> **先说边界**：SHA256 无法逐位复现（debug 签名 + zip/PyInstaller 内嵌时间戳），验收请按第五节口径，不要对哈希。

---

## 〇、正式签名 keystore 管理规程（2026-11-15 起，v1.29.3 生效）

> **丢 keystore = 所有已装设备无法覆盖升级**（签名不一致只能卸载重装、应用数据全丢）。
> 本节是唯一权威来源，改流程先改这里。

- **keystore 本体**：`D:\Android\keystore\movo-release.jks`，alias `movo`，RSA 2048 / 10000 天，
  生成参数 `keytool -genkeypair -v -keystore movo-release.jks -alias movo -keyalg RSA -keysize 2048
  -validity 10000 -dname "CN=MoVo, OU=MoVo_PC, O=MoVo, C=CN"`。
- **仓库接入**：`android/key.properties`（storeFile/storePassword/keyAlias/keyPassword）——
  **该文件与任何 .jks 一律不进 git**（`android/.gitignore` 已忽略，提交前确认）。
- **密码**：记录在 OneDrive 备份目录的 `密码说明.txt`，**由用户保管**，不写进仓库、不进聊天记录之外的任何渠道。
- **备份（唯一灾备点，随 OneDrive 同步）**：
  `C:\Users\41456\OneDrive\我编写的常用工具\MoVo\keystore\` 内放
  `movo-release.jks` + `key.properties` 副本 + `密码说明.txt`。换电脑/重装系统先确认这份还在。
- **备份二（异地第三备份，2026-11-16 用户决策）**：私有仓库内 `keystore.rar`——
  **rar 已加密**，密钥与密码分离（仓库泄漏也拿不到签名身份，密码只在用户手里）。
  仓库仍应保持 private；rar 内文件与备份一一致。
- **构建行为**：`android/app/build.gradle.kts` 读 key.properties 配 release 签名；
  文件缺失时回落 debug 签名并打警告（构建不挂，但产物**严禁发布**）。
- **历史教训**：旧 debug keystore 随旧开发机环境丢失且从未备份，导致 1.29.2 → 1.29.3
  只能卸载重装。此后**这个 keystore 就是唯一正式签名，绝对不能再丢**。
> 本文只写「从零到出包」；每个坑的来龙去脉在 [`pc/BUILD_NOTES.md`](pc/BUILD_NOTES.md) 和 [`BT_KEYBOARD_NOTES.md`](BT_KEYBOARD_NOTES.md)。

---

## 一、基准产物（2026-11-13 本机实测）

| 产物 | 位置 | 大小 | 版本 | SHA256（仅参考） |
|---|---|---|---|---|
| Android APK | `build/app/outputs/flutter-apk/app-release.apk`（发布名 `MoVoPC-1.28-arm64-rev1.apk`） | 56,474,107 B（53.9 MB） | `versionName 1.28.0` / `versionCode 2029` | `97b859d4…ebbf` |
| Windows 安装包 | `pc/installer/MoVoPC-Setup-1.27.0.exe` | 201,860,580 B（192.5 MB） | `FileVersion 1.27.0.0` | `024831f5…86fc` |

### APK 体积构成（用来判断有没有漏东西）

| 部分 | 大小 | 说明 |
|---|---|---|
| `assets/flutter_assets/assets/fonts/` | 27.9 MB | 江城圆体 400W（13.7）+ 500W（14.2），另有 FusionPixel-12px，**三个 ttf 都已被 git 跟踪** |
| `lib/arm64-v8a/` | 20.4 MB | `libflutter.so` 10.5 + `libapp.so` 5.1 + `libbarhopper_v3.so` 4.7 |
| `lib/x86` / `x86_64` / `armeabi-v7a` | 14.7 MB | **只有 ML Kit 的 `libbarhopper_v3.so`**，没有 `libflutter.so` / `libapp.so` |
| `classes*.dex` | 2.3 MB | |
| 其余 | 1.3 MB | ML Kit 条码 `.tflite` 模型、`CupertinoIcons.ttf` 等 |

> 看到 x86 / armeabi 的 `.so` **不要以为命令写错了**：Flutter 的 `--target-platform android-arm64` 只作用于 Flutter 引擎和 Dart AOT，第三方 AAR（这里是小程序扫码用的 ML Kit 条码）会把自己四个架构的 so 全带进来。这也是 APK 从早期 39 MB 涨到 53.9 MB 的主因之一（另一个是新增字体）。

---

## 二、工具链版本（必须对齐）

| 组件 | 版本 | 本机路径 / 说明 |
|---|---|---|
| Flutter | **3.29.2**（stable） | `D:\flutter`，不在 PATH，要写全 `flutter.bat` |
| Dart | 3.7.2 | 随 Flutter |
| JDK | **Temurin 17.0.20.1+1** | `D:\jdk-17.0.20.1+1`，必须设 `JAVA_HOME` |
| Gradle | 8.10.2（wrapper 锁定） | `android/gradle/wrapper/gradle-wrapper.properties` |
| AGP | 8.7.0 | `android/settings.gradle.kts` |
| Kotlin | 2.0.21 | 同上 |
| compileSdk / targetSdk / minSdk | **36 / 35 / 26** | `android/app/build.gradle.kts` |
| NDK | 26.3.11579264 | 同上，Flutter 构建会校验 |
| Android build-tools | 35.0.0（`aapt` 用它） | `D:\Android\Sdk\build-tools\35.0.0` |
| Python | **3.10.11** | `%LOCALAPPDATA%\Programs\Python\Python310\python.exe`；**不要用系统里其它 3.13**（无依赖，见 BUILD_NOTES 第一节） |
| PyInstaller | 6.20.0 | 装在上面的 3.10 里 |
| Inno Setup | 6.7.x | `%LOCALAPPDATA%\Programs\Inno Setup 6\ISCC.exe` |

### PC 端 Python 依赖（`requirements.txt` 不全，按下面补）

`pc/requirements.txt` 只有 6 个包（aiohttp / cryptography / keyboard / pillow / qrcode / pystray），实际还依赖降噪与 Qt，**必须补齐**：

| 包 | 版本 |
|---|---|
| torch | 2.12.0+cpu（CPU 版） |
| torchaudio | 2.11.0+cpu |
| DeepFilterNet / DeepFilterLib | 0.5.6 |
| PySide6_Essentials | 6.8.3 |
| loguru | 0.7.3 |
| numpy | 1.26.4 |
| soundfile | 0.13.1 |
| aiohttp | 3.13.5 |
| cryptography | 48.0.0 |
| websocket-client | 1.9.0 |
| pystray | 0.19.5 |
| keyboard | 0.13.5 |
| pillow / qrcode | 12.2.0 / 8.0 |

```powershell
$PY = "$env:LOCALAPPDATA\Programs\Python\Python310\python.exe"
cd pc
& $PY -m pip install -r requirements.txt
& $PY -m pip install torch==2.12.0+cpu torchaudio==2.11.0+cpu --index-url https://download.pytorch.org/whl/cpu
& $PY -m pip install loguru==0.7.3 numpy==1.26.4 soundfile==0.13.1 DeepFilterNet==0.5.6 PySide6_Essentials==6.8.3 pyinstaller==6.20.0
```

---

## 三、手机端 APK

### 0. 先跑环境自检

```bash
python tools/check_build_env.py
```

按第二节的版本表逐项检查 Python / `JAVA_HOME` / Flutter / Android SDK / Inno Setup / 字体 / Gradle 代理 / 已有产物，
有 `FAIL` 先解决。换机器最容易挂的是「Gradle 代理」那一项。

### 1. 取代码

```bash
git clone ssh://git@ssh.github.com:443/anturong/MoVo_PC.git
cd MoVo_PC
git checkout adc7e6f     # 或 tag v1.28.0 之后的最新 main
```

### 2. 先处理代理（换机器最容易翻车的一步）

`android/gradle.properties` 末尾写死了本机的 `127.0.0.1:10808`：

```properties
systemProp.http.proxyHost=127.0.0.1
systemProp.http.proxyPort=10808
systemProp.https.proxyHost=127.0.0.1
systemProp.https.proxyPort=10808
```

- 新机器**没有代理** → 把这 4 行删掉；
- 有代理但端口不同（本机实际是 **9283**）→ 改成实际端口，或用
  `GRADLE_OPTS="-Dhttps.proxyHost=127.0.0.1 -Dhttps.proxyPort=9283"` 覆盖。
- 首次构建需能访问 `pub.dev`、`maven.google.com`、`services.gradle.org`（下载 Gradle 发行包）。

### 3. 版本号规则（别踩 versionCode 坑）

- `pubspec.yaml` 的 `version: 1.28.0+15`：Flutter 会把 `+15` 当成 **versionCode = 15**，不是我们要的值。
- 本项目约定：**`versionCode = 2028 + 修订号`**（首版 2028、r1 = 2029）。所以必须显式传 `--build-number`。
- `lib/version.dart` 的 `version / display / revision` 只给人看，不参与构建，但发布时要同步改。
- 修订版**不要升 versionName**（用户明确要求：只加修订号）。

### 4. 构建

```bash
export JAVA_HOME="D:/jdk-17.0.20.1+1"

"D:/flutter/bin/flutter.bat" pub get
"D:/flutter/bin/flutter.bat" analyze                 # 期望：0 issues
"D:/flutter/bin/flutter.bat" build apk --release --target-platform android-arm64 --build-number=2029
```

产物：`build/app/outputs/flutter-apk/app-release.apk`

> 为什么不用 `--split-per-abi`：本项目只发 arm64 一个包，用 `--target-platform android-arm64` 即可；
> `--split-per-abi` 会产出 3 个 APK、命名不同，发布脚本对不上。

### 5. 验收

```bash
AAPT="D:/Android/Sdk/build-tools/35.0.0/aapt.exe"
"$AAPT" dump badging build/app/outputs/flutter-apk/app-release.apk | grep -E "^package:|native-code"
```

期望输出包含：

```
package: name='com.movo.input' versionCode='2029' versionName='1.28.0' ... compileSdkVersion='36'
native-code: 'arm64-v8a' 'armeabi-v7a' 'x86' 'x86_64'
```

再核对大小：**53–56 MB**。低于 50 MB 通常说明字体没打进去；**高于 60 MB 说明这次没带 `--target-platform android-arm64`**
（全 ABI 会到 66 MB 左右）。`app-release.apk` 是个会被反复覆盖的文件名，发布前一定要用 `aapt` 再确认一次版本与 ABI。

### 6. 装到手机（ColorOS 必须带 `-g`）

```bash
ADB="D:/Android/Sdk/platform-tools/adb.exe"
MSYS_NO_PATHCONV=1 "$ADB" -s <serial> install -r -g build/app/outputs/flutter-apk/app-release.apk
"$ADB" -s <serial> shell "am force-stop com.movo.input"
MSYS_NO_PATHCONV=1 "$ADB" -s <serial> shell "am start -n com.movo.input/.MainActivity --es route /bt"
```

- 必须 `force-stop` 再起：`initialRoute` 只在 Flutter 引擎创建时读，`singleTop` 复用旧 Activity 不生效。
- `-g` 一次性授予运行时权限；ColorOS 拒绝 `adb shell pm grant`（见 `ADB_KEYCODE_PROBE.md`）。
- Git Bash 会把独立的 `/bt` 当路径改写 → 整条命令加引号或 `MSYS_NO_PATHCONV=1`。

---

## 四、Windows 安装包

### 1. 取代码

用仓库里的 `pc/` 目录。**不要用 `D:\PCBuild`**——那是 1.26.0 的旧构建目录（`app.py` 与仓库差 938 行）。

```bash
cd MoVo_PC/pc
```

### 2. 语法检查（省一次 3 分钟构建）

```bash
"$PY" -m py_compile server.py app.py cert.py
```

### 3. 主程序（PyInstaller）

必须清掉宿主注入的 Tcl/Tk 变量，否则 `hook-tkinter` 误判、主 exe 启动即 `No module named 'tkinter'`：

```bash
env -u TCL_LIBRARY -u TK_LIBRARY -u _PYI_APPLICATION_HOME_DIR -u TCL_ROOT \
  "$PY" -m PyInstaller "MoVo PC.spec" --noconfirm
```

产出 `dist/MoVo PC/`。**打包前别删 `dist/`**（会被权限/沙箱拦），先把旧目录 `mv` 成带时间戳的名字。

### 4. 剪贴板窗口（单独单文件，Qt 不能进主程序）

```bash
"$PY" -m PyInstaller "ClipWindow.spec" --noconfirm
cp "dist/MoVo 剪贴板.exe" "dist/MoVo PC/"
```

主程序绝不 import PySide6（否则 isolate 子进程 import torch 崩 `0xC0000409`），托盘按路径拉起这个独立 exe。

### 5. 生成安装包（Inno Setup）

```bash
"C:/Users/<you>/AppData/Local/Programs/Inno Setup 6/ISCC.exe" installer.iss
```

- 产物：`pc/installer/MoVoPC-Setup-1.27.0.exe`
- **不要加 `/Q`**：`ISCC /Q installer.iss` 会报 "more than one script filename"。
- `installer.iss` 必须存成 **UTF-8 with BOM**，否则中文文案乱码。
- 载荷目录默认 `dist\MoVo PC`，可用 `/DPayloadDir=...` 指向新目录，避免动旧 dist。
- 输出目录被上一次的 Setup 占用会失败 → 先关掉正在运行的安装程序，或换 `OutputDir`。

### 6. 验收

```powershell
(Get-Item "pc\installer\MoVoPC-Setup-1.27.0.exe").VersionInfo | Select FileVersion, ProductVersion
# 期望 1.27.0.0 / 1.27.0.0；大小 190–195 MB
```

---

## 五、可复现边界（为什么哈希对不上）

| 因素 | 影响 | 处理 |
|---|---|---|
| APK 用 **debug 签名** | `android/app/build.gradle.kts` 里 `signingConfig = signingConfigs.getByName("debug")`；签名块含随机/时间信息 | 哈希必然不同；功能一致即可。要上架必须换正式 keystore |
| zip 时间戳 | APK 内每个 entry 带构建时间 | 同上 |
| PyInstaller 时间戳 | exe/`_internal` 内嵌打包时间 | 同上 |
| 字体 | 缺 ttf → APK 掉到 ~26 MB 且界面字体回退 | 三个 ttf 已入库，clone 即有 |
| 代理 | `gradle.properties` 写死 10808 | 按第三节第 2 步改 |
| Python 版本 | 用 3.13 打包会缺依赖 / 行为不同 | 必须 3.10.11 |

**验收口径（按顺序）**：版本号正确 → 大小在区间内 → `aapt badging` 的 ABI/compileSdk 正确 → 装机后 `/bt` 页面能注册 HID 并连上电视 → PC 安装包装完能起服务、托盘与剪贴板正常。

---

## 六、故障速查（症状 → 处理）

| 症状 | 根因 | 处理 |
|---|---|---|
| `INSTALL_FAILED_VERSION_DOWNGRADE` | 新包 versionCode 小于已装 | 加 `--build-number`，按 `2028+修订号` 递增 |
| 安装后无蓝牙页面/按键无反应，页面显示「未注册」 | HID 注册被旧进程占用 | `am force-stop` 后重拉；重装 APK 后必须重连一次 |
| Kotlin 编译报 `NoSuchMethodError: registerApp` | compileSdk 36 只有 5 参数签名，API 28–32 只有 4 参数 | 已用反射兜底（`BluetoothHidController.kt`），别删 |
| Gradle 报 `unknown property 'android'` | `~/.gradle/caches/jars-9` 脚本缓存残缺 | 整个 `jars-9` 改名（别删）让 Gradle 重建 |
| 主 exe 启动 `No module named 'tkinter'` | 宿主 `TCL_LIBRARY` 等变量污染 | 用第 3 步的 `env -u ...` |
| Gradle 下载超时 / 代理拒绝 | 写死 10808，实际端口不同 | 改 `gradle.properties` 或 `GRADLE_OPTS` 覆盖 |
| `ISCC /Q` 报 "more than one script filename" | 该版本 ISCC 不认 `/Q` | 直接 `ISCC installer.iss` |
| 安装向导中文乱码 | iss 不是 UTF-8 BOM | 另存为 UTF-8 with BOM |
| APK 只有 26 MB、界面字体不对 | 字体没进包 | 确认 `assets/fonts/*.ttf` 存在且 `pubspec.yaml` 的 `fonts:` 段完整 |

更细的 PC 打包/部署坑见 [`pc/BUILD_NOTES.md`](pc/BUILD_NOTES.md)；HID 与电视适配见 [`BT_KEYBOARD_NOTES.md`](BT_KEYBOARD_NOTES.md)、[`ADB_KEYCODE_PROBE.md`](ADB_KEYCODE_PROBE.md)。
