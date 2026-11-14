# 阶段总结 2026-11-14 · 小米 MiTV2-49 全链路取证收工

> 一句话：**小米这台（Android 4.3 / Linux 3.1.10）静态键码与华为完全同构，现有三套 `NavScheme`
> 一套不用改；但「触控板当鼠标」在小米上被证明是死路（连闭源 App 也失效），真正的差异
> 不在键码，而在「电视是否给第三方 HID 建指针设备」，而 MiTV 不给。**
> 本阶段产出：1 份电视适配报告、1 份闭源 App 逆向报告、1 个鼠标抓包工具、3 处代码改动（未提交）。

---

## 一、本阶段做完了什么

### 1. 小米电视静态键码链路（07:01–07:10）
- 电视侧 adb 只读取证：Android 4.3 / API 18，内核 `Linux 3.1.10`，比华为那台差近十年。
- 结论：**现有 `kNavSchemes` 三套导航逻辑可直接复用，键码表一行不改。**
  逐条核对了 Linux 3.1.10 主线 `hid-input.c` 的 Consumer 映射（`0x041/0x042–0x045/0x223/0x224`），全都在。
- 判据必须换：小米 MIUI 4.3 的 `dumpsys bluetooth_manager` **输出 0 行**，
  华为那套「看 `mInputDevices` 状态 0→2」的方法完全不可用；
  改用 `getevent -i` 的 `bus=0005` 设备 + `/sys/bus/hid/devices/` 节点 + `dumpsys input` 的 `KeyLayoutFile`。
- 报告：`reports/xiaomi_MiTV2-49.md`

### 2. 端到端实测（手机 → 电视，真机）
| 项 | 结果 |
|---|---|
| 配对 / HID 建链 | ✅ 电视枚举出 `OPPO Reno10 5G`，`bus=0005` |
| 方向键 DPAD | ✅ 可用，且**按几何位置走**（跳到相邻控件，不看 DOM 顺序） |
| **Tab** | ✅ **可用，跨容器跳焦点**（同一屏幕连按 4 次会跳过整块区域）；DPAD 走位置、Tab 走控件顺序，**互补** |
| **Menu（遥控器菜单键）** | ✅ 可用，拉起小米系统工具条 —— **Tab 做不到，必须两者都保留** |
| 确认 / 返回 / 主页 / 音量 | ✅ 全部对上 |
| 触控板（滑动手势 → 方向键） | ✅ 降级方案有效 |
| 光标跟随 | ❌ 无（原因见下） |

> ⚠️ 更正过的一处误判：早前我判断「Tab 在 launcher 上没语义」，是因为**只按了 1 次、位移不明显**。
> 按 1 次 / 4 次 + DPAD 对照后推翻。文档已同步更正，别再引用旧结论。

### 3. 「触控板为什么不跟手」查到底了
三层证据，逐层排除：

1. **电视框架本身有指针通路**：`dumpsys input` 里 `eventserver-Mouse` 有
   `Sources 0x00002002`(SOURCE_MOUSE) + `CursorInputMapper: Mode: pointer`，Motion Range 0..1919 × 0..1079。
2. **我们的描述符缺 Mouse 集合** → 主机侧压根不建指针设备。已补 Report 3（4 字节：buttons + REL_X + REL_Y + wheel），
   但**老包 1.28.0 r1 不受影响，必须重新出包才生效**（本机无 Flutter/JDK 环境，未打包）。
3. **闭源 App 对照实验**：`com.android.superli.btremote` 1.1.0 电视侧能力位图
   —— REL 只有 `0x06(HWHEEL)`、无 `BTN_LEFT`、`Sources 0x01000711`（无 SOURCE_MOUSE）、
   落到 `JoystickInputMapper`。用 `input swipe` 自测它的触控板 → 电视收到 `KEY_F/Y/M/J`，
   全挤在 4 ms 内，**无任何轴事件** → 报文被当键盘解析，**它的飞鼠在 MiTV 上同样失效**。
   → 用户那句「感觉是小米系统的事」判断正确。

4. **小米自己的飞鼠怎么做到的**（彻底破解）：`com.xiaomi.mitv.remotecontroller.service` 用
   `libEventInjector.so` + `/dev/uinput` 现场伪造 `eventserver-Mouse` / `eventserver-Joystick`，
   靠 `INJECT_EVENTS`（系统签名级权限）。方向走 **Joystick 的 ABS 轴 / HAT 帽**，不是鼠标 REL。
   **第三方 App 复制不了**（权限 + uinput 都拿不到）。

### 4. 结论：在 MiTV 上加 Mouse 集合大概率是白改
既然连专做飞鼠的 App 在这台机器上都被降级成键盘，我们加 Mouse 集合也可能被同样处理。
**默认路线回到 DPAD + Tab + Menu，跟手靠提高事件频率**，而不是指望光标。
（新增待验证项：电视是否**截断过长描述符** —— 用能力位图 vs 源码声明比对，需新 APK 才能验。）

---

## 二、代码改动（均未提交）

| 文件 | 改动 |
|---|---|
| `lib/bt/bt_keyboard_screen.dart` | 触控板从「滑动阈值发方向键」改为相对位移驱动指针 + 压感 0.55x–2.0x 调速度 + 轻点左键 / 长按 380ms 拖拽 / 双指滚轮 + 荧光光斑；加「指针 / 方向键」切换；修复配对列表不可滚动 |
| `lib/bt/hid_protocol.dart` | 新增 `mouseReport(dx, dy, buttons, wheel)`，`releaseReport` 支持 Report 3 |
| `lib/bt/hid_codes.dart` | 新增 `kReportMouse`、`kMouseLeft` 等常量 |
| `android/.../BluetoothHidController.kt` | 描述符加第三集合 Generic Desktop/Mouse（144 字节，本地解析器校验 Report1=64bit / 2=16bit / 3=32bit） |
| `tools/tv_bt_mouse_capture.py` | 新建：接真实蓝牙鼠标时自动抓能力位图 / dumpsys / sysfs uevent / hidraw descriptor / 15s 事件 / 截图 |
| `reports/xiaomi_airmouse_reverse.md` | 新建：闭源 App 完整证据链 |
| `reports/xiaomi_MiTV2-49.md` | 新增第 9 节端到端实测、9.3 光标证据、9.4 Tab/DPAD/Menu 对比 |
| `BT_KEYBOARD_NOTES.md` | 结论 2 重写、结论 3 补「空中飞鼠旁证」、新设备分级快筛表 |

**产品化判断（上阶段结论，仍有效）**：不做「按机型建键码表」，也做不到「靠 keylayout 自动识别」
（手机读不到 kl；kl 只覆盖三段链路里的第三段；kl 按 VID/PID 选不按机型选）。
正确做法是**按能力分支 + 记忆**：`Map<MAC, schemeId>` 持久化，首连走 3 步试配向导。

---

## 三、下一阶段：投影（本篇交接点）

用户去开机，串 L0 快筛。**投影多数与电视同构，先 5–10 分钟快筛，不要一上来就 adb 取证。**

### L0 快筛（人工，10 分钟内）
1. 投影蓝牙设置里看能不能搜到手机、配对是否成功。
   - 若蓝牙菜单**只有音频/音箱**、没有「输入设备 / 键盘鼠标」→ 基本是只做 A2DP，**到此为止**，记一笔即可。
2. 配对成功后，App 内按 方向 / 确认 / 返回 / 音量，界面切三套 scheme 看哪套生效。
3. 记：MAC + 设备名 + 生效 scheme + 有没有光标。

### L1 取证（仅 L0 三套全不动时）
```bash
# 先找到投影 IP：开 adb 调试后
python tools/tv_hid_probe.py dump 192.168.x.x:5555 --out reports/projector_xxx.md
```
只读、无需 root。重点看四项：`/proc/version`（内核版本决定 Consumer 映射）、
`getevent -i` 有没有 `bus=0005`、`/sys/bus/hid/devices/`、`dumpsys input` 的 `KeyLayoutFile` 与 `Sources`。

### 需要用户提供的
- 投影的**品牌型号**（决定要不要查厂商私有 HID 栈）
- 开好无线 adb 后的 **IP**（投影的「开发者选项」通常藏得深，设置 → 关于 → 连点版本号）
- 快筛结果：三套 scheme 哪套动、有没有光标

---

## 四、可以复现的命令

```bash
# 电视侧静态报告
python tools/tv_hid_probe.py dump 192.168.3.106:5555 --out reports/xiaomi_MiTV2-49.md

# 抓按键（15s）
python tools/tv_hid_probe.py keys 192.168.3.106:5555 15

# 接真实蓝牙鼠标时（鼠标到手再跑）
python tools/tv_bt_mouse_capture.py 192.168.3.106:5555
```

环境坑（都是踩过的）：
- 电视 `toolbox` **无 `head`/`tail`/`pidof`**，`logcat -d -t N | tail` 会报 not found。
- 截图必须 `screencap -p /sdcard/x.png` 再 `adb pull`；`exec-out screencap` 在这台返回 **0 字节**。
- 并行 `adb shell` 会互踢 daemon → 同一次调用内 `connect` + 串行采集。
- `sendevent` 往 `eventserver-Mouse` 注入 rc=0 但**完全无效**（SELinux Permissive、无独占也一样），
  虚拟设备不能代跑真实 HID。
