---
# 蓝牙机型适配档案模板（开源社区共建）
# 复制本文件，改名为「品牌-型号.md」，按注释逐项填写；
# 头部字段是机器可读的（App 导入后自动套用 quirks），正文写给人看的证据。
# 注意：冒号后面跟一个空格；列表用 `  - item` 或 `[a, b]`；# 开头行是注释。

# ── 基本信息 ──────────────────────────────────────────────
# 品牌，打头（华为 / 坚果 / 小米 / TCL ...）
brand:
# 型号（KANT-350C / H70 / MiTV2-49 ...）
model:
# 宿主系统与版本（Android 10 / EMUI 12 / Android 5.1 ...）
os:
# 型号类别名数组（参与自动匹配）：连接宿主时自动匹配本档案（忽略大小写）。
# 填宿主在系统蓝牙里显示的名字的关键词，可多填几个提高命中率。
# 写型号关键词与具体词（如 H70、KANT-350C）；含字母数字的别名按词边界匹配，
# 即 H70 不会误命中 OPPO H700 这类更长的串。注意不要填裸品牌词（2 字符品牌词
# 如「坚果」误命中面大），品牌词请放到 brand_aliases。
# 旧键 bt_name 仍被兼容读取（仅当缺 model_aliases 时回读），新档案请用本键。
model_aliases:
  - 机型蓝牙名关键词1
  - 机型蓝牙名关键词2
# 品牌类别名数组（**仅展示提示，不参与自动匹配**）：填品牌词，如 华为 / 坚果。
brand_aliases:
  - 品牌
# 实测人（社区署名，可留空）
tested_by:
# 实测日期 yyyy-MM-dd
date:

# ── quirks：键盘集合（Report 1/2）────────────────────────
# 旧主机兼容：true = 键盘报文改写成 2 字节（仅当宿主把 8 字节键盘报文
# 解析成鼠标位移时才开；缓存清干净后应关掉）
quirks.keyboard.legacy_host: false
# 导航键方案：remote（键盘方向+Enter 确认+Consumer 返回/主页，默认）
#            hybrid（全 Consumer 遥控 usage）
#            keyboard（纯键盘语义，PC/输入框用）
quirks.keyboard.nav_scheme: remote
# 宿主是否认 Consumer 集合（true/false；存档字段，暂不生效）
quirks.keyboard.consumer_keys: true

# ── quirks：触控板（Report 3）────────────────────────────
# 宿主认鼠标集合、指针模式可用（存档字段，暂不生效）
quirks.touchpad.pointer: true
# 滚轮 REL_WHEEL 可用（存档字段，暂不生效）
quirks.touchpad.scroll_wheel: true
# 指针灵敏度建议倍率（1.0 = 默认；存档字段，暂不生效）
quirks.touchpad.sensitivity: 1.0

# ── quirks：手柄（Report 4）──────────────────────────────
# 十字键输出档位：native（标准 HID hat，默认）/ android / web
quirks.gamepad.dpad_mode: native
# 宿主认手柄五轴（存档字段，暂不生效）
quirks.gamepad.axes_supported: true
---

# 品牌型号：把上面的 brand/model 抄到这里当标题

## 证据（人可读）
在这节写实测过程：怎么发现问题、取了什么证据（adb logcat / getevent /
report_descriptor 字节数 / dumpsys 输出摘录）、怎么修、验收结果。
格式随意，但请给出**可复现的命令**，例如：

```bash
adb -s <host> shell "wc -c < /sys/class/hidraw/hidraw0/device/report_descriptor"
adb -s <host> shell "getevent -lt /dev/input/eventN"
```

## 已知问题与修法
- （示例）宿主缓存过旧描述符 → 「忘记此设备」重新配对，见
  docs/BT_HID_TROUBLESHOOTING.md 第 3 节。
