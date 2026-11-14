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
