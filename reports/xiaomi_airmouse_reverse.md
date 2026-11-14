# 小米电视「空中飞鼠」实现还原（闭源 App 逆向）

> 目的：搞清小米电视上「手机当空中飞鼠操作电视」是怎么实现的，判断 MoVo 的
> 蓝牙 HID 方案是否能复用它的思路，以及我们的光标方案有没有戏。
> 时间：2026-11-14。对象：Xiaomi MiTV2-49 / Android 4.3 / Linux 3.1.10。

## 1. 一句话结论

**电视上那个 `eventserver-Mouse` 和 4 个 `eventserver-Joystick`，不是系统自带设备，
而是 `com.xiaomi.mitv.remotecontroller.service` 用 `/dev/uinput` 现场伪造的虚拟输入设备。**

它靠 `INJECT_EVENTS`（系统签名权限）+ uinput 写入，在系统内部"凭空造出一个外设"。
**第三方 App 学不了这条路**，但它证明了电视端完全接受「虚拟输入设备」这个模型。

## 2. 证据链

### 2.1 服务注册

```
com.xiaomi.milink.action.AirmouseService:
    com.xiaomi.mitv.remotecontroller.service/.airmouse.AirMouseServer
com.xiaomi.mitv.remotecontroller.service.voice.SERVICE:
    com.xiaomi.mitv.remotecontroller.service/.voice.VoiceServer
```

运行时进程存在：`system 2054 ... com.xiaomi.mitv.remotecontroller.service`。

### 2.2 APK 内的 native 注入库

APK 路径 `/data/app/com.xiaomi.mitv.remotecontroller.service-1.apk`（5,253,287 字节），
含两个 so：

| so | 大小 |
|---|---|
| `lib/armeabi/libEventInjector.so` | 17,560 |
| `lib/armeabi/libevent-injector.so` | 21,996 |

JNI 导出符号（`Java_com_xiaomi_mitv_remotecontroller_service_airmouse_Events_*`）：

```
createMouseDevice / destroyMouseDevice
createJoystickDevice / destroyJoystickDevice
relMove                                          ← 鼠标：相对位移
absMoveXY / absMoveXYZ / absMoveZ / absMoveRXY
absMoveRXYZ / absMoveRZ / absMoveZRZ             ← 摇杆：绝对轴
absHAT0X / absHAT0Y                              ← 十字帽（方向）
sendKeyDown / sendKeyUp / sendKey
sendTouchClick / sendTouchDownOrUp
intEnableDebug
```

关键字符串：**`/dev/uinput`**、**`eventserver-Mouse`**、**`eventserver-Joystick`**。

### 2.3 权限

```
android.permission.INJECT_EVENTS               ← signature|privileged，只有系统 App 能拿
android.permission.BIND_ACCESSIBILITY_SERVICE
```

### 2.4 造出来的设备长什么样

`getevent -i` 实际枚举（本机电视）：

```
/dev/input/event5  bus=0000  "eventserver-Mouse"
    KEY (0001): 0110 0111 0112          ← BTN_LEFT / RIGHT / MIDDLE
    REL (0002): 0000 0001 0008          ← REL_X / REL_Y / REL_WHEEL

/dev/input/event6..9  bus=0003  "eventserver-Joystick"  ×4
    KEY (0001): 0130..013b              ← BTN_SOUTH/EAST/.../SELECT/START
    ABS (0003): 0000..0005  (0..255)    ← ABS_X / Y / Z / RX / RY / RZ
                0010 0011  (-1..1)      ← ABS_HAT0X / ABS_HAT0Y
    MSC (0004): 0004
```

→ **飞鼠的方向走的是 Joystick 的 ABS 轴 / HAT 帽，不是鼠标的相对位移。**
Mouse 那套是给「光标模式」用的。

## 3. 对我们的意义

1. **不要照抄它的实现方式**：`INJECT_EVENTS` 拿不到，`/dev/uinput` 普通 App 也无权限。
   MoVo 走蓝牙 HID 是从"外部"呈现成设备，它是在"内部"伪造设备 —— 方向不同，但都被
   电视同一条输入管线接收。
2. **电视对 joystick 的支持面很大**（4 个 joystick 设备同时在用）。若 HID 鼠标光标
   这条路走不通，**描述符改注册 Gamepad 集合发 `ABS_HAT0X/ABS_HAT0Y`** 是更稳的备选 ——
   Android 的 `JoystickInputMapper` 会把 HAT 转成方向，电视桌面按 DPAD 处理。
3. **光标能不能显示，仍取决于电视是否绘制 HID 鼠标的 PointerIcon**，这一点这个 App
   回答不了（它是 uinput 内部设备，跟外部 HID 走不同初始化路径）。

## 4. 已验证无效的做法（别再试）

向 `/dev/input/event5`（eventserver-Mouse）直接 `sendevent` 注入：

- `REL_X/REL_Y` 分步 ±60/±40、先 -5000 归零再 +960/+540 定位屏幕中心
- `BTN_LEFT`(272) 按下/抬起
- 条件核查：SELinux = **Permissive**、`sendevent` rc=0、无进程独占该节点
- 结果：**`getevent` 读不回来，画面/焦点/前台 Activity 全无变化**（点击前后三张截图
  字节数完全一致：1997256）

说明这个 uinput 设备由服务侧特殊初始化（只在 `createMouseDevice` 后有效），外部写入无效。
**要拿真实鼠标行为，只能接真实外设。**

## 5. 待验证项

| # | 要验什么 | 怎么验 | 状态 |
|---|---|---|---|
| 1 | 电视画不画 HID 鼠标光标 | 真实蓝牙鼠标配对 + 截图 | 待鼠标到手 |
| 2 | 真实鼠标的 HID 描述符与事件序列 | `tools/tv_bt_mouse_capture.py` | 工具已就绪 |
| 3 | 空中飞鼠运行时到底走哪个设备、什么事件 | 用户在电视/手机上开飞鼠操作，同抓 `getevent` + 截图 | 待现场 |
| 4 | 飞鼠操作时电视是否出现光标 | 同上，截图 | 待现场 |

## 6. 工具

`tools/tv_bt_mouse_capture.py`（新增，2026-11-14，纯标准库 + adb）

```bash
# 先让鼠标在电视上配对成功并能移动
python tools/tv_bt_mouse_capture.py 192.168.3.106:5555 --out reports/bt_mouse_capture.md
```

自动产出：能力位图 / `dumpsys input` 的 Sources+CursorInputMapper+idc / sysfs uevent
（HID_ID）/ hidraw `report_descriptor` / 15 秒真实事件序列 / 电视截图。
脚本会自己 `adb connect`（本机每次调用间 daemon 会被回收，必须同一次调用内连）。

## 7. 复现命令

```bash
ADB="$LOCALAPPDATA/Android/platform-tools/adb.exe"
"$ADB" connect 192.168.3.106:5555

# 服务与权限
"$ADB" -s 192.168.3.106:5555 shell "dumpsys package com.xiaomi.mitv.remotecontroller.service" > /tmp/rc.txt

# 拉 APK 拆 so
"$ADB" -s 192.168.3.106:5555 pull /data/app/com.xiaomi.mitv.remotecontroller.service-1.apk .
# python: zipfile 读 lib/armeabi/libEventInjector.so，提取可打印字符串
```

> 电视 shell 是精简 toolbox：**没有 `head` / `tail` / `pidof` / `od` / `grep -E`**，
> 抓数据一律"原始输出拉回本地再分析"；后台任务用 `$!` 记 PID，别用 `pidof`。

---

## 8. 对照实验：第三方蓝牙遥控 App「BT Remote」在小米电视上的实测（2026-11-14）

> 目的：用户手头有一个"能用的"闭源蓝牙遥控 App，想照它的实现做。结论是 **它在这台小米电视上
> 同样是坏的** —— 而且坏法与我们的假设完全相反，比逆向小米服务更有价值。

### 8.1 对象与连接

| 项 | 值 |
|---|---|
| 包名 | `com.android.superli.btremote`（应用名 BT Remote，versionName 1.1.0） |
| 相关页面 | `ui.activity.tool.MouseActivity`（飞鼠/触控板页） |
| 连接证据 | `CachedBluetoothDevice: profile HID DEVICE, 10:48:B1:80:BA:DB, state 1 → 2`（CONNECTING → CONNECTED） |
| 电视侧枚举 | `OPPO Reno10 5G`，`/dev/input/event10`，`bus=0x0005`（蓝牙） |

### 8.2 电视侧看到的它的 HID 能力（`getevent -i` / `dumpsys input`）

| 项 | 实测值 | 含义 |
|---|---|---|
| KEY 位图 | `0x01–0xB7` 几乎全套 PC 键盘，外加 `0x161(KEY_SELECT)`、`0x162/0x166/0x16A…0x1BA` | 键盘 + Consumer 合体 |
| REL | **只有 `0x06`（REL_HWHEEL 横向滚轮）** | **没有 REL_X / REL_Y** |
| ABS | **只有 `0x20`（ABS_VOLUME，0–1023）** | 摇杆/滑速类，非 X/Y |
| 鼠标键 | **`0x110 BTN_LEFT` 不存在** | 没有鼠标键 |
| Sources | **`0x01000711`** = KEYBOARD\|BUTTON + DPAD\|BUTTON + GAMEPAD\|BUTTON + JOYSTICK | **没有 `SOURCE_MOUSE(0x2002)`** |
| 电视给的 mapper | `KeyLayoutFile: Generic.kl` + **`Joystick Input Mapper`** | 被当键盘+摇杆，不是指针 |

### 8.3 自测：往它的触控板注入滑动（不依赖人手）

手机端 `input swipe` / `input tap` 打在 `MouseActivity` 触控板区域（`y 90–1870`），
电视端同时 `getevent -c 120 -t -l /dev/input/event10`。注入 **3 次滑动 + 1 次点击**，电视收到：

```
[4636.422635] EV_KEY KEY_F DOWN      ← 第 1 次滑动
[4636.423679] EV_KEY KEY_Y UP
[4636.423859] EV_KEY KEY_Y DOWN      ← 第 2 次
[4636.425391] EV_KEY KEY_M DOWN      ← 第 3 次
[4636.426514] EV_KEY KEY_J DOWN      ← 第 4 次（点击）
```

**4 次手势 → 4 个随机字母 `F / Y / M / J`，全部挤在 4 毫秒内。** 方向键、`ABS_*`、`REL_*`
一个都没有。同时电视截图：**桌面无任何光标**，焦点也没动。

另抓到它的键盘直通行为：手机输入法打拼音时，电视收到的是一串裸字母
（`KEY_N/W/Y/Z/0/MINUS/APOSTROPHE/F5/F2/SYSRQ`…）。它转发的是**按键事件不是文本**，
所以中文永远不会出现在电视上。

### 8.4 结论

1. **这个 App 的触控板在 MiTV2-49 上无效**。它发出去的东西被电视按**键盘报文**解析成了随机字母
   —— 说明电视端没把它的"鼠标/摇杆"那份报文按预期 demux，`REL_X/Y`、`BTN_LEFT` 一概没生效。
2. 因此**用户"是不是小米系统的事"的直觉是对的**：同一套报文在华为（新内核/新框架）能用，
   在这台 Android 4.3 + Linux 3.1.10 上被解析错位。
3. **推论（对我们最关键）**：在 MiTV 上给 HID 描述符加 Mouse 集合这条路**大概率也是白改** ——
   第三方成熟 App 已经踩过同一个坑，且它的失败方式（字节被当键码）指向电视端 HID 解析能力有限
   （最可能是描述符长度截断或 Report ID demux 不完整）。
4. **可行路线回到键盘面**：DPAD 键 + `KEY_TAB` 焦点遍历（这两条都已在 MiTV 实测有效），
   外加 Consumer `0x0040`(Menu)。要把"跟手"做出来，靠的是**提高方向事件频率**，不是换集合。

### 8.5 由此新增的待验证项

| # | 要验什么 | 怎么验 |
|---|---|---|
| 5 | 电视是否**截断过长描述符**（决定了能不能加第三集合） | 连我们的 App，比对电视 `getevent -i` 报出的能力位图与 `BluetoothHidController.kt` 里描述符声明是否一致；不一致即截断 |
| 6 | 华为端同一 App 的鼠标页是否真能出光标 | 需 `.85`（疑似华为）在电视上点"允许调试"后才能抓 |

> 本轮复现命令：见 §7；把 `dumpsys package` 换成 `dumpsys package com.android.superli.btremote`，
> APK 用 `pm path` + `adb pull` 拉取（本机留档 `btremote.apk`，2.5 MB，未入库）。

