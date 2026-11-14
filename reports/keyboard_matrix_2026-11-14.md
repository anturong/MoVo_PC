# 跨机型键盘信息矩阵（2026-11-14）

> **一句话结论**：`kNavSchemes` 那套键码不用按机型重写，但**有三个 keycode 在不同宿主上语义不同**
> （`28` / `102` / `127`），另外还有一批键在电视/投影上属于"能发出去、没人接"的死键。
> 这一份把四台机器的 `Generic.kl` 与实际消费情况逐条钉死，作为 v1.29 键位取舍的依据。

采集口径：

- **只读**：宿主侧 `cat /system/usr/keylayout/Generic.kl`、`getevent -lt`、`dumpsys input`；不做任何写入。
- **"有效"的判定标准**：宿主 UI 有可见变化（前后帧像素差 > 0）才算**被消费**；只有内核 `EV_KEY` 事件、
  UI 无变化，记为**半通**（到了内核，但没人处理）。只看得到事件就下结论，是这份记录里被推翻过一次的误判。
- **四台样本**：

| 代号 | 机型 | 系统 | 内核 | 角色 |
|---|---|---|---|---|
| ① 小米 | MiTV2-49（`192.168.3.106`） | Android 4.3 / API 18，MIUI 7.10.17 | 3.1.10 | 最老的宿主，键布局是旧格式 |
| ② 华为 | KANT-350C（`192.168.3.61`，"主卧的智慧屏"） | Android 10 / API 29，EMUI 12.0.0 | — | 新系统基准 |
| ③ 坚果 | JMGO H70（`192.168.3.25`） | Android 5.1.1 | 3.14.29 | 唯一可 root、唯一画出真光标 |
| ④ 手机 | OPPO Reno10 5G（PHW110） | Android 14 | — | HID 设备侧，只看它自己的映射做对照 |

---

## 1. 键布局文件：三台的差异都在 `Generic.kl` 里

| 项 | ① 小米 4.3 | ② 华为 10 | ③ 坚果 5.1.1 |
|---|---|---|---|
| `Generic.kl` 行数 | 422 | — | — |
| 文件格式 | **旧格式**：`key <十进制 keycode> <Android keycode>`，`grep -c usage` = **0** | 新格式，含 `key usage 0x0c00xx` 段 | 新格式，含 `key usage 0x0c00xx` 段 |
| `/vendor/usr/keylayout/` | 不存在 | 存在（只读） | 存在（只读） |
| 厂商改键 | **无**（`Generic.kl` + 两份 Vendor kl 映射一致） | 无 | **有 2 行**：`key 28 ENTER→DPAD_CENTER`、`key 70 SCROLL_LOCK→MIC_KEY`（方向/返回/音量未改） |
| HID 键盘用哪份 | VID/PID 不是 `2717:32b4` → 回落 `Generic.kl` | 同 | 同 |

> 关键点：**方向 / 返回 / 音量三组三台完全一致**，所以"一套键码通吃"成立；差异只在
> 少数几个 keycode 的**语义**上——坚果把 `28` 改成确认、把 `70` 改成麦克风（见第 3 节）。

---

## 2. 一条按键报文要过三个环节

```
手机 App          HID usage          内核 hid-input.c        Generic.kl        宿主 Android
Report 1/2  →  0x0007:0x004F   →   hid_keyboard[0x4F]  →  key 106 ...   →    KEYCODE_DPAD_RIGHT
               0x000C:0x0224   →   HID_UP_CONSUMER 分支 →  key 158 BACK  →    KEYCODE_BACK
```

三台机器的第二个环节（内核映射）**完全一致**；第三个环节（`Generic.kl`）只有个别行不同。
`kotlin/dart` 侧任何"按机型换键码表"的方案都是过度设计，**只需要按能力分支三个特例**。

---

## 3. 关键差异表（核心）

`—` = 该机 `Generic.kl` 未采集到 / 未验证（**不猜**，留白比编造好）。

| Linux KEY | 我们发的 HID usage | ① 小米 4.3 | ② 华为 10 | ③ 坚果 5.1.1 | ④ 手机 14 | 后果 |
|---|---|---|---|---|---|---|
| `28` KEY_ENTER | 键盘 `0x28` | `ENTER` | `ENTER` | **`DPAD_CENTER`** | `ENTER` | 坚果把回车当"确认"，另两台上是回车 |
| `102` KEY_HOME | 键盘 `0x4A` | **`HOME`** | `MOVE_HOME` | `MOVE_HOME` | `MOVE_HOME` | 键盘 Home 只有 4.3 老小米真的回桌面 |
| `107` KEY_END | 键盘 `0x4D` | — | `MOVE_END` | `MOVE_END` | `MOVE_END` | 新系统上只是"光标到行尾"，电视无意义 |
| `172` KEY_HOMEPAGE | Consumer `0x0223` | `HOME` | `HOME` | `HOME` | `HOME` | **回桌面唯一的通用走法** |
| `127` KEY_COMPOSE | 键盘 `0x65`(Application) | `MENU` | — | `MENU` | `MENU` | 映射都在，但坚果系统不消费 MENU |
| `139` KEY_MENU | Consumer `0x0040` | `MENU` | — | `MENU` | — | 备用菜单通道 |
| `15` KEY_TAB | 键盘 `0x2B` | ✅ 实测 | — | ✅ 实测 | `TAB` | 小米/坚果都能跨容器跳焦点 |
| `217` KEY_SEARCH | Consumer `0x0221` | — | — | `SEARCH` | `SEARCH` | 映射在，但桌面/宿主 App 不处理（见 4③） |
| `104` / `109` | 键盘 PgUp/PgDn | `PAGE_UP` / — | `PAGE_UP` / — | `PAGE_UP` / `PAGE_DOWN` | `PAGE_UP` / `PAGE_DOWN` | 有映射，但 TV 列表控件不响应翻页 |
| `99` / `119` | 键盘 PrtSc / Pause | — | — | `SYSRQ` / `BREAK` | `SYSRQ` / `BREAK` | Android 侧无任何行为，**死键** |
| `70` KEY_SCROLLLOCK | 键盘 `0x47` | — | — | **`MIC_KEY`**（厂商改） | `SCROLL_LOCK` | 只有坚果把它改成了麦克风键，其余是死键 |
| `353` KEY_SELECT | Consumer `0x0041` | `DPAD_CENTER` | `DPAD_CENTER` | `DPAD_CENTER` | — | 小米原装遥控器位图里没有 353，只作兼容方案 |
| `224` / `225` | Consumer `0x06F` / `0x070` | — | ✅ `key usage` 行 | ✅ `key usage` 行 | ✅ `key usage` 行 | 映射存在，但电视/投影亮度不走按键通道 |

---

## 4. 逐机实测证据

### ① 小米 MiTV2-49（Android 4.3）

| 键 | 实测 | 判定 |
|---|---|---|
| Tab | 连通后按 4 次，焦点逐块跳过整片区域 | ✅ 可用，跨容器跳焦点 |
| DPAD | 几何方向导航，与 Tab 互补 | ✅ |
| Menu（`input keyevent 82`） | 拉起小米系统工具条 | ✅ **Tab 做不到，必须保留** |

`Generic.kl` 相关行（旧格式，原文）：`key 28 ENTER` / `key 102 HOME` / `key 127 MENU` / `key 139 MENU` /
`key 172 HOME` / `key 353 DPAD_CENTER` / `key 158 BACK`。

> 注意 `key 102 HOME`——这是四台里**唯一**把键盘 Home 映射成真 HOME 的机器（Android 4.3 还没有
> `MOVE_HOME` 这个 keycode）。它恰好证明：靠键盘 `0x4A` 实现"回桌面"是**版本运气**，不是能力。

### ② 华为 KANT-350C（Android 10 / EMUI 12）

13 个 usage 的 `getevent` 报文全部抓到（明细见 `reports/huawei_KANT-350C.md` §4），映射与内核一致。
Menu 可用（历史台账实测）。

`Generic.kl` 关键行：`key 28 ENTER` / `key 102 MOVE_HOME` / `key 172 HOME` / `key 353 DPAD_CENTER` /
`key 224 BRIGHTNESS_DOWN` / `key 225 BRIGHTNESS_UP` / `key usage 0x0c006F BRIGHTNESS_UP` /
`key usage 0x0c0070 BRIGHTNESS_DOWN`。

> 这台是"新系统基准"：凡是华为上 `MOVE_HOME` / `MOVE_END` 的，坚果和手机也都一样。

### ③ 坚果 JMGO H70（Android 5.1.1）

| 键 | 报文 | 内核 KEY | 判定 |
|---|---|---|---|
| Tab | `0007002b` | `KEY_TAB` 15 | ✅ |
| ↑↓←→ | `00070052/51/50/4f` | `KEY_UP/DOWN/LEFT/RIGHT` | ✅ |
| 确认 | `00070028` | `KEY_ENTER` 28 → `DPAD_CENTER` | ✅（本来就该是确认） |
| 返回 | `000c0224` | `KEY_BACK` 158 | ✅ |
| 主页 | `000c0223` | `KEY_HOMEPAGE` 172 | ✅ |
| Menu | 系统层 `input keyevent 82 / 176 / 256 / 187 / 84` | — | ❌ **全部 0 像素变化** |

> 这台同时说明两件事：**Enter 在它这里天然是确认**（`key 28 DPAD_CENTER`），
> 而 **MENU 语义整台机器都不消费**（遥控器上的"菜单"走厂商私有通路）。要给"更多选项"，
> 只能用长按确认或返回，让宿主 App 自己弹。

`Generic.kl` 原文（2026-11-14 17:00 补采，`ro.build.version.release=5.1.1` / `sdk=22` / 内核 `3.14.29`）：

```
key 15    TAB            key 102   MOVE_HOME       key 172   HOME
key 28    DPAD_CENTER    key 107   MOVE_END        key 217   SEARCH
key 70    MIC_KEY        key 109   PAGE_DOWN       key 224   BRIGHTNESS_DOWN
key 99    SYSRQ          key 127   MENU            key 225   BRIGHTNESS_UP
key 119   BREAK          key 139   MENU            key 353   DPAD_CENTER
```

两处值得记的：

- **`key 28 DPAD_CENTER`**：AOSP 原版是 `key 28 ENTER`，坚果改成了确认——所以我们发键盘 `0x28`，
  在这台机器上落到的就是"确认"，语义正好。
- **`key 70 MIC_KEY`**：AOSP 原值是 `SCROLL_LOCK`（死键），坚果把它改成了麦克风键。
  也就是说我们的 F 行 `Scroll` 键**只在这台投影上不是死键**（会触发厂商的麦克风 keycode），
  另两台是 `SCROLL_LOCK`、Android 无行为。

**语音键的实机结论（同批测的）**：`SEARCH`(217) 与 `VOICE_ASSIST`(231) 注进去，前台窗口都不变
（当时前台是 `com.xiaodianshi.tv.yst` 小电电视，自身不处理 SEARCH；这台也没有全局语音助手接管）。
所以 `Consumer 0x0221` 属于**"映射通、宿主 App 决定要不要"**，不是系统级按键。

**音量键**：`settings get system volume_music` 在 `VOLUME_DOWN`/`VOLUME_UP` 前后都是 `11`，
未见变化——这台投影的音量走厂商音频通路，不跟 Android 音频流。音量类 Consumer 键
在小米/华为上是实测可用（历史台账），坚果上**未证实**。

### ④ 手机 OPPO Reno10（Android 14，仅作映射对照）

`Generic.kl` 实测行：`key 28 ENTER` / `key 102 MOVE_HOME` / `key 107 MOVE_END` / `key 127 MENU` /
`key 172 HOME` / `key 104 PAGE_UP` / `key 109 PAGE_DOWN` / `key 217 SEARCH` / `key 99 SYSRQ` /
`key 70 SCROLL_LOCK` / `key 119 BREAK` / `key usage 0x0c006F BRIGHTNESS_UP` / `key 225 BRIGHTNESS_UP`。

它与华为、坚果同属"新映射"一派，可以作为没有宿主机在手的离线对照。

---

## 5. 结论 → 对 v1.29 键位的三条硬约束

1. **"回桌面"必须走 Consumer `0x0223`，不能用键盘 `0x4A`。**
   键盘 Home 只在 Android 4.3 上是 `HOME`，5.1 及以上全是 `MOVE_HOME`（光标到行首）。
   这是 v1.28 里"Home 键按了没反应"的真因，不是键码错。

2. **"确认"保持键盘 `0x28`，不要换成 Consumer `0x0041`。**
   小米原装遥控器的能力位图里没有 353，`0x041` 只适合当现场兼容方案；坚果上 `0x28` 本来就是
   `DPAD_CENTER`，在另外两台上是 `ENTER`——统一用 `0x28` 三台都能确认。

3. **Menu 必须按能力分支。** 小米显示（能拉工具条）；坚果隐藏（系统完全不消费）。
   同一份描述符、同一套键码，只换 UI 上键的有无。

4. **这些键不要放上 F 行/导航列**：PrtSc（`SYSRQ`）、Scroll Lock、Pause（`BREAK`）、
   PgUp/PgDn（TV 列表不响应）、End（`MOVE_END`）、亮度±（投影/电视不走按键通道）。

5. **Fn 不上报文。** HID Keyboard/Keypad page 里没有 Fn 这个 usage，实体键盘的 Fn 是控制器内部层开关，
   主机永远看不到。我们照同样做法：Fn 只是本地切层，产物是那 9 个 Consumer 键。

---

## 6. 据此做的键位改动（v1.29，对应 `lib/bt/key_layouts.dart`）

| 位置 | 原键 | 现键 | 依据 |
|---|---|---|---|
| 第 2 行末 | `Home`（键盘 `0x4A`） | **桌面**（Consumer `0x0223`） | 约束 1 |
| 第 3 行末 | `PgUp`（`104`） | **语音**（Consumer `0x0221` → `SEARCH`） | 约束 4；坚果实测「映射通、宿主 App 不处理」，属半可用 |
| 第 4 行末 | `PgDn`（`109`） | **静音**（Consumer `0x00E2`，小米侧源码级已核） | 约束 4 |
| 第 5 行末 | `End`（`0x4D`） | **播放**（Consumer `0x00CD`，小米侧源码级已核） | 约束 4 |
| 底行 Ctrl 右侧（原 `M` 位） | `M`（本地，切触控板） | **菜单**（键盘 `0x65` → Linux `127` → `KEYCODE_MENU`） | 约束 3；触控板入口改到左侧竖条 |
| 数字行 | `Esc` 重复出现 | Esc 只在 F 行首格 | 版式 bug：`_digitRow()` 自带 Esc 导致整表 17u |
| F 行末三格 | `PrtSc` / `Scroll` / `Delete` | **仍是 `PrtSc` / `Scroll` / `Delete`** | 未改。按约束 4 这两格是死键，待清理（v1.29 只清到右列，F 行留给下一轮） |

> 坚果类机型上 `菜单` 会被隐藏（约束 3），小米/华为保留。

---

## 7. 复现命令

```bash
# 1) 键布局（三台都免 root 可读）
adb -s <ip:5555> shell cat /system/usr/keylayout/Generic.kl

# 2) 报文落地情况（谁发的 usage → 哪个 KEY）
adb -s <ip:5555> shell getevent -lt /dev/input/eventN

# 3) 判定是否被系统消费（比截图，帧差 > 0 才算）
adb -s <ip:5555> shell input keyevent 82
adb -s <ip:5555> exec-out screencap -p > before.png   # 按之前先截一张
# 按完再截一张，统计像素差；0 像素即未消费

# 4) 设备枚举（确认宿主把手机当成了什么输入设备）
adb -s <ip:5555> shell dumpsys input | grep -A 6 "bus=0005"
```

工具：`tools/tv_hid_probe.py`（一次拉齐系统、蓝牙、输入设备、`Generic.kl`）。

---

## 8. 未采集 / 待补

- [x] 坚果 H70 的 `key 127` / `key 107` → **2026-11-14 17:00 补采完成**（`127 MENU`、`107 MOVE_END`），
      同时发现厂商改键 `key 70 MIC_KEY`
- [ ] 小米 4.3 的 `key 107`（本次电视未开机 / adb 未开，连接被拒；不影响结论）
- [ ] 第四台宿主（小米家庭音响 / 其他盒子）补测，凑齐第五个样本
- [ ] 触控板 `Consumer 0x0041–0x0045` 在坚果上的 UI 级别验证（内核事件已通，UI 响应未单测）
- [ ] 坚果 `MIC_KEY` 的实际行为（是否唤起系统语音/麦克风）：本次只拿到键布局，未做行为验证
- [ ] 坚果音量键未证实：`volume_music` 不随 `VOLUME_UP/DOWN` 变化，需确认是走厂商音频通路还是未处理
