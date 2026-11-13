# 软件 B：手机当电视的蓝牙键盘

> **键码是怎么拿到的（本次重点）**：见 [ADB_KEYCODE_PROBE.md](ADB_KEYCODE_PROBE.md) ——
> 电视端 adb 只读探析，把 `dumpsys input` / `getevent -i` / `Generic.kl` / Linux
> `hid-input.c` 拼成 HID usage → Linux KEY_* → Android keycode 的完整证据链，
> 并据此推翻了「键码不对」「电视不是 HID 主机」等猜测。实测报告在
> `reports/huawei_KANT-350C.md`，可复用工具是 `tools/tv_hid_probe.py`。

## 修订 1（1.28.0 r1，2026-11-13 傍晚）：端到端实测后的键码校正

### 先打通了连接
- 手机覆盖安装 1.28.0 / versionCode 2028（`adb install -r -g` 授权），
  重新 `am force-stop` + `am start --es route /bt` → HID 注册成功
  （「已注册，等待主机连接」），电视 `HidHostService.mInputDevices` 里
  手机 MAC 从 **0 变成 2**，页面显示「已连接 · 主卧的智慧屏」。
- 电视枚举出 `Device 6: OPPO Reno10 5G`（bus=0005、/dev/input/event5、
  Classes `0x80000123`、Generic.kl、无厂商 .idc）。
  **HID 通道问题已解决**，此前「全键无反应」是状态 0（通道没建），不是键码。
- 手机开了无线 adb（`adb tcpip 5555` → `192.168.3.220:5555`），跨房间也能抓日志。

### 实测推翻了上一版的键码判断（重要）
- `getevent -l` 抓到**键盘集合报文有效**：
  `MSC_SCAN 0007001e → KEY_1`、`0007001a → KEY_W`。数字字母能用；
  外接键盘 + 输入框焦点会正常唤起百度电视输入法
  （`com.baidu.input_baidutv`），这属于预期行为，不是键码错。
- **Consumer 0x042–0x045（Menu Up/Down/Left/Right）在这台华为电视内核里
  没有产生任何输入事件** → 方向键、弹出式触控板滑动（复用同一组
  `_tapNav`）全部无效。
- 上一版把 `getevent -i` 位图里列有 KEY_UP(103)/KEY_BACK(158)/
  KEY_HOMEPAGE(172)/KEY_SELECT(353) 当成「每个 Consumer usage 都能出事件」，
  是误判：那只是描述符 usage 范围 `0x0000–0x03FF` 声明出来的能力位图，
  不代表内核对每个 usage 都做了事件映射。

### 修订内容
1. 默认「遥控器」方案改回**键盘方向 0x4F–0x52 + 键盘 Enter 0x28 +
   Consumer 返回 0x0224 / 主页 0x0223**（原装遥控器 HDRC-BV1 同款）。
2. 原来的全 Consumer 方案保留为「Consumer」备用逻辑，供小米电视现场切换；
   「纯键盘」逻辑不变。
3. `Esc` 键改发 `navRole: back`（控制器的返回），不再是键盘 ESCAPE；
   只有切到「纯键盘」时才真发 0x29。
4. 字母数字键位与 HID 描述符**一个字节没动**，输入能力保留。
5. 触控板随方向键一起恢复（它调用的就是同一组导航动作）。
6. 主界面右上角第三个「小虫子」（测 bug 时的调试模式图标）换成**蓝牙标志**，
   点击直接进蓝牙键盘页并展开弹出式触控板；调试模式收进
   「设置 > 调试」用 Switch 开启，长按查看日志的入口也移进设置页。
7. 版本：**versionName 保持 1.28.0**，只加修订号 r1
   （pubspec `+14→+15`、versionCode `2028→2029`、APK 名带 rev1）。
   PC 端依旧零改动。

### 现场复验命令
```bash
# 电视侧：确认手机 MAC 状态是 2，并抓按键原始事件
adb -s 192.168.3.61:5555 shell "dumpsys bluetooth_manager | grep -A 6 'Profile: HidHostService'"
adb -s 192.168.3.61:5555 shell "timeout 15 getevent -l -t /dev/input/event5"
# 期望：方向键出现 00070052 → KEY_UP / 00070051 → KEY_DOWN 等键盘 usage 事件
#      （不再是没有任何事件的 Consumer 0x042）
# 手机侧：重新拉起页面（必须 force-stop，initialRoute 只在引擎创建时读）
adb -s 192.168.3.220:5555 shell "am force-stop com.movo.input"
MSYS_NO_PATHCONV=1 adb -s 192.168.3.220:5555 shell "am start -n com.movo.input/.MainActivity --es route /bt"
```

## 定位

MoVo 里其实是**两个软件打包在一起**：

| | 软件 A：MoVo PC | 软件 B：蓝牙键盘 |
|---|---|---|
| 链路 | WiFi / WS → PC 服务 | 经典蓝牙 HID → 电视 |
| 能力 | 语音到 PC、文字、剪贴板、音频示波 | 方向键、确认、返回、输入、音量 |
| 依赖 | PC 端 server.py、端口、IP | 无 PC、无网络、无端口 |

两者唯一交汇点：现有 AppBar 上的「蓝牙切换模式」按钮。软件 B 不 import、不复用软件 A 的任何界面、WS 服务或连接配置。

**第一优先级：保证电视能用。** 能连上、能按方向键/确认/返回，比功能丰富重要。

## 接入

用户自己的「蓝牙切换模式」按钮：

```dart
import 'bt/bt_mode.dart';

onPressed: () => openBtKeyboard(context),
```

`openBtKeyboard()` 强制横屏、进入独立全屏页，退出后恢复竖屏并注销 HID 注册。

另外注册了路由 `/bt`（`lib/main.dart` 的 `routes` 加一行，**不改任何现有界面 Widget**），用于 adb 现场直达，不必等入口按钮做完就能实测：

```bash
# 必须先冷启动：initialRoute 只在 Flutter 引擎创建时读取，singleTop 复用旧 Activity 不生效
adb -s <手机serial> shell am force-stop com.movo.input

# Git Bash 会把独立的 /bt 参数转成 Windows 路径（C:/.../bt），导致路由匹配失败。
# 二选一：整条 shell 命令加引号，或加 MSYS_NO_PATHCONV=1
adb -s <手机serial> shell "am start -n com.movo.input/.MainActivity --es route /bt"
# 或：MSYS_NO_PATHCONV=1 adb -s <手机serial> shell am start -n com.movo.input/.MainActivity --es route /bt
```

**Windows / Git Bash 必看**：`--es route /bt` 里的 `/bt` 若作为独立参数，会被 MSYS 路径转换成
`C:/Users/.../PortableGit/bt`，Flutter 路由表里没有这个键 → 停在首页、不会进蓝牙页、
不会调用 `start()` → **自然也不会弹权限框**。PowerShell / cmd 无此问题。

页面自己负责横屏/恢复（`initState` / `dispose`），所以两条进入方式行为一致。

### 权限：OPPO / ColorOS 不允许 shell 代授

`adb shell pm grant ... android.permission.BLUETOOTH_CONNECT` 会报
`SecurityException: Neither user 2000 nor current process has android.permission.GRANT_RUNTIME_PERMISSIONS`。
**改用安装时授权**，一次到位、不需要任何弹窗：

```bash
adb -s <手机serial> install -r -g D:\MoVoBuild\build\app\outputs\flutter-apk\app-debug.apk
adb -s <手机serial> shell dumpsys package com.movo.input | grep -A5 'runtime permissions:'
# 期望 BLUETOOTH_CONNECT / BLUETOOTH_SCAN 都是 granted=true
```

`-g` 在安装阶段授予全部运行时权限，绕开 ROM 的运行时授权限制。验证过：OPPO Reno10 5G (PHW110) 有效。

## 文件清单

| 文件 | 作用 |
|---|---|
| `lib/bt/hid_codes.dart` | HID 键码、修饰键位、Consumer usage、3 套导航逻辑 |
| `lib/bt/hid_protocol.dart` | 8B 键盘报文 / 2B Consumer 小端报文组装 |
| `lib/bt/hid_channel.dart` | MethodChannel + EventChannel 封装 |
| `lib/bt/key_layouts.dart` | **唯一**一套键位表（弹出式版，数据驱动） |
| `lib/bt/bt_keyboard_screen.dart` | 独立横屏页：键盘 + 底部胶囊 + 浮动触控板 + 自检 |
| `lib/bt/bt_mode.dart` | 入口契约 `openBtKeyboard(context)` |
| `android/.../BluetoothHidController.kt` | BluetoothHidDevice 注册、权限、报文透传、LED |
| `tools/tv_hid_probe.py` | 电视侧 adb 探针：dump / watch / keys（小米电视复用） |
| `reports/huawei_KANT-350C.md` | 华为智慧屏实测原始证据 |
| `tools/bt_hid_probe.py` | Windows 侧 HID 探针（备用，需把遥控器配对到 PC） |

## 键位（弹出式那一版）

Bluke 极简 5 行 15 列，键盘吃满横屏全宽（键距约 8.9 mm），触控板按需弹出浮层。

右下角用户圈出的位置改成倒 T 方向键：

| 原键位 | 现在 | 角色 |
|---|---|---|
| 右 Shift (12.25, y3) | ↑ | up |
| Fn (14, y3) | 返回 | back |
| 右 Win (10.75, y4) | ← | left |
| 右 Alt (12.25, y4) | ↓ | down |
| 右侧留白 (13.75, y4) | → | right |
| 橙色 Enter 大键 | Enter | ok（遥控确认语义） |

左上 Alt/Win/Ctrl/Shift 保留为粘性修饰键，点一下切换、再点取消。

## 描述符与报文

SDP：`name="MoVo Keyboard"`，`description="Bluetooth Keyboard"`，子类 `SUBCLASS1_KEYBOARD`（**不用 combo**）。
只有两个顶层集合，避免电视整包拒收：

| ID | 集合 | 报文 | 内容 |
|---|---|---|---|
| 1 | Keyboard | 8 B | `mod, 0, k1..k6`；LED output 回传 CAPS/NUM |
| 2 | Consumer Control | 2 B | **16 位 usage 数组、小端**（不是位图），Logical Max `0x03FF` |

`0x03FF` 足够装下 `0x0223 / 0x0224`（AC Home / AC Back），不需要改描述符。
没有鼠标集合、没有手柄集合：多数电视不显示鼠标光标，多一个集合就多一份被拒风险。
浮动触控板因此**降级**：滑动 → 方向键，双指 → 上下方向，三键条 → 确认 / 主页 / 返回。

## 导航键逻辑（三套，同一套界面）

顶栏「逻辑」下拉切换。这三套只改报文、不换布局、不重编原生代码。

| 方案 | 上下左右 | 确认 | 返回 / 主页 | 用途 |
|---|---|---|---|---|
| 遥控器（默认） | Consumer `0x0042–0x0045` | `0x0041` → DPAD_CENTER | `0x0224` / `0x0223` | Android TV 标准语义 |
| 兼容 | 键盘 `0x4F–0x52` | 键盘 `0x28` → ENTER | `0x0224` / `0x0223` | 华为实机 1:1 复刻 |
| 键盘 | 键盘 `0x4F–0x52` | 键盘 `0x28` | `0x29` / `0x0223` | 仅 PC / 输入框 |

**为什么不再把「键盘回车无效」归咎于键码**：见下节实测。

## 华为智慧屏 KANT-350C 实测（2026-11-13，adb 只读）

设备：`192.168.3.61:5555`，HUAWEI KANT-350C，`4.2.0.128(C00E505R1P504)`，
Android 10 / SDK 29 / EMUI 12.0.0（带 HarmonyOS 兼容层），蓝牙名「主卧的智慧屏」。
手机：OPPO Reno10 5G `PHW110`，Android 15 / SDK 35，`bluetooth.profile.hid.device.enabled=true`，
同时装着 `dev.arnv.bluke` 与 `com.movo.input`，已与电视配对。

**结论 1：这台电视是经典蓝牙 HID 主机。** 蓝牙栈里有 `Profile: HidHostService`；
`dumpsys input` 里自带遥控器 `HDRC-BV1` 是 `bus=0x0005`（BUS_BLUETOOTH），
vendor `0x7d02`，厂商 keylayout `/vendor/usr/keylayout/Vendor_7d02_Product_0002.kl`。
之前「电视可能不充当 BT HID 主机」的推测对这台机器**不成立**。

**结论 2：Bluke 全键无反应的根因是 HID 通道没建立，不是键码。**

```
Profile: HidHostService
  mInputDevices:
    18:70:**:**:**:1F : 2    ← 自带遥控器，已连接
    D4:BA:**:**:**:92 : 0    ← 手机，已配对但 HID 未连接
```

配对（bond）成功，但 HID profile 没连上，所以**一个键都不会有反应**。
高概率原因仍是 combo 四集合描述符被拒 / 主机缓存旧 SDP / 两个 app 抢 HID 单例。

**结论 3：键码映射逐条查实，默认方案是对的。**
证据 = 本机 `/system/usr/keylayout/Generic.kl` + Linux `drivers/hid/hid-input.c`：

| 发出 | 内核 KEY_* | 本机 Generic.kl → Android |
|---|---|---|
| 键盘 `0x52/0x51/0x50/0x4F` | UP/DOWN/LEFT/RIGHT (103/108/105/106) | `DPAD_UP/DOWN/LEFT/RIGHT` |
| Consumer `0x042/0x043/0x044/0x045` | 同一组 KEY_* | 同上，**两套方向键等价** |
| Consumer `0x041` | KEY_SELECT (353) | `DPAD_CENTER` |
| 键盘 `0x28` | KEY_ENTER (28) | `ENTER`（**不是** DPAD_CENTER） |
| 键盘 `0x29` | KEY_ESC (1) | `ESCAPE`（**不是** BACK） |
| Consumer `0x0224` / `0x0223` | KEY_BACK (158) / KEY_HOMEPAGE (172) | `BACK` / `HOME` |
| Consumer `0x0E9/0x0EA/0x0E2/0x0CD` | VOLUMEUP/VOLUMEDOWN/MUTE/PLAYPAUSE | 对应媒体键 |

`Generic.kl` 里只有两条 usage 直接映射：`0x0c006F → BRIGHTNESS_UP`、`0x0c0070 → BRIGHTNESS_DOWN`，其余走内核标准表。

**结论 4：华为自带遥控器的能力位图（getevent -i）**
`HDRC-BV1` 声明了 `ESC/BACKSPACE/ENTER/HOME/UP/PAGEUP/LEFT/RIGHT/END/DOWN/DELETE/MUTE/VOL±/BACK/HOMEPAGE`，
**没有** `KEY_SELECT(353)`、**没有** `KEY_PLAYPAUSE(164)`。
也就是说它的「确认」用的是键盘 `Enter`（`0x28`），而不是 `0x041`。
所以「兼容」方案按这个实机复刻：方向用键盘箭头、确认用 Enter、返回/主页用 Consumer。
用户说「回车也没用」，正确解释是 HID 没连上；同时 `ENTER` 确实不等于 `DPAD_CENTER`。

**读不到的部分（已确认无害）**：`adb root` 在 user build 不可用；
`/vendor/usr/keylayout/Vendor_7d02_Product_0002.kl` 与 `/sys/bus/hid/devices/*/report_descriptor`
都被 SELinux 拒（`avc: denied { read } ... vendor_keylayout_file`）。
但 `getevent -i` 的 keycode 位图 + `Generic.kl` 已经足够反推，不必提权。

## 现场验证流程（两端都连着 adb）

```
# 1. 电视侧起监听（会打印按键事件 + HID 状态变化）
python tools/tv_hid_probe.py watch 192.168.3.61:5555 120

# 2. 手机装最新 debug APK：-g 顺带授予蓝牙运行时权限，不会有任何弹窗
adb -s 486d21e4 install -r -g D:\MoVoBuild\build\app\outputs\flutter-apk\app-debug.apk

# 3. 冷启动 + 直达蓝牙页（整条命令加引号，避免 /bt 被 Git Bash 转成 Windows 路径）
adb -s 486d21e4 shell am force-stop com.movo.input
adb -s 486d21e4 shell "am start -n com.movo.input/.MainActivity --es route /bt"

# 4. 页面里点「配对/连接」选「主卧的智慧屏」，按右下角方向键、Enter、返回、音量
```

判定顺序：

1. `watch` 里手机 MAC 的状态从 `0` 变 `2` → HID 通道建立；**这是第一优先级**，
   没变就先查「忘记重配 / 停用 Bluke / 描述符被拒」，此时换键码毫无意义。
2. 状态变 2 后 `getevent -l` 应出现 `/dev/input/eventN` 的 `KEY_UP/DPAD` 之类事件；
   页面第二行同时显示 `ID=x  hex bytes`。
3. 有事件但焦点不动 → 切「逻辑」下拉试另外两套，看是 `ENTER` 还是 `DPAD_CENTER` 生效。
4. 三套都不动 → `python tools/tv_hid_probe.py keys <serial> 30`，按电视自带遥控器，
   直接抄它实际产生的 keycode，再反推 usage 1:1 复刻。

## 小米电视适配清单（同一套工具，换 serial 即可）

```
adb connect <小米电视IP>:5555
python tools/tv_hid_probe.py dump <serial> --out reports/xiaomi_<model>.md
python tools/tv_hid_probe.py watch <serial> 120
```

重点看四件事：

1. `Profile: HidHostService` 是否存在（没有就说明这台不支持经典 BT HID，软件 B 无解）。
2. `mInputDevices` 里手机的状态是否从 0 → 2；小米同样可能有 SDP 缓存，先两端忘记重配。
3. `Generic.kl` / `/vendor/usr/keylayout/` 是否改过 DPAD / CENTER / BACK 的映射；
   若厂商 kl 改了，照报告第 4 节重新对照，必要时调整 `hid_codes.dart` 的 `kNavSchemes`。
4. 部分 ROM 对非白名单 vendor 的 HID 设备有限制；若状态始终 0，可试把 SDP 的
   `name/description/provider` 改成更常见的键盘名（改 `BluetoothHidController.kt` 的三行字符串）。

## 已知限制

- 尚未在电视上完成端到端按键实测（APK 与 adb 通道已就绪，需人在电视前按键）。
- 未注册鼠标集合，所以没有指针；触控板是方向键降级版。
- API 28+ 才支持 `BluetoothHidDevice`；Android 12+ 需要 `BLUETOOTH_CONNECT`，API 28–30 还需要定位权限。
- 键位「后期可能会改」：直接改 `lib/bt/key_layouts.dart` 的数据即可，渲染与报文都不用动。
- 本机编译需 `JAVA_HOME=D:\jdk-17.0.20.1+1`；`gradle.properties` 写死的 10808 代理
  要用 `GRADLE_OPTS=-Dhttps.proxyPort=9283 ...` 覆盖（代理实际端口 9283）。
