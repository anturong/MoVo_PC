---
name: movo-tv-keycode-probe
description: 电视 / 投影 / 盒子等 Android 宿主的蓝牙 HID 按键码取证与适配方法。用于判定宿主是否为经典蓝牙 HID 主机、手机 HID 通道是否建立、用 getevent 位图 + Generic.kl + 内核 hid-input 映射反推「HID usage → Linux KEY_* → Android keycode」、用前后帧像素差判定按键是否真被系统消费、并把结论落成「三码合一」机型适配档案（键盘码 / 遥控码 / 鼠标码 + 每键兜底顺序）。当出现「按键完全没反应 / 方向键按了不动 / 回车不等于确认 / 换一台电视要重取键码 / 要写或校订机型适配 .md」时使用。
agent_created: true
---

# 电视端蓝牙按键码取证（三码合一）

## 这个技能解决什么

手机充当电视的蓝牙 HID 设备时，**「发什么码」和「宿主认什么码」是两件事**：
读开源 App 源码只知道前者，只有在宿主（电视 / 投影 / 盒子）上取证才知道后者。
本技能把这件事固化成可复现的流程：先判通道通不通，再取宿主认哪些码，再用像素差判定有没有真被消费，
最后落成一份能直接导入 App 的机型适配档案。

## 三条铁律（违反就会得出错误结论）

1. **先判通道，再论码。** 宿主侧 HID 设备状态不是「已连接」时，换任何键码都无效——历史上
   「方向键全没用」的真因就是 HID 通道没建立，不是键码错。
2. **「有效」= 宿主 UI 有可见变化（前后帧像素差 > 0）。** 只有内核 `EV_KEY` 事件、界面无变化，
   记为**半通**（码到了内核，但没有组件消费它）。只看 `getevent` 有输出就判「可用」是已被推翻的误判。
3. **不猜，留白。** 某台设备没采集到 `Generic.kl` 某行就写「未采集」，不要用「应该和别的机器一样」填值。

## 工作流

### 第 0 步：把两端连上 adb

```bash
ADB=/d/Android/Sdk/platform-tools/adb.exe      # Windows/Git Bash 下 PATH 里通常没有 adb，写全路径
$ADB connect <宿主IP>:5555
$ADB devices -l
```

判据：宿主出现在 `devices` 里且状态 `device`（不是 `offline` / `unauthorized`）。
宿主没开网络 adb 时用 USB 线连，serial 换成 `$ADB devices` 里那一串。

### 第 1 步：一次拉齐全量证据（自动出报告）

```bash
python scripts/tv_hid_probe.py dump <宿主IP>:5555 --out reports/<品牌>_<型号>.md
python scripts/tv_hid_probe.py keys <宿主IP>:5555 30      # 只抓按键：让用户按遥控器
python scripts/tv_hid_probe.py watch <宿主IP>:5555 600    # 实时看按键 + HID 状态变化
```

`dump` 采集：系统属性、`dumpsys input`（识别 `bus=0005` 的蓝牙 HID 设备）、`getevent -i` 的 KEY 位图、
`Generic.kl` 关键行、`dumpsys bluetooth_manager` 的 `HidHostService` 设备状态、shell 权限，
并自动生成 usage→KEY→Android 对照表。

判据（看到什么算什么）：

| 观察点 | 通过 | 不通过时的含义 |
|---|---|---|
| `Profile: HidHostService` | 存在 | 宿主不是经典蓝牙 HID 主机，手机这套方案在这台设备上不可用 |
| `dumpsys input` 里有 `bus=0005` 设备 | 有（自带遥控器通常就是） | 宿主没枚举任何蓝牙 HID 设备 |
| `HidHostService.mInputDevices` 里手机 MAC 后跟 `2` | `2` = 已连接 | `0` = 配对成功但 HID 未连接 → **先去修通道，别改码** |

### 第 2 步：取宿主自带遥控器的真实 keycode

```bash
$ADB -s <IP>:5555 shell dumpsys bluetooth_manager | grep -A8 'Profile: HidHostService'
$ADB -s <IP>:5555 shell getevent -i                     # 找 bus=0005 那台的 KEY (0001) 位图
```

把位图里的 Linux keycode 逐个记下来（`getevent -i` 的位图是十六进制小端块，脚本已解析）。
这一步的用途：**1:1 复刻自带遥控器**，比自己猜哪套通道有效快得多。

### 第 3 步：把 keycode 翻成 Android 键

```bash
$ADB -s <IP>:5555 shell cat /system/usr/keylayout/Generic.kl
```

只看需要的行（`DPAD_*` / `ENTER` / `ESCAPE` / `BACK` / `HOME` / `DPAD_CENTER` / `VOLUME_*` /
`MEDIA_PLAY_PAUSE` / `MOVE_HOME` / `MENU`），并注意厂商是否改过：

- 旧系统（Android 4.3）`Generic.kl` 是旧格式：`key <十进制 keycode> <Android key>`，`grep usage` 为 0
- 新系统有 `key usage 0x0c00xx <Android key>` 段
- **厂商改键是真实存在的**：坚果 H70 把 `key 28` 改成 `DPAD_CENTER`、`key 70` 改成 `MIC_KEY`

完整对照（键盘码 / 遥控码 / 三台实测差异 / 死键清单）见 `references/code-map.md`。

### 第 4 步：动态验证——按下去，看宿主收到什么

```bash
$ADB -s <IP>:5555 shell getevent -lt /dev/input/eventN     # N 从第 2 步的 dumpsys input 里拿
```

一边在手机 App 上按键，一边看这条通道。判据与分支：

| 现象 | 结论 | 下一步 |
|---|---|---|
| 完全无 `EV_KEY` 输出 | 码没到宿主 | 查通道状态（回到第 1 步）；查描述符集合是否被宿主接受；查报文长度 / Report ID |
| 有 `EV_KEY`，但宿主 UI 无变化 | **半通** | 换通道：键盘码 ↔ Consumer 遥控码 互换；见 `references/pitfalls.md` 的假阴性说明 |
| 有事件且界面响应 | 该码在这台设备上可用 | 记进档案 `cap.*` 与 `keys.*` |

像素差判定（「半通」的唯一客观依据）：

```bash
$ADB -s <IP>:5555 exec-out screencap -p > before.png
# 在手机上按下目标键
$ADB -s <IP>:5555 exec-out screencap -p > after.png
# 用任意图像库算两图差异像素数；0 = 未被消费
```

### 第 5 步：鼠标码单独取证（决定触控板出不出光标）

多数电视**不给第三方 HID 建指针设备**，所以「鼠标码」必须单独验证，不能因为键盘码通就推断鼠标通。

```bash
python scripts/tv_bt_mouse_capture.py <宿主IP>:5555 --out reports/bt_mouse.md
```

做法：把一只**真实蓝牙鼠标**配对到宿主，按脚本提示做移动 / 左键 / 右键 / 滚轮，脚本抓
`getevent -l`、`report_descriptor`、`idc` 配置。判据：

- 真实鼠标能动光标 → 宿主有指针能力，手机发鼠标集合（Report 3）才有意义
- 真实鼠标也不能动 → 宿主不给第三方 HID 建指针设备，触控板只能走方向键降级

### 第 6 步：落成「三码合一」档案

复制 `assets/profile-template.md` → `profiles/<品牌>-<型号>.md`，按实测填：

| 字段 | 含义 | 取值来源 |
|---|---|---|
| `brand` / `model` / `os` | 身份 | 第 0 步 `getprop` |
| `model_aliases` | 参与自动匹配的蓝牙名关键词 | 宿主在手机蓝牙列表里显示的名字 |
| `cap.keyboard: standard` | 键盘集合整体有效 | 第 4 步逐键实测 |
| `cap.consumer: [0x0223, 0x0224]` | 只列**实测有效**的 Consumer usage | 第 4 步，无效的不要写 |
| `quirks.touchpad.pointer` | 触控板能否发真指针 | 第 5 步 |
| `keys.<界面键>: [a, b]` | 该键的兜底顺序，取第一个被认的 | 第 4 步 |

语义要点：

- 键**存在但值为空数组** = 该键在这台设备上明确不可用（UI 置灰）；键**不存在** = 走默认兜底顺序
- `cap.consumer` 是**允许清单**，不是能力声明：不在清单里 = 这台不认，不要「保险起见多写几个」
- 宿主缓存过旧描述符时，新增集合永远不生效 → 两端「忘记此设备」重新配对，见 `references/pitfalls.md`

导入与验证：App 设置页 / TV 键盘抽屉导入该 `.md`，状态显示已加载档案数 +1；重连宿主后
逐键按一遍，按第 4 步的判据确认生效。

## 输出物

| 产物 | 落点 |
|---|---|
| 宿主取证报告 | `reports/<品牌>_<型号>.md`（脚本 `--out` 自动生成） |
| 机型适配档案 | `profiles/<品牌>-<型号>.md`（模板在 `assets/`） |
| 跨机型差异结论 | 追加到 `reports/keyboard_matrix_2026-11-14.md` 同类矩阵 |

## 附：本仓已有的实测样本（可直接对照，不要重复测）

| 宿主 | 系统 | 结论要点 |
|---|---|---|
| 华为 KANT-350C「主卧的智慧屏」 | Android 10 / EMUI 12 | 键盘方向 `0x4F–0x52` 与 Consumer 方向 `0x042–0x045` 等价；`0x28` 只出 ENTER；`0x0224`/`0x0223` 返回/主页有效；Consumer 方向在这台**无效**（允许清单不声明就不认） |
| 小米 MiTV2-49 | Android 4.3 | 静态码表与华为同构；`key 102 HOME`（唯一把键盘 Home 当真 HOME 的老系统）；原装遥控器位图里没有 `KEY_SELECT(353)` |
| 坚果 JMGO H70 投影 | Android 5.1.1 | 厂商改键：`key 28 DPAD_CENTER`、`key 70 MIC_KEY`；MENU 语义整机不消费；唯一能画出真光标的样本 |

## 参考文件

- `references/code-map.md`：HID usage → Linux KEY → Android 全表、三台实测差异、死键清单、三条键位硬约束
- `references/pitfalls.md`：adb / Git Bash / 权限 / 描述符缓存 / 假阴性 / 常见误判
- `assets/profile-template.md`：机型适配档案模板（含每个字段的填写说明）
- `scripts/tv_hid_probe.py`：宿主侧一次拉齐证据
- `scripts/tv_bt_mouse_capture.py`：用真实蓝牙鼠标验证宿主指针能力

## 一句话

**先证明通道通，再证明码对，再证明界面动；三样都过才写进档案。**
