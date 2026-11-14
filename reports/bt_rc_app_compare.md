# 闭源遥控 App 能力取证（superli）与我们的技术路线对比

- 被测 App：`com.android.superli.btremote` v1.1.0（2023-11-06 安装，界面名「蓝牙遥控器」）
- 主机：坚果 JMGO H70（192.168.3.25，Android 5.1.1 / 内核 3.14.29）
- 手机：OPPO Reno10 5G（PHW110，无线 adb 192.168.3.220:5555）
- 时间：2026-11-14 09:38–09:55
- 证据文件：`analysis/superli/base.apk`、`screenshots/rc_*.png`、`backup/jmgo_btcfg/bt_config.xml.bak`

---

## 1. 它用的是什么通道（结论：和我们同一条）

dex 静态扫描：

| 符号 | 命中次数 | 说明 |
|---|---|---|
| `BluetoothHidDevice` | 4 | 走 Android 官方 HID Device API |
| `registerApp` | 2 | 注册为 HID 从设备 |
| `getProfileProxy` | 1 | 取 HID_DEVICE profile |
| `BluetoothSocket` / `createRfcomm` / `createL2capChannel` | 0 | **没有**自己拼 L2CAP |
| `uinput` / `INJECT_EVENTS` | 0 | **没有**伪造输入设备 |
| `BluetoothGatt` / `writeCharacteristic` | 0 | 不是 BLE HOGP |

→ **它就是 `BluetoothHidDevice.registerApp()` + `sendReport()`，与我们完全同一条技术路线**，
差别全在「描述符怎么声明」和「报文怎么填」。

---

## 2. 它的 Report Descriptor（111 字节，dex offset 1701880）

```
05 01 09 02 a1 01        Usage Page(Generic Desktop) Usage(Mouse) Collection(Application)
  09 01                    Usage(Pointer)
  a1 00                    Collection(Physical)
    85 01                  Report ID = 1            ← 鼠标是 Report 1
    05 09 19 01 29 03      Usage Page(Button) 1..3
    15 00 25 01 95 03 75 01  逻辑 0..1，3 个 1bit
    81 02                  Input(Data,Var,Abs)      → 左/右/中键
    95 01 75 05 81 03      Input(Const)             → 5bit 填充
    05 01 09 30 09 31 09 38   Usage X / Y / Wheel
    15 81 25 7f            Logical -127..127
    75 08 95 03 81 06      Input(Data,Var,Rel)      → dx, dy, wheel（各 1 字节）
  c0 c0
05 01 09 06 a1 01        Usage Page(Generic Desktop) Usage(Keyboard) Collection(Application)
  85 02                    Report ID = 2            ← 键盘是 Report 2
  05 07 19 e0 29 e7        修饰键 E0–E7（8bit）
  15 00 25 01 75 01 95 08 81 02
  95 01 75 08 81 01        1 字节保留
  15 00 25 65 05 07 19 00 29 65 81 00   键值 0x00–0x65（6 字节数组）
  05 08 95 05 75 01 19 01 29 05 91 02   LED 输出（5bit）
  95 01 75 03 91 03
c0
```

**集合构成：Mouse(ID 1) + Keyboard(ID 2)。没有 Consumer / 多媒体集合。**

投影侧枚举结果（`/proc/bus/input/devices` + `dumpsys input`）：

```
N: Name="OPPO Reno10 5G"
H: Handlers=sysrq kbd mouse0 event10
B: EV=120017      B: KEY=70000 ...      B: REL=103        ← REL_X + REL_Y + REL_WHEEL
Sources: 0x00002303
Motion Ranges: X/Y/PRESSURE/VSCROLL 全部 source=0x00002002 (SOURCE_MOUSE)
```

→ 主机为它建了**真鼠标设备**（`mouse0` 句柄 + CursorInputMapper），所以画光标。

> 附证：投影 `bt_config.xml` 里 2023-09-16 那份 111 字节缓存，逐字节等于本 APK 的描述符
> —— 这台投影历史上就是被这个 App 连过，这也是此前所有"描述符玄学"的来源。

---

## 3. 「鼠标」页实测：每个控件调用了什么

| App 控件 | 实测投影内核事件 | HID 用法 |
|---|---|---|
| 触摸面板 上滑 | `REL_Y -12`，约 20 ms/次（50 Hz） | Report 1，byte2 |
| 触摸面板 横滑 | `REL_X -7~-8`，约 11 ms/次（90 Hz） | Report 1，byte1 |
| 左键 | `BTN_LEFT DOWN/UP` | Report 1，bit0 |
| 右键 | `BTN_RIGHT DOWN/UP` | Report 1，bit1 |
| 滚轮区 按下 | `BTN_MIDDLE DOWN/UP` | Report 1，bit2（副作用） |
| 滚轮区 上下滑 | `REL_WHEEL +4~+6` | Report 1，byte3 |

原始样本（`getevent -lt /dev/input/event10`）：

```
EV_KEY  BTN_LEFT  DOWN      EV_REL REL_X fffffff7   EV_SYN
EV_KEY  BTN_RIGHT DOWN      EV_REL REL_X fffffff7   EV_SYN
EV_KEY  BTN_MIDDLE UP       EV_REL REL_WHEEL 00000005  EV_SYN
```

要点：
- 固定步长、固定频率，**不随手势速度变化**（滑动快慢只改次数，不改步长）；
- 每个报文都带 4 字节全量（buttons / dx / dy / wheel），**残留轴值不清零**（按左键时仍带 `REL_X -9`）；
- 无压感、无绝对坐标、无惯性、无加速曲线。

---

## 4. 「无线遥控器」页实测：每个键调用了什么

| App 按键 | 实测投影内核事件 | HID 用法 | 判定 |
|---|---|---|---|
| ↑ | `KEY_UP` | Kbd 0x52 | ✅ |
| ↓ | `KEY_DOWN` | Kbd 0x51 | ✅ |
| ← | `KEY_LEFT` | Kbd 0x50 | ✅ |
| → | `KEY_RIGHT` | Kbd 0x4F | ✅ |
| OK | `KEY_ENTER` | Kbd 0x28 | ✅ |
| 返回（↩） | **`KEY_ENTER`** | Kbd 0x28 | ⚠️ **它把"返回"发成了 Enter** |
| 音量 + | 无任何事件 | — | ❌ 无效 |
| 音量 − | 无任何事件 | — | ❌ 无效 |
| 静音 | 无任何事件 | — | ❌ 无效 |
| 菜单 | 仅 `SYN_REPORT value=1`，无键 | — | ❌ 无效 |
| 信源 | 仅 `SYN_REPORT value=1`，无键 | — | ❌ 无效 |
| 电源 | 未测（避免关机） | — | 推测同菜单 |

原因很直接：**描述符里没有 Consumer 集合**，音量/静音/信源/菜单这类多媒体与电视功能键
无处可放——要么 App 发了无效 Report ID（被内核整包丢弃），要么干脆没发。

用户主观感受「这个 App 好用」，实测支撑点是：**它的光标真的跟着走**（主机建了 mouse0），
而遥控部分其实只有方向键/OK 可用，音量与菜单全是哑键。

---

## 5. 与我们技术路线的差别（同一通道，不同声明）

| 维度 | superli（闭源，实测） | 我们 v1.28.0（线上包） | 我们新代码（未打包） |
|---|---|---|---|
| 通道 | `BluetoothHidDevice.registerApp` | 同 | 同 |
| 集合 | Mouse(ID1) + Keyboard(ID2) | Keyboard(ID1) + Consumer(ID2) | Key(ID1) + Consumer(ID2) + **Mouse(ID3)** |
| 触控板 | REL_X/REL_Y 固定步长 7–12px，50–90Hz | 阈值触发方向键（无位移） | REL_X/REL_Y + 压感调速 |
| 光标 | ✅ 有（描述符含鼠标集合） | ❌ 无 | ✅ 有 |
| 左/右/中键 | BTN_LEFT/RIGHT/MIDDLE | — | 左键 + 长按拖拽 |
| 滚轮 | REL_WHEEL（按下先送中键） | 双指滚轮 | 双指滚轮 |
| 方向键 | Kbd 0x52/51/50/4F | 同 | 同 |
| 确认 | Kbd 0x28 | 同 | 同 |
| 返回 | ❌ Kbd 0x28（错的） | ✅ Consumer 0x0224 → KEY_BACK | 同 |
| 主页 | ❌ 未提供 | ✅ Consumer 0x0223 | 同 |
| 音量/静音 | ❌ 无 Consumer 集合 | ✅ 可用 | ✅ 可用 |
| 菜单 | ❌ 无效 | ✅ 小米类有效 | 同 |

**一句话结论：它赢在"有鼠标集合"，我们赢在"有 Consumer 集合"。两边各缺一半，我们的新代码正好补齐。**

### 5.1 三个可直接落地的差异点

1. **Report ID 必须避开主机缓存冲突**
   两者都用 `Report 1` 放不同东西（它=鼠标，我们=键盘）。主机把对端描述符永久落在
   `bt_config.xml` 后不再重做 SDP，于是「按 Tab 变鼠标位移」「滑动冒出随机字母」全部由此而来。
   → 要么约定固定 ID 布局（鼠标 1 / 键盘 2 / 消费 3），要么首连时提示"忘记设备重配"。

2. **三集合齐上，别二选一**
   键盘（方向/Enter/Tab/字符）+ 鼠标（REL 位移 + 三键 + 滚轮）+ 消费（返回/主页/音量/菜单），
   一个描述符全给。坚果已实测支持鼠标集合，小米不支持（但会忽略，不报错）。

3. **触控手感不是靠"步长"，是靠频率与加速**
   它固定 12px/50Hz，能用但拖沓；我们已有压感调速，缺的是"位移→像素"的增益曲线与
   惯性收尾。可参考它的下限（12px/帧、50Hz）作为保底档。

---

## 6. 复现步骤

```bash
# 1) 让投影用它的描述符（关键：清/还原 HID 缓存）
#    还原 2023 那份（= 本 App 的 111B）
adb -s 192.168.3.25:5555 push backup/jmgo_btcfg/bt_config.xml.bak /data/local/tmp/bt_orig.xml
PID=$(adb -s 192.168.3.25:5555 shell "ps | grep com.android.bluetooth | awk '{print \$2}'")
adb -s 192.168.3.25:5555 shell "kill -9 $PID; sleep 1; cp /data/local/tmp/bt_orig.xml /data/misc/bluedroid/bt_config.xml; chown bluetooth:net_bt_stack /data/misc/bluedroid/bt_config.xml; chmod 660 /data/misc/bluedroid/bt_config.xml"
# 2) 手机启动 App 并点已配对的投影
adb -s 192.168.3.220:5555 shell "am force-stop com.android.superli.btremote; am start -n com.android.superli.btremote/.SplashActivity"
# 3) 验证描述符为 111 字节、以 05 01 09 02 开头
adb -s 192.168.3.25:5555 shell "for d in /sys/bus/hid/devices/*; do wc -c < \$d/report_descriptor; done"
# 4) 抓事件
adb -s 192.168.3.25:5555 shell "getevent -lt /dev/input/event10"
```

---

## 7. 未完成 / 待办

- [ ] 「电源」键未测（怕把投影关掉），「数字键」页与「键盘」页未逐键取码
- [ ] 想 100% 确认音量键是"没发"还是"发了被丢"，需要 HCI snoop（`btsnoop_hci.log`）抓原始报文
- [ ] 我们新包（v1.29，三集合）打出来后，在同一台坚果上做 A/B：光标跟随、压感调速 vs 它固定步长
