# 电视 HID 适配报告

- 设备 serial: `192.168.3.61:5555`
- 采集时间: 2026-11-13 16:42:33

## 1. 系统 / 蓝牙
```
[ro.build.display.id]: [KANT-350C 4.2.0.128(C00E505R1P504)]
[ro.build.type]: [user]
[ro.build.version.emui]: [EmotionUI_12.0.0]
[ro.build.version.release]: [10]
[ro.build.version.sdk]: [29]
[ro.debuggable]: [0]
[ro.product.brand]: [HUAWEI]
[ro.product.model]: [KANT-350C]
```
```
enabled: true
  state: ON
  address: C4:2B:44:**:**:**
  name: 主卧的智慧屏
  time since enabled: 07:32:35.795
  Name: 主卧的智慧屏
  Address: C4:2B:**:**:**:66
  State: ON
  A2dpOffloadEnabled: false
  Bonded devices:
Profile: HidHostService
Profile: HidDeviceService
  isInbandRingingEnabled: true
```

## 2. 已枚举的输入设备（bus=0x0005 即蓝牙 HID）
```
Devices:
      Classes: 0x40000023
      Path: <virtual>
      KeyLayoutFile: /system/usr/keylayout/Generic.kl
      KeyCharacterMapFile: /system/usr/keychars/Virtual.kcm
      ConfigurationFile: 
      Classes: 0x00000003
      Path: /dev/input/event3
      KeyLayoutFile: /system/usr/keylayout/Generic.kl
      KeyCharacterMapFile: /vendor/usr/keychars/Generic.kcm
      ConfigurationFile: 
      Classes: 0x00000014
      Path: /dev/input/event2
      KeyLayoutFile: 
      KeyCharacterMapFile: 
      ConfigurationFile: /system/usr/idc/qwerty.idc
      Classes: 0x00000008
      Path: /dev/input/event1
      KeyLayoutFile: 
      KeyCharacterMapFile: 
      ConfigurationFile: 
      Classes: 0x00000077
      Path: /dev/input/event0
      KeyLayoutFile: /system/usr/keylayout/Generic.kl
      KeyCharacterMapFile: /vendor/usr/keychars/Generic.kcm
      ConfigurationFile: 
      Classes: 0x00000421
      Path: /dev/input/event4
      KeyLayoutFile: /vendor/usr/keylayout/Vendor_7d02_Product_0002.kl
      KeyCharacterMapFile: /vendor/usr/keychars/Generic.kcm
      ConfigurationFile: /vendor/usr/idc/Vendor_7d02_Product_0002.idc
  Unattached video devices:
  Device -1: Virtual
  Device 1: Hi Keypad
  Device 2: qwerty
  Device 3: Hi mouse
  Device 4: Hi keyboard
  Device 17: HDRC-BV1
```
```
total 0
lrwxrwxrwx 1 root root 0 2026-11-13 16:38 0005:7D02:0002.000D -> ../../../devices/virtual/misc/uhid/0005:7D02:0002.000D
```

## 3. 遥控器暴露的 Linux keycode

蓝牙 HID 设备（bus=0x0005）：**HDRC-BV1**

- **HDRC-BV1** (bus=0005)：181 个 KEY，遥控相关 16 个 → KEY_ESC(1), KEY_BACKSPACE(14), KEY_ENTER(28), KEY_HOME(102), KEY_UP(103), KEY_PAGEUP(104), KEY_LEFT(105), KEY_RIGHT(106), KEY_END(107), KEY_DOWN(108), KEY_DELETE(111), KEY_MUTE(113), KEY_VOLUMEDOWN(114), KEY_VOLUMEUP(115), KEY_BACK(158), KEY_HOMEPAGE(172)
- **Hi Keypad** (bus=0006)：254 个 KEY，遥控相关 19 个 → KEY_ESC(1), KEY_BACKSPACE(14), KEY_ENTER(28), KEY_HOME(102), KEY_UP(103), KEY_PAGEUP(104), KEY_LEFT(105), KEY_RIGHT(106), KEY_END(107), KEY_DOWN(108), KEY_DELETE(111), KEY_MUTE(113), KEY_VOLUMEDOWN(114), KEY_VOLUMEUP(115), KEY_BACK(158), KEY_MEDIA_PLAY_PAUSE(160), KEY_HOMEPAGE(172), KEY_BRIGHTNESS_DOWN(224), KEY_BRIGHTNESS_UP(225)
- **qwerty** (bus=0000)：1 个 KEY，遥控相关 0 个 → 无
- **Hi mouse** (bus=0000)：5 个 KEY，遥控相关 0 个 → 无
- **Hi keyboard** (bus=0000)：766 个 KEY，遥控相关 20 个 → KEY_ESC(1), KEY_BACKSPACE(14), KEY_ENTER(28), KEY_HOME(102), KEY_UP(103), KEY_PAGEUP(104), KEY_LEFT(105), KEY_RIGHT(106), KEY_END(107), KEY_DOWN(108), KEY_DELETE(111), KEY_MUTE(113), KEY_VOLUMEDOWN(114), KEY_VOLUMEUP(115), KEY_BACK(158), KEY_MEDIA_PLAY_PAUSE(160), KEY_HOMEPAGE(172), KEY_BRIGHTNESS_DOWN(224), KEY_BRIGHTNESS_UP(225), KEY_SELECT(353)

## 4. 本机实际映射表（Linux hid-input.c + 本机 Generic.kl）

| 我们发的 HID usage | 按下时的报文 | 内核 KEY_* | 本机 Generic.kl → Android | 蓝牙遥控器声明该 KEY |
|---|---|---|---|---|
| 键盘 0x52 UpArrow | `ID=1  00 00 52 00 00 00 00 00` | KEY_UP / 103 | DPAD_UP | ✅ |
| 键盘 0x51 DownArrow | `ID=1  00 00 51 00 00 00 00 00` | KEY_DOWN / 108 | DPAD_DOWN | ✅ |
| 键盘 0x50 LeftArrow | `ID=1  00 00 50 00 00 00 00 00` | KEY_LEFT / 105 | DPAD_LEFT | ✅ |
| 键盘 0x4F RightArrow | `ID=1  00 00 4F 00 00 00 00 00` | KEY_RIGHT / 106 | DPAD_RIGHT | ✅ |
| 键盘 0x28 Enter | `ID=1  00 00 28 00 00 00 00 00` | KEY_ENTER / 28 | ENTER（非 DPAD_CENTER） | ✅ |
| 键盘 0x29 Esc | `ID=1  00 00 29 00 00 00 00 00` | KEY_ESC / 1 | ESCAPE（不是 BACK） | ✅ |
| 键盘 0x2A Backspace | `ID=1  00 00 2A 00 00 00 00 00` | KEY_BACKSPACE / 14 | DEL | ✅ |
| Consumer 0x042 MenuUp | `ID=2  42 00` | KEY_UP / 103 | DPAD_UP | ✅ |
| Consumer 0x043 MenuDown | `ID=2  43 00` | KEY_DOWN / 108 | DPAD_DOWN | ✅ |
| Consumer 0x044 MenuLeft | `ID=2  44 00` | KEY_LEFT / 105 | DPAD_LEFT | ✅ |
| Consumer 0x045 MenuRight | `ID=2  45 00` | KEY_RIGHT / 106 | DPAD_RIGHT | ✅ |
| Consumer 0x041 MenuPick | `ID=2  41 00` | KEY_SELECT / 353 | DPAD_CENTER | — |
| Consumer 0x223 AC Home | `ID=2  23 02` | KEY_HOMEPAGE / 172 | HOME | ✅ |
| Consumer 0x224 AC Back | `ID=2  24 02` | KEY_BACK / 158 | BACK | ✅ |
| Consumer 0x0E9 Vol+ | `ID=2  E9 00` | KEY_VOLUMEUP / 115 | VOLUME_UP | ✅ |
| Consumer 0x0EA Vol- | `ID=2  EA 00` | KEY_VOLUMEDOWN / 114 | VOLUME_DOWN | ✅ |
| Consumer 0x0E2 Mute | `ID=2  E2 00` | KEY_MUTE / 113 | VOLUME_MUTE | ✅ |
| Consumer 0x0CD PlayPause | `ID=2  CD 00` | KEY_PLAYPAUSE / 164 | MEDIA_PLAY_PAUSE | — |
| Consumer 0x06F Bright+ | — | Generic.kl key usage | BRIGHTNESS_UP | — |
| Consumer 0x070 Bright- | — | Generic.kl key usage | BRIGHTNESS_DOWN | — |

## 5. Generic.kl 关键行
```
# 所有 usage 直接映射
440:# Keys defined by HID usages
441:key usage 0x0c006F BRIGHTNESS_UP
442:key usage 0x0c0070 BRIGHTNESS_DOWN

# 导航 / 媒体 keycode 映射
23:key 1     ESCAPE
36:key 14    DEL
50:key 28    ENTER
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
260:key 224   BRIGHTNESS_DOWN
261:key 225   BRIGHTNESS_UP
324:key 353   DPAD_CENTER
```

## 6. 厂商 keylayout 文件（可能 SELinux 不可读）
```
/system/usr/keylayout/:
total 224
-rw-r--r-- 1 root root  811 2018-08-08 00:01 AVRCP.kl
-rw-r--r-- 1 root root 9799 2018-08-08 00:01 Generic.kl
-rw-r--r-- 1 root root  810 2018-08-08 00:01 Vendor_0079_Product_0011.kl
-rw-r--r-- 1 root root 1543 2018-08-08 00:01 Vendor_045e_Product_028e.kl
-rw-r--r-- 1 root root 1568 2018-08-08 00:01 Vendor_045e_Product_02d1.kl
-rw-r--r-- 1 root root 1402 2018-08-08 00:01 Vendor_045e_Product_02e0.kl
-rw-r--r-- 1 root root 1341 2018-08-08 00:01 Vendor_045e_Product_02e3.kl
-rw-r--r-- 1 root root 1568 2018-08-08 00:01 Vendor_045e_Product_02ea.kl
-rw-r--r-- 1 root root 1574 2018-08-08 00:01 Vendor_045e_Product_02fd.kl
-rw-r--r-- 1 root root 1416 2018-08-08 00:01 Vendor_046d_Product_b501.kl
-rw-r--r-- 1 root root 1027 2018-08-08 00:01 Vendor_046d_Product_c216.kl
-rw-r--r-- 1 root root  943 2018-08-08 00:01 Vendor_046d_Product_c219.kl
-rw-r--r-- 1 root root  925 2018-08-08 00:01 Vendor_046d_Product_c21d.kl
-rw-r--r-- 1 root root  950 2018-08-08 00:01 Vendor_046d_Product_c21f.kl
-rw-r--r-- 1 root root 1325 2018-08-08 00:01 Vendor_046d_Product_c294.kl
-rw-r--r-- 1 root root 1392 2018-08-08 00:01 Vendor_046d_Product_c299.kl
-rw-r--r-- 1 root root 2793 2018-08-08 00:01 Vendor_046d_Product_c532.kl
-rw-r--r-- 1 root root 1560 2018-08-08 00:01 Vendor_054c_Product_0268.kl
-rw-r--r-- 1 root root 1411 2018-08-08 00:01 Vendor_054c_Product_0268_Version_8000.kl
-rw-r--r-- 1 root root 1411 2018-08-08 00:01 Vendor_054c_Product_0268_Version_8100.kl
-rw-r--r-- 1 root root 1393 2018-08-08 00:01 Vendor_054c_Product_0268_Version_8111.kl
-rw-r--r-- 1 root root 1745 2018-08-08 00:01 Vendor_054c_Product_05c4.kl
-rw-r--r-- 1 root root 1690 2018-08-08 00:01 Vendor_054c_Product_05c4_Version_8000.kl
-rw-r--r-- 1 root root 1690 2018-08-08 00:01 Vendor_054c_Product_05c4_Version_8100.kl
-rw-r--r-- 1 root root 1672 2018-08-08 00:01 Vendor_054c_Product_05c4_Version_8111.kl
-rw-r--r-- 1 root root 1745 2018-08-08 00:01 Vendor_054c_Product_09cc.kl
-rw-r--r-- 1 root root 169
```

## 7. HID 主机侧设备状态（0=未连接 / 2=已连接）
```
Profile: HidHostService
  mTargetDevice: 
  mInputDevices:
    18:70:**:**:**:1F : 2
    D4:BA:**:**:**:92 : 0

Profile: HidDeviceService

Profile: HeadsetService
```

## 8. shell 权限
```
uid=2000(shell) gid=2000(shell) groups=2000(shell),1004(input),1007(log),1011(adb),1015(sdcard_rw),1028(sdcard_r),3001(net_bt_admin),3002(net_bt),3003(inet),3006(net_bw_stats),3009(readproc),3011(uhid) context=u:r:shell:s0
```

## 结论模板（据实填写）

- 电视蓝牙栈有 `HidHostService` → 支持经典蓝牙 HID 主机。
- 若手机 MAC 在 `mInputDevices` 里是 `: 0`，说明配对成功但 HID 通道没建立；此时**所有键都无效**，与键码无关。两端忘记重配、并卸载其它 HID app 后重试。
- 手机填上表第 4 节的 usage 即可；`0x0041/0x0042-45/0x0223/0x0224` 需描述符 Logical Maximum ≥ 0x03FF（我们的 Consumer 集合已满足）。
