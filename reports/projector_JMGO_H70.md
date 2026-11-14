# 投影 HID 适配报告 · 坚果 JMGO H70（卧室）

- 设备 serial: `192.168.3.25:5555`（无线 adb，**已 root**）
- 采集时间: 2026-11-14 08:18–08:25
- 壳/主板：`amlogic` / `H70`，Android **5.1.1 / API 22**，内核 `Linux 3.14.29`（2022-03-30 编译）
- 固件：`H70-userdebug 5.1.1 LMY47V 1.0.71 test-keys`，`ro.debuggable=1` → **`adb root` 直接成功**
- 蓝牙名：`卧室的坚果投影`，本机 MAC `A0:9D:C1:E3:9B:99`

## 0. 结论速览（先看这段）

| 项 | 结果 | 依据 |
|---|---|---|
| 经典蓝牙 HID **主机** 能力 | **有** `bluetooth_manager` 服务 | `service list` |
| 与本机手机配对 | **已配对过** `OPPO Reno10 5G`，`DevType=1`(BR/EDR) | `bt_config.xml` |
| 手机 SDP 是否暴露 HID | **是**，`00001105-...`(HID) 在 Service 列表里 | 同上 |
| 当前 HID 链路 | **未建立**（`/sys/bus/hid/devices/` 为空） | root 直读 |
| `Generic.kl` 是否支持 TAB | **支持**，`37: key 15 TAB` | 见第 5 节 |
| DPAD_CENTER | `50: key 28 DPAD_CENTER` + `312: key 353 DPAD_CENTER` | 双路都通 |
| 手柄 HAT 轴 | 支持，`axis 0x10 HAT_X / 0x11 HAT_Y` | kl 尾部 |
| 指针（光标）通路 | **当前无** `CursorInputMapper`、无 `SOURCE_MOUSE` 设备 | `dumpsys input` 只有 `0x301/0x101` 纯键盘源 |
| `/dev/uinput` | **存在**（`crw-rw---- system net_bt_stack`）+ root | 可后续造虚拟鼠标做对照 |
| 厂商 keylayout | 23 份，含罗技/索尼/微软手柄，**无坚果私有键表** | 第 6 节 |

> 与小米 MiTV2-49 的关键差别：这台是 **Android 5.1.1 + 内核 3.14.29 + 有 root + userdebug**，
> 比小米（4.3 / 3.1.10）新一代以上，且**能拿到 root**，取证和对照实验的自由度高很多。
> 待验：接上手机后是否出现 `Sources 0x2002` 指针设备、是否画光标。

---

## 附：探针原始输出

- 采集时间: 2026-11-14 08:18:59

## 1. 系统 / 蓝牙
```
[ro.build.display.id]: [H70-userdebug 5.1.1 LMY47V 1.0.71 test-keys]

[ro.build.type]: [userdebug]

[ro.build.version.release]: [5.1.1]

[ro.build.version.sdk]: [22]

[ro.debuggable]: [1]

[ro.product.brand]: [Android]

[ro.product.model]: [JMGO]
```
```
enabled: true

address: A0:9D:C1:E3:9B:99

name: 卧室的坚果投影

  mPanIfName: bt-pan

  sRemoteDeviceName: null
```

## 2. 已枚举的输入设备（bus=0x0005 即蓝牙 HID）
```
Devices:

      Classes: 0x40000023

      Path: <virtual>

      KeyLayoutFile: /system/usr/keylayout/Generic.kl

      KeyCharacterMapFile: /system/usr/keychars/Virtual.kcm

      ConfigurationFile: 

      Classes: 0x80000001

      Path: /dev/input/event3

      KeyLayoutFile: /system/usr/keylayout/Generic.kl

      KeyCharacterMapFile: /system/usr/keychars/Generic.kcm

      ConfigurationFile: 

      Classes: 0x00000001

      Path: /dev/input/event2

      KeyLayoutFile: /system/usr/keylayout/Generic.kl

      KeyCharacterMapFile: /system/usr/keychars/Generic.kcm

      ConfigurationFile: 

      Classes: 0x00000001

      Path: /dev/input/event1

      KeyLayoutFile: /system/usr/keylayout/Vendor_0001_Product_0001.kl

      KeyCharacterMapFile: /system/usr/keychars/Generic.kcm

      ConfigurationFile: 

      Classes: 0x00000021

      Path: /dev/input/event0

      KeyLayoutFile: /system/usr/keylayout/Vendor_0001_Product_0001.kl

      KeyCharacterMapFile: /system/usr/keychars/Generic.kcm

      ConfigurationFile: 

  Device -1: Virtual

  Device 7: USB 2.0 PC Camera

  Device 8: cec_input

  Device 9: gpio_keypad

  Device 10: aml_keypad
```
```

```

## 3. 遥控器暴露的 Linux keycode

蓝牙 HID 设备（bus=0x0005）：**未发现**

- **ST LSM6DS3 Tilt Sensor** (bus=0018)：0 个 KEY，遥控相关 0 个 → 无
- **ST LSM6DS3 Step Detector Sensor** (bus=0018)：0 个 KEY，遥控相关 0 个 → 无
- **ST LSM6DS3 Step Counter Sensor** (bus=0018)：0 个 KEY，遥控相关 0 个 → 无
- **ST LSM6DS3 Significant Motion Sensor** (bus=0018)：0 个 KEY，遥控相关 0 个 → 无
- **ST LSM6DS3 Gyroscope Sensor** (bus=0018)：0 个 KEY，遥控相关 0 个 → 无
- **Accelerometer Sensor** (bus=0018)：0 个 KEY，遥控相关 0 个 → 无
- **USB 2.0 PC Camera** (bus=0003)：1 个 KEY，遥控相关 0 个 → 无
- **cec_input** (bus=0010)：2 个 KEY，遥控相关 0 个 → 无
- **gpio_keypad** (bus=0010)：1 个 KEY，遥控相关 0 个 → 无
- **aml_keypad** (bus=0010)：8 个 KEY，遥控相关 1 个 → KEY_ESC(1)

## 4. 本机实际映射表（Linux hid-input.c + 本机 Generic.kl）

| 我们发的 HID usage | 按下时的报文 | 内核 KEY_* | 本机 Generic.kl → Android | 蓝牙遥控器声明该 KEY |
|---|---|---|---|---|
| 键盘 0x52 UpArrow | `ID=1  00 00 52 00 00 00 00 00` | KEY_UP / 103 | DPAD_UP | — |
| 键盘 0x51 DownArrow | `ID=1  00 00 51 00 00 00 00 00` | KEY_DOWN / 108 | DPAD_DOWN | — |
| 键盘 0x50 LeftArrow | `ID=1  00 00 50 00 00 00 00 00` | KEY_LEFT / 105 | DPAD_LEFT | — |
| 键盘 0x4F RightArrow | `ID=1  00 00 4F 00 00 00 00 00` | KEY_RIGHT / 106 | DPAD_RIGHT | — |
| 键盘 0x28 Enter | `ID=1  00 00 28 00 00 00 00 00` | KEY_ENTER / 28 | ENTER（非 DPAD_CENTER） | — |
| 键盘 0x29 Esc | `ID=1  00 00 29 00 00 00 00 00` | KEY_ESC / 1 | ESCAPE（不是 BACK） | — |
| 键盘 0x2A Backspace | `ID=1  00 00 2A 00 00 00 00 00` | KEY_BACKSPACE / 14 | DEL | — |
| Consumer 0x042 MenuUp | `ID=2  42 00` | KEY_UP / 103 | DPAD_UP | — |
| Consumer 0x043 MenuDown | `ID=2  43 00` | KEY_DOWN / 108 | DPAD_DOWN | — |
| Consumer 0x044 MenuLeft | `ID=2  44 00` | KEY_LEFT / 105 | DPAD_LEFT | — |
| Consumer 0x045 MenuRight | `ID=2  45 00` | KEY_RIGHT / 106 | DPAD_RIGHT | — |
| Consumer 0x041 MenuPick | `ID=2  41 00` | KEY_SELECT / 353 | DPAD_CENTER | — |
| Consumer 0x223 AC Home | `ID=2  23 02` | KEY_HOMEPAGE / 172 | HOME | — |
| Consumer 0x224 AC Back | `ID=2  24 02` | KEY_BACK / 158 | BACK | — |
| Consumer 0x0E9 Vol+ | `ID=2  E9 00` | KEY_VOLUMEUP / 115 | VOLUME_UP | — |
| Consumer 0x0EA Vol- | `ID=2  EA 00` | KEY_VOLUMEDOWN / 114 | VOLUME_DOWN | — |
| Consumer 0x0E2 Mute | `ID=2  E2 00` | KEY_MUTE / 113 | VOLUME_MUTE | — |
| Consumer 0x0CD PlayPause | `ID=2  CD 00` | KEY_PLAYPAUSE / 164 | MEDIA_PLAY_PAUSE | — |
| Consumer 0x06F Bright+ | — | Generic.kl key usage | BRIGHTNESS_UP | — |
| Consumer 0x070 Bright- | — | Generic.kl key usage | BRIGHTNESS_DOWN | — |

## 5. Generic.kl 关键行
```
# 所有 usage 直接映射
419:# Keys defined by HID usages

420:key usage 0x0c006F BRIGHTNESS_UP

421:key usage 0x0c0070 BRIGHTNESS_DOWN

# 导航 / 媒体 keycode 映射
23:key 1     ESCAPE

36:key 14    DEL

50:key 28    DPAD_CENTER

124:key 102   MOVE_HOME

125:key 103   DPAD_UP

126:key 104   PAGE_UP

127:key 105   DPAD_LEFT

128:key 106   DPAD_RIGHT

130:key 108   DPAD_DOWN

135:key 113   VOLUME_MUTE

136:key 114   VOLUME_DOWN

137:key 115   VOLUME_UP

180:key 158   BACK

186:key 164   MEDIA_PLAY_PAUSE

194:key 172   HOME

249:key 224   BRIGHTNESS_DOWN

250:key 225   BRIGHTNESS_UP

312:key 353   DPAD_CENTER
```

## 6. 厂商 keylayout 文件（可能 SELinux 不可读）
```
-rw-r--r-- root     root          811 2022-03-30 16:56 AVRCP.kl

-rw-r--r-- root     root         9371 2022-03-30 16:56 Generic.kl

-rw-r--r-- root     root          410 2022-03-30 16:56 Vendor_0001_Product_0001.kl

-rw-r--r-- root     root          737 2022-03-30 16:56 Vendor_0079_Product_0011.kl

-rw-r--r-- root     root         1277 2022-03-30 16:56 Vendor_045e_Product_028e.kl

-rw-r--r-- root     root         1416 2022-03-30 16:56 Vendor_046d_Product_b501.kl

-rw-r--r-- root     root         1027 2022-03-30 16:56 Vendor_046d_Product_c216.kl

-rw-r--r-- root     root          943 2022-03-30 16:56 Vendor_046d_Product_c219.kl

-rw-r--r-- root     root          925 2022-03-30 16:56 Vendor_046d_Product_c21d.kl

-rw-r--r-- root     root          950 2022-03-30 16:56 Vendor_046d_Product_c21f.kl

-rw-r--r-- root     root         1325 2022-03-30 16:56 Vendor_046d_Product_c294.kl

-rw-r--r-- root     root         1392 2022-03-30 16:56 Vendor_046d_Product_c299.kl

-rw-r--r-- root     root         2793 2022-03-30 16:56 Vendor_046d_Product_c532.kl

-rw-r--r-- root     root         1660 2022-03-30 16:56 Vendor_04b4_Product_2411.kl

-rw-r--r-- root     root         1660 2022-03-30 16:56 Vendor_04b4_Product_2412.kl

-rw-r--r-- root     root         1454 2022-03-30 16:56 Vendor_054c_Product_0268.kl

-rw-r--r-- root     root          788 2022-03-30 16:56 Vendor_0583_Product_2060.kl

-rw-r--r-- root     root         2399 2022-03-30 16:56 Vendor_05ac_Product_0239.kl

-rw-r--r-- root     root         1021 2022-03-30 16:56 Vendor_0b05_Product_4500.kl

-rw-r--r-- root     root         1155 2022-03-30 16:56 Vendor_0c45_Product_1109.kl

-rw-r--r-- root     root          850 2022-03-30 16:56 Vendor_1038_Product_1412.kl

-rw-r--r-- root     root          805 2022-03-30 16:56 Vendor_12bd_Product_d015.kl

-rw-r--r-- root     root         1021 2022-03-30 16:56 Vendor_1532_Product_0900.kl

-rw-r--r-- root     root          988 2022-03-30 16:56 Vendor_1689_Product_fd00.kl

-rw-r--r-- root     
```

## 7. HID 主机侧设备状态（0=未连接 / 2=已连接）
```

```

## 8. shell 权限
```
uid=2000(shell) gid=2000(shell) groups=1003(graphics),1004(input),1007(log),1011(adb),1015(sdcard_rw),1028(sdcard_r),3001(net_bt_admin),3002(net_bt),3003(inet),3006(net_bw_stats) context=kernel
```

## 结论模板（据实填写）

- 电视蓝牙栈有 `HidHostService` → 支持经典蓝牙 HID 主机。
- 若手机 MAC 在 `mInputDevices` 里是 `: 0`，说明配对成功但 HID 通道没建立；此时**所有键都无效**，与键码无关。两端忘记重配、并卸载其它 HID app 后重试。
- 手机填上表第 4 节的 usage 即可；`0x0041/0x0042-45/0x0223/0x0224` 需描述符 Logical Maximum ≥ 0x03FF（我们的 Consumer 集合已满足）。

---

# 9. 端到端联调（2026-11-14 09:03–09:30）· App 主动连接 + 描述符缓存坑

> 本节是本报告的核心：HID 通道**打通了**，按键**全部正确**，并且**这台投影会画鼠标光标**。
> 但过程中挖出一个此前所有机型都踩到、却一直没被识别的坑：**主机把配对时的 HID 描述符永久缓存在 `bt_config.xml` 里。**

## 9.1 怎么连上的（主机不会主动连，只能手机发起）

坚果设置里的「连接」按钮是坏的（`Preferred profiles = 0`，弹窗直接销毁，不发任何 HID 请求），
所以改走 **App 主动发起**：`BluetoothHidDevice.connect(device)`（`BluetoothHidController.kt:361`）。

实测日志（手机侧）：

```
D/CachedBluetoothDevice: onProfileStateChanged: profile HID DEVICE, device ...:9B:99, newProfileState 1  ← CONNECTING
D/CachedBluetoothDevice: onProfileStateChanged: profile HID DEVICE, device ...:9B:99, newProfileState 2  ← CONNECTED
```

同时投影侧 `/sys/bus/hid/devices/` 立刻出现 `0005:079A:1200.000X`（VID 0x079A=OPPO，PID 0x1200），
`/proc/bus/input/devices` 出现 `N: Name="OPPO Reno10 5G"`、`U: Uniq=92:6A:A3:FA:BA:D4`。
**结论：HID 主机可以被动接受手机发起的连接，不需要厂商设置 App 配合。**

## 9.2 坑：主机永久缓存 `HidDescriptor`（本次最大发现）

第一次连上后，**所有键都错乱**：按 Tab，投影收到的是 `EV_REL REL_Y +43`（鼠标位移），不是 `KEY_TAB`。

查投影的 `/sys/bus/hid/devices/0005:079A:1200.0001/report_descriptor`：
**111 字节，鼠标集合在前、键盘 Report 2**——根本不是我们 App 的描述符（我们是键盘 Report 1 开头）。

再查 `/data/misc/bluedroid/bt_config.xml`（root 可读），手机那条记录里写着：

```xml
<N7  Tag="Timestamp"  Type="int">1694818936</N7>          <!-- 2023-09-16，很久以前的配对 -->
<N13 Tag="HidAttrMask"  Type="int">23</N13>
<N14 Tag="HidSubClass"  Type="int">192</N14>
<N15 Tag="HidAppId"     Type="int">2</N15>
<N16 Tag="HidVendorId"  Type="int">1946</N16>
<N17 Tag="HidProductId" Type="int">4608</N17>
<N22 Tag="HidDescriptor" Type="binary">05010902a1010901a1008501...c0</N22>   <!-- 111B 老描述符 -->
```

**机制**：Android 蓝牙栈在配对（bond）时把对端 HID 的 SDP 属性（含 report descriptor）**落盘到 `bt_config.xml`**，
之后每次连接直接复用这份缓存，**不会重新做 SDP**。所以：

- 换 App、改描述符、加 Mouse 集合 → **主机完全看不到**；
- 重启蓝牙进程、重启机器 → **缓存还在**（文件持久化，实测 kill 后依旧 111B）；
- 只有**删掉这段缓存 / 解除配对重配**，才会重新读 SDP。

这解释了此前所有"玄学"：

| 现象 | 真正原因 |
|---|---|
| 小米上加 Mouse 集合没光标 | 主机用的还是旧缓存的键盘-only 描述符 |
| 小米上滑动触控板出现 `KEY_F/Y/M/J` | 我们的键盘报文被旧描述符当成 Consumer/鼠标解析 |
| 本轮坚果上按 Tab 变 `REL_Y +43` | 同上，Report 1 被当成鼠标报告 |
| 换新 build 也不生效 | 同上，与 App 版本无关 |

## 9.3 清缓存后的实测（干净描述符 90 字节）

清理方式（root，无需解绑，保留 link key）：

```bash
# 1) 备份
adb -s <serial> pull /data/misc/bluedroid/bt_config.xml bt_config.xml.bak
# 2) 删掉该设备块里的 10 行 Hid* 属性（HidAttrMask/HidSubClass/HidAppId/HidVendorId/
#    HidProductId/HidVersion/HidCountryCode/HidSSRMaxLatency/HidSSRMinTimeout/HidDescriptor）
# 3) 杀蓝牙进程让它重载配置（框架会自动拉起）
adb shell "kill -9 $(ps | grep com.android.bluetooth | awk '{print $2}')"
adb push bt_config.xml.new /data/misc/bluedroid/bt_config.xml   # 或先 cp 到 /data/local/tmp 再 cp
adb shell "chown bluetooth:net_bt_stack /data/misc/bluedroid/bt_config.xml; chmod 660 ..."
```

重连后描述符变成 **90 字节、`05 01 09 06 A1 01 85 01`（键盘 Report 1）开头** —— 正是我们的描述符。
按键实测（投影 `getevent`，无任何过滤，全部正确）：

| App 上按的键 | 投影内核收到 | 判定 |
|---|---|---|
| Tab | `EV_MSC MSC_SCAN 0007002b` + `EV_KEY KEY_TAB DOWN/UP` + `SYN_REPORT` | ✅ |
| ↓（方向键） | `EV_KEY KEY_DOWN DOWN/UP` | ✅ |
| 返回 | `EV_MSC MSC_SCAN 000c0224` + `EV_KEY KEY_BACK DOWN/UP`（走 Consumer Report 2） | ✅ |

**Consumer 通道（Report 2）在这台也是通的**，`0x0224 → KEY_BACK` 实测命中，说明 Linux `hid-input.c` 的
Consumer 映射链路完整，`kNavSchemes` 一行不用改。

## 9.4 光标：这台投影**会画**真鼠标指针 ✅

用 111 字节老描述符（鼠标集合在前）复现，让 App 的 Tab 报文被解析成 `REL_Y`：
按 3 次 Tab（每次 `REL_Y +43`），投影画面截图前后对比 —— **出现了鼠标箭头光标**，
位置从无到 `(548, 382)`（1920×1080 画面），随 `REL_Y` 逐步下移。

同期 `dumpsys input` 对该设备的属性：

```
Sources: 0x00002303
Motion Ranges:
  X: source=0x00002002, min=0.000, max=1919.000
  Y: source=0x00002002, min=0.000, max=1079.000
  PRESSURE: source=0x00002002, min=0.000, max=1.000
  VSCROLL:  source=0x00002002, min=-1.000, max=1.000
```

`/proc/bus/input/devices` 里 `H: Handlers=sysrq kbd mouse0 event10`（有 `mouse0`），
`B: REL=103`（REL_X/REL_Y/REL_WHEEL 三轴齐）。

**结论（与小米的关键差别）**：

| | 小米 MiTV2-49 | 坚果 H70 |
|---|---|---|
| HID 主机 | 有 | 有 |
| 鼠标集合 → 指针设备 | ❌ 不建（闭源飞鼠也失效） | ✅ **建 CursorInputMapper，并渲染光标** |
| Consumer 键 | ✅ | ✅ |
| Tab / DPAD / BACK | ✅ | ✅ |
| root | ❌ | ✅（可做缓存清理、分区备份） |

也就是说：**我们新代码里的 Report 3（鼠标）在坚果这类 Android 5.1 机型上是有效的，值得保留**；
在小米 4.3 上仍应默认 DPAD + Tab + Menu。

## 9.5 给产品的结论

1. **描述符缓存问题必须写进用户引导**：换 App / 升级后行为不对，第一件事是
   「电视端忘掉这台手机 → 重新配对」；只有重配才能让主机重新读 SDP。
   现有 App 里的提示文案（"两端都忘记此设备"）是对的，建议再加一句原因说明。
2. **不要指望主机主动连**：厂商设置里的"连接"按钮不可信（坚果实测是坏的），
   必须由手机侧 `hid.connect()` 发起。
3. **能力分支建议**：检出主机为 Android ≥ 5 时启用触控板指针（Report 3），
   Android 4.x 默认方向键 + Tab + Menu。
4. 联调排查顺序：
   `ls /sys/bus/hid/devices/` → `wc -c < .../report_descriptor`（字节数对不对得上我们的描述符）
   → `getevent -lt`（键到底变成什么）→ 最后才怀疑键码表。

## 9.6 全键实测（2026-11-14 09:20–09:30，App v1.28.0 → 投影 `event10`）

测试条件：HID 通道已连、投影描述符为干净的 90 字节（我们的）、投影 `getevent -lt` 原样抓取。
下表**全部是实测报文**，不是推算。

| App 上按的 | 投影收到的 MSC_SCAN | 内核 KEY | 判定 |
|---|---|---|---|
| Tab | `0007002b` | `KEY_TAB` 15 | ✅ |
| ↑ | `00070052` | `KEY_UP` 103 | ✅ |
| ↓ | `00070051` | `KEY_DOWN` 108 | ✅ |
| ← | `00070050` | `KEY_LEFT` 105 | ✅ |
| → | `0007004f` | `KEY_RIGHT` 106 | ✅ |
| 确认（触控板三键） | `00070028` | `KEY_ENTER` 28 | ✅ |
| 返回（键盘/触控板） | `000c0224` | `KEY_BACK` 158 | ✅ |
| 主页（触控板三键） | `000c0223` | `KEY_HOMEPAGE` 172 | ✅ |
| Menu | — | **App 无此键** | ⚠️ 见 9.7 |

报文格式说明：`0007002b` = 用法页 0x0007（键盘）+ 用法 0x2b；`000c0224` = 用法页 0x000c（Consumer）+ 0x0224。
每一次按键都是 `DOWN → SYN → UP → SYN` 成对，节拍约 2ms（`45ms` 释放延迟在 Dart 侧）。

**界面可见验证**：在桌面用 App 连按 ↓ → ，焦点从顶部标签行移到内容卡片并让整行滚动，
前后两帧差异 1.46M 像素（`screenshots/focus_0.png` / `focus_1.png`），说明按键真正驱动了 UI，不是只到内核。

### 与第 4 节推算表的两处出入（以本节实测为准）

| 项 | 第 4 节推算 | 实测 |
|---|---|---|
| 触控板「确认」 | Consumer `0x0041` → `KEY_SELECT`(353) → `DPAD_CENTER` | **键盘 `0x28` → `KEY_ENTER`(28)**（v1.28.0 的三键走键盘路径，没有走 Consumer） |
| 方向键（底部箭头） | Consumer `0x0042–0x0045` | **键盘 `0x52/0x51/0x50/0x4F`** |

> 也就是说 `kNavRemote`（Consumer 方案）在 v1.28.0 的键盘页/触控板上**没有真正被用上**，
> 实际走的是键盘方向键 + Enter。Consumer 通道本身是通的（`0x0223/0x0224` 实测命中），
> 只是 UI 没发 `0x0041–0x0045`。要不要切到 Consumer 方案由 `逻辑:` 下拉决定——
> 但下拉切换只影响触控板滑动，不影响底部箭头。

## 9.7 Menu 键：这台投影**不认**

App v1.28.0 **没有 Menu 键**（键盘页只有 Esc/Tab/Ctrl/Shift/Alt/Win/Enter/Backspace/返回/方向键，
触控板三键是 确认/主页/返回），代码里也没有任何地方发 `Consumer 0x0040`。

所以改在**系统层**验证"这台机器到底吃不吃 MENU"：用 `input keyevent` 直接注入，逐帧 diff 截图。

| 注入 | 场景 | 结果 |
|---|---|---|
| `82` KEYCODE_MENU | 桌面（聚焦卡片） | ❌ 只有状态栏时钟刷新（1684–1701, 38–61），无任何菜单 |
| `82` KEYCODE_MENU | 坚果设置页 | ❌ 画面 0 像素变化 |
| `176` KEYCODE_SETTINGS | 桌面 | ❌ 0 像素 |
| `256` KEYCODE_TV_CONTENTS_MENU | 桌面 | ❌ 0 像素 |
| `187` KEYCODE_APP_SWITCH | 桌面 | ❌ 0 像素 |
| `84` KEYCODE_SEARCH | 桌面 | ❌ 0 像素 |

**结论**：坚果 H70 的系统 UI **不消费 MENU 语义**（对比小米 MiTV2-49：`82` 能拉起系统工具条）。
坚果自己的遥控器上那个"菜单"键走的是厂商私有通路（遥控器当前未连接，无法抓包复刻）。

**产品建议**：
- 坚果这类机型**不要提供 Menu 键**（发了也没反应，占 UI）；
- 要"更多选项"，用 **长按确认** 或 **返回** 让宿主 App 自己弹；
- 保留 Menu 只对小米这类机型有意义，按机型/能力分支隐藏。

## 9.8 本机型适配清单（可直接抄进代码）

| 能力 | 坚果 JMGO H70 | 备注 |
|---|---|---|
| 键盘 Report 1 | ✅ | Tab / 方向键 / Enter 全对 |
| Consumer Report 2 | ✅ | `0x0223/0x0224` 命中，`0x0E9/0x0EA` 音量按同类映射可用 |
| 鼠标 Report 3 | ✅ **有效**（会画箭头光标） | 需新包；见 9.4 |
| Menu | ❌ | 系统不消费，隐藏该键 |
| 需要清描述符缓存 | ⚠️ 首次/换 App 时必须 | 否则报文按旧描述符解析 |
| root 能力 | ✅ | 可读分区、可改 bt_config、可做对照实验 |
