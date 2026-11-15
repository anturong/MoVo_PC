---
brand: 华为
model: KANT-350C
os: Android 10 / EMUI 12
model_aliases: [主卧的智慧屏, KANT-350C, 智慧屏]
brand_aliases: [华为]
tested_by: anturong
date: 2026-11-13
quirks.keyboard.legacy_host: false
quirks.keyboard.nav_scheme: remote
quirks.keyboard.consumer_keys: partial
quirks.touchpad.pointer: true
quirks.touchpad.scroll_wheel: true
quirks.touchpad.sensitivity: 1.0
quirks.gamepad.dpad_mode: native
quirks.gamepad.axes_supported: true
# N2 宿主能力表（2026-11-13 端到端实测，getevent 佐证见正文）：
# 键盘集合整体有效（字母数字 / 方向 0x4F–0x52 / Enter 0x28 / Esc 0x29）；
# Consumer 方向 0x042–0x045 不产生任何输入事件 —— 允许清单里不声明即不认；
# 返回 0x0224 / 主页 0x0223 有效；鼠标集合未确认，不声明（走保守默认）。
cap.keyboard: standard
cap.consumer: [0x0223, 0x0224]
---

# 华为 KANT-350C「主卧的智慧屏」

> 由根目录 `ADB_KEYCODE_PROBE.md`（2026-11-13 电视端 adb 只读探析实录）提炼。

## 关键结论

| 项 | 结论 |
|---|---|
| HID 主机能力 | `Profile: HidHostService` 存在，自带遥控器 HDRC-BV1 是 bus=0x0005 蓝牙 HID |
| 首次全键无反应根因 | `HidHostService.mInputDevices` 手机 MAC 状态 `0`（配对成功但 HID 通道没建立），不是键码错 |
| 确认键 | 键盘 `0x28` Enter（原装遥控器位图没有 KEY_SELECT(353)，它的确认就是 KEY_ENTER） |
| Esc | `0x29` 只产生 ESCAPE，不是 BACK；遥控「返回」要发 Consumer `0x0224` |
| Consumer Menu Up/Down/Left/Right (0x042–0x045) | **不产生任何输入事件**（内核没映射），方向键必须走键盘 `0x4F–0x52` |
| Consumer 0x0223/0x0224 | 主页 / 返回 可用 |
| Consumer 音量/播放 0x0E9/0x0EA/0x0E2/0x0CD | 可用（Generic.kl 有映射） |
| 能力表（N2 `cap.*`） | `cap.keyboard: standard`；`cap.consumer: [0x0223, 0x0224]`；`cap.mouse` 不声明（未确认，走保守默认） |

## 证据链（完整版见 ADB_KEYCODE_PROBE.md）

```bash
adb connect 192.168.3.61:5555
adb -s 192.168.3.61:5555 shell dumpsys bluetooth_manager | grep -A6 'Profile: HidHostService'
adb -s 192.168.3.61:5555 shell getevent -i
adb -s 192.168.3.61:5555 shell cat /system/usr/keylayout/Generic.kl
# 实测：0007001e → KEY_1、0007001a → KEY_W（键盘集合完全有效）
```

## 已知问题与修法

- 按键全无反应先查 `HidHostService.mInputDevices` 状态是否 `0 → 2`，
  与键码无关；必要时两端「忘记此设备」重新配对。
- 电视确认键是 ENTER 而非 DPAD_CENTER，所以本档案 `nav_scheme: remote`
  （键盘方向 + Enter 确认 + Consumer 返回/主页），与原装遥控器同通道。
- 工具：`tools/tv_hid_probe.py`（dump / watch / keys 三个子命令）可整链复用。
