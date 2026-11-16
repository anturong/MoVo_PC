# MoVo APK 编译·装机·归档：踩坑全集（2026-11-16 定稿）

> 与 `docs/PC_PACKAGING_PITFALLS.md` 同族：手机端出包的坑一次钉死。
> 配套可复用技能：`~/.workbuddy/skills/movo-apk-build/`（SKILL.md）。

## 一、七个坑（全部真实发生过）

| # | 现象 | 根因 | 正确做法 |
|---|---|---|---|
| 1 | 构建卡死 30 分钟+，日志无输出 | `D:\MoVoSrcBuild` 经历半截同步后 Kotlin 增量编译缓存损坏（SLRUMap/PersistentHashMap 异常） | `android/gradle.properties` 写死 `kotlin.incremental=false`；卡死就清 `build/ .gradle .dart_tool` 重来 |
| 2 | AOT 阶段 exit 255 / impellerc 写失败 | 仓库在中文路径（`D:\RAID_NAS备份\...`） | **只在 ASCII 副本 `D:\MoVoSrcBuild` 构建**；junction 会被 flutter canonicalize 回真实路径，无效 |
| 3 | 源码改了、包里行为没变 | 同步副本失败——`robocopy /MIR` **会静默失败** | 一律 `cp -r`，同步后 `grep -c` 校验关键改动确实进了副本 |
| 4 | `adb install` 报 `failed to stat` | `MSYS_NO_PATHCONV=1` 时斜杠路径风格不匹配 | 传 `D:/...` Windows 风格；adb 的 stat/push 也不支持中文路径，先拷到 ASCII 位置 |
| 5 | 装完 App 功能全无 / 自启动失效 | 覆盖安装后 Android stopped state：广播/Job/闹钟**全投不进**，持久 Job 被注销（平台语义，非 ROM 缺陷） | **打开一次 App 即恢复**（服务自起→注册→自动连回上次主机，实测 3 秒）；已开 ColorOS 自启动时 MY_PACKAGE_REPLACED 可放行 |
| 6 | 覆盖安装报"降级" | versionCode 没 +1 | 每版 `versionName` +0.01、`versionCode` +1；契约测试 `test/version_contract_test.dart` 兜底 |
| 7 | 产物散落 / 用户找不到 | 没归档 | 双份归档：仓库 `build\MoVoPC-<版本>-arm64.apk` + `OneDrive\我编写的常用工具\MoVo\releases\` |

## 二、标准流程（一步不能省）

```bash
# 0. 升版本（两处一起改，契约测试守）
pubspec.yaml: version: X.Y.Z+NNNN       # versionCode 必须 +1
lib/version.dart: version = 'X.Y.Z+NNNN'; display = 'X.Y.Z'

# 1. 同步 ASCII 副本（cp -r！同步后 grep 校验）
cp -r lib/. "D:/MoVoSrcBuild/lib/" && cp -r android/. "D:/MoVoSrcBuild/android/" && cp pubspec.yaml "D:/MoVoSrcBuild/"

# 2. 构建
cd /d/MoVoSrcBuild
MOVO_JDK=D:/jdk-17.0.20.1+1 MOVO_FLUTTER=/d/flutter/bin MOVO_SDK=D:/Android/Sdk bash tools/build_apk.sh release

# 3. 版本校验
"/d/Android/Sdk/build-tools/35.0.0/aapt2.exe" dump badging build/app/outputs/flutter-apk/app-release.apk | grep ^package

# 4. 归档（双份）
cp ...app-release.apk "/d/RAID_NAS备份/x/MoVo-Input/build/MoVoPC-X.Y.Z-arm64.apk"
cp ...app-release.apk "/c/Users/41456/OneDrive/我编写的常用工具/MoVo/releases/MoVoPC-X.Y.Z-arm64.apk"

# 5. 装机（D:/ 风格路径）
export MSYS_NO_PATHCONV=1
adb -s <serial> install -r -g "D:/MoVoSrcBuild/MoVoPC-X.Y.Z-arm64.apk"

# 6. 装后验证
adb shell dumpsys package com.movo.input | grep -E 'versionName|lastUpdateTime'

# 7. 提交 + tag + push
git commit -am "feat(...): ...（versionCode NNNN）" && git tag vX.Y.Z && git push origin main && git push origin vX.Y.Z
```

## 三、真机验证清单（不验证 = 没装）

- [ ] `dumpsys package` 的 versionName/lastUpdateTime = 本次
- [ ] 打开 App 后功能正常（键盘/触控板）
- [ ] 覆盖安装后：打开一次 App 即自动恢复（stopped state 兜底）
- [ ] 涉及蓝牙/HID 的改动：看 `logcat -s MoVoHid`（重启后日志消失 → `adb shell setprop persist.log.tag V`）
- [ ] 涉及桥接：joy.cpl 出现虚拟 X360 + 按键响应

## 四、日志"没眼睛"应急

- ColorOS 重启后会把应用日志级别重置 → `adb shell setprop persist.log.tag V`（persist，重启不丢）
