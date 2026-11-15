# 软件 B：手机当电视的蓝牙键盘

> **键码是怎么拿到的（本次重点）**：见 [ADB_KEYCODE_PROBE.md](ADB_KEYCODE_PROBE.md) ——
> 电视端 adb 只读探析，把 `dumpsys input` / `getevent -i` / `Generic.kl` / Linux
> `hid-input.c` 拼成 HID usage → Linux KEY_* → Android keycode 的完整证据链，
> 并据此推翻了「键码不对」「电视不是 HID 主机」等猜测。实测报告在
> `reports/huawei_KANT-350C.md`，可复用工具是 `tools/tv_hid_probe.py`。

> **状态提示（2026-11-15）**：本文件是按日期记录的**演进笔记**，下面「v1.29 增补 /
> r2 修订」等章节描述的是 2026-11-14 当时状态，其中「Gamepad Report 4 待接」
> 「描述符还没有 Gamepad 集合」「HID 报文待接」等表述**均已过时**。
> 当前状态以文末「2026-11-15 状态更新：四集合 229B / Report 4 已接入 / 键盘主题」一节为准：
> 四集合描述符 229B，Gamepad Report 4 已接入并发出报文。带日期的 144B / 三集合记录保留不改。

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
| `lib/bt/hid_protocol.dart` | 8B 键盘 / 2B Consumer / 4B 鼠标报文组装 |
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
三个顶层集合，用 Report ID 隔离：

| ID | 集合 | 报文 | 内容 |
|---|---|---|---|
| 1 | Keyboard | 8 B | `mod, 0, k1..k6`；LED output 回传 CAPS/NUM |
| 2 | Consumer Control | 2 B | **16 位 usage 数组、小端**（不是位图），Logical Max `0x03FF` |
| 3 | Mouse（Generic Desktop） | 4 B | `buttons, REL_X, REL_Y, wheel`；X/Y 为相对位移 −127..127 |

`0x03FF` 足够装下 `0x0223 / 0x0224`（AC Home / AC Back），不需要改描述符。
**Report 3 是「电视上出现与手指位置对应的光标」的唯一途径**：主机只有收到
Generic Desktop / Mouse 集合、且带 REL_X/REL_Y + BTN_LEFT，才会创建指针设备并绘制光标。
描述符共 144 字节，用本地解析器验过：Report 1 = 64 bit、Report 2 = 16 bit、Report 3 = 32 bit。
子类仍保持 `SUBCLASS1_KEYBOARD` —— 只有主机主动协商 boot protocol 时才只认键盘集合，
Android 侧走 report protocol，三个集合都能用；若某台电视整包拒收，再改 `SUBCLASS1_COMBO` 复验。
触控板有两种模式（面板上「指针 / 方向键」切换）：指针 = Report 3 真鼠标；方向键 = 旧的
滑动步进降级，给不认鼠标集合的主机兜底。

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

## 小米电视 MiTV2-49 实测结论（2026-11-14）

完整报告：`reports/xiaomi_MiTV2-49.md`。设备 `192.168.3.106:5555`，
Android 4.3 / API 18 / MIUI 7.10.17.2728 / 内核 Linux 3.1.10。

- **键码表可直接复用，无需机型专属适配**：`Generic.kl`、`Vendor_2717_Product_32b4.kl`
  （原装 BLE 遥控器）、`Vendor_3697_Product_0001.kl`（红外）三份布局对方向/确认/
  返回/音量的映射与华为 KANT-350C 完全一致；原装遥控器位图同样
  **没有 KEY_SELECT(353)**，确认走 `KEY_ENTER(28)`。
- 用 Linux **v3.1** 主线 `hid-input.c` 逐条核对：`0x041 / 0x042–045 / 0x223 / 0x224 /
  0x0E9 / 0x0EA / 0x0E2 / 0x0CD` 全部有映射，老内核不缺高位 Consumer usage。
- **调试判据要换**：MIUI 4.3 的 `dumpsys bluetooth_manager` 输出 0 行、`dumpsys -l`
  不支持、toolbox 无 `tail`、`Generic.kl` 是旧格式无 `usage` 行，所以
  `tv_hid_probe.py dump` 在这台会产出空壳报告；改看 `getevent -i` 是否新增
  `bus=0005` 设备、`/sys/bus/hid/devices/` 是否新增节点。
- 端到端按键实测未做：手机与电视尚未配对，HID sysfs 只有原装遥控器。

原「适配清单」四条逐项结案：

1. `HidHostService` — 服务在（`service list` 有 `bluetooth_manager`），但 dump 为空；
   由 uhid 节点 `0005:2717:32B4.0001` 证明内核 HID 栈可用。**是否接受第三方
   经典蓝牙 HID 仍未证实**。
2. `mInputDevices 0→2` — 该方法在这台不可用，见上。
3. 厂商 keylayout 改键 — **没有改**，`kNavSchemes` 不用动。
4. 非白名单 vendor 限制 — 待端到端验证；若枚举失败，改 SDP 三行字符串。

## 小米 MiTV2-49 端到端实测（2026-11-14 上午）

这次 HID 通道真的通了：手机 `192.168.3.220:5555` 在电视侧被枚举成
`OPPO Reno10 5G`（`/dev/input/event10`，`bus=0005`），`getevent -l` 逐键抓到的结果：

| 界面动作 | 发出 | 电视端事件 | Android 语义 |
|---|---|---|---|
| 右下角 → | 键盘 `0x4F` | `KEY_RIGHT` (106) | `DPAD_RIGHT` |
| 右下角 ↑ / ↓ / ← | `0x52 / 0x51 / 0x50` | `KEY_UP/DOWN/LEFT` | `DPAD_*` |
| 橙色 Enter（确认） | 键盘 `0x28` | `KEY_ENTER` (28) | `DPAD_CENTER`（TV 上等同确认） |
| 触控板「返回」 | Consumer `0x0224` | `KEY_BACK` (158) | `BACK` |
| 触控板「主页」 | Consumer `0x0223` | `KEY_HOMEPAGE` (172) | `HOME` |
| **Tab 键** | 键盘 `0x2B` | `KEY_TAB` (15) | `AKEYCODE_TAB` (61) |
| 触控板右滑（方向键模式） | 连续 7 次 `0x4F` | 7 组 `KEY_RIGHT` down/up | 焦点逐步右移 |

**结论 1（键码）**：三套导航逻辑的报文在这台电视上**全部有效**，包括此前在华为
被证伪的 Consumer 组 —— `Generic.kl` 里 `key 139 MENU`、`key 15 TAB`、`key 158 BACK`、
`key 172 HOMEPAGE` 都在，Consumer 0x0223/0x0224 经 Linux 3.1.10 的 `hid-input.c`
落到 `KEY_HOMEPAGE` / `KEY_BACK`。**键码表不用改。**

**结论 2（Tab = 焦点遍历；Menu = 菜单键，两者是两回事）**：

Tab 发的是标准键盘 `0x2B` → `KEY_TAB`(15) → `AKEYCODE_TAB`(61)。**这在小米电视 launcher 上
确实能驱动焦点顺序前进**，2026-11-14 桌面截图实测：

| 操作 | 焦点变化 |
|---|---|
| TAB ×1 | 「小城良方」大卡 → 「伟大的长征」卡 |
| TAB ×4（累计） | 跳到底部导航「电影」按钮（**跨区域跳**） |
| DPAD_RIGHT ×1 | 「电影」→「动漫」（**相邻几何移动**） |

即：**Tab 走 View 焦点遍历（focus traversal），DPAD 走方向性焦点搜索**，两种导航模型并存。
早前"Tab 像坏了"的判断有两处偏差：一是当时只按一次、焦点位移不明显；二是当时误判成
"launcher 没语义"。**Tab 有语义，且有效**，只是它按控件顺序跳、不按屏幕几何位置跳。

Menu 是另一个键，对应遥控器上的菜单键语义：`KEYCODE_MENU`(82)，来源 HID 键盘 usage `0x76`
或 Consumer `0x0040`(Menu)。实测在小米 launcher 上会**拉起顶部系统工具条**：搜索 / 模式 /
一键优化 / 米家 / 信号源 / 设置 / 投屏 / 通知 / 用户反馈，焦点自动落在「搜索」。
注意 `0x76` 超出当前描述符的键盘 usage 范围（`0x00–0x65`），走 Consumer `0x0040` 不用改描述符。

**结论 3（为什么没有光标 —— 触控板"不能用"的真因）**：电视自带的输入设备列表里有
`eventserver-Mouse`（`REL_X/REL_Y/REL_WHEEL` + `BTN_LEFT/RIGHT/MIDDLE`）和 `widi_hid device`，
且 `dumpsys input` 里该设备的映射器明确是光标模式：

```
Device 6: eventserver-Mouse
  Sources: 0x00002002
  Cursor Input Mapper:  Mode: pointer   HasAssociatedDisplay: true
  Motion Ranges: X 0..1919 / Y 0..1079
```

说明**框架本身完全支持指针**；但我们的描述符只声明了键盘 + Consumer 两个集合，
主机根本不会创建指针设备，所以滑动只能靠模拟方向键，电视上永远看不到"手指位置对应的光标"。
连上 HID 后电视桌面截图也无任何光标图形。

> **注入验证的边界（2026-11-14）**：用 `sendevent /dev/input/event5` 直接往 `eventserver-Mouse`
> 注入 `REL_X/REL_Y`（±数千像素，分步）和 `BTN_LEFT`(272) 按下/抬起，注入命令退出码 0，
> 但点击前后三张截图的字节数完全一致（1997256），焦点框、画面、前台 Activity 均无变化。
> 结论：**这条系统虚拟设备路径验不出真实 HID 鼠标的行为** —— 手机接入时会新建 `bus=0005`
> 的输入设备，走另一套 idc 配置与 cursor 初始化路径，不能拿 eventserver-Mouse 代跑。
> 「电视是否绘制 HID 鼠标光标」最终只能等新描述符的 APK 实机确认。

**旁证：电视上的「空中飞鼠」是怎么做的（2026-11-14 逆向，详见
[reports/xiaomi_airmouse_reverse.md](reports/xiaomi_airmouse_reverse.md)）**

逆向 `com.xiaomi.mitv.remotecontroller.service` 得到结论：电视上那 1 个
`eventserver-Mouse` 和 4 个 `eventserver-Joystick` **都不是系统自带设备**，而是这个
App 用 `/dev/uinput` 现场伪造的；注入逻辑在 `libEventInjector.so`，靠
`android.permission.INJECT_EVENTS`（系统签名权限）驱动。

对我们的三个含义：

1. **这条路第三方 App 学不了**（`INJECT_EVENTS` + `/dev/uinput` 都拿不到），
   MoVo 走蓝牙 HID 是唯一可行方向 —— 它在系统内部伪造设备，我们从外部呈现设备，
   最终进的是同一条输入管线。
2. **飞鼠方向走的是 Joystick 的 `ABS_X/Y` 与 `ABS_HAT0X/Y`，不是鼠标 REL**。
   若电视不画 HID 鼠标光标，描述符改注册 Gamepad 集合发 HAT 是更稳的备选
   （Android 的 `JoystickInputMapper` 会把 HAT 转成方向，桌面按 DPAD 处理）。
3. 直接往 `eventserver-Mouse` 注入 `sendevent`（REL + BTN_LEFT）**无效**：
   SELinux Permissive、rc=0、无独占，但事件读不回也不生效 —— 该设备由服务侧
   `createMouseDevice` 初始化后才有效，外部写入没用。**要拿真实鼠标行为只能接真实外设。**

因此触控板改为**真指针**（Report 3），方向键降级保留为可切换模式：

- 单指滑动 → 相对位移（`REL_X/REL_Y`，积攒到整数再发，避免碎报文）；
- **压感调速度**：`(pressure - pressureMin) / (pressureMax - pressureMin)` 映射到
  `0.55x – 2.0x`；设备不报压感（`pressureMax - pressureMin < 0.05`）时恒为 1.0x；
- 轻点（位移 < 9 px 且 < 340 ms）→ 左键单击；长按 380 ms → 按住左键拖拽，松手释放；
- 双指滑动 → 滚轮（`wheel`，−4..4 步进）；
- 落点有暖色荧光光斑，松手淡出（本地视觉反馈，不影响报文）。

> **换描述符后必须两端「忘记此设备」重新配对**。HID report descriptor 是配对时经 SDP
> 交换的，主机侧会缓存；只覆盖安装 APK 不重配，电视仍按旧的两集合描述符解析，
> Report 3 直接被丢弃，现象还是"没有光标"。华为那次就踩过同样的坑（配对但 HID 状态 0）。

### 旁证（2026-11-14）：成熟的第三方 App 在 MiTV 上同样失效

拿一个"能用的"闭源蓝牙遥控 App（`com.android.superli.btremote` 1.1.0，飞鼠页
`MouseActivity`）在 MiTV2-49 上做了对照自测：它连上后声明的能力里**没有 `REL_X/Y`、
没有 `BTN_LEFT`**，电视把它归成 `Sources 0x01000711`（键盘+DPAD+手柄+摇杆，
**无 `SOURCE_MOUSE`**）、挂 `Joystick Input Mapper`，桌面**无光标**。

往它的触控板注入 3 次滑动 + 1 次点击（adb `input swipe/tap`，不用人手），电视收到的是
**`KEY_F / KEY_Y / KEY_M / KEY_J` 四个随机字母，全挤在 4 ms 内**，没有一条轴事件。
即它的鼠标/摇杆报文被电视按**键盘报文**解析了 —— 这也解释了用户"这台小米上压感没反应、
华为上有"的观察。

**对我们的意义**：在 MiTV 上**不要指望 Mouse 集合**，第三方成熟 App 已经踩过同一个坑；
真要试，也必须先验证电视有没有截断过长描述符（`apps` 报出的能力位图与源码描述符不一致即截断）。
默认方案仍走**键盘 DPAD + Tab 焦点遍历**，跟手靠提高事件频率，不靠换集合。
详情见 `reports/xiaomi_airmouse_reverse.md` §8。

## 多机型适配策略：不按机型建表，也不靠 keylayout 自动识别

**为什么不能靠 keylayout 自动识别**（三个独立原因）：

1. **手机读不到**。keylayout 在电视侧文件系统，手机是 HID 从设备，蓝牙 HID 通道
   只有中断报表，没有文件访问；要读 `/system/usr/keylayout/*.kl` 必须 adb/root。
   普通用户不开 adb，App 无权限 —— 今天能读是调试通道，不是运行时能力。
2. **只读到半条链路**。完整链路是
   `HID usage →（内核 hid-input.c）→ Linux KEY_* →（keylayout）→ Android keycode → 焦点行为`。
   keylayout 只覆盖第三段；第一段在内核二进制里，文件系统读不到。小米这次正是
   决定 `0x223/0x224` 可用性的 Linux 3.1.10 `hid-input.c` 起了作用，keylayout 里
   一个字都没有，最后靠查主线源码才确认。
3. **keylayout 按输入设备 VID/PID 选，不按电视机型选**。Android 匹配顺序是
   `Vendor_xxxx_Product_yyyy.kl → Generic.kl`，由我们手机上报的 VID/PID 决定。
   今天小米给原装遥控器/红外用两份厂商 kl，手机接进来仍落到 `Generic.kl`。
   真正造成机型差异的是内核版本、蓝牙栈是否接受第三方 HID、框架层焦点逻辑 —— 都不在 kl 里。

**结论**：华为（较新内核）与小米（Android 4.3 / Linux 3.1.10，差近十年）静态链路
完全一致。按机型维护专属键码表是维护地狱且无必要；正确做法是**按能力维度分支**：

- 现有 `kNavSchemes` 三套（遥控器 / Consumer / 纯键盘）已经是对的能力抽象。缺的只是
  **记忆与引导**：`bt_keyboard_screen.dart` 目前硬编码 `NavScheme _nav = kNavRemote`，
  切换不持久化。
- 项目已有 `shared_preferences`；Android 侧 `onConnectionStateChanged(device, state)`
  与 `pairedDevices()` 能拿到电视的 **MAC 与设备名**。最小改动方案：
  `Map<MAC, schemeId>` 存本地，连上自动套用；再叠一层按 MAC OUI / 设备名的
  厂商倾向默认值（厂商数 ≪ 机型数，可维护）。**首次连接不弹向导、不打断用户**，
  档案里没有这台机就按默认 `kNavRemote` 直接可用 —— 三台实测证明默认方案在
  「接受第三方 HID 的主机」上本来就成立。
- **自检向导（方向 → 确认 → 返回 → 音量 → 光标各按一次，问「动了吗」）定位为高级备用功能，
  默认关闭**，入口只放在「设置 > 调试」。它是给"默认方案在这台机上不灵"的极少数用户
  手动打开的排障手段，不是入门流程；不做首次配对强引导，也不做失败弹窗。
- adb 取证降级为**开发者工具**：只在遇到怪机型时用来出报告、补一条兼容记录，
  不进终端用户运行时。

### 适用范围与降级策略（2026-11-14 定稿）

**适用机型**：宿主接受第三方蓝牙 HID 键盘的电视 / 投影 / 盒子。
判定标准只有一条 —— 配对后 `dumpsys input` 里能出现以手机（OPPO Reno10 5G 之类）命名的
输入设备。出现了，就在范围内；没出现，**不在适配范围内，不做兜底、不做降级、不列为缺陷**。

**明确不做的三件事**（避免把宿主策略问题算成我们的 bug）：

| 不做 | 原因 |
|---|---|
| 不支持第三方 HID 的主机适配 | 蓝牙 HID 从设备这条路在宿主侧就被拒，无软件解；换 BLE GATT / uinput 都需要系统权限 |
| 强求「真指针光标」 | 宿主不建鼠标输入设备就没有光标可画（小米 MiTV2-49 已由闭源 App 复现同样失败）。触控板在该机型退化为「滑动 = 方向键」，UI 不宣传光标 |
| 为机型写 if/else 键码表 | 三台跨 Android 4.3–5.1.1 / 三种芯片实测同构，键码是标准件；差异只可能来自描述符缓存或宿主能力 |

**唯一需要用户动手的环节**：换描述符后必须在主机上「忘记此设备」再重配（见上文缓存说明）。
这是协议决定的，不是我们的实现缺陷；App 侧要做的是把版本号编进设备名并给出这句话。


**新设备要不要全测 —— 分级快筛，不必每台都做完整 adb 取证**（还有 1 台投影 + 2 个盒子）：

| 级别 | 做什么 | 何时做 |
|---|---|---|
| L0 快筛 | 装 r1 APK、配对、按方向/确认/返回/音量，界面切三套 scheme 看哪套生效；记 MAC + 名称 + 生效方案 | **每台 5–10 分钟都做**；不需要 adb |
| L1 取证 | 开无线 adb，抓 `getevent -i` / `/proc/version` / `Generic.kl` / HID sysfs | **仅 L0 三套全不动时** |
| L2 加分支 | 确需改键码时，优先加一条 `NavScheme` 数据，不写机型 if/else | 极少数 |

盒子比投影更值得先测：不同厂商裁剪蓝牙 HID 主机栈、可能只认自家 BLE 遥控器，
是差异最大的一类；投影多数与电视同构（若蓝牙只做 A2DP 音频，配对阶段就会暴露）。
**建议先把小米这次端到端跑通，作为 L0 流程样板**，后面三台照着按即可。

## 已知限制

- **本次指针化改动尚未实机验证**：本机没有 Flutter / Dart SDK，也没有 JDK，无法重新打包；
  描述符只做了结构校验（144 字节、三个 Report 长度正确）。要验证「电视上光标跟手」，
  需要用能编译的环境出包后覆盖安装 —— 旧的 1.28.0 r1 仍只注册键盘 + Consumer 两集合。
- 未注册鼠标集合时没有指针，触控板只能走方向键降级；现在 Report 3 已加上，但老包不受影响。
- API 28+ 才支持 `BluetoothHidDevice`；Android 12+ 需要 `BLUETOOTH_CONNECT`，API 28–30 还需要定位权限。
- 键位「后期可能会改」：直接改 `lib/bt/key_layouts.dart` 的数据即可，渲染与报文都不用动。
- 本机编译需 `JAVA_HOME=D:\jdk-17.0.20.1+1`；`gradle.properties` 写死的 10808 代理
  要用 `GRADLE_OPTS=-Dhttps.proxyPort=9283 ...` 覆盖（代理实际端口 9283）。

## v1.29 界面改版：两套 16 列版式 + 音效 + Fn 层（2026-11-14）

**设计来源**：用户给的两份设计稿（`键盘1-带F行版.html` / `键盘2-无F行版.html`）与
Bluke（`github.com/arnav-kr/Bluke`，AGPL-3.0，手机上已装 1.1.0）的键盘页 UI。

### 已落地

| 项 | 实现 |
|---|---|
| 版式 | `key_layouts.dart` 两套：`kLayoutFull`（6 行 × 16 列，Esc + F1–F12 + PrtSc/Scroll/Delete + 右侧 Home/PgUp/PgDn/End）、`kLayoutSlim`（5 行 × 16 列）。**全局单位坐标**（Bluke 模型），列严格对齐、键帽恒正方 |
| 网格 | `u = min(可用宽/列数, 可用高/行数)`，键盘板居中偏上，多出的高度留在下方（无 F 行版不会把键帽拉长） |
| 顶栏 | 横向滚动 chip，顺序与 Bluke 一致：Close / Keyboard Mode / 设备+状态灯 / Reconnect / CAPS·NUM·SCR / 版式 / 音色 / Cafe / 喇叭 |
| 锁指示灯 | 不是纯显示：点 CAPS/NUM/SCR 会真的发 `0x39` / `0x53` / `0x47` |
| 音效 | 关掉系统音效也能响：Android 侧 `KeySoundPlayer.kt` 用正弦+指数包络合成两种点击（`buckling` / `balanced`），写 WAV 到 cacheDir 交给 SoundPool；**不用 Bluke 的音频资源**（其音源来自 kbs.im，混进闭源包有许可风险） |
| Fn 层 | 按 Fn 切层，F1→静音、F2/F3→音量±、F4→上一曲、F5→播放、F6→下一曲、F7/F8→亮度±、F12→休眠；全部 Consumer usage ≤ 0x3FF，现有描述符不用改 |
| M 键 | 原 Win 位换成 MoVo 功能键（深棕键帽），不发报文，只开关触控板 |
| 触控板 | 从底部横条改成**左侧竖排按钮**（点开浮层面板，对齐键盘板顶部），三键条 + 指针/方向键切换保留 |
| 诊断 | 报文与导航逻辑从常驻状态栏收进「长按设备 chip」的对话框，主界面不再有调试噪音 |

### 尚未验证 / 待办

- **本机无 Flutter / JDK / Android SDK，这批改动一行都没编译过**（见下方「已知限制」）。需要能出包的机器跑一次 `flutter analyze` + 装机。
- 音色只有 2 种（Bluke 有 12 种 + Mechvibes 自定义包）；要扩就在 `KeySoundPlayer` 里加合成参数。
- 版式/音色/配色选择**未持久化**（跨次启动会回到默认）。要持久化得给 `shared_preferences` 加三个 key。
- **四种输入模式的产品划分已定**（2026-11-14）：① 电视/投影键盘（当前唯一可用）② 游戏手柄
  ③ 摇杆/飞行手柄 ④ PC 自定义键盘。模式层已抽成 `lib/bt/input_mode.dart`，顶栏 chip 可循环、
  长按出四模式清单，未实现的只提示不切换。
  **硬约束**：四种模式必须共用同一份描述符、一次注册（Report 1 键盘 / 2 Consumer / 3 Mouse /
  4 Gamepad / 5 Joystick），切模式只换报文。因为描述符由主机在配对时缓存，换描述符＝要求用户
  重新配对。集合变多会让描述符变长，而小米这类主机会截断过长描述符 —— 每加一个集合都要逐台回归。
- Bluke 的手柄模式支持 Native / Android / Web 三套映射**实时切换**（不重配），这是我们 ②③ 的
  直接参考：映射表放 Dart 层，切模式只换 usage 表，不碰描述符。
- Bluke 的 `HidDescriptorRevision`（`CURRENT_HID_DESCRIPTOR_REVISION = 5`）印证了描述符版本治理是同类产品的必要动作，我们这边还没做。

## v1.29 增补：游戏手柄界面 + 布局编辑器（2026-11-14）

**这一版（2026-11-14）的范围**：把四种输入模式里的 ①电视键盘 做成真正能出的包；②游戏手柄和
「Edit Layout」的**界面**先落地，报文与持久化留桩。判据写在 `input_mode.dart`：
`uiReady`（进得去、按得动）与 `hidReady`（真的发得出报文）分开，**当时**手柄是
`uiReady=true / hidReady=false`，切过去会明确提示「HID 报文待接」，不做假动作。
（**2026-11-15 更新**：`input_mode.dart` 中 `gamepad.hidReady` 已为 `true`，
Report 4 报文正常发出，不再提示「待接」；见文末状态更新。）

| 文件 | 内容 |
|---|---|
| `lib/bt/gamepad_panel.dart` | 手机上的触控手柄：D-pad 十字（8 向）、ABXY、LT/LB/RB/RT、View/Menu/MoVo、双摇杆（拖动归一化 + 超界截断，松手回中）。位索引照 Bluke 的 UI 位定义（0 A … 18 Touchpad）。（**2026-11-14 当时**：`GamepadState.toReport()` 已按 14 字节写好但无调用方、描述符还没有 Gamepad 集合；**2026-11-15 已接入**：Gamepad Report 4 集合 + `gamepadReport()` 14B 报文出口、19 按钮 + Hat Switch + 5 根 16 位轴、bit18 触摸板按键，见文末状态更新） |
| D-pad 三档输出 | `native / android / web`，即 Bluke 的 Native/Android/Web：同一份描述符下只换 hat 与 Button 12–15 的编码，切换不需重配蓝牙 |
| `lib/bt/layout_editor_screen.dart` | `Edit Layout` 页：16 列网格画布、拖动改位置（松手吸附整格）、选键改宽度（±0.25u）/删除、底部键位调色盘（字母/数字/F 行/导航/媒体）、导出布局 JSON 到剪贴板、恢复默认。**保存只回传、不落盘** |
| `bt_keyboard_screen.dart` | 主体按 `_mode` 切换（`_modeBody`）；模式清单原区分「界面可用 · HID 报文待接」与「下一版」；摇杆模式给占位页 + 一键回键盘。（**2026-11-15 更新**：`input_mode.dart` 里 `gamepad.hidReady=true`，手柄模式报文已正常发出；r2 修订已取消独立 `layout_editor_screen.dart` / 顶栏 `Edit Layout` chip，改由 `GamepadController` 的面板内拖拽编辑） |

### 状态

- 工具链首次装好：`D:/tools/jdk17`（Corretto 17）、`D:/tools/flutter`（3.50.0 / Dart 3.14）、
  `D:/tools/android-sdk`（platform-tools + android-36 + build-tools 36.0.0）。
  一键脚本：`tools/setup_toolchain.sh`、`tools/build_apk.sh`、`tools/fetch_parallel.sh`。
- Gradle 里的 `systemProp.*.proxyPort=10808` 已删（端口失效会让构建静默卡死），改由
  `build_apk.sh` 从环境注入 `GRADLE_OPTS`。
- 待接（**2026-11-14 当时的清单**）：手柄 Report 4 / 摇杆 Report 5 的描述符集合与逐台回归；
  编辑器持久化（`shared_preferences` 三个 key：layout / gamepad / editor）；`Edit Layout` 存下的布局参与实际发送。
  **2026-11-15 进度**：手柄 Report 4 已接入并发出 14B 报文（Native / Android / Web 三档）；
  `GamepadController` 的布局仍只在内存（未持久化），摇杆 Report 5 / Joystick 集合仍未接入
  （见下一节「飞行手柄」的「无报文出口」说明）；逐台真机回归待做。

## v1.29 r2 修订（2026-11-14 下午–夜间）：键位纠错、取消 TV 键盘编辑器、Game/飞行手柄落地

上一节写的 `layout_editor_screen.dart` 与「顶栏加 Edit Layout」**已作废**，以本节为准。

### 1. 键位纠错（依据 `reports/keyboard_matrix_2026-11-14.md`）

- **两个 Esc 的根因**：`kLayoutFull` 的 F 行手写了 `Esc`，第 2 行又调 `_digitRow()`（它本身以 `Esc` 开头），
  加上 `Backspace` 2u → 数字行 17u，`Home` 被挤出面板。改法：`_digitRow({esc, backspace})`，
  带 F 行版传 `esc: false`，整表严格 6 行 × 16u。
- **右列换成 Consumer 真键**：`Home → 桌面(0x0223)`、`PgUp → 语音(0x0221)`、`PgDn → 静音(0x00E2)`、
  `End → 播放(0x00CD)`。理由：键盘 `0x4A` 在 Android ≥5.1 上是 `MOVE_HOME`（只把光标移到行首），
  只有 4.3 的老小米映射成 `HOME`；PgUp/PgDn/End 在 TV 列表控件上没人响应。
- **底行原 `M` 位 → 菜单**（HID `0x65` Application → Linux `KEY_COMPOSE 127` → `KEYCODE_MENU`），橙色。
  触控板入口改由左侧竖条承担。坚果类机型系统不消费 MENU，该键按能力隐藏。
- **仍在的死键（未清理）**：F 行末的 `PrtSc`（`SYSRQ`）与 `Scroll`（`SCROLL_LOCK`），Android 无行为。
- Fn 不上报文（HID 无 Fn usage），只做本地切层；产物是那 9 个 Consumer 键，亮度± 在电视上无效。

### 2. TV 键盘编辑功能取消

删 `lib/bt/layout_editor_screen.dart`、顶栏 `Edit Layout` chip、`_openEditor()`。
TV 键盘不再有网格编辑器；需要改键位就改 `lib/bt/key_layouts.dart` 的数据。

### 3. Game 手柄：按 Bluke 源码 1:1 重做

- 参考实现是**原生 Kotlin + Compose**（`D:/Projects/Bluke` 的 `ui/GamepadView.kt`，2943 行自绘），不是 Flutter。
- 版面照原版三列：左（LT/LB + 摇杆 + L3）、中（VIEW/SHARE/MENU + Guide）、右（RT/RB + 面键菱形 + R3）；
  Xbox Series 与 PlayStation 5 两套键位/符号，十字键默认偏移也照抄（Xbox 右下 / PS 左上）。
- **编辑模式是原版那套**（非网格）：每个控件外包拖拽层（拖动移动 + 双指缩放 0.6–1.8），右下角 22dp 圆手柄；
  顶栏 `Edit Layout` → `✓ Done`，动过布局才出现 `Reset Defaults`。编辑框颜色 = M3 dark primary `#D0BCFF`。
- 状态收在 `GamepadController`（ChangeNotifier）：edit / console / vibration / layouts，顶栏与面板共用一份。
- 顶栏合并成**单行**（原版就是单行）：手柄模式下右组追加 `Mode: Native|Android|Web` / `Reset Defaults` /
  `Edit Layout` / 主机名 / 震动；左组把 Reconnect 收成图标、隐藏 CAPS·NUM·SCR。按键音 chip 保留。
- **震动**：`HapticFeedback.lightImpact()`，按下/十字键换向/L3R3 切换触发；manifest 加 `VIBRATE`。
  实测 logcat 有 `vendor.qti.vibrator: Vibrator on for timeoutMs: 65`。
- 仍缺（**2026-11-14 当时**）：Gamepad 集合（Report 4）与报文出口、布局持久化、Guide 键用 MoVo 自己的图形。
  **2026-11-15 更新**：Report 4 集合与 `gamepadReport()` 14B 报文出口已接入（见文末状态更新）；
  仍缺的只有布局持久化与 Guide 键自绘图形。

### 4. 飞行手柄（Stick Mode）

`lib/bt/flight_stick_panel.dart`：左列微调盘/旋钮/油门，中列遥测 OLED + 解锁·起飞·降落三键 + 四根滑轨
（P/R/RATE/EXPO），右列三段模式拨杆 + 云台竖条 + 右摇杆。三键已从整行收进中列（`_trio`），
不再单独占一行。`_channels` 算 CH1–CH10 PWM，但**无报文出口**（描述符没有 Joystick 集合）。
进入键盘页切 `immersiveSticky`，避免上推油门/滑轨时被系统手势切出 App。

### 5. 触控板

弹出方案改成**铺满整个键盘区**：标题 + 指针/方向键 chip +「× 返回键盘」+ 三键条 + 大触控面。
不再是小浮窗，也不再占底行键位。键盘板用 `Center + FittedBox(contain)` 包裹，修「最后一行被裁」。

---

## 2026-11-15 状态更新：四集合 229B / Report 4 已接入 / 键盘主题

本节是当前状态；上面各带日期章节里「三集合 144B」「Gamepad Report 4 待接」等表述是当时记录，按时间线保留。

### 1. 描述符：四集合 229B

`android/app/src/main/kotlin/com/movo/input/BluetoothHidController.kt` 的四个 `hidBytes(...)`
集合直接拼接（`:222-227`），`:145 enableExtraCollections=true`、`:199 enableGamepadCollection=true`，
`:329` 原样传给 `BluetoothHidDeviceAppSdpSettings`，`:331` 日志打 `descriptor.size`：

| 集合 | Report ID | 字节 | 报文 |
|---|---|---|---|
| Keyboard | 1 | 65 | 8B：修饰键 + 保留 + 6 键码 |
| Consumer | 2 | 25 | 2B：16 位 usage（小端） |
| Mouse | 3 | 54 | 4B：buttons + REL_X + REL_Y + wheel |
| Gamepad | 4 | 85 | 14B（见下） |
| **合计** | | **229** | `65+25+54+85=229`，**不是 230B** |

**已配对的宿主升级后必须删除配对重连**：主机首次配对时缓存 SDP，之后重连不再做 SDP，
旧缓存（111B / 65B / 90B / 144B）会让新增的 Report 4 整个失效。Android 主机看
`bt_config.xml` 的 `HidDescriptor` 字节数，Windows 看 PnP 的 `BTHENUM` 枚举，
证据链见 [`docs/BT_HID_TROUBLESHOOTING.md`](docs/BT_HID_TROUBLESHOOTING.md) 3.1 / 3.2 / 3.2.1 节。

### 2. Gamepad Report 4 已接入（替代上文「待接」）

`input_mode.dart` 里 `gamepad.hidReady = true`；报文编码在 `lib/bt/hid_protocol.dart` 的
`gamepadReport()`，UI 在 `lib/bt/gamepad_panel.dart`：

- **14B 布局**：byte0–2 = 19 个按钮位图（小端，byte2 只用低 3 位）；byte3 低 4 位 = Hat Switch
  （回中 `0x0F`）；byte4–13 = 五根 16 位小端轴 X / Y / Z / Rx / Rz，范围 0..65535、中值 32767。
- **按钮位**：UI 位 0 A / 1 B / 2 X / 3 Y / 4 LB / 5 RB / 6 LT / 7 RT / 8 View / 9 Menu /
  10 L3 / 11 R3 / 16 Guide / 17 Share / **18 Touchpad**（PS5 风格面板已补「触摸板」按键）；
  Web 模式下 D-pad 落到 Button 12–15。
- **三档 D-pad**（顶栏 `Mode:` chip 切换，不需重配蓝牙）：Native = 标准 HID hat；
  Android = 按钮位重排 + 右摇杆走 Z/Rz + Rx 镜像右 X；Web = D-pad 变 Button 12–15 且 hat 恒回中。
- **摇杆**：拖动每帧更新视觉，14B 报文按 16ms 节流并尾部补发保证终态；松手回中、
  按键按下/抬起不受节流。

### 3. 键盘主题 / 外观

`lib/bt/keyboard_theme.dart`（31 个色层 + 8 内置预设 + `shared_preferences` 自定义主题、
选中 id 持久化、非法 id 回落默认）+ `lib/widgets/theme_picker.dart`（横幅式选择卡片、
预设色板编辑器）。入口：键盘页顶栏主题 chip（点击选择 / 长按编辑）与「设置 > 键盘外观」，
两处共用 `KeyboardThemeController` 单例，选完立即生效。

### 4. 键帽「少边」修复与性能

`_buildBoard()` 加 `kBoardEdgeUnits = 0.16`（四周各 0.08u 虚拟边距，键位整体内移半格），
`Stack(clipBehavior: Clip.none)` 让描边/圆角/阴影不被硬裁；真机 707.6×304.6 布局下
右列/底行余量由 1.07px 提升到 4.10px，16u × 7.25u 键位比例与 `kRowGap=0.25` 不变。
`_lastReport` 改 `ValueNotifier` + 100ms 尾部补发节流（局部刷新、报文零延迟）；
`docs/BT_HID_TROUBLESHOOTING.md` 的验收脚本补了 Report 4 端到端一项。

### 5. 仍未完成

摇杆 Report 5 / Joystick 集合（飞行手柄仍无报文出口）、`GamepadController` 布局持久化、
Guide 键自绘图形、手柄逐台真机回归。


## 真机复验 · 2026-11-15 晚（华为 KANT-350C，v1.29.2）

### #6 方向键模式三键退化 ✅ 通过

背景：重新配对后 HID 通道重建（手机侧删配对 → 电视重新配对 → force-stop 重拉 /bt 触发 registerApp）。

电视侧 `getevent -lt /dev/input/event5`（Device 11: OPPO Reno10 5G），手机触控板面板切「方向键」模式后依次点三键：

```
左键 → EV_KEY KEY_ENTER    DOWN/UP   (00070028)  = ok
中键 → EV_KEY KEY_HOMEPAGE DOWN/UP   (c0223)     = 主页
右键 → EV_KEY KEY_BACK     DOWN/UP   (c0224)     = 返回
```

`BTN_MOUSE / BTN_MIDDLE / BTN_RIGHT` 与 `REL_X / REL_Y` **零出现**——方向键模式下三键不夹带鼠标键位，验收通过。
指针模式对照（同坐标）：三键分别发 `BTN_MOUSE / BTN_MIDDLE / BTN_RIGHT`，两模式语义分离清晰。

### #7 冷启动时序 ✅ 核心判据通过

`am force-stop` → `am start --es route /bt`，logcat 单条证据：

```
11-15 19:16:05.874 D MoVoHid : onAppStatusChanged registered=true host=00:1A:7D:DA:71:11
11-15 19:16:05.874 D MoVoHid : applyHostOverride 00:1A:7D:DA:71:11 legacy=false source=auto
```

`applyHostOverride` 由原生 `onAppStatusChanged` 路径触发（`source=auto`），先于任何 Dart 下发。重新配对后 host MAC 变为
`C4:2B:44:04:72:66`，同样走 `source=auto` 恢复。`_maybeApplyProfile` 的 UI 计时未测（无阻塞症状，留待有症状时再测）。

### 新坑（进 PROBE_HOWTO）：重新配对后宿主不自动回连

重装 / force-stop 之后历史经验是电视会自动回连；但**两端删配对重新配对后**，华为这台电视停在状态 0 不主动回连
（手机 `registerApp accepted=true`、电视 `mInputDevices` 状态 0），电视蓝牙 toggle 三次、原装遥控器按键均无效，
最终由用户在电视设置里手动重新配对/切换后恢复（`D4:BA…: 0 → 2`）。已登记 ROADMAP → PROBE_HOWTO 坑清单。

### UX 反馈（用户）：模式开关命中区偏小

触控板「方向键/指针」开关难以点中（用户与 adb 自动化均多次点偏），后续应加大命中区或改成长按面板切换。

## v1.29.3 新增：覆盖安装 / 关机后键盘自恢复（HID 常驻服务 + 巡检）

### 真机实测结论（2026-11-15 晚，OPPO Reno10 5G / ColorOS，电视 KANT-350C）

**「覆盖安装后键盘失灵」的真因不是宿主 SDP 缓存，而是进程没人拉起：**

- 同签名 `adb install -r` 会把 App 进程杀掉，且**系统不会重启它**（`logcat -s MoVoHid`
  在装后 60s 完全为空、`pidof` 为空）；此前「必须去电视删配对重配」的直觉是错的——
  手机主动 connect 就能连上，电视侧根本不需要重配。
- 本 ROM 覆盖安装时**不发 `MY_PACKAGE_REPLACED`**（全量 logcat 无该广播记录；
  只发 `PACKAGE_REMOVED` + `PACKAGE_ADDED`，且 `PACKAGE_ADDED` 只投递给系统/OEM 应用，
  第三方 App 的静态接收器收不到）。我们已把三种广播都声明
  （MY_PACKAGE_REPLACED / BOOT_COMPLETED / PACKAGE_ADDED+PACKAGE_REPLACED `data=package`），
  接收器注册与过滤经 `dumpsys package` 核实无误，但系统这一层不投递。

### 已落地的架构（v1.29.3）

1. `BluetoothHidController` 改为**进程级单例**（`get(context)`）：Activity 与服务共用同一
   注册持有者；Activity `onDestroy` 只 `detach()` 通道，不再注销 HID。
2. `HidKeepAliveService`：前台服务（`connectedDevice` 类型 + 常驻通知「MoVo 键盘运行中」+
   `START_STICKY`），持有注册并在注册成功/掉线后启动 60s 重连窗口（2s/4s/8s/15s/30s，
   connected 即停；单实例守卫，防重复启动）。
3. `PackageReplacedReceiver`（三路广播）+ `MoVoApp`（`Application.onCreate` 兜底）。
4. `HidWatchdogJobService`：`JobScheduler` 15 分钟周期巡检（`setPersisted(true)`）——
   实测 `result=1` 且 `dumpsys jobscheduler` 可见持久任务，首轮巡检真实执行并打出
   `watchdog: 15min 巡检执行 service/registered/connected` 状态行。
5. 设置页开关「开机/更新后自动保持键盘可用」（默认开，原生 prefs 唯一权威）。

### ROM 基线（如实登记，别含糊）

- ColorOS 上**「覆盖安装后 60s 零操作自动恢复」做不到**（广播被系统拦，App 侧无法绕过；
  已在 3 次严格验收中复现：装前 TV `D4:BA=2` → `install -r` → 60s → `D4:BA=0`、
  电视无 OPPO 枚举、手机无进程无日志）。
- ColorOS 当前可达到的最好行为：**更新后首次打开 App 即零点击自动恢复**
  （`MoVoApp.onCreate → 服务 → registerApp accepted=true → connect ok=true`，实测电视
  回 2 且枚举 `OPPO Reno10 5G`）。
- 若用户在系统「自启动管理」给 MoVo 放行，理论上广播/开机路径会生效，需真机复验后
  才能改写本基线——**未验证前不得声称已支持**。

### 真机复验 · 2026-11-16 晨（切换测试：电视 ⇄ PC 双向）

- **电视 → PC**：连接主机列表点一下即发 `connect`；但这台 PC（DFJFUU4）的 Windows 侧配对记录已丢失（孤儿记录），HID 握手永不完成（`ok=true` 但 200 条报文被拒、`onConnectionStateChanged` 不触发）→ Windows 端重新添加配对一次后，点击即连、打字/触控正常。
- **PC → 电视**：点「主卧的智慧屏」秒连，双向闭环。
- **Windows 类宿主行为差异（重要结论）**：不接受设备端发起的 HID 重连——手机 `connect ok=true` 只是蓝牙层接受，需**主机侧回连**（PC 蓝牙开关切换实测有效）。App 侧对策：`noteConnectAttempt` 4s 看门狗识别假成功 → 失败计数 → 「电视没响应？」入口引导。
- **覆盖安装 stopped state（平台语义定稿）**：Android 覆盖安装后 App 处于停止态，广播/Job/闹钟全部投不进（`MY_PACKAGE_REPLACED` 被 ColorOS 拦截 + 持久 Job 被注销均实测）——**零操作自恢复在平台层不可能**。当前最优行为：**用户打开一次 App 即自动恢复**（前台服务自起、注册、自动连回上次主机，实测 3s 内完成）。「重启手机 + 自启动放行」路径待验证。

### 切换测试闭环 · 2026-11-16 06:48（用户实测）

- **电视 ⇄ PC 双向切换（含 TV→PC→TV 双切回程）：用户实测通过，未发现问题。**
- 证据链（同日 logcat + 电视 dumpsys）：两个方向均观测到 `connect <宿主MAC> … ok=true` + `applyHostOverride <MAC> source=auto` + 电视侧 `dumpsys input` OPPO 枚举随切换出现/消失；PC 端 `HID Keyboard Device` 在线 + 记事本打字、触控板用户确认正常。
- 前提条件（一次性，已实测）：Windows 类宿主首次使用需在 PC 侧完成一次配对；宿主端配对记录被清理后（孤儿记录）需重新添加一次。此后进「点一下就切」的正常池子。
- 遗留监控项：PC→TV 回切后电视侧 getevent 打字取证未单独留档（用户确认无问题），下次顺路补一条 getevent 记录即可。

### 补记 · 2026-11-16 06:51（重启后双切 + 日志异常观察）

- 重启手机后用户双切 TV⇄PC：**打字/触控确认正常**（PC 端 `HID Keyboard Device` 在线，App 顶栏绿点 DESKTOP-DFJFUU4）。
- ⚠️ 异常观察：App 进程存活、UI 显示已连接、功能正常，但 `logcat -d -b all -s MoVoHid` **0 行**（重启后全程）。疑似 ColorOS 重启后抑制应用 debug 日志输出（系统层日志正常）。**不影响功能**，下次复现时先用 `adb shell run-as` 或 debug 包核对，暂不排查。

### 补记 · 2026-11-16 07:09（日志修复 + 双切字节级证据 + 1.29.4 前提修正）

- **日志抑制已修复**：`adb shell setprop persist.log.tag V`（persist 属性，重启不丢）。ColorOS 重启后会把应用日志级别重置导致"没眼睛"——交接文档已收录此恢复命令。修复后 122 行日志即刻恢复。
- **双切字节级证据（07:08:59–07:09:08 全链）**：registerApp accepted → 系统挂回电视 → connectRetry #1 connect 电视 ok → 用户随即点 PC（hostHistory 翻转）→ applyHostOverride PC → connect PC ok → **07:09:02 停止重连（已连接）** → sendReport 键码正常流出。快速连点两台设备无时序竞争，hostHistory/override/重连停止全部正确。
- **1.29.4 前提修正**：「Windows 不认设备端 HID 重连」来自脏状态会话（反复切换叠加）；干净会话里 PC 设备端直连成功。被动待连大改**暂缓**，仅保留小项：切换时立即停发旧宿主报文。待周六坚果/小米样本再定是否需要宿主类型分流。

### 补记 · 2026-11-16 07:28（1.29.4：切换停发 + 覆盖安装零操作恢复首次成功）

- **切换停发落地**：`sendReport` 只发给协议栈确认 `STATE_CONNECTED` 的设备；未就绪时拦截 + 限频日志（1s）。切换瞬间的"200 条被拒刷屏"根除，Dart 侧收到 false 只显示「报文未送出」，无副作用。
- **⭐ 覆盖安装后零操作自恢复首次实测成功**：07:24 覆盖安装 1.29.4 → 用户零操作 → 服务自动拉起（ServiceRecord 证据：`tempAllowListReason: MY_PACKAGE_REPLACED, code:PACKAGE_REPLACED`）→ PC 链路 `STATE_CONNECTED`（bluetooth_manager 实证）→ Windows `HID Keyboard Device` 在线 → 用户确认键盘回来了。
- **结论修正（推翻 07:09 前的记录）**：`MY_PACKAGE_REPLACED` 被"拦"不是 ColorOS 一刀切——**用户在 ColorOS 设置里开启「自启动」后广播即放行**。判定链：自启动关 = 拦截（昨天证据）；自启动开 = 放行（今天证据）。
- **1.29.4 被动待连大改维持暂缓**：干净会话双切（含 PC 回程）字节级证据正常（07:09 链），切换停发小项落地后无新异常。周六坚果/小米样本再定宿主分流是否需要。
- **待复验**：重启（非覆盖安装）路径——自启动已放行广播，理论上 BOOT_COMPLETED 也应放行，下次重启顺路验证。
