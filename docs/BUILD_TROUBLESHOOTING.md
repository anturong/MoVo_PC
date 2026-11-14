# 编译踩坑记录（Windows 本机 / 无 Android Studio）

这份文档记录的是**在这台机器上从零把 MoVo_PC 编出 APK** 时实际踩到的每一个坑，
每条都带原始报错和可复用的解法。目标很朴素：换一台机器、换一次会话（代理端口会变），
照这份走能一次过，不用再把时间花在同样的地方。

一键脚本：`tools/setup_toolchain.sh`（装环境）、`tools/build_apk.sh`（出包）、
`tools/fetch_parallel.sh`（大文件下载）。

---

## 0. 最终可用的版本矩阵

| 组件 | 版本 | 为什么是这个 |
|---|---|---|
| Flutter | **3.29.3**（Dart 3.7.2） | 与工程原生配置对齐：Gradle 8.10.2 / AGP 8.7.0 / Kotlin 2.0.21 |
| JDK | **Amazon Corretto 17.0.21** | Gradle 8.10 支持 17–21；Adoptium 会 302 到 GitHub release，本机对该域名有限制 |
| Gradle | 8.10.2（wrapper） | 工程自带 |
| AGP | 8.7.0 | 工程自带 |
| Kotlin | 2.0.21 | 工程自带 |
| Compile SDK | android-36 | `app/build.gradle.kts` 写死 |
| Build Tools | 36.0.0 | 跟 compileSdk 配对 |
| NDK | 27.0.12077973（r27） | `jni` 插件（`record` 的依赖）强制要求 |

安装位置：`D:\tools\{jdk17, flutter329, android-sdk}`。

---

## 坑 1：大文件下载会被截断（最耗时的坑）

**现象**：`gh release download`、Python `urllib` 直连 GitHub release 资产，在 **~2.2–2.4MB**
处停住；`curl` 不加 `--ssl-no-revoke` 直接报 `schannel: CRYPT_E_REVOCATION_OFFLINE`；
单连接稳定在 **300–600KB/s**。

**根因**：本机 HTTPS 全走代理，单连接被限速，且部分 CDN 的 TLS 中途断。

**解法**：`tools/fetch_parallel.sh <url> <out> [段数]`——按 Content-Length 切片，
多连接并发，段内 `curl -r` 续传，任一段断了只补那一段，最后拼接并校验总大小。
实测 8–10 段能把带宽打到 **1.8–2.7MB/s**。

```bash
bash tools/fetch_parallel.sh "https://..." /d/tools/dl/flutter.zip 10
```

**注意**：`services.gradle.org` 会 307 到 GitHub 签名直链，签名 URL 里的 `sig` 有时效；
先 `curl -sSI -L` 取出最后的 `Location`，再把它喂给脚本（脚本内 GET 不带 `-L`）。

---

## 坑 2：Ghost Downloader 任务会自己 pause

**现象**：`ghd add` 后进度能跑到 5%–15%，几分钟后全部变 `paused`；`ls` 看到的文件大小
是**预分配的完整大小**，但 `unzip -t` 报 `cannot find zipfile directory`——文件是空壳。

**解法**：换成 `tools/fetch_parallel.sh`。如果非要用 `ghd`，每次都得 `ghd start <id>` 续，
不适合无人值守（`ghd wait` 遇到 paused 会直接返回 exit 1）。

---

## 坑 3：`sdkmanager` 的代理参数是拆开的

**错误写法**（报 `Error: Valid proxy types are "socks" and "http".`）：

```bash
sdkmanager --proxy="$https_proxy" --licenses
```

**正确写法**：

```bash
sdkmanager --proxy=http --proxy_host=127.0.0.1 --proxy_port=56319 --licenses
```

端口从 `$https_proxy` 里拆。licenses 接受完才能装包，否则 `platforms;android-36` 会被拒。

---

## 坑 4：Flutter 版本必须和工程的 AGP/Gradle 对齐（决定成败的一条）

**报错原文**：

```
Your project's Gradle version (8.10.2) is lower than Flutter's minimum supported version of 9.3.1.
```

Flutter 3.50.0 的模板常量（`packages/flutter_tools/lib/src/android/gradle_utils.dart`）是
**Gradle 9.5.0 / AGP 9.3.1 / Kotlin 2.4.20**，而这个工程是 **8.10.2 / 8.7.0 / 2.0.21**——
正好是 Flutter 3.29 那代的模板。

**别信** `--android-skip-build-dependency-validation`：跳过前置检查后，会立刻炸在
AGP 新 API 上：

```
'com.android.build.api.dsl.ApplicationDefaultConfig com.android.build.api.dsl.ApplicationExtension.getDefaultConfig()'
```

**两个选择**：
- 升 Gradle 9.5 + AGP 9.3.1 + Kotlin 2.4.20（AGP 是新大版本，`kotlinOptions`、`enableJetifier`
  等都要改，插件兼容性未知）→ 风险高；
- **降 Flutter 到 3.29.3**（Dart 3.7.2，满足 `pubspec` 的 `^3.7.2`）→ 工程一行不用改。

本机选的是后者。

**换 Flutter 后要做的三件事**：改 `android/local.properties` 的 `flutter.sdk`、
把 `PATH` 指向新 SDK、重跑 `flutter pub get`（`.dart_tool` 里记的是老 SDK 路径）。

---

## 坑 5：Gradle wrapper 的 zip 是坏的

**报错**：`java.util.zip.ZipException: zip END header not found`（`GradleWrapperMain` 里抛出）。

原因是 wrapper 自己下载 `gradle-8.10.2-all.zip` 时被坑 1 截断。

**解法**：手工下好，塞进 wrapper 缓存的确切目录，wrapper 会自己解压并写 `.ok`：

```
%USERPROFILE%\.gradle\wrapper\dists\gradle-8.10.2-all\<hash>\gradle-8.10.2-all.zip
```

`<hash>` 是已经生成好的那串（本机是 `7iv73wktx1xtkvlq19urqw1wm`）。**不要删 `.ok` 之后的
东西**，只要保证那个 zip 完整（`unzip -t` 通过）即可。

---

## 坑 6：`local.properties` 被转义写坏

用 `printf 'sdk.dir=D:\\\\tools\\\\...'` 写出来会变成
`sdk.dir=D:////tools////android-sdk/nflutter.sdk=...`（`\n` 被当成换行）。

**解法**：用**正斜杠**，Java properties 认：

```properties
sdk.dir=D:/tools/android-sdk
flutter.sdk=D:/tools/flutter329
```

---

## 坑 7：Gradle 不读 `http_proxy` 环境变量

**现象**：`gradle.properties` 里写死过 `systemProp.https.proxyPort=10808`，代理换端口后
构建静默卡死（没有报错，就是不动）。

**解法**：`gradle.properties` 里不写代理；构建脚本从环境注入：

```bash
export GRADLE_OPTS="-Dhttp.proxyHost=$h -Dhttp.proxyPort=$p -Dhttps.proxyHost=$h -Dhttps.proxyPort=$p"
```

Gradle 只认 `systemProp.*` / `-D` 系统属性，不认 `https_proxy` 环境变量。

---

## 坑 8：NDK 缺失，而且目录名必须是版本号

**报错**：

```
Failed to install the following SDK components: ndk;27.0.12077973
java.util.zip.ZipException: Archive is not a ZIP archive
```

谁要的：`jni` 插件（`record` 的依赖）里写着 `ndkVersion flutter.ndkVersion`，
Flutter 3.29 的默认值是 `27.0.12077973`。

**为什么不能直接删 `ndkVersion`**：删掉工程里的声明后，AGP 会改用 Flutter 插件给的默认值，
照样要装——它真的要编原生库，绕不过去。

**解法**：

```bash
bash tools/fetch_parallel.sh \
  "https://dl.google.com/android/repository/android-ndk-r27-windows.zip" \
  /d/tools/dl/android-ndk-r27-windows.zip 8
unzip -q android-ndk-r27-windows.zip -d /d/tools/android-sdk/ndk
cd /d/tools/android-sdk/ndk && mv android-ndk-r27 27.0.12077973
```

两个细节：
- **目录名必须是版本号**（`27.0.12077973`），AGP 按目录名找，`android-ndk-r27` 不认；
- AGP 失败时会在 `ndk/` 下留一个空壳同名目录，要先挪走再放真包，否则它认为已安装但内容为空。

---

## 坑 9：新版 Flutter 会偷偷改工程文件

Flutter 3.50 的 migrator 在 `pub get` 时往 `android/gradle.properties` 里加了：

```properties
android.builtInKotlin=false
android.newDsl=false
```

这两个只有新 AGP 认，回 3.29 后要删掉。同一批迁移还会写 `analysis_options.yaml`
的 `exclude: [build/**, android/**]`（这个无害，可留）。

**判据**：`git status` 里出现你没改过的 `gradle.properties` / `analysis_options.yaml`，
就是被工具动过。

---

## 坑 10：`flutter analyze` 的两类"看着像能用"的错误

改了代码没编译过的时候，这几类错误最容易漏：

1. **静态常量与同名方法冲突**：`static const Color _chip` 和 `Widget _chip(...)` 不能共存
   （`conflicting_static_and_instance`），报错会连累所有 `_chip(...)` 调用点变成
   `invocation_of_non_function_expression`——**看第一个错，别看一片**。
2. **`clamp` 返回 `num`**：`double.clamp()` / `int.clamp()` 的静态类型是 `num`，
   赋给 `double` / `int` 字段必须 `.toDouble()` / `.toInt()`。
3. **`const` 列表里放 `final` 变量**：`const List<X> l = [aFinal, bFinal]` 非法，改 `final`。
4. **可空对象的连续访问**：`final K? k = cond ? ... : null;` 之后 `k!.a` 只在那一处提升，
   后面 `k.b` 仍报错；要么每次 `!`，要么用 `if (k == null) ... else ...` 让流分析提升。

---

## 时间成本（实测，供估算）

| 步骤 | 耗时 |
|---|---|
| 下载 Flutter（1.87GB / 10 段） | ~12 min |
| 下载 JDK（188MB / 6 段） | ~9 min |
| 下载 NDK（781MB / 8 段） | ~11 min |
| 下载 Gradle 发行包（218MB / 8 段） | ~3 min |
| 解压 Flutter（1.12GB 包） | ~7 min |
| 解压 NDK（781MB 包） | ~4 min |
| 首次构建（含 maven 依赖） | 20–35 min |

首次全流程约 **1.5 小时**，其中 90% 是下载；第二次起构建在 3 分钟内。

---

## 复现命令（新机器照着跑）

```bash
# 1) 装环境（脚本内会下三个包；也可以先用 fetch_parallel 下好放进 D:/tools/dl）
bash tools/setup_toolchain.sh

# 2) 出包
bash tools/build_apk.sh release

# 3) 装机 + 直接进键盘页
adb install -r build/app/outputs/flutter-apk/app-release.apk
adb shell am start -n com.movo.input/.MainActivity --es route /bt
```
