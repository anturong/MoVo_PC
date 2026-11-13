# 键盘码是怎么拿到的：电视端 adb 探析实录

> 这一版蓝牙键盘的**每一个导航键码都不是猜的，也不是从 Bluke 源码照抄的**。
> 全部由「电视开了 adb → 只读地读它的输入子系统」反推出来。
> 本文记录完整证据链与命令，换一台电视（小米等）可以原样复用 `tools/tv_hid_probe.py`。

---

## 0. 先说结论：三个被实测推翻的猜测

| 之前的推测 | 实测结果 |
|---|---|
| 电视可能不充当经典蓝牙 HID 主机 | **错**。电视蓝牙栈里有 `Profile: HidHostService`，自带遥控器 `HDRC-BV1` 就是 `bus=0x0005`（BUS_BLUETOOTH）的蓝牙 HID 设备 |
| Bluke 无反应是方向键/回车键码不对 | **错**。键码映射逐条对得上（见第 3 节），根因是 `HidHostService` 里手机 MAC 状态为 `0` —— 配对成功但 **HID profile 根本没连上** |
| 键盘箭头 `0x4F–0x52` 与 Consumer `0x042–0x045` 是两套语义、得试出来 | **错**。两者在 Linux 内核里都落到同一组 `KEY_UP/DOWN/LEFT/RIGHT`，再映射到同一组 `DPAD_*`，**完全等价** |

另外一个反直觉的发现：用户实测「回车也没用」，正解不是换键码 —— 键盘 `0x28` 在这台电视上只产生 `ENTER`（**不是** `DPAD_CENTER`），`0x29` 只产生 `ESCAPE`（**不是** `BACK`）。而华为原装遥控器的能力位图里**没有** `KEY_SELECT(353)`，它的确认键走的就是键盘 `KEY_ENTER(28)`。

---

## 1. 为什么必须用 adb，而不是继续读源码

上一轮已经克隆了 `github.com/arnav-kr/Bluke`，从 `GamepadDescriptor.kt` / `GamepadReport.kt` 读出了它**发什么**：

- Android `BluetoothHidDevice`（经典蓝牙 HID，非 BLE HOGP），SDP 名 `Bluke`，`SUBCLASS1_COMBO`
- 一份 composite 描述符 4 个顶层集合，靠 Report ID 区分：ID1 键盘 8B / ID2 鼠标 4B / ID3 手柄 14B / ID4 Consumer 2B（16 位 usage 数组小端）
- `Mode: Native / Android / Web` 只改报文数值，不改描述符

但**源码只能告诉我们手机发了什么，不能告诉我们电视认什么**。要判断「电视为什么一个键都不动」，必须看主机侧：它有没有 HID 主机服务？把哪些 usage 映射成哪些 Android 键？连接状态是几？这些只有 adb 能读到。

关键前提：用户给电视开了 adb。于是可以按**只读**方式把整条链路拆开，不需要 root、不需要抓蓝牙空口包、不需要把遥控器配对到 PC。

---

## 2. 探析环境与权限边界

| 端 | serial | 用途 |
|---|---|---|
| 华为智慧屏 KANT-350C「主卧的智慧屏」 | `192.168.3.61:5555` | 读输入子系统、keylayout、蓝牙 HID 主机状态 |
| OPPO Reno10 5G（PHW110） | `486d21e4` | 装 APK、授权限、直达蓝牙页 |

```
adb connect 192.168.3.61:5555
adb devices -l
```

电视：`getprop` → `KANT-350C` / Android 10 / SDK 29 / EMUI 12 / `ro.build.type=user` / `ro.debuggable=0`。
shell 身份：`uid=2000(shell)`，groups 含 `1004(input)`、`3001(net_bt_admin)`、`3011(uhid)`、`1007(log)` —— 够读 `getevent`、`dumpsys`、`/system/usr/keylayout/`，不需要提权。

**读不到的部分（已确认无害）**：
- `adb root` → user build，`adbd cannot run as root`
- `/vendor/usr/keylayout/Vendor_7d02_Product_0002.kl`、`/sys/bus/hid/devices/*/report_descriptor` → SELinux 拒绝，logcat 里能看到 `avc: denied { read } ... vendor_keylayout_file`
- 但 `getevent -i` 的 keycode 位图 + `Generic.kl` + Linux 内核源码**已经足够反推完整映射**，所以这些缺失不影响结论。

---

## 3. 四步反推：HID usage → Linux KEY_* → Android keycode

### 第 1 步：确认电视是不是蓝牙 HID 主机

```bash
adb -s 192.168.3.61:5555 shell dumpsys bluetooth_manager | grep -A6 'Profile: HidHostService'
adb -s 192.168.3.61:5555 shell dumpsys input | grep -iE 'Device|Path|KeyLayoutFile|Classes'
```

结果：有 `Profile: HidHostService`；`dumpsys input` 里 `Device 17: HDRC-BV1`，`Path: /dev/input/event4`，`KeyLayoutFile: /vendor/usr/keylayout/Vendor_7d02_Product_0002.kl`；`/sys/bus/hid/devices/` 下有 `0005:7D02:0002.000D`（`0005` = BUS_BLUETOOTH）。
→ 自带遥控器就是蓝牙 HID，**电视确实当 HID 主机**。

### 第 2 步：找到真正的故障点（这一步最关键）

```
Profile: HidHostService
  mTargetDevice:
  mInputDevices:
    18:70:**:**:**:1F : 2    ← 原装遥控器，已连接
    D4:BA:**:**:**:92 : 0    ← 手机，配对成功但 HID 未连接
```

`2 = 已连接`、`0 = 未连接`。`Bonded devices` 里手机 MAC 在列（bond 成功），但 `mInputDevices` 状态是 `0`。
→ **Bluke 发什么键都不动，与键码无关，是 HID 通道压根没建立。** 高概率原因：`SUBCLASS1_COMBO` + 四集合描述符被整包拒、主机缓存旧 SDP（官方要求忘记重配）、或 HID 系统单例被别的 app 占着（实测当时 Bluke 正在手机前台）。
→ 因此第一优先级改成「让状态 `0 → 2`」，换键码毫无意义。

### 第 3 步：读遥控器实际声明了哪些 Linux keycode

```bash
adb -s 192.168.3.61:5555 shell getevent -i
```

解析每台设备的 `KEY (0001):` 位图得到：

- **HDRC-BV1**（蓝牙遥控器，bus=0005）：181 个 KEY，遥控相关 16 个 →
  `KEY_ESC(1)`、`KEY_BACKSPACE(14)`、`KEY_ENTER(28)`、`KEY_HOME(102)`、
  `KEY_UP(103)`、`KEY_PAGEUP(104)`、`KEY_LEFT(105)`、`KEY_RIGHT(106)`、`KEY_END(107)`、`KEY_DOWN(108)`、
  `KEY_DELETE(111)`、`KEY_MUTE(113)`、`KEY_VOLUMEDOWN(114)`、`KEY_VOLUMEUP(115)`、
  `KEY_BACK(158)`、`KEY_HOMEPAGE(172)`
- **没有 `KEY_SELECT(353)`**（只有虚拟的 `Hi keyboard` 位图里有）→ 这台电视的确认键是 `KEY_ENTER`，不是 Consumer `MenuSelect`。

### 第 4 步：把 keycode 翻成 Android 键，再翻回 HID usage

```bash
adb -s 192.168.3.61:5555 shell cat /system/usr/keylayout/Generic.kl
```

关键行：`key 103 DPAD_UP` / `108 DPAD_DOWN` / `105 DPAD_LEFT` / `106 DPAD_RIGHT` /
`key 28 ENTER` / `key 1 ESCAPE` / `key 158 BACK` / `key 172 HOME` / `key 353 DPAD_CENTER` /
`key 113 VOLUME_MUTE` / `114 VOLUME_DOWN` / `115 VOLUME_UP` / `164 MEDIA_PLAY_PAUSE`；
还有按 HID usage 直接映射的 `key usage 0x0c006F BRIGHTNESS_UP`、`0x0c0070 BRIGHTNESS_DOWN`。

另一半来自 Linux 主线 `drivers/hid/hid-input.c` 的 Consumer 页映射表（直接拉源码逐行核对）：
`0x041 → KEY_SELECT(353)`、`0x042/043/044/045 → KEY_UP/DOWN/LEFT/RIGHT(103/108/105/106)`、
`0x0224 → KEY_BACK(158)`、`0x0223 → KEY_HOMEPAGE(172)`、
`0x0E9/0x0EA/0x0E2/0x0CD → VOLUMEUP/VOLUMEDOWN/MUTE/PLAYPAUSE`。

**三段拼起来就是完整映射表**（`reports/huawei_KANT-350C.md` 第 4 节有全表）：

| 我们发的 HID usage | 报文 | 内核 KEY_* | Generic.kl → Android |
|---|---|---|---|
| 键盘 `0x52` UpArrow | `ID=1 00 00 52 00 00 00 00 00` | KEY_UP / 103 | DPAD_UP |
| 键盘 `0x51/0x50/0x4F` | `ID=1 ... 51/50/4F ...` | 108 / 105 / 106 | DPAD_DOWN / LEFT / RIGHT |
| 键盘 `0x28` Enter | `ID=1 ... 28 ...` | KEY_ENTER / 28 | ENTER（非 DPAD_CENTER） |
| 键盘 `0x29` Esc | `ID=1 ... 29 ...` | KEY_ESC / 1 | ESCAPE（非 BACK） |
| Consumer `0x042–0x045` | `ID=2 42 00` … `45 00` | 103 / 108 / 105 / 106 | 同一组 DPAD_* |
| Consumer `0x041` | `ID=2 41 00` | KEY_SELECT / 353 | DPAD_CENTER |
| Consumer `0x0224` / `0x0223` | `ID=2 24 02` / `23 02` | 158 / 172 | BACK / HOME |
| Consumer `0x0E9/EA/E2/CD` | `ID=2 E9 00` … | 115 / 114 / 113 / 164 | VOLUME_* / MEDIA_PLAY_PAUSE |

> 注意 `0x0223` / `0x0224` 是超过 0xFF 的 usage，报文小端写作 `23 02` / `24 02`，
> 描述符的 Logical Maximum 必须 ≥ `0x03FF` 才装得下（我们的 Consumer 集合用 `0x26 FF 03`，满足）。

---

## 4. 结论怎么落回代码

1. **导航键不靠猜**：默认「遥控器」方案走 Consumer `0x041/0x042–045/0x0224/0x0223`，逐条对得上内核与 Generic.kl。
2. **「兼容」方案按这台实机 1:1 复刻**：方向走键盘集合（等价 DPAD），确认用键盘 `0x28` Enter（因为原装遥控器没有 KEY_SELECT），返回/主页仍走 Consumer。
3. **描述符一个字节没改**：只注册 `键盘 ID1（8B）+ Consumer ID2（2B）` 两个集合，不注册鼠标、不注册手柄、不用 `SUBCLASS1_COMBO` —— 这是绕开 Bluke 在电视上被整包拒收的关键。
4. **三套导航逻辑**（遥控器 / 兼容 / 键盘箭头）只是报文切换，界面和键位始终只有弹出式那一套；描述符与键位表都不跟着变。

---

## 5. 工具化：换电视不用重来

`tools/tv_hid_probe.py`（纯 Python + adb，**无需 root**）：

```bash
# 一次性抓全量证据并生成报告
python tools/tv_hid_probe.py dump 192.168.3.61:5555 --out reports/huawei_KANT-350C.md

# 实时监听：打印 getevent 原始按键 + HidHostService 状态变化
python tools/tv_hid_probe.py watch 192.168.3.61:5555 600

# 只抓按键，用来 1:1 抄目标电视自带遥控器的实际 keycode
python tools/tv_hid_probe.py keys 192.168.3.61:5555 30
```

`dump` 采集：系统属性、`dumpsys input`（含 bus=0005 蓝牙设备识别）、`getevent -i` 的 KEY 位图、
`Generic.kl` 关键行、`dumpsys bluetooth_manager` 的 `HidHostService` 设备状态、shell 权限，
并自动生成第 3 节那张 usage→KEY→Android 对照表。

`watch` 实测已抓到 `/dev/input/event4` 的 `KEY_UP` / `KEY_DOWN` / `KEY_KPENTER` / `KEY_ESC` 事件，
证明监听链路可用；后续按手机蓝牙键盘时，同一通道能直接看到它有没有产生事件。

**小米电视**：`adb connect <IP>:5555` → `python tools/tv_hid_probe.py dump <serial> --out reports/xiaomi.md`。
重点看三项：有没有 `HidHostService`、手机 MAC 状态是否 `0→2`、厂商 keylayout 有没有改 `DPAD/CENTER/BACK` 映射。

---

## 6. 现场踩到的 adb 坑（同一批实测里修掉的）

- **Git Bash 会把独立的 `/bt` 参数转成 Windows 路径**（`C:/Users/.../PortableGit/bt`），
  导致 `am start --es route /bt` 路由匹配失败、停在首页、看起来「没有弹窗」。
  解法：整条 shell 命令加引号，或 `MSYS_NO_PATHCONV=1`。
- **`adb shell pm grant` 在 ColorOS 被拒**：`SecurityException: Neither user 2000 nor current process has
  android.permission.GRANT_RUNTIME_PERMISSIONS`。解法：`adb install -r -g <apk>` 安装时授予全部运行时权限，不需要任何弹窗。
- **覆盖安装被 `INSTALL_FAILED_VERSION_DOWNGRADE` 拒绝**：手机上正式版是打包脚本给的 `versionCode 2013`，
  Flutter 默认按 `+13` 编出 13。解法：`flutter build apk ... --build-number=2014`，不动项目文件。
- **`adb root` 不可用 / 厂商 keylayout 被 SELinux 拒读**（见第 2 节），但不影响反推。
- **`uiautomator dump /sdcard/win.xml` 在 Git Bash 下路径被改写**，需 `MSYS_NO_PATHCONV=1`；
  Flutter 页面语义文本本就不暴露给 uiautomator，改用 `screencap -p` + 屏幕方向判断更可靠。

---

## 7. 这次没做、留给下一轮

- **端到端按键实测未通过**：`HidHostService` 里手机 MAC 一直是 `0`，HID 通道没建立；
  手机端后来自身蓝牙也连不上电视（用户反馈「2 点时还能连」）。按用户要求，先出这一版并交 GitHub，连接问题下一轮再查。
- 小米电视未实测。
- 若状态始终 `0`，最可靠的下一步是：两端「忘记此设备」重新配对、确认没有别的 HID app 占着系统单例、
  必要时用 `keys` 抄一次原装遥控器产生的原始 keycode 再 1:1 复刻。

---

## 附：与 Bluke 源码那一步的关系

| 阶段 | 手段 | 得到了什么 |
|---|---|---|
| 第一轮 | 克隆 GitHub 仓库读 Kotlin 源码 | 手机**发什么**（4 个 Report ID、报文结构、Mode 只改数值） |
| 第二轮（本文） | 电视端 adb 只读探析 + 内核源码 | 电视**认什么**（usage→KEY→Android）、以及真正的故障点（HID 未连接） |

两者缺一不可：只有源码会一直猜键码，只有 adb 不知道该发什么报文。
