# 路线图

> 最后更新：2026-11-15

本文件记录**已规划但未实现**的工作。已完成的能力见 [USER_GUIDE.md](USER_GUIDE.md)，
历史演进见 [BT_KEYBOARD_NOTES.md](../BT_KEYBOARD_NOTES.md)。

---

# 重点计划 1：Windows XInput 兼容（ViGEmBus 桥接）

## 为什么需要

当前手机通过**标准蓝牙 HID** 注册成通用手柄（Report ID 4，19 按钮 + Hat + 5 根 16 位轴）。
Windows 能正确识别（`joy.cpl` 里可见、四集合 COL01–COL04 全部枚举），但它落在 **DirectInput** 体系里。

问题出在游戏侧：

| 场景 | 现状 | 影响 |
|---|---|---|
| Android TV / 电视盒子 / 平板 | 完全正常 | 无 |
| Windows 通用软件操作、Steam（Steam Input 接管） | 正常 | 无 |
| **只支持 XInput 的 Windows 游戏** | **完全不认这个手柄** | 无法游玩 |
| 部分 XInput 优先的游戏 | 能识别但按键映射错乱 | 需手动配置 |

XInput 是 Windows 游戏事实上的手柄标准。用户拿手机当 PC 手柄时，兼容性会明显不如真实 Xbox 手柄或 DS4Windows 这类方案。

## 目标

在**不破坏现有零安装路径**的前提下，为 Windows 提供一条可选的 XInput 输出路径：

- 不装任何东西时：蓝牙 HID 直连，行为与今天完全一致（DirectInput）
- 装了桥接后：游戏看到一台**虚拟 Xbox 360 手柄**（XInput），兼容性对齐 DS4Windows

## 方案设计：双路径并存

```
路径 A（现有，保留）
  手机 ──经典蓝牙 HID──> 主机系统 HID 驱动 ──> DirectInput 设备
  特点：零安装、跨平台（Windows/macOS/Linux/Android TV）、有蓝牙延迟

路径 B（新增，可选）
  手机 ──数据通道──> PC 端桥接程序 ──ViGEmClient──> ViGEmBus 虚拟 Xbox 360 手柄 ──> XInput
  特点：需装 ViGEmBus 驱动 + 运行 PC 端程序、仅 Windows、兼容性最好
```

两条路径**互不干扰**，用户按需选择。路径 B 不替代路径 A。

## 路径 B 的数据通道：两个候选

| 方案 | 链路 | 优点 | 缺点 |
|---|---|---|---|
| **B1 读 HID 报告** | 蓝牙 HID → PC 用 `hidapi` 读 Report 4（14 字节） → `vgamepad` 输出 | 不依赖网络；纯蓝牙 | 需额外依赖 hidapi；要处理设备枚举与报告解析；无法回传震动 |
| **B2 走 WSS**（推荐） | 手机手柄页 → WSS（MoVo 现有链路，默认端口 8888） → PC 直接收摇杆/按键数据 → `vgamepad` 输出 | 复用已有 PC 端与协议；无需解析 HID；**可双向传震动**；延迟可控 | 需要同一 WiFi；需要 PC 端程序运行 |

**推荐 B2**。理由：MoVo 已经有 PC 端（`server.py`）和 WSS 基础设施，手柄页也已有完整的报文组装逻辑（`hid_protocol.dart` 的 `gamepadReport`），只需在 PC 端把「收到的摇杆数据」翻译成 `vgamepad` 调用，改动集中在 PC 侧，手机侧仅需增加一个「手柄数据推送」开关。

## 技术选型

| 组件 | 选择 | 授权 | 状态 |
|---|---|---|---|
| 虚拟手柄驱动 | **ViGEmBus** | BSD-3-Clause | ⚠️ **2023-11-02 归档停更**（见下节） |
| 客户端库 | ViGEmClient | MIT | 随驱动一并归档 |
| Python 绑定 | `vgamepad`（封装 ViGEmClient，提供 `VX360Gamepad` / `VDS4Gamepad`） | MIT | 需在实施前复核维护状态 |

### ⚠️ ViGEmBus 的选型风险（必须知悉）

- ViGEmBus 已于 **2023-11-02 因商标冲突（与 ViGEM GmbH）停止开发并归档**，最后版本 **1.22.0**
- 驱动本身**仍可正常安装使用**，DS4Windows、DualSenseX、Parsec 等仍在依赖它
- **不再有安全更新与兼容性修复**：未来 Windows 大版本更新可能导致失效
- 官方继任项目 **VirtualPad** 尚在开发中，未发布稳定版

**应对**：把虚拟手柄输出层做成**可替换的适配器接口**（`VirtualPadBackend`），首版实现 ViGEmBus，未来 VirtualPad 稳定后新增一个实现即可，不改上层逻辑。

## 实施步骤（建议顺序）

1. **PC 端骨架**：在 `server.py` 侧新增 `virtual_pad.py`，定义 `VirtualPadBackend` 抽象（`connect / update(axes, buttons, hat) / disconnect`），先实现一个「空后端」用于无驱动环境测试
2. **ViGEm 后端**：实现 `ViGEmBackend`，用 `vgamepad.VX360Gamepad`；驱动缺失时给出明确提示与安装指引，不崩溃
3. **协议扩展**：WSS 新增消息类型（如 `pad_state`），字段与现有 `gamepadReport` 对齐（按钮位掩码、Hat、5 轴），保持前后端同源
4. **手机侧开关**：设置页新增「手柄走 PC 桥接（XInput）」开关，开启后手柄页同时向 WSS 推状态；关闭则保持纯蓝牙 HID
5. **震动回传**（可选，二阶段）：PC 收到 XInput 震动指令后回推手机，手机触发振动马达
6. **文档与引导**：USER_GUIDE 增加「想在 Windows 游戏里用？装桥接」一节，含驱动安装、杀软误报说明

## 验收标准

- [ ] 不装 ViGEmBus 时，路径 A 行为与今天**完全一致**（无回归）
- [ ] 装了驱动后，`joy.cpl` 中出现 **Xbox 360 Controller**（虚拟设备）
- [ ] 只支持 XInput 的游戏（如 Forza 系列、部分赛车/体育游戏）能直接识别并可用
- [ ] 摇杆/扳机/十字键/面键映射与真实 Xbox 手柄一致
- [ ] 端到端延迟（手指移动 → 游戏响应）< 20ms（局域网）
- [ ] 驱动缺失、WSS 断连等异常路径有明确提示，不崩溃
- [ ] 与现有蓝牙 HID 路径可同时工作（手机同时被识别为 HID 手柄 + 虚拟 Xbox 手柄时，用户可自行禁用一个）

## 待决问题

1. 桥接是否需要做进现有 `server.py`，还是独立可执行文件（后者对用户更清晰，但要处理分发）
2. 是否要在手机端显示「当前是 XInput 模式」，避免用户困惑于「为什么 `joy.cpl` 里有两个手柄」
3. `vgamepad` 的维护状态与 Python 版本兼容性需实测
4. 驱动安装涉及的杀软误报、管理员权限，需要写进引导文档

---

# 计划 2：设备级配置记忆 ✅ 已实现并随 v1.29.1 发版（2026-11-15）

> **实现状态**：B1–B5 全部落地，版本号 `1.29.1+2036`。核心验收点已在 `DESKTOP-RECSLPS`
> 真机通过：`applyHostOverride 00:1A:7D:DA:71:11 legacy=false source=auto`，顶栏 `Std·自动`，
> 换主机不再串味。坚果投影也已实测接入：重连重走 SDP，缓存写入 229B 四集合描述符，
> `Handlers=sysrq kbd mouse0 event10` 键鼠同机；切回 PC 后 `Std·自动`、三灯全灭、
> 40 条标准键盘报文无 `(compat)`。字节级佐证因 logcat 被清有缺口，详见交班记录第九节。
> 仍待补：冷启动重连、升级迁移、B5 主动点亮三灯、坚果保持 Compat 时切 PC。
>
> - `legacy_host` 改为按蓝牙地址存于 SharedPreferences 单 key `device_overrides`
>   （JSON `{ "AA:BB:..": { legacy, nav, dpad, source } }`）
> - 原生在 **三条路径**自主恢复该设备的配置：`connect()` 成功、`onAppStatusChanged`（主机挂上来）、
>   `onConnectionStateChanged(CONNECTED)`——不依赖 Dart 主动下发，冷启动 / 后台重连同样正确
> - Dart 侧修正 `getOverrides()` 恢复 nav / dpad；顶栏 chip 显示 `Std·自动 / Compat·手动`
> - 长按 chip 可「清除本机手动设置 / 恢复自动」（回落档案值，无档案则 Std）
> - 旧全局 key `legacy_host` **主动丢弃不迁移**（无法判断归属，迁移等于把串味 bug 搬进新表）
> - B5：`connect()` 成功分支补 `resetLeds()`，换主机不再残留上一台的灯
> - 测试：**152 条全绿**（基线 70 + 本轮新增 82），`flutter analyze` 干净；加上第八节的鼠标键修复后当前为 **156 条**
>
> **尚未验证**：整包 APK 构建（本机沙箱把 `wsl.exe` 列入程序黑名单，flutter 工具链起不来）、
> 真机回归（见 `HANDOFF_2026-11-15.md` 第七节的验收清单）。

## 要解决的三个症状

1. **`legacy_host` 跨设备污染**：该开关是全局存储（`BluetoothHidController.kt:99` 的 `prefs`），给坚果 H70 开过 `Compat` 后，换到 Windows 也带着。而 Compat 模式下键盘报文会改成 2 字节塞进 `id=2`，在标准主机上**打不出字**（实测日志 `sendReport id=2 len=2 00 39 (compat)`）
2. **同品牌不同型号无法各记各的**：坚果 M4（与通用逻辑兼容）和 G9（需要 Compat）必须共用一个全局开关，来回切换要手动改
3. **看不出当前是自动匹配还是手动设的**

## 改动清单

| # | 内容 |
|---|---|
| B1 | `legacy_host` 改为按蓝牙地址存储，默认 Std |
| B2 | 新增设备级 override 表：`{ "AA:BB:..": { nav, legacy, dpad, source } }`，`source` 为 `auto` / `manual` |
| B3 | 顶栏 chip 显示来源（手动改过加标记），自动时保持原样 |
| B4 | 长按 chip 弹面板，提供「清除本机手动设置 / 恢复自动」 |
| B5 | 顺带：`connect()` 切新主机时补 `resetLeds()` |

## 依据

- 经典蓝牙 MAC 不随机化，作为主键稳定（BLE 会随机化，但本项目只走经典 HID）
- 手动切换后立即落盘，避免下次连接丢配置
- 存储用一个 JSON key 存全部设备，便于「清除全部」

---

# 计划 3：宿主能力表（三合一码表）

## 目标

把「按机型猜参数」升级为「按宿主能力选码」。当前只有 7 个导航键有 3 套 `NavScheme` 可切换，
键盘字母数字、Consumer 遥控键、鼠标能力全部是单套固定。

> **状态（2026-11-15）**：主体未开工，但两块地基已随发版落地 —— v1.29.1 的设备级
> override 表（按 MAC 逐台积累），v1.29.2 的机型档案随包内置（assets + 运行时合并）。
> 能力表将来可直接沿用同一个「随包发布 + 按设备覆盖」的容器，不必另起炉灶。

## 需要的能力表结构

```yaml
host: 华为 KANT-350C
probe: 2026-11-13 getevent
keyboard:            # 键盘集合里实测有效的 usage
  dpad_up: 0x52
  enter: 0x28
consumer:            # Consumer 集合里实测有效的 usage（null = 这台不认）
  ac_back: 0x0224
  menu_up: null
mouse:
  rel_axes: true     # REL_X/Y 是否被认（决定能否画真指针）
keys:                # 每个界面键的兜底顺序
  桌面: [consumer.ac_home, keyboard.0x4A]
```

## 前置条件

> **探针不是开工门槛，而是长期累积过程。**
> 真实用户的硬件永远拿不全——这正是「三合一表」要解决的问题，而不是它的阻塞理由。
> 表做成**逐设备增量生长**的形态：识别到的设备用实测值，没见过的设备走**保守安全默认**
> （键盘走标准 HID usage、Consumer 只发已知安全的键、不假设宿主有鼠标集合）。
> 每补一台设备的 `getevent` 就往表里加一条，随时可发版；不存在「等数据齐了才能做」。

1. **已有探针**：华为 KANT-350C、坚果 H70（2 台）。其余设备（小米电视等）留空占位，遇到再补，
   空位走安全默认，不影响已知设备
2. **依赖计划 2**（✅ 已满足，v1.29.1）：码表切换后必须按设备记住，否则切了也会丢。
   `device_overrides` 已按蓝牙地址存 `legacy / nav / dpad / source`；v1.29.2 又证明
   「随包内置 + 用户层覆盖」这条发布链路可用，能力表沿用即可
3. **改动面大**：从「3 套枚举」改成「能力表 + 每键兜底顺序」，涉及 `hid_codes.dart`、`device_profile.dart`、渲染层

## 顺带修复

- 档案 `bt_name` 拆成 `model_aliases`（参与自动匹配）/ `brand_aliases`（仅用于提示，不套参数）
  —— **仍待计划 3 主体**
- ✅ **v1.29.2 已做**：`matchesDeviceName` 改为别名子串匹配并删掉反向 `startsWith`
  （`H7` 不再误命中 `H70`，「卧室的坚果投影」能命中坚果档案）。
  这是**过渡实现**，拆分字段时记得给型号类别名加词边界：`H70` 目前会误命中 `OPPO H700`
- ✅ **v1.29.2 已做**：`profiles/华为-KANT-350C.md` / `坚果-H70.md` 随 APK 内置发布，
  `loadAll()` 运行时叠加、内置档不写回 prefs，真机设置页显示「已加载 2 份机型档案」

### 移交计划 3 的非阻塞优化（v1.29.2 QA 提出，本轮未实施）

| 项 | 说明 |
|---|---|
| `saveAll()` 仍是 public | 实仓唯一调用点是 `importFromText()`，当前无 bug；但加「编辑/删除档案」时若误传 `loadAll()` 合并结果，会把内置档固化进 prefs。收口为私有 `_saveStored` 时**需同步改** `test/qa_profile_attack_test.dart` 的 `QA-N` 用例（它直接调 public `saveAll()` 实证该风险） |
| `_profileKey` 裸拼 `brand::model` | brand/model 含 `::` 会碰撞（真实档案不含），可换转义或 record |
| 子串匹配的词边界 | 最短别名「坚果」2 字符；型号类别名（如 `H70`）需禁止后面紧跟字母/数字 |
| 真机正例匹配 | 需开坚果投影：连「卧室的坚果投影」应弹 toast「已套用机型档案：坚果-H70」；连 PC 应为负例 |

---

# 待评估

| 项 | 说明 |
|---|---|
| 顶栏状态点与真实连接不同步 | 出现过「橙点但报文能发出去」，需查明 `_state['state']` 的更新时机 |
| 灯 pending 超时 500ms | 可降到 300ms 改善体感 |
| `emit()` 里的 LED 值是执行时读取而非快照 | 理论竞态（断连瞬间可能消息与灯错配），概率≈0，仅记录 |
| NUM 灯是否保留 | 本 App 无小键盘，该灯只能反映主机 NumLock 状态 |
| SDP 缓存名刷新 | 改了产品名后，已配对的主机需删配对重连才显示新名字 |
