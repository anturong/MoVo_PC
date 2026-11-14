# 小米电视 2（MiTV2-49）蓝牙 HID 键盘码适配报告

- 采集时间：2026-11-14 07:01–07:10（北京时间）
- 设备 serial：`192.168.3.106:5555`（无线 adb）
- 采集方式：电视侧 adb 只读，无 root、无抓包；Linux 3.1 主线 `hid-input.c` 源码逐条核对
- 结论摘要：**静态键码链路与华为 KANT-350C 完全一致，现有 `kNavSchemes` 三套导航逻辑可直接复用，无需改键码表。** 端到端按键实测尚未做（手机与电视当前未配对，见第 7 节）。

---

## 1. 设备与系统

| 项 | 值 |
|---|---|
| model / manufacturer | `MiTV2-49` / `Xiaomi`（product `entrapment`） |
| Android | **4.3 / API 18** |
| MIUI 版本 | `7.10.17.2728` |
| 内核 | `Linux 3.1.10 (jenkins@qh-dk-box-build00) gcc 4.7 #1 SMP PREEMPT Tue Oct 17 15:38:35 CST 2017` |
| shell | `uid=2000(shell)`，groups 含 `input / net_bt_admin / net_bt / inet`，`context=u:r:adbd:s0` |
| 蓝牙开关 | `settings get global bluetooth_on` = `1` |

**这是本次适配最大的变量**：Android 4.3 + Linux 3.1.10，比华为那台老得多。所以第 5 节特意用内核源码逐条核对了 Consumer 映射是否齐全。

---

## 2. 蓝牙 HID 主机能力

| 检查 | 结果 |
|---|---|
| `service list \| grep -i blue` | `39  bluetooth_manager: [android.bluetooth.IBluetoothManager]` ✅ 服务在 |
| `dumpsys bluetooth_manager` | **输出 0 行**（MIUI 4.3 的该服务不实现 dump） |
| `dumpsys input` / `getevent -i` | 有 `bus=0005` 蓝牙 HID 设备，正常枚举 |
| `/sys/bus/hid/devices/` | `0005:2717:32B4.0001 -> ../../../devices/virtual/misc/uhid/0005:2717:32B4.0001` |
| `settings global bluetooth_on` | `1` |
| `/data/misc/bluedroid/bt_config.xml` | `Permission denied`（SELinux，符合预期） |

**判据要换**：华为那套 `dumpsys bluetooth_manager | grep -A8 'Profile: HidHostService'` 看 `mInputDevices` 状态 `0→2` 的方法，在这台电视上**完全不可用**（服务 dump 为空，且 Android 4.3 的 `dumpsys` 不支持 `-l`）。替代判据：

1. `getevent -i` 是否多出一个 `bus=0005` 的键盘设备；
2. `/sys/bus/hid/devices/` 是否多出一个 HID 节点；
3. `dumpsys input` 是否多出一条带 `KeyLayoutFile:` 的设备记录。

目前 HID sysfs 里**只有原装 BLE 遥控器**（走 `uhid`），说明内核 HID 栈可用，但**是否接受第三方经典蓝牙 HID 键盘尚未证实** —— 这是端到端验证的第一道关。

---

## 3. 已枚举的输入设备（`getevent -i`，共 10 个）

| event | bus | 名称 | KeyLayoutFile（`dumpsys input`） |
|---|---|---|---|
| event9 / 8 / 7 / 6 | 0003 | `eventserver-Joystick` ×4 | `Generic.kl` |
| event5 | 0000 | `eventserver-Mouse` | — |
| event4 | **0005** | `MiSensor:0`（2717:32b4） | — |
| event3 | **0005** | **小米语音触控遥控器**（2717:32b4，MAC `08:eb:29:5b:88:64`） | **`Vendor_2717_Product_32b4.kl`** |
| event2 | 0018 | `XIAOMI Smart TV IR Receiver` | **`Vendor_3697_Product_0001.kl`** |
| event1 | 0006 | `widi_hid device` | — |
| event0 | 0019 | `mstr_apm` | `Generic.kl` |

原装蓝牙遥控器（event3）的 KEY 位图里包含：`0001`(ESC/1)、`001c`(ENTER/28)、`0066`(HOME/102)、`0067`(UP/103)、`0069`(LEFT/105)、`006a`(RIGHT/106)、`006c`(DOWN/108)、`0071/0072/0073`(MUTE/VOL-/VOL+，113/114/115)、`008b`(MENU/139)、`009e`(BACK/158)。

> **位图里没有 `0161`（KEY_SELECT / 353）** —— 和华为 KANT-350C 一样，这台电视的确认键走 `KEY_ENTER(28)`，不产生 `DPAD_CENTER`。

---

## 4. 键布局文件（厂商有没有改键？）

`/system/usr/keylayout/` 共 18 个文件，**没有** `/vendor/usr/keylayout/`。

**① `Generic.kl`（422 行，旧格式）** —— `grep -c usage` = **0**，Android 4.3 还不支持 `key usage 0x...` 新语法，全是 `key <十进制 Linux keycode> <Android keycode>`：

```
key 1     ESCAPE          key 102   HOME          key 127   MENU
key 14    DEL             key 103   DPAD_UP       key 139   MENU
key 28    ENTER           key 105   DPAD_LEFT     key 158   BACK
key 104   PAGE_UP         key 106   DPAD_RIGHT    key 164   MEDIA_PLAY_PAUSE
key 108   DPAD_DOWN       key 113   VOLUME_MUTE   key 172   HOME
key 114   VOLUME_DOWN     key 115   VOLUME_UP     key 353   DPAD_CENTER
```

**② `Vendor_2717_Product_32b4.kl`（原装 BLE 遥控器，2023-10-22 更新）** 全文只有 16 条：

```
key 158 BACK     key 127 MENU    key 108 DPAD_DOWN  key 103 DPAD_UP
key 102 HOME     key 105 DPAD_LEFT   key 106 DPAD_RIGHT
key 115 VOLUME_UP  key 114 VOLUME_DOWN  key 28 ENTER
key 116 POWER    key 104 PAGE_UP  key 109 PAGE_DOWN
key 68 F10       key 87 F11      key 67 F9
```

**③ `Vendor_3697_Product_0001.kl`（红外接收器）**：`103/108/105/106 → DPAD_*`、`28 → ENTER`、`158 → BACK`。

> **三份布局对方向键 / 确认 / 返回 / 音量的映射完全一致，厂商没有改键。** 华为那份对照表可以原样搬过来。

**手机接入时会用哪份？** 手机作为独立 HID 键盘上报的 VID/PID 不会是 `2717:32b4`，因此按 Android 规则回落到 `Generic.kl` —— 也就是上表 ①，标准映射。

---

## 5. 完整对照表（源码级实证）

内核这一环节没有靠推测：直接取 Linux **v3.1** `drivers/hid/hid-input.c`（31,734 字节）逐条 grep 核对 `hid_keyboard[256]` 与 `HID_UP_CONSUMER` 分支。结果：MoVo 用到的 usage **在 3.1 内核里全都有映射**，与较新内核无差异。

| 手机发的 HID usage | 内核（v3.1 `hid-input.c`） | Linux KEY | 电视 `Generic.kl` → Android | 小米 |
|---|---|---|---|---|
| 键盘 `0x52` UpArrow | `hid_keyboard[0x52]=103` | KEY_UP / 103 | `DPAD_UP` | ✅ |
| 键盘 `0x51` DownArrow | `hid_keyboard[0x51]=108` | KEY_DOWN / 108 | `DPAD_DOWN` | ✅ |
| 键盘 `0x50` LeftArrow | `hid_keyboard[0x50]=105` | KEY_LEFT / 105 | `DPAD_LEFT` | ✅ |
| 键盘 `0x4F` RightArrow | `hid_keyboard[0x4F]=106` | KEY_RIGHT / 106 | `DPAD_RIGHT` | ✅ |
| 键盘 `0x28` Enter | `hid_keyboard[0x28]=28` | KEY_ENTER / 28 | **`ENTER`**（非 DPAD_CENTER） | ✅ |
| 键盘 `0x29` Esc | `hid_keyboard[0x29]=1` | KEY_ESC / 1 | **`ESCAPE`**（不是 BACK） | ✅ |
| 键盘 `0x2A` Backspace | `hid_keyboard[0x2A]=14` | KEY_BACKSPACE / 14 | `DEL` | ✅ |
| Consumer `0x042` MenuUp | `case 0x042: KEY_UP` | KEY_UP / 103 | `DPAD_UP` | ✅ |
| Consumer `0x043` MenuDown | `case 0x043: KEY_DOWN` | KEY_DOWN / 108 | `DPAD_DOWN` | ✅ |
| Consumer `0x044` MenuLeft | `case 0x044: KEY_LEFT` | KEY_LEFT / 105 | `DPAD_LEFT` | ✅ |
| Consumer `0x045` MenuRight | `case 0x045: KEY_RIGHT` | KEY_RIGHT / 106 | `DPAD_RIGHT` | ✅ |
| Consumer `0x041` MenuPick | `case 0x041: KEY_SELECT` | KEY_SELECT / 353 | `DPAD_CENTER` | ✅（Generic.kl 有 353） |
| Consumer `0x040` Menu | `case 0x040: KEY_MENU` | KEY_MENU / 139 | `MENU` | ✅ |
| Consumer `0x046` MenuEscape | `case 0x046: KEY_ESC` | KEY_ESC / 1 | `ESCAPE` | ✅ |
| Consumer `0x223` AC Home | `case 0x223: KEY_HOMEPAGE` | KEY_HOMEPAGE / 172 | `HOME` | ✅ |
| Consumer `0x224` AC Back | `case 0x224: KEY_BACK` | KEY_BACK / 158 | `BACK` | ✅ |
| Consumer `0x0E9` Vol+ | `case 0x0e9: KEY_VOLUMEUP` | KEY_VOLUMEUP / 115 | `VOLUME_UP` | ✅ |
| Consumer `0x0EA` Vol− | `case 0x0ea: KEY_VOLUMEDOWN` | KEY_VOLUMEDOWN / 114 | `VOLUME_DOWN` | ✅ |
| Consumer `0x0E2` Mute | `case 0x0e2: KEY_MUTE` | KEY_MUTE / 113 | `VOLUME_MUTE` | ✅ |
| Consumer `0x0CD` PlayPause | `case 0x0cd: KEY_PLAYPAUSE` | KEY_PLAYPAUSE / 164 | `MEDIA_PLAY_PAUSE` | ✅ |

注意 `0x223/0x224` 这类高位 usage 需要描述符 `Logical Maximum ≥ 0x03FF`（项目 Consumer 集合已满足）；v1.28.0 r1 的 Consumer 报文是双字节小端，`0x224` 发 `24 02`。

---

## 6. 与华为 KANT-350C 的对比 / 适配结论

| 对比项 | 华为 KANT-350C | 小米 MiTV2-49 | 是否要改 |
|---|---|---|---|
| `Generic.kl` 导航映射 | 标准 | 标准（旧格式，值相同） | 否 |
| 厂商 keylayout 改键 | 无 | 无（三份布局一致） | 否 |
| 确认键 | `KEY_ENTER(28)` → ENTER | `KEY_ENTER(28)` → ENTER，**位图无 353** | 否 |
| 返回键 | `0x224` → BACK(158) | `0x224` → BACK(158) | 否 |
| 内核 Consumer 映射 | 较新内核 | **Linux 3.1.10，但逐条核对齐全** | 否 |
| HID 主机状态判据 | `dumpsys bluetooth_manager` 的 `mInputDevices 0→2` | **服务 dump 为空，改看 `getevent -i` / HID sysfs** | 工具/流程要改 |
| 手机 HID 接入 | 已实测 | 未配对，未验证 | 待端到端 |

**结论：**

1. **键码表不用动。** `lib/bt/hid_codes.dart` 的 `kNavSchemes` 三套导航逻辑在小米上语义与华为完全相同，现有 r1 默认方案（键盘方向 `0x4F–0x52` + 键盘 `0x28` Enter + Consumer `0x224` 返回 / `0x223` 主页 / `0x0E9/0x0EA` 音量）就是首选。
2. **不建议把确认键改成 Consumer `0x041`**（KEY_SELECT → DPAD_CENTER）。虽然 `Generic.kl` 有 `key 353 DPAD_CENTER`，但原装遥控器位图里没有 353，MIUI 4.3 的焦点逻辑以 ENTER 为主；`0x041` 只适合当「兼容方案」在现场对比测试。
3. **键盘 `0x29` Esc 仍然只产生 `ESCAPE`，不是 BACK** —— 返回必须用 Consumer `0x224`。
4. 唯一实质风险是 Android 4.3 的早期 Bluedroid 对非白名单 HID vendor 的限制；若手机始终枚举不出来，按 `BT_KEYBOARD_NOTES.md` 第 4 点改 SDP 的 `name/description/provider` 再试，与键码无关。

---

## 7. 现场端到端验证（未完成，需人配合）

**当前状态**：手机 `486d21e4`（OPPO Reno10 5G）蓝牙 ON、`ConnectionState: STATE_DISCONNECTED`，配对列表只有两个 `oplusEarBuds`，**没有小米电视**；电视侧 HID sysfs 也只有原装遥控器。即：两端尚未配对，所以静态取证能做完、实按抓事件做不了。

步骤：

```bash
ADB="C:/Users/anturong/AppData/Local/Android/platform-tools/adb.exe"
"$ADB" connect 192.168.3.106:5555

# 1) 手机装 1.28.0 r1 APK，与电视配对并开启「蓝牙键盘」模式
# 2) 确认电视侧已枚举出手机（这一步不能用 dumpsys bluetooth_manager）
"$ADB" -s 192.168.3.106:5555 shell "getevent -i | grep -A6 'bus:      0005'"
"$ADB" -s 192.168.3.106:5555 shell "ls -l /sys/bus/hid/devices/"

# 3) 人在电视前按方向/确认/返回/音量，抓真事件
python tools/tv_hid_probe.py keys 192.168.3.106:5555 60
# 或带 HID 状态轮询
python tools/tv_hid_probe.py watch 192.168.3.106:5555 120
```

判定顺序：`getevent -i` 出现新的 `bus=0005` 键盘 → 有 `KEY_UP/DOWN/LEFT/RIGHT`、`KEY_ENTER`、`KEY_BACK` 事件 → 焦点确实移动/返回 → 若不动，切另外两套导航逻辑对比；三套都不动则用 `keys` 抄原装遥控器实际产生的 keycode 再反推。

---

## 8. 本次踩到的工具坑（写在这里免得下次重犯）

- **每次 Bash 工具调用结束会回收 adb daemon**，跨调用的连接不保留；必须在**同一次调用内**先 `adb connect` 再采集，否则所有命令都报 `device not found`。曾因此产出一份全空的 dump 报告（已用手工取证重做）。
- **Android 4.3 / MIUI 的 `dumpsys bluetooth_manager` 输出为空**，`dumpsys -l` 也不支持（报 `Can't find service: -l`），只有 `service list` 能列出服务名；`bt_config.xml` 被 SELinux 拒读。
- **toolbox 缺 `tail`**，`logcat | grep ... | tail` 会直接失败；`grep -E` 可用，`grep -A` 不可靠。
- **`Generic.kl` 是旧格式、无 `usage` 行**，探针脚本第 5 节的 `grep -n 'usage' Generic.kl` 必然为空。
- 因此 `tools/tv_hid_probe.py dump` 在这台电视上会产出空壳报告；本次改用「原始输出抓回本地 → 本地分析」的方式。**脚本要不要适配 Android 4.3，另行决定。**

---

## 9. 端到端实测（2026-11-14 07:27，HID 通道已连通）

手机 `192.168.3.220:5555`（OPPO Reno10 5G / PHW110），电视 `192.168.3.106:5555`。

### 9.1 连通

在 App 的「配对 / 连接」里点「客厅的小米电视」（`10:48:B1:80:BA:DB`）后，
手机侧 `HidDeviceService` 变 `STATE_CONNECTED`，电视侧 `getevent -i` 立刻多出：

```
add device 11: /dev/input/event10
  bus:      0005
  name:     "OPPO Reno10 5G"
  id:       "d4:ba:fa:a3:6a:92"
```

**这台 Android 4.3 电视接受第三方经典蓝牙 HID**，第 7 节里"未证实"的那条结案。

### 9.2 逐键实测（`getevent -l /dev/input/event10`）

| 界面动作 | HID 报文 | 电视端事件 | 结论 |
|---|---|---|---|
| → 键 | 键盘 `0x4F` | `MSC_SCAN 0007004f` + `KEY_RIGHT` down/up | ✅ |
| ↑ / ↓ / ← | `0x52 / 0x51 / 0x50` | `KEY_UP / KEY_DOWN / KEY_LEFT` | ✅ |
| Enter（确认） | 键盘 `0x28` | `KEY_ENTER` | ✅ |
| 触控板「返回」 | Consumer `0x0224` | `KEY_BACK` | ✅ |
| 触控板「主页」 | Consumer `0x0223` | `KEY_HOMEPAGE` | ✅ |
| Tab | 键盘 `0x2B` | `KEY_TAB` | ✅ 能驱动焦点顺序前进（见 9.4） |
| 触控板右滑（方向键模式） | 连续 7 次 `0x4F` | 7 组 `KEY_RIGHT` down/up | ✅ 步进可用 |

> Tab 与 Menu 是**两个不同语义**，都要保留：Tab = 界面内焦点顺序遍历（`AKEYCODE_TAB(61)`），
> Menu = 遥控器菜单键（`AKEYCODE_MENU(82)`）。实测对比见 9.4。

### 9.4 Tab 焦点遍历 vs DPAD 几何导航 vs Menu 菜单键（2026-11-14 追加实测）

三者在电视上**都生效，但模型不同**。用 `input keyevent` 注入（与 HID 按键走同一条
KeyEvent 分发链），逐次截图比焦点框位置（电视 1920×1080，前台 `com.mitv.tvhome` 桌面）：

| 操作 | 焦点落点 | 行为模型 |
|---|---|---|
| TAB ×1 | 「小城良方」大卡 → 「伟大的长征」卡 | 控件顺序遍历 |
| TAB ×4（累计） | 跳到底部导航「电影」按钮（跨区域） | 控件顺序遍历 |
| DPAD_RIGHT ×1 | 「电影」→「动漫」（相邻） | 屏幕几何方向搜索 |
| **MENU ×1** | 拉起顶部系统工具条「搜索 / 模式 / 一键优化 / 米家 / 信号源 / 设置 / 投屏 / 通知 / 用户反馈」，焦点给「搜索」 | 系统菜单 |

结论：

- **Tab 可用，而且是跨区域跳的**。此前判"launcher 上按 Tab 什么都不会发生"是错的 ——
  当时只按了一次、焦点位移不明显就下了结论。`0x2B` → `KEY_TAB` → 焦点前进，链路完整。
- **Tab 和 DPAD 互补**：DPAD 按屏幕位置走（遥控器习惯），Tab 按控件顺序走（PC 习惯）。
  顶部导航 / 内容区这种跨容器跳转，DPAD 要按很多次，Tab 一两次就过去。
- **Menu 必须单独发**：`KEYCODE_MENU(82)` 拉起系统工具条，Tab 做不到这件事。
  来源走 Consumer `0x0040`(Menu) 即可，无需扩描述符（键盘 `0x76` 超出 `0x00–0x65` 范围）。

### 9.3 为什么没有"跟手的光标"（触控板不能用的真因）

电视自带输入设备里有：

```
name: "eventserver-Mouse"
  KEY (0001): 0110 0111 0112      ← BTN_LEFT/RIGHT/MIDDLE
  REL (0002): 0000 0001 0008      ← REL_X / REL_Y / REL_WHEEL

name: "widi_hid device"           ← 同样带 REL + 三键
```

框架支持指针这一点毋庸置疑 —— `dumpsys input` 里该设备的映射器明确是光标模式：

```
Device 6: eventserver-Mouse
  Sources: 0x00002002
  Cursor Input Mapper:
    Parameters: HasAssociatedDisplay: true   Mode: pointer
  Motion Ranges: X 0..1919 / Y 0..1079 / PRESSURE 0..1 / VSCROLL -1..1
```

问题在**我们的 HID 描述符只声明了键盘 + Consumer 两个集合**，主机不会为它创建指针设备，
所以电视上永远不会有光标。连上 HID 后抓电视画面确认：桌面无任何光标图形，只有焦点高亮。

**注入验证（2026-11-14，说明这条路的验证边界）**：用 `sendevent /dev/input/event5` 直接往
`eventserver-Mouse` 注入 `REL_X/REL_Y`（分步 ±60/±40，以及先 -5000 归零再 +960/+540 定位到
屏幕中心）和 `BTN_LEFT`(272) 按下/抬起，注入命令退出码 0，但点击前后三张截图的**字节数完全
一致（1997256）**，焦点框、画面内容、前台 Activity 全部无变化。

> 结论：**不能拿系统虚拟设备代跑真实 HID 鼠标**。手机接入时会新建 `bus=0005` 的输入设备，
> 走独立的 idc 配置与 cursor 初始化路径；`eventserver-Mouse` 是系统内部虚拟设备，可能被
> InputDispatcher 特判或 launcher 直接忽略。「电视是否绘制 HID 鼠标光标」只能等新描述符的
> APK 实机确认 —— 而本机无 Flutter/JDK 出不了包，所以这一步暂时卡在工具链上。

**改法**：描述符加第三个顶层集合 Generic Desktop / Mouse（Report 3，4 字节
`buttons, REL_X, REL_Y, wheel`），触控板改发相对位移；压感按 `0.55x–2.0x` 调指针速度，
轻点 = 左键、长按 380 ms = 拖拽、双指 = 滚轮。已知限制：本次改动**尚未实机验证**
（本机无 Flutter/JDK，无法出包），描述符只做了 144 字节结构校验。

### 9.5 顺带发现的 App bug：配对列表不可滚动

`bt_keyboard_screen.dart` 的 `_showPairing()` 用的是 `Column` + `mainAxisSize.min`，
没有滚动容器。已配对设备超过 2 个时，第 3 个及以后**被裁到屏幕外，根本点不到** ——
小米电视正好排第 3 位。本次是把 `wm density` 从 480 临时降到 280 才点到的
（调试完已恢复）。修法：把设备列表包进 `Flexible` + `ListView`（或 `SingleChildScrollView`），
并给整个 `Column` 加 `isScrollControlled: true` / 限定最大高度。

---

## 附：本次采集的原始证据（临时文件，未入库）

`getevent -i`（193 行）、`dumpsys input`（515 行）、`dumpsys bluetooth_manager`（0 行）、`Generic.kl`（422 行）、`Vendor_2717_Product_32b4.kl`、keylayout 目录列表、`/proc/version`、`service list`、Linux v3.1 `hid-input.c`（31,734 字节）。
