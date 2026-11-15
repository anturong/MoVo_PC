# 蓝牙 HID 排障手册（v1.29）

这篇是「手机当电视/投影蓝牙键盘」这条线**从按键不生效到四集合（229B）全部打通**的完整排障记录：
症状怎么读、证据怎么取、每个坑长什么样、怎么修、怎么验收、怎么把自己改过的调试状态还原。

结论先给：**90% 的"按键不生效"不是键码错，是主机缓存的 HID 描述符和我们当前注册的对不上。**
只要学会对比「手机发出去的报文」和「主机解析出来的事件」，这类问题十分钟能定位。

配套文档：

| 文档 | 内容 |
|---|---|
| [`reports/bt_hid_history.md`](../reports/bt_hid_history.md) | 跨设备台账：谁配过谁、每台主机的能力、时间线 |
| [`reports/projector_JMGO_H70.md`](../reports/projector_JMGO_H70.md) | 坚果 H70 的完整证据链（描述符缓存首次发现） |
| [`reports/keyboard_matrix_2026-11-14.md`](../reports/keyboard_matrix_2026-11-14.md) | 四台机器的 `Generic.kl` 逐键差异 |
| [`BT_KEYBOARD_NOTES.md`](../BT_KEYBOARD_NOTES.md) | 键码设计与三套导航报文逻辑 |
| [`docs/BUILD_TROUBLESHOOTING.md`](BUILD_TROUBLESHOOTING.md) | 编译环境的坑（与本篇无关，出包失败看那个） |

---

## 1. 一分钟定位表

| 症状 | 最可能的原因 | 直接去看 |
|---|---|---|
| 手机日志有 `sendReport`，主机 `getevent` 只冒出 `EV_REL REL_Y`（值等于键码） | 主机把 Report 1 当**鼠标**解析 | 第 4 节：读主机 `report_descriptor` 字节数 |
| 主机一个事件都没有 | 没建立 HID 通道 / 被别的 App 抢注 / 主机不接受第三方 HID | `dumpsys bluetooth_manager`、`logcat` 里的 `registerApp` |
| 字母键能打、返回/主页/音量全哑 | 描述符里缺 Consumer 集合（或 ID 错位） | 第 6 节：`id=2` 是否被丢弃 |
| 触控板滑了没反应 | 描述符里缺 Mouse 集合，主机没建 `mouse0` | `/proc/bus/input/devices` 里 `Handlers=` |
| 键盘页右侧/底部按键被切 | Flutter 布局越界（与 HID 无关） | 第 5.1 节 |
| 换屏后按键位置对不上（点 A 出 S） | 点击坐标来自过期的 `uiautomator dump` | 第 5.2 节 |
| 手机日志 `connect ... ok=true` / `HID_DEVICE connected`，Windows PC 却没冒出任何新 HID 设备 | ①配对记录缓存了旧 SDP 服务列表；②**Windows 侧的 HID 服务压根没勾选** | 第 3.2.1 节（缓存）/ 第 3.2.2 节（HID 服务未勾选，先查这个） |

---

## 2. 方法论：三层取证

排 HID 问题只做三件事，缺一层就会瞎猜。

### 2.1 手机侧：我们到底发了什么

```bash
adb -s <phone> logcat -c
adb -s <phone> logcat -s MoVoHid:D
```

关键行：

```
registerApp: sdp name=MoVo Keyboard subclass=0x40 desc=65 accepted=true
sendReport id=1 len=8 00:00:16:00:00:00:00:00
```

- `desc=` 是**我们注册时声明的描述符字节数**；
- `id=` / `len=` / hex 是**实际发出的报文**。

### 2.2 主机侧：它收到了什么、认成了什么设备

```bash
# 这个手机在主机上被枚举成了什么
adb -s <host> shell "cat /proc/bus/input/devices"

# 主机内核眼里的描述符（唯一的真相）
adb -s <host> shell "for f in /sys/class/hidraw/hidraw*/device/report_descriptor; do echo -n \"$f \"; wc -c < $f; done"

# 实时事件
adb -s <host> shell "getevent -pl | grep -B1 -i oppo"     # 先确认节点
adb -s <host> shell "getevent -lt /dev/input/eventN"
```

三条判据：

1. `Handlers=sysrq kbd leds` → 只有键盘；`sysrq kbd mouse0` → 有鼠标集合；
2. `report_descriptor` 字节数 = 我们声明的那份？不等就是主机用了缓存；
3. `getevent` 收到的事件类型是否与报文语义一致（`EV_KEY` vs `EV_REL`）。

### 2.3 对照：报文 ↔ 描述符 ↔ 内核事件

三集合描述符（144B）的报文布局：

| Report | 长度 | 内容 | 期望事件 |
|---|---|---|---|
| 1 | 8B | 修饰键 + 保留 + 6 个键码 | `MSC_SCAN 0007xxxx` + `KEY_*` |
| 2 | 2B | 16 位 Consumer usage | `MSC_SCAN 000cxxxx` + `KEY_BACK/KEY_HOMEPAGE` |
| 3 | 4B | buttons + dx + dy + wheel | `BTN_LEFT` / `EV_REL REL_X/Y` |

一旦主机按**错的**描述符解析，就会出现「语义串台」的固定指纹：

```
# 我们发键盘 A（0x04）
sendReport id=1 len=8 00:00:04:00:00:00:00:00
# 主机收到的是鼠标位移
/dev/input/event10: EV_REL REL_Y 00000004
```

值一一对应、只是类型变了 → 不用再怀疑键码，直接去读主机的描述符。

---

## 3. 核心坑：主机永久缓存 HID 描述符

这是这条线**唯一真正的坑**，其他都是它的衍生症状。

### 3.1 机制

主机在**配对/首次连接**时把对端的 SDP 记录（`HidSubClass` + `HidDescriptor` 等 10 个字段）
写进自己的蓝牙配置：

```
/data/misc/bluedroid/bt_config.xml   →  设备块内
  <N Tag="HidAttrMask">
  <N Tag="HidSubClass">        ← 0x40=Keyboard / 0xC0=Combo
  <N Tag="HidAppId">
  <N Tag="HidVendorId">
  <N Tag="HidProductId">
  <N Tag="HidVersion">
  <N Tag="HidCountryCode">
  <N Tag="HidSSRMaxLatency">
  <N Tag="HidSSRMinTimeout">
  <N Tag="HidDescriptor" Type="binary">…hex…</N>
```

此后**只要设备块里还缓存着 `Hid*` 字段，重连就不再走 SDP**，日志里只有
`bta_hh_co_open: Found an existing device with the same handle`。
所以：改 App、改描述符、加 Mouse 集合——全部不生效，报文按旧表解析。
**例外**：缓存为空时重连会自动重走 SDP，见 3.2.3 节（2026-11-15 坚果投影实测）。

### 3.2 四个出现过的大小，正好四个时代

| 字节 | 内容 | 来源 |
|---|---|---|
| 111B | Mouse(ID1, 4B) + Keyboard(ID2, 2B) | 2023 年同款闭源 App 留下的缓存 |
| 65B | Keyboard(ID1, 8B) | v1.28 我们注册的纯键盘 |
| 90B | Keyboard(1) + Consumer(2) | v1.28 双集合 |
| **144B** | Keyboard(1) + Consumer(2) + Mouse(3) | v1.29 三集合 |
| **229B** | Keyboard(1) + Consumer(2) + Mouse(3) + Gamepad(4) | **2026-11-15 四集合（当前）** |

看到 `111B` / `65B` / `90B` / `144B` 而代码声明的是 `229B` → 就是这个坑。

字节数以代码为唯一口径（`android/app/src/main/kotlin/com/movo/input/BluetoothHidController.kt` 的
四个 `hidBytes(...)` 集合；`:145` `enableExtraCollections=true`、`:199` `enableGamepadCollection=true`，
所以 `:222-227` 拼出来就是四集合全量，`:329` 原样传进 SDP、`:331` 日志打 `descriptor.size`）：

```
keyboardCollection 65 + consumerCollection 25 + mouseCollection 54 + gamepadCollection 85 = 229
（65+25=90，+54=144，+85=229）
```

> 曾把四集合误写成 230B（多算 1 字节），按 230B 去读 `report_descriptor` 会永远读不到、
> 误判成「缓存没刷新」。**验收只认 229B**。

> **四集合上线注意（2026-11-15）**：新增手柄集合后描述符变成 229B。
> **缓存里仍是旧描述符的宿主**必须先在主机侧「忘记此设备 / 删除配对」，再重新配对连接——
> 主机在首次配对时把 SDP 描述符写进 `bt_config.xml`，之后重连不再走 SDP
> （见 3.1 节），旧缓存（111B / 65B / 90B / 144B）会让 Report 4 手柄集合
> 整个失效，表现为手柄按键、摇杆全无反应。只改 App / 只重连 / 只重启都不够。
> **例外**：缓存为空时重连会自动重走 SDP，不必删配对、也不必改文件，见 3.2.3 节。
> **Windows PC 侧的实测证据链见第 3.2.1 节**（PnP 枚举里根本没出现新 HID 设备）。

### 3.2.1 实测旁证：Windows PC 升级四集合后根本没枚举（2026-11-15）

四集合（229B）上线当天用一台 Windows PC 复现了 3.1 节的缓存机制在**Windows 侧**的表现，
结论与 Android 主机一致：**已配对的宿主不删除配对重连，新增集合永远不会生效**。

| 项 | 值 |
|---|---|
| 主机 | Windows PC `DESKTOP-RECSLPS` |
| 蓝牙适配器 | CSR USB 蓝牙 dongle，MAC `00:1A:7D:DA:71:11` |
| 手机（PC 侧配对名） | `OPPO Reno10 5G` |
| 版本 | 四集合描述符 229B（Keyboard1 / Consumer2 / Mouse3 / Gamepad4） |

手机侧链路全部成功，日志没有异常：

```
connect ... bonded=true registered=true ok=true
registerApp accepted=true
HID_DEVICE connected
```

但界面与主机侧对不上：

- 顶栏状态点仍是**橙色（未连接）**，按钮显示 `Reconnect`，与日志里的 `HID_DEVICE connected` 对不上；
- PC 侧 `Get-PnpDevice -Class HIDClass` **没有出现任何新设备**；
- `BTHENUM\{00001124-...}`（HID profile / HID service 枚举）下**只有 8BitDo Pro 2**，没有 MoVo；
- `bthserv` 服务 `Running`，蓝牙栈本身没挂；
- `pnputil /scan-devices` 因权限被拒（只作旁证，不是原因）；
- `am force-stop` 杀掉 App、重启后重连，**结果完全相同** —— 排除 App 内状态残留。

排查命令：

```powershell
# 1) 手机侧：确认注册 / 连接链路（有 connected 却无设备 = 主机侧缓存）
adb logcat -s MoVoHid:D

# 2) PC 侧：有没有为手机新建 HID 设备节点
Get-PnpDevice -Class HIDClass |
  Select-Object Status, FriendlyName, InstanceId

# 3) PC 侧：HID profile 的 BTHENUM 枚举（00001124 = HID service UUID）
Get-PnpDevice |
  Where-Object { $_.InstanceId -like 'BTHENUM\{00001124-*' } |
  Select-Object Status, FriendlyName, InstanceId

# 4) 蓝牙服务在跑 ≠ 会重做 SDP；scan-devices 需要管理员权限
Get-Service bthserv | Select-Object Name, Status
pnputil /scan-devices
```

结论与处置：Windows 在**首次配对**时把对端的 SDP 服务列表缓存进配对记录，
重连直接沿用旧列表、不再重新枚举 HID service —— 于是即使手机侧注册的是 229B 四集合，
PC 也压根不会为它建 HID 节点。**必须在 PC 端「设置 → 蓝牙和其他设备 → 移除
`OPPO Reno10 5G`」后重新配对一次**，让 Windows 重新枚举服务，四集合才会出现。

> **注意：这不是代码缺陷**：报文组装、描述符、`registerApp`、`connect` 全部按预期工作；
> force-stop 重启 App、反复重连、`bthserv` 正常都绕不过配对记录里的旧服务列表。
> 与 3.3 节 A 方案是同一条规则，只是取证方式不同：Android 主机看
> `bt_config.xml` 的 `HidDescriptor` 字节数，Windows 看 PnP 的 `BTHENUM` 枚举。

### 3.2.2 Windows 配对后必须手动启用 HID 服务（2026-11-15 实测）

> **先读这句：这是与 3.2.1 完全不同的另一个坑，别混。**
> 3.2.1 是「Windows 缓存了对端的**旧 SDP 服务列表**」→ 修法是删配对重连刷新描述符；
> 本节是「配对记录里 **HID 服务本身就没被勾选**」→ 修法是**勾选**，删配对重连也没用
> （Windows 从「添加设备」新配对出来的记录，这一项默认还是没勾）。
> 两者唯一的共同点是「Android 侧日志全都显示成功」。

#### 现象

手机侧一切正常，日志没有任何异常：

```
bonded=true
Encryption success
connect ... ok=true
registerApp accepted=true
```

但：

- App 顶栏状态点一直是**橙色（未连接）**；
- Android 侧 `HidDeviceService` 列表**为空**，`onConnectionStateChanged` 一次都没回调；
- PC 侧该设备的**全部服务节点**里**没有 `00001124`**（HID service UUID）——实测该设备共 20 个节点
  （`Get-PnpDevice | ? InstanceId -like '*D4BAFAA36A92*'` 返回 20 条），逐个看完确实没有 HID。

#### 定位

Windows「设置 → 蓝牙和其他设备」→ 点中该设备 →「更多蓝牙选项 / 属性」→「服务」标签页，
列表里 **「键盘、鼠标等的驱动程序(HID)」默认未勾选**，而 A2DP / HFP / PBAP / PAN 全都已勾选。

> 这一条是纯 GUI 取证，adb / logcat 都看不到 —— 因为**手机根本不知道** PC 是否启用了这个服务，
> 蓝牙层握手、加密、连接全部成功，只是 PC 不打算为它建 HID 节点。

#### 修法

勾选「键盘、鼠标等的驱动程序(HID)」→ 应用 → 确定。Windows 会立刻重新做 SDP 并枚举，
四集合（Keyboard1 / Consumer2 / Mouse3 / Gamepad4）当场出现，不用重配对，也不用重启手机。

#### 验收（四条都出现才算通）

```powershell
Get-PnpDevice -Class HIDClass |
  Where-Object { $_.InstanceId -like '*0001001D*' } |
  Select-Object Status, FriendlyName, InstanceId
```

期望（父节点 `BTHENUM\{00001124-…}_VID&0001001D_PID&0000`）：

| 节点 | 对应集合 |
|---|---|
| `HID Keyboard Device`（COL01） | Report 1 键盘 |
| `符合 HID 标准的用户控制设备`（COL02） | Report 2 Consumer |
| `HID-compliant mouse`（COL03） | Report 3 鼠标（触控板） |
| `HID-compliant game controller`（COL04） | Report 4 手柄 |

再回到 App：顶栏状态点转绿、按钮变 `Reconnect`，按键 / 触控板 / 手柄三项逐一点过即可。

#### 注意：改了 SDP 产品名后同样需要重配对

1.29.0 起 SDP 产品名由 `MoVo Keyboard` 改为 `MoVo Keyboard & Gamepad`（描述符注册了四集合，
只叫 Keyboard 会让用户在游戏控制器列表里认不出手柄）。

**已配对过的 Windows 会缓存旧 SDP**，所以「设备和打印机」「游戏控制器」里仍显示旧名字。
这属于 **3.2.1 的缓存问题**——必须**删配对重连**才能刷新，与本节「勾选 HID 服务」是两回事：

| 想解决 | 看哪节 | 修法 |
|---|---|---|
| 名字还是旧的、或新增集合不生效 | 3.2.1 | 删配对重连 |
| 手机侧全绿但 PC 没任何反应 | 3.2.2（本节） | 服务页勾选 HID |

#### 附带结论：配对必须从 PC 侧发起

**手机侧发起配对在 Windows 上会回滚**，指纹：

- 手机蓝牙栈 `WAIT_AUTH_COMPLETE → IDLE`；
- 日志里 `state 1→0`；
- `bredr_linkkey_known:F`（link key 没落盘）。

所以流程固定为：**PC「添加设备或其他设备」→ 选手机 → 手机确认配对码**。
反过来（手机搜 PC 发起绑定）在**本机实测**（PHW110 + Windows 10/11，单次验证）会被回滚——
数字确认能过，但认证收尾时被 Windows 侧中断；不同 Windows 版本/蓝牙栈的表现可能不同，
若你在自己的机器上手机发起能成功，以实机为准。挂掉之后还得先「移除设备」清掉半截记录。

### 3.2.3 正向补充：缓存为空时重连会自动重走 SDP（2026-11-15 坚果投影实测）

> 3.1 / 3.2.1 描述的是「**设备块里已经缓存了 `Hid*` 字段**」的情形，
> 不要把它读成「任何情况下重连都不做 SDP」。这一节是当天投影实测拿到的反向证据，
> 也是「宿主缓存铁律」的正向补充。

| 时点 | 投影 `bt_config.xml` | `hidraw` / input 枚举 |
|---|---|---|
| 13:40 刚开机 | **完全没有** `HidDescriptor` / `HidSubClass` 字段 | — |
| 连接之后 | `HidDescriptor` 458 hex = **229B**，`HidSubClass=0x40` | `report_descriptor` 实读 **229 字节**，与声明一致 |
| `/proc/bus/input/devices` | `Name="OPPO Reno10 5G"` | `Handlers=sysrq kbd mouse0 event10`、`EV=12001f` → 键鼠同机 |

→ 缓存为空时重连**自动重走 SDP** 并写入当前描述符，旧的 144B 缓存问题自然消解；
不必手工改 `bt_config.xml`，也不必靠「忘记设备重配」绕过缓存。
快照本地归档 `backup/jmgo_btcfg3/bt_config.229.xml`（`backup/` 被 `.gitignore` 忽略，未入库）。

判据仍然只有两条：`report_descriptor` 字节数 == 声明值（当前 **229B**），
且 `/proc/bus/input/devices` 该机 `Handlers=` 含 `mouse0`。
若缓存里已有旧值，才需要按 3.3 节的 A / B 两种修法处理。

### 3.3 两个修法

**A. 用户侧（无需 root，最省事）**：主机「设置 → 蓝牙 → 忘记此设备」→ 重新配对。
重配对会重做 SDP，写进新的描述符。

**B. 有 root 时直接改缓存**（保留 link key，不用重新配对）：

```bash
# 关键：必须让协议栈「冷启动」，否则它退出时用内存副本把文件写回去
adb -s <host> shell pm disable com.android.bluetooth
adb -s <host> pull /data/misc/bluedroid/bt_config.xml bt_config.backup.xml
# 改成目标描述符（hex）后：
adb -s <host> push bt_config.new.xml /data/misc/bluedroid/bt_config.xml
adb -s <host> shell "chown bluetooth:net_bt_stack /data/misc/bluedroid/bt_config.xml; chmod 660 /data/misc/bluedroid/bt_config.xml; sync"
adb -s <host> shell pm enable com.android.bluetooth
adb -s <host> shell reboot
```

**踩过一次的顺序错误**：先 `kill -9 com.android.bluetooth` 再 push —— 文件会在栈重新起来时被写回旧值，
表现为「明明改了 144B，重连枚举还是 65B」。判定方法就是 `report_descriptor` 的字节数没变。

### 3.4 验收（缺一不可）

```bash
# 1) 主机内核拿到的描述符字节数
adb -s <host> shell "wc -c < /sys/class/hidraw/hidraw0/device/report_descriptor"   # 三集合时代期望 144；四集合（2026-11-15 起）期望 229

# 2) 主机建了鼠标设备
adb -s <host> shell "cat /proc/bus/input/devices" | grep -A3 -i oppo   # Handlers 含 mouse0

# 3) 端到端：键盘、Consumer、鼠标各打一发
adb -s <host> shell "getevent -lt /dev/input/eventN"
# 期望：MSC_SCAN 00070016 + KEY_S / MSC_SCAN 000c0223 + KEY_HOMEPAGE / EV_REL REL_X REL_Y

# 4) 端到端：Report 4 手柄集合（四集合版本必验，144B 时代没有这一项）
adb -s <phone> logcat -s MoVoHid:D        # 手机侧应有 sendReport id=4 len=14 ...
adb -s <host> shell "cat /proc/bus/input/devices" | grep -A4 -i movo   # 应另有手柄/Joystick 节点（带 BTN / ABS）
adb -s <host> shell "getevent -lp /dev/input/eventN"                     # 用 -lp 先认出哪个节点声明了 BTN_A / ABS_X
adb -s <host> shell "getevent -lt /dev/input/eventN"                     # 按 A、推左摇杆、按「触摸板」
# 期望：EV_KEY（A 面键）+ EV_ABS（X/Y 轴）+ 触摸板按钮（bit18）；
#       三者全无 → 描述符仍是旧缓存，回 3.1 节 / 3.2.1 节删除配对重配
```

2026-11-14 坚果 H70 实测结果：描述符 144B、`Handlers=sysrq kbd mouse0 event10`、`REL=143`；
投影搜索框真实打出 `1sxqwhwer`；桌面键回首页；触控板指针模式连续 `REL_X/REL_Y` 且左键能打开卡片。

---

## 4. 完整排障过程（含每次误判）

按真实顺序记，重点是**怎么排除**，不是结论本身。

1. **怀疑版本**。用户说"装了最新版还是不生效"。
   `dumpsys package com.movo.input.dev | grep -E "versionName|versionCode|lastUpdateTime"` → 1.29.0 / 2034 / 19:42，
   与构建产物 `aapt dump badging` 一致 → 版本没问题，往下查行为。
2. **看手机发了什么**。`logcat -s MoVoHid:D` 有 `sendReport id=1 len=8 00 00 16 …`（S 键），说明 HID 通道活着。
3. **看主机收到什么**。`getevent` 只有 `EV_REL REL_Y 00000016` → 报文被当成鼠标位移解析。
4. **直接读主机描述符**。`report_descriptor` = **111 字节**，而手机日志里 `desc=65` → **两端不一致**，
   矛盾点锁定在主机侧缓存。
5. **排除抢注**。手机 `logcat` 里 `checkCallingUid(): caller UID doesn't match registered user UID`
   曾让人以为 `superli.btremote` / Bluke 抢了注册；`am force-stop` 这两个 App + 重启蓝牙后
   `registerApp accepted=true` 正常，排除。
6. **确认缓存内容**。`adb root` 后读 `bt_config.xml`：`HidSubClass=192(0xC0)` + `HidDescriptor` 111B，
   与第 3.2 节的闭源 App 描述符逐字节相同 → 这就是 2023 年那次配对留下的。
7. **清缓存**。删 10 行 `Tag="Hid*"` → push → `kill -9 com.android.bluetooth` → 重连，
   描述符变回 65B，键盘立刻正常（`MSC_SCAN 00070016 / KEY_S`）。**注意这一步能成是因为改动方向是"变小且栈没来得及写回"，
   不可靠**，后来恢复三集合时翻车，见第 3.3 节。
8. **加回三集合**。144B 写进去后重连仍是 65B → 才明白「栈活着时改文件无效」，改用
   `pm disable → push → pm enable → reboot`，一次成功。
9. **验收三条通路**：键盘（`KEY_S`）、Consumer（`KEY_HOMEPAGE`）、鼠标（`REL_X/REL_Y` + `BTN_LEFT`）。

期间还顺手排除的两个"伪原因"：

- **SDP subclass**：`registerApp(subclass=0x40)` 只影响主机给的图标/首选 profile，
  和 Report Descriptor 完全解耦；改成 `0xC0` 也不会让主机改解析方式。
- **主机设置里的"连接"按钮**：坚果 `com.jmgo.setting.x` 点已配对设备时
  `Preferred profiles = 0`，弹窗直接销毁，**不发任何 HID 请求**——必须手机侧 `BluetoothHidDevice.connect()` 发起。

---

## 5. UI / 调试手法上的坑

### 5.1 键盘被裁切（TV 横屏）

- 现象：右列「桌面」键窄了 31px、底部一行被切。
- 根因：`Center > FittedBox(fit: contain)` 在**宽度受限**时按高度缩放，画出来的板子超出父级约束，
  `RenderBox` 不会报错但像素被屏边切掉。
- 修法：外层 `SizedBox(width: min(boardW, c.maxWidth), height: min(boardH, c.maxHeight))` 夹死，
  `FittedBox` 改 `scaleDown`（只缩不放），整板单位 `u` 再乘 0.985 留 1.5% 余量。
- 教训：`contain` 会**放大**板子，导致渲染位置和语义坐标（`globalPosition`）不一致，点击全偏。

### 5.2 `uiautomator dump` 的 bounds 会过期

- 现象：按 dump 算坐标点 A，实际出来 S，一度以为是坐标偏移 bug。
- 实测：`input tap 653 524` → Flutter 收到 `globalPosition=(218,175)`，653/3=217.7，**完全吻合**。
- 根因：dump 是上一次的界面快照，Flutter 已经换了布局。
- 规矩：**定位按键只用真实截图量像素**，不用 dump 的 bounds；真要用就先 `dump` 再立刻 `screencap` 对齐。

### 5.3 顶栏 chip 插错位置

- 现象：新加的 `Compat` 开关点了没反应。
- 根因：插入点落在 `_vibrationChip(s),` 之后，把外层 `Row` 的子节点结构拆坏了，
  点击区域被别的 Widget 吃掉。
- 修法：按 `Row` 子节点顺序插，改完 `flutter analyze` 看括号与类型。

### 5.4 触控板默认展开

- 现象：一进键盘页触控板就是开着的，横屏下压掉一整列键。
- 修法：`openBtKeyboard` 不再传 `initialPadOpen`，默认收起，用户点左侧竖条再展开。

### 5.5 选主机列表：顺序 + 可滚动 + 竖屏

- `bondedDevices` 返回 `Set`，**顺序不保证**；13 台设备里坚果排第 10，旧弹层是不可滚动的 `Column`，
  后面几台点都点不到。
- 现在：独立的 `BtConnectScreen`（`ListView` 可滚动 + 手动 MAC 直连 + 记住上次主机），
  原生侧存 `host_history`（最多 12 条），**最后连上的排第一并标「上次使用」**，其余标「最近」。
- 这个页面是**竖屏**（列表是长条），横屏只在键盘页切。

### 5.6 兼容开关（`legacyHost`）

主机缓存一时清不掉的兜底：顶栏 `Std`/`Compat`。开启后键盘报文改写成
`id=2` 的 2 字节 `[修饰键, 键码]`（老 combo 描述符里键鼠被认成 ID2 的 2 字节键盘），
Consumer 报文直接丢弃。代价：桌面/返回/音量失效。**缓存清干净后应关掉。**

---

## 6. adb 调试本身的坑

| 坑 | 现象 | 处置 |
|---|---|---|
| 无线 adb daemon 随会话回收 | 下一条命令报 `device not found` | 每条命令内 `start-server` + `connect` + 操作，一次做完 |
| mDNS 名称端口会变 | 旧的 `IP:port` 连不上 | 用 `adb mdns services` 取当前名字/端口 |
| `getevent` 抓错节点 | 抓到 `AVRCP` 的 keycode，看着像"按键变成了媒体键" | `getevent -pl \| grep -B1 -i <机型>` 先确认；节点会随重连变化 |
| 后台 `getevent` 跨命令必断 | 文件里没内容或只有半截 | 同一条命令里 `connect + getevent + 触发 + 读文件` |
| Android 5.1 缺命令 | `svc bluetooth` / `cmd bluetooth_manager` / `dd bs=1M` / `restorecon` 都不存在 | 用 `pm enable|disable`、`settings`、字节数 `dd` |
| 主机设置没有"取消配对" | 定制设置只有"连接"，`com.android.settings/.bluetooth.BluetoothSettings` 直接 Error type 3 | 走 root 改 `bt_config.xml`（第 3.3 节） |
| 主机弹不出蓝牙开关 | 关了蓝牙后面板没有开关可点 | 改配置后 `reboot`，开机自启会读新配置 |
| 手机 `bondedDevices` 漏设备 | 列表里少一台 | 原生侧 `getRemoteDevice(address)` 兜底 + 手动 MAC 输入 |

---

## 7. 一键验收脚本

```bash
ADB=adb; PH=<phone-serial>; HOST=<host-ip>:5555

# 手机：注册信息
$ADB -s $PH logcat -c; $ADB -s $PH logcat -s MoVoHid:D

# 主机：描述符 + 设备节点
$ADB -s $HOST shell "wc -c < /sys/class/hidraw/hidraw0/device/report_descriptor"
$ADB -s $HOST shell "cat /proc/bus/input/devices" | grep -A3 -i oppo

# 主机：抓 40 个事件（另一条命令里按手机上的键）
$ADB -s $HOST shell "getevent -lt -c 40 /dev/input/eventN"
```

判读：`KEY_S` 出现 → 键盘通；`KEY_HOMEPAGE` → Consumer 通；`REL_X/REL_Y` → 鼠标通。
三者只要有一个变成 `EV_REL` 或干脆没有，回到第 2 节。

---

## 8. 调试痕迹还原清单

联调期间会在两端留下东西，收工前按这张表清干净（本次已全部执行）。

### 8.1 手机（无 root）

| 项 | 联调时改成 | 还原 |
|---|---|---|
| 息屏超时 | `settings put system screen_off_timeout 2147483647` | `300000`（5 分钟）或按个人习惯 |
| 充电常亮 | `settings put global stay_on_while_plugged_in 7` | 改回原值（本机原来是 `15`） |
| 自动旋转 | `settings put system accelerometer_rotation 0` | `1` |
| 强制旋转 | `settings put system user_rotation 0/1` | `0` |
| 屏幕密度 | `wm density 240/160/120` | `wm density reset` |
| 分辨率 | `wm size 2560x1600` / `2412x1500` | `wm size reset` |
| 截图与 dump | `/sdcard/*.png`、`/sdcard/ui*.xml` | 删除 |

> 这些改动都只影响当前用户，**重启不会自动复原**，必须手动改回。

### 8.2 主机（投影/电视）

| 项 | 联调时改成 | 还原 |
|---|---|---|
| 蓝牙服务被停用 | `pm disable com.android.bluetooth` | `pm enable com.android.bluetooth` + 确认进程在跑 |
| 蓝牙总开关 | `settings put global bluetooth_on 0` | `1` |
| HID 描述符缓存 | 改成 144B | **保留**（这就是修复结果）；原始备份在 `backup/jmgo_btcfg2/` |
| 临时抓包 | `/data/local/tmp/ev*.txt` | 删除 |
| 截图与 dump | `/sdcard/*.png`、`/sdcard/ui*.xml` | 删除 |

### 8.3 电脑

联调用的 `screenshots/`、`backup/` 都在仓库外/`.gitignore` 内，不入库；
`applicationIdSuffix = ".dev"` 已在发版前删除（包名回归 `com.movo.input`）。

---

## 9. 给现场的一句话

> 按键不对、光标不出来、滑动冒字母——先别改代码。
> 在主机上读一眼 `report_descriptor` 的字节数，跟我们注册的比；
> 不一样就让主机「忘记此设备」重配一次，八成当场好。
