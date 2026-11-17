# 码表对照：HID usage → Linux KEY_* → Android keycode

本文件是 `movo-tv-keycode-probe` 的查表附件。所有条目都来自实测（`getevent -lt` 报文 +
`Generic.kl` 原文 + Linux `drivers/hid/hid-input.c` 逐行核对），未采集到的一律留空并标注。

## 1. 一条按键报文要过三个环节

```
手机 App          HID usage            内核 hid-input.c         Generic.kl          宿主 Android
Report 1/2  →  0x0007:0x004F      →   hid_keyboard[0x4F]   →   key 106    ...   →   KEYCODE_DPAD_RIGHT
               0x000C:0x0224      →   HID_UP_CONSUMER 分支  →   key 158  BACK   →   KEYCODE_BACK
```

- 第二环节（内核映射）在 Android 各版本上**完全一致**
- 第三环节（`Generic.kl`）只有个别行不同，且**厂商会改**
- 结论：不需要「按机型换整套码表」，只需按能力分支几个特例

## 2. 键盘集合（Usage Page 0x07，Report ID 1）

| HID usage | 报文示例（8 字节） | Linux KEY | Android（常见） |
|---|---|---|---|
| `0x52` UpArrow | `01 00 00 52 00 00 00 00` | KEY_UP / 103 | DPAD_UP |
| `0x51` DownArrow | `01 00 00 51 00 00 00 00` | KEY_DOWN / 108 | DPAD_DOWN |
| `0x50` LeftArrow | `01 00 00 50 00 00 00 00` | KEY_LEFT / 105 | DPAD_LEFT |
| `0x4F` RightArrow | `01 00 00 4F 00 00 00 00` | KEY_RIGHT / 106 | DPAD_RIGHT |
| `0x28` Enter | `01 00 00 28 00 00 00 00` | KEY_ENTER / 28 | ENTER（**不是** DPAD_CENTER，坚果除外） |
| `0x29` Esc | `01 00 00 29 00 00 00 00` | KEY_ESC / 1 | ESCAPE（**不是** BACK） |
| `0x2B` Tab | `01 00 00 2B 00 00 00 00` | KEY_TAB / 15 | TAB |
| `0x2C` Space | `01 00 00 2C 00 00 00 00` | KEY_SPACE / 57 | SPACE |
| `0x2A` Backspace | `01 00 00 2A 00 00 00 00` | KEY_BACKSPACE / 14 | DEL |
| `0x4A` Home | `01 00 00 4A 00 00 00 00` | KEY_HOME / 102 | HOME（仅 4.3）/ **MOVE_HOME**（5.1+） |
| `0x4D` End | `01 00 00 4D 00 00 00 00` | KEY_END / 107 | MOVE_END（电视无意义） |
| `0x4B` PageUp | `01 00 00 4B 00 00 00 00` | KEY_PAGEUP / 104 | PAGE_UP（TV 列表不响应） |
| `0x4E` PageDown | `01 00 00 4E 00 00 00 00` | KEY_PAGEDOWN / 109 | PAGE_DOWN（同上） |
| `0x65` Application | `01 00 00 65 00 00 00 00` | KEY_COMPOSE / 127 | MENU |
| `0x47` ScrollLock | `01 00 00 47 00 00 00 00` | KEY_SCROLLLOCK / 70 | 死键（坚果被改成 MIC_KEY） |
| `0x46` PrintScreen | `01 00 00 46 00 00 00 00` | KEY_SYSRQ / 99 | 无行为 |
| `0x48` Pause | `01 00 00 48 00 00 00 00` | KEY_PAUSE / 119 | 无行为 |

字母数字：`a`=`0x04` 起连续到 `z`=`0x1D`；`1`–`9`=`0x1E`–`0x26`，`0`=`0x27`。
修饰键用报文第 0 字节位掩码：左 Ctrl `0x01`、左 Shift `0x02`、左 Alt `0x04`、左 GUI `0x08`，
右 Ctrl `0x10`、右 Shift `0x20`、右 Alt `0x40`、右 GUI `0x80`。

## 3. Consumer 遥控集合（Usage Page 0x0C，Report ID 2）

报文 2 字节，16 位 usage **小端**：`0x0224` 写成 `24 02`，`0x0E9` 写成 `E9 00`。
描述符 Logical Maximum 必须 ≥ `0x03FF`（本文实现用 `0x26 FF 03`），否则装不下 `0x02xx` 的值。

| HID usage | 报文 | Linux KEY | Android | 实测备注 |
|---|---|---|---|---|
| `0x0041` Menu Select | `41 00` | KEY_SELECT / 353 | DPAD_CENTER | 华为原装遥控器位图里**没有** 353，仅作兼容方案 |
| `0x0042` Menu Up | `42 00` | KEY_UP / 103 | DPAD_UP | 华为实测**无效**（允许清单不声明就不认） |
| `0x0043` Menu Down | `43 00` | KEY_DOWN / 108 | DPAD_DOWN | 同上 |
| `0x0044` Menu Left | `44 00` | KEY_LEFT / 105 | DPAD_LEFT | 同上 |
| `0x0045` Menu Right | `45 00` | KEY_RIGHT / 106 | DPAD_RIGHT | 同上 |
| `0x0223` AC Home | `23 02` | KEY_HOMEPAGE / 172 | HOME | **回桌面唯一通用走法** |
| `0x0224` AC Back | `24 02` | KEY_BACK / 158 | BACK | 通用 |
| `0x00E9` Volume Up | `E9 00` | KEY_VOLUMEUP / 115 | VOLUME_UP | 小米 / 华为可用；坚果走厂商音频通路，未证实 |
| `0x00EA` Volume Down | `EA 00` | KEY_VOLUMEDOWN / 114 | VOLUME_DOWN | 同上 |
| `0x00E2` Mute | `E2 00` | KEY_MUTE / 113 | VOLUME_MUTE | 小米侧源码级已核 |
| `0x00CD` Play/Pause | `CD 00` | KEY_PLAYPAUSE / 164 | MEDIA_PLAY_PAUSE | 小米侧源码级已核 |
| `0x0221` AC Search | `21 02` | KEY_SEARCH / 217 | SEARCH | 映射通，宿主 App 决定是否处理（半通） |
| `0x0040` Menu | `40 00` | KEY_MENU / 139 | MENU | 备用菜单通道 |
| `0x006F` / `0x0070` Brightness | `6F 00` / `70 00` | KEY_BRIGHTNESS_* / 224 / 225 | BRIGHTNESS_* | 映射在，但电视/投影亮度不走按键通道 |

## 4. 鼠标集合（Usage Page 0x01，Report ID 3）

4 字节：`[按键位, REL_X, REL_Y, 滚轮]`，X/Y 为**有符号单字节**（-127..127），按键位
左 `0x01`、右 `0x02`、中 `0x04`。

**关键判据**：宿主只有在内核收到鼠标集合（含 REL 轴）后才会创建带 REL 轴的输入设备并画光标。
所以「键盘通」不等于「鼠标通」，必须用真实蓝牙鼠标单独验证（`scripts/tv_bt_mouse_capture.py`）。

## 5. 三台宿主的实测差异（同一份码表，只有个别行不同）

| Linux KEY | 我们发的 usage | 小米 4.3 | 华为 10 | 坚果 5.1.1 | 后果 |
|---|---|---|---|---|---|
| `28` KEY_ENTER | 键盘 `0x28` | `ENTER` | `ENTER` | **`DPAD_CENTER`**（厂商改） | 坚果上回车天然是确认；另两台上是回车 |
| `102` KEY_HOME | 键盘 `0x4A` | **`HOME`** | `MOVE_HOME` | `MOVE_HOME` | 键盘 Home 只有老小米真正回桌面 → 不能靠它做「桌面」 |
| `172` KEY_HOMEPAGE | Consumer `0x0223` | `HOME` | `HOME` | `HOME` | 三台一致，回桌面用它 |
| `107` KEY_END | 键盘 `0x4D` | 未采集 | `MOVE_END` | `MOVE_END` | 电视上无意义 |
| `127` KEY_COMPOSE | 键盘 `0x65` | `MENU` | 未采集 | `MENU` | 映射在，坚果系统不消费 MENU |
| `353` KEY_SELECT | Consumer `0x0041` | `DPAD_CENTER` | `DPAD_CENTER` | `DPAD_CENTER` | 小米原装遥控器位图无 353，仅兼容用 |
| `70` KEY_SCROLLLOCK | 键盘 `0x47` | — | — | **`MIC_KEY`**（厂商改） | 只有坚果不是死键 |

`Generic.kl` 关键行（原文摘要）：

- 小米 4.3（旧格式）：`key 28 ENTER` / `key 102 HOME` / `key 127 MENU` / `key 172 HOME` /
  `key 353 DPAD_CENTER` / `key 158 BACK`
- 华为 10：`key 28 ENTER` / `key 102 MOVE_HOME` / `key 172 HOME` / `key 353 DPAD_CENTER` /
  `key 224 BRIGHTNESS_DOWN` / `key 225 BRIGHTNESS_UP` / `key usage 0x0c006F BRIGHTNESS_UP`
- 坚果 5.1.1：`key 15 TAB` / `key 28 DPAD_CENTER` / `key 70 MIC_KEY` / `key 99 SYSRQ` /
  `key 107 MOVE_END` / `key 127 MENU` / `key 172 HOME` / `key 217 SEARCH` / `key 353 DPAD_CENTER`

## 6. 不要放上界面的死键

`PrtSc`(SYSRQ 99)、`Scroll`(70)、`Pause`(BREAK 119)、`PgUp/PgDn`(104/109，TV 列表不响应)、
`End`(MOVE_END 107)、亮度 ±（宿主不走按键通道）。

`Fn` 不要发报文：HID Keyboard/Keypad 页里没有 Fn 这个 usage，实体键盘的 Fn 是控制器内部层开关，
主机永远看不到。Fn 只能作为本地切层，产物是那组 Consumer 键。

## 7. 三条键位硬约束（跨机型实测得出）

1. **回桌面必须走 Consumer `0x0223`**，不能用键盘 `0x4A`——5.1 及以上是 `MOVE_HOME`（光标到行首）。
2. **确认保持键盘 `0x28`**，不要换 Consumer `0x0041`——小米原装遥控器位图无 353；`0x28` 三台都能确认。
3. **Menu 必须按能力分支**——小米能拉工具条、坚果整机不消费；同一份描述符、同一套码，只改 UI 上键的有无。

## 8. 报文与描述符速查

| Report ID | 集合 | 报文长度 | 布局 |
|---|---|---|---|
| 1 | 键盘 | 8 B | 修饰键 1 + 保留 1 + 6 个键码 |
| 2 | Consumer | 2 B | 16 位 usage 小端 |
| 3 | 鼠标 | 4 B | 按键位 + REL_X + REL_Y + 滚轮 |
| 4 | 手柄 | 14 B | 19 按钮 + Hat + 5 根 16 位轴（中位 32767） |

全量描述符 = 键盘 65 + Consumer 25 + 鼠标 54 + 手柄 85 = **229 B**（不是 230）。
宿主缓存过旧描述符时不认新增集合，见 `references/pitfalls.md`。
