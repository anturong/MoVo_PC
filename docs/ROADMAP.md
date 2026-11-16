# 路线图 · 当前进度与后续计划

> 最后更新：2026-11-16（**UI 改版批闭环**：1.29.9 r9 → 1.30.3 r13。r13 三改：机型适配卡片化、PC 粘键统一（Win 单击弹开始菜单/双击一次性）、PC 触控板默认指针。详见 [HANDOFF_2026-11-16_UI_1.30.md](HANDOFF_2026-11-16_UI_1.30.md) 与 [PLAN_2026-11-16_UI_FIX.md](PLAN_2026-11-16_UI_FIX.md)）

本文件记录**当前进度与后续计划**：已闭环的能力只留结论、证据指针与遗留缺口，
未开工的部分保留设计要点与验收标准。面向使用者的说明见 [USER_GUIDE.md](USER_GUIDE.md)，
实现演进见 [BT_KEYBOARD_NOTES.md](../BT_KEYBOARD_NOTES.md)，
当日过程与取证见 [HANDOFF_2026-11-15.md](../HANDOFF_2026-11-15.md)。

## 当前进度总览

| 项 | 状态 |
|---|---|
| 发布版本 | `1.30.3+2063`（r13）；安装包在 OneDrive `我编写的常用工具\MoVo\releases\MoVoPC-1.30.3-r13-arm64.apk`，仓库 `build/` 同步一份 |
| 验证基线 | `flutter analyze` No issues found / `flutter test` **272 条全绿** / 真机 OPPO Reno10 装机核对（每版一装） |
| 计划 2 设备级配置记忆 | ✅ v1.29.1 已发版，PC 真机验收通过（下文只留结论） |
| 计划 3 两块地基 | ✅ v1.29.1 `device_overrides` + v1.29.2 机型档案内置 |
| **下一步（优先）** | **HID 注册自动恢复并入 1.29.3**（2026-11-15 真机故障实锤，见下）→ 计划 3 收尾（N3/N4 + 必交付 `docs/PROBE_HOWTO.md`）→ 计划 1 XInput 桥接 |
| **1.29.3 开发中** | ① 版本号单点（pubspec↔version.dart 契约测试、PC version.txt 单点）② **HID 注册掉线自动恢复**：原生 `registered=false` 自动重注册（退避 1s/2s/4s）、Reconnect 按钮先注册再连接、重注册后自动回连最近宿主——真机故障链：`registered=false` 后 App 内重连全部 `ok=false`，唯一恢复=杀 App，用户实锤体验恶劣 |
| 之后 | 计划 1 Windows XInput / ViGEmBus 桥接（选型设计已备好，未开工） |
| **开源交付物** | 计划 3 收尾时**必须同时交付独立探针文档**，见下文「开源自助适配闭环」；能力做完不等于交付完成 |
| 真机遗留 | 见文末「待补测（真机，统一清单）」10 项，均不阻塞开发 |
| PC 端 | 未改动，仍 v1.27.0 安装包 |

---

# 重点计划 1：Windows XInput 兼容（ViGEmBus 桥接）

> **状态（2026-11-15）**：未开工，排在计划 3 之后。以下是选型设计与验收标准，尚未实施；
> ViGEmBus 的停更状态实施前需重新核实，不要把本节当作已验证的结论。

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

> 本计划已闭环，**本节只留结论与设计决策**。实施前的设计稿（三个症状 /
> B1–B5 改动清单 / 存储依据）已清理，过程见 `HANDOFF_2026-11-15.md` 第七节。

- `legacy_host` 全局布尔改为按蓝牙 MAC 存 `device_overrides`
  （JSON `{ "AA:BB:..": { legacy, nav, dpad, source } }`），`source` = `auto` / `manual`；
  旧全局 key **主动丢弃不迁移**（无法判断归属，迁移等于把串味 bug 搬进新表）
- 原生在三条路径自主恢复：`connect()` 成功、`onAppStatusChanged`、
  `onConnectionStateChanged(CONNECTED)` —— 不依赖 Dart 下发，冷启动 / 后台重连同样正确
- 顶栏 chip 显示 `Std·自动 / Compat·手动`；长按可「清除本机手动设置 / 恢复自动」
- B5：`connect()` 成功分支补 `resetLeds()`，换主机不残留上一台的灯
- 真机（`DESKTOP-RECSLPS` / `00:1A:7D:DA:71:11`）：
  `applyHostOverride … legacy=false source=auto`、`Std·自动`、40 条 `id=1 len=8` 无 `(compat)`；
  坚果投影重连重走 SDP 写入 229B、`Handlers=sysrq kbd mouse0 event10` 键鼠同机
- **整包 APK 构建与真机回归均已完成**：当天曾因 `wsl.exe` 黑名单受阻，
  已由 `tools/build_apk.sh` 改走 `flutter.bat` 解决，v1.29.1 / v1.29.2 均已出包并发 Release
  （交班第九、十节）。收尾基线：`flutter analyze` 干净、**181 条全绿**

**遗留缺口**（字节级佐证，见文末统一清单）：坚果保持 Compat 时切 PC、冷启动后台重连、
B5 主动点亮三灯后换主机、升级迁移。

---

# 计划 3：宿主能力表（三合一码表）

## 目标

把「按机型猜参数」升级为「按宿主能力选码」。当前只有 7 个导航键有 3 套 `NavScheme` 可切换，
键盘字母数字、Consumer 遥控键、鼠标能力全部是单套固定。

> **状态（2026-11-15）**：主体未开工，但两块地基已随发版落地 —— v1.29.1 的设备级
> override 表（按 MAC 逐台积累），v1.29.2 的机型档案随包内置（assets + 运行时合并）。
> 能力表将来可直接沿用同一个「随包发布 + 按设备覆盖」的容器，不必另起炉灶。

## 下一步（按顺序，当前有效）

| # | 事项 | 为什么现在做 / 判据 |
|---|---|---|
| **N1** ✅ 已完成（2026-11-15，全量测试 215 条全绿，未随包发版） | 档案 `bt_name` 拆 `model_aliases`（参与自动匹配）/ `brand_aliases`（仅提示，不套参数）；含 ASCII 字母数字的别名走 **token 边界**（命中段左右不得紧邻 `[0-9A-Za-z]`，`H70` 不再误命中 `OPPO H700`），纯 CJK 别名子串命中；旧键 `bt_name` 兼容回读，`toJson` 三键镜像（新旧 App 双向兼容）。坚果档去掉裸「坚果」，改「坚果投影」（「卧室的坚果投影」由其子串命中）。实现 `lib/services/device_profile.dart`，测试 `test/n1_alias_boundary_test.dart`（16 条）+ `test/qa_n1_adversarial_test.dart`（21 条），QA-I 翻正为已修复 |
| **N2** ✅ 已完成（2026-11-15，全量测试 256 条全绿 0 skip，未随包发版） | 新增 `lib/bt/host_capability.dart`：`HostCapability` 三集合（keyboard/consumer 允许清单 + mouseAxes）+ `keys` 每键有序候选（键存在但空 = 显式不可用置灰，键不存在 = 默认顺序），`actionFor` 取首个宿主认的候选；三档改 `NavPreset` 预设包（id 与旧 NavScheme / `device_overrides.nav` / `nav_scheme` 逐字对齐，报文语义与旧 kNavRemote/Hybrid/Keyboard 等价，测试锁定）；优先级链四层：手动 override > 档案 cap.*/keys.* > nav_scheme 预设 > 保守默认（未知设备：标准键盘 usage + Consumer 只发 0x0223/0x0224 + 不假设鼠标集合，触控板初值改方向键降级、Switch 可切回）；华为/坚果档案携带实测能力表（华为 `cap.keyboard: standard` + `cap.consumer: [0x0223,0x0224]`）。实现 + 测试 `test/n2_host_capability_test.dart`（22 条）；QA 回归中发现并修复 QA-BUG-1（`_applyQuirks` 多余守卫导致屏内切主机能力表残留，探针测试已转正并做变异验证） |
| **N3** | 逐台补 `getevent -i` 位图 + `getevent -lt` 抓包 | **长期累积，不是开工门槛**；每补一台加一条、随时可发版，没有「等数据齐」的分支 |
| **N4** | 真机补测收口 | 按文末「待补测（真机，统一清单）」逐项划掉，优先需要开投影的第 1、4、5 项 |
| **N5** ✅ 已完成（与 N2 同批） | `saveAll()` → 私有 `_saveAll`（外部写只走 `importFromText`，全仓无遗漏调用点）；`_profileKey` 转义 `\`→`\\`、`:`→`\:`（可逆无碰撞），运行时计算值不落盘故无存量迁移问题 |

> 计划 1（XInput 桥接）排在计划 3 之后；两者代码基本不重叠，可并行但不建议同时开工。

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

## 已落地的地基（v1.29.2）

- ✅ `profiles/华为-KANT-350C.md` / `坚果-H70.md` 随 APK 内置发布，`loadAll()` 运行时叠加、
  内置档不写回 prefs；真机设置页显示「已加载 2 份机型档案」
- ✅ `matchesDeviceName` 改为别名子串匹配、删掉反向 `startsWith`（`H7` 不再误命中 `H70`，
  「卧室的坚果投影」能命中坚果档案）—— **过渡实现**，遗留 `H70` 误命中 `OPPO H700`，由 N1 收口
- ✅ QA 的 `QA-N` 已改造为不依赖 `saveAll()` 可见性的 B2 不变量（反复写入循环不许把内置档落盘），
  因此 N5 收口私有化**无测试阻塞**

## 开源自助适配闭环（计划 3 必须同时交付）

> **本项目是开源项目：主线能力做完 ≠ 交付完成。** 最终形态是
> 「谁拿到仓库，都能给自己那台设备做适配」——不需要 maintainer 介入、不需要改代码、不需要重新出包。

**一句话闭环**：照文档采集探针 → 生成自己的三合一文件 → App 设置页导入 → 按蓝牙 MAC 自动套用。
导入走 `importFromText()` 的用户层，与随包内置档运行时叠加，升级不丢（内置档绝不写回 prefs）。

计划 3 收尾时**新建独立文档** `docs/PROBE_HOWTO.md`（当前未建，避免空文档 / 死链），
定位是**自包含、可整份交给 AI 照着复现**：不引用本会话、不依赖本机私有路径、
不假设读者已读过仓库里其它文档；每条命令可直接复制，每个判据都写明「看到什么算成功」。

文档必须覆盖：

| # | 内容 |
|---|---|
| 1 | 前置条件与工具清单（adb / 设备端权限 / `getevent` / 宿主配对状态），明确哪些步骤可选、哪些必须 |
| 2 | 逐步命令：识别宿主（蓝牙名 / MAC）、`getevent -i` 抓位图、`getevent -lt` 逐键抓包、把 usage 对应到界面键 |
| 3 | 三合一文件的**完整字段说明 + 一份可照抄的模板**（`keyboard` / `consumer` / `mouse` + `keys` 兜底顺序），逐项解释含义与留空语义 |
| 4 | 验收判据：怎么算采全、导入后怎么确认生效（输入枚举 / 报文 / UI 显示）、如何区分「宿主缓存旧描述符」与「码表写错」 |
| 5 | 坑清单：logcat 环形缓冲易失、`#32768` / `GetAsyncKeyState` 假阴性、宿主 SDP 缓存、中文 asset 与两层配置；可链接 [`BT_HID_TROUBLESHOOTING.md`](BT_HID_TROUBLESHOOTING.md) 作为细节。**必须含「HID 回连恢复」操作步骤（用户实测踩坑）**：force-stop / 重装 / 重新配对后，宿主不一定会自动回连手机（实测华为：手机 `registerApp accepted=true`、宿主侧状态停在 0）→ 依次给三招：① 宿主蓝牙关闭再开启（`svc bluetooth disable/enable`，原装遥控器会先回连）；② 仍不连则两端删除配对重新配对（手机蓝牙里删宿主后，**宿主侧也要删**，否则键不匹配永远连不上）；③ 配对时手机保持 MoVo 蓝牙键盘页在前台（显示「已注册，等待主机连接」） |

**验收标准**：拿一台仓库里没有的设备，只靠这份文档 + 任意 AI，从零采集到成功适配，
期间**未修改仓库任何代码**。文档是 N3「逐台累积」的对外接口——能力表按设备增量生长，
这份文档保证任何人都能贡献自己的那一条。

发布该文档时同步更新 [`README.md`](../README.md) 文档索引与 [`reports/README.md`](../reports/README.md)，
别再出现「文档提到一个仓库里不存在的文件」。

---

# 待补测（真机，统一清单）

> 交班第九、十节的两份「仍待补测」已合并去重为这 10 项。**均为发布后补测，不阻塞后续开发**；
> 做一台划一台，需要开投影的第 1、4、5 项尽量一次开机跑完。

| # | 项 | 归属 | 前置 |
|---|---|---|---|
| 1 | 连「卧室的坚果投影」应弹「已套用机型档案：坚果-H70」；连「主卧的智慧屏」命中华为档；连 PC 为负例 | v1.29.2 正例匹配 | 开坚果投影 |
| 2 | `OPPO H700` 不应命中 `H70`（N1 加词边界后回归） | v1.29.2 子串误命中 | N1 |
| 3 | 改一份内置 md 重新出包、覆盖安装，确认新档案生效且 prefs 里不落内置内容 | v1.29.2 升级换内置档 | 出包即可，无需 root |
| 4 | 坚果保持 `Compat·手动` **不清除**时切 PC，应仍 `Std·自动`、无 `(compat)` | B1/B2 串味强场景 | 开投影 |
| 5 | 坚果切 Compat → 断开重连仍 `Compat·手动`；B4 长按清除回落 `Std·自动`（要字节级日志） | B1/B4 | 开投影 |
| 6 | ✅ 2026-11-15 华为实测通过：左键 `KEY_ENTER`、中键 `KEY_HOMEPAGE`、右键 `KEY_BACK`，鼠标事件零出现（证据 `BT_KEYBOARD_NOTES.md` 真机复验节） | 触控板三键退化 | 任一主机 |
| 7 | ✅（核心判据）2026-11-15 华为实测：冷启动 `onAppStatusChanged → applyHostOverride source=auto` 先于 Dart（证据同上）；`_maybeApplyProfile` UI 计时未测（无阻塞症状） | B 批次 / v1.29.2 | USB adb |
| 8 | 连 A 点亮 CAPS/SCR → 断开或直连 B，三灯立刻全灭 | B5 | 两台主机 |
| 9 | 旧版留过 `legacy_host=true` → 装新版 → 该 key 消失、`device_overrides` 初始为空 | 升级迁移 | 需读 `shared_prefs`（root 或 debug 包） |
| 10 | 手柄轴/按键映射在 `joy.cpl` 里逐个核对（目前只确认过枚举成功） | 四集合 | PC |

> **取证纪律**：先约定「谁都不清 logcat」，每做完一小段立刻 `logcat -d` 读走；
> 状态类结论优先看 UI / 宿主缓存 / input 枚举（见交班第九节「logcat 被清的教训」）。

---

# 待评估

| 项 | 说明 |
|---|---|
| 顶栏状态点与真实连接不同步 | 出现过「橙点但报文能发出去」，需查明 `_state['state']` 的更新时机 |
| 灯 pending 超时 500ms | 可降到 300ms 改善体感 |
| `emit()` 里的 LED 值是执行时读取而非快照 | 理论竞态（断连瞬间可能消息与灯错配），概率≈0，仅记录 |
| NUM 灯是否保留 | 本 App 无小键盘，该灯只能反映主机 NumLock 状态 |
| SDP 缓存名刷新 | 改了产品名后，已配对的主机需删配对重连才显示新名字 |
| Tab/Menu 未接入能力表 | keys.tab/keys.menu 解析与存档已就绪，仅 UI 接线未做；当前两键固定键盘码在华为/小米实测可用，接入属增强非修复 |
| 切到无档案主机残留上一台能力表/指针初值 | N2 之前就存在的既有行为（_applyQuirks 只在有档案时重置）；建议断连时清 `_profile`/`_capability`/`_padPointer` |
| 档案重放盖回触控板手动选择 | 用户手动切过触控板 Switch 后，换设备/清手动设置触发档案重放会把 pointer 盖回档案值；可考虑指针选择按 MAC 记忆 |
| 华为档案 Consumer 清单偏保守 | 音量/播放等实测可用的 usage 未列入（Fn 层键不受能力表裁决，行为不变）；补探针时逐键登记 |
| 触控板模式开关命中区偏小（用户反馈） | 「方向键/指针」开关难以点中（人与 adb 自动化均多次点偏），应加大命中区或改交互 |
| 宿主感知键盘皮肤（2026-11-16 用户提出） | 连着 PC（DESKTOP-DFJFUU4）时顶栏同时显示「TV」皮肤 chip 与 PC 宿主 chip：TV 键位表套在 PC 上是错的，且两 chip 并存语义易混。目标：TV 和 PC 将来用**不同的键位表/皮肤**，皮肤跟随宿主类型自动切换或按宿主记忆，顶栏明确区分「皮肤」与「宿主」两个维度 |


## Betaflight 借鉴清单（2026-11-16 评估结论）

> 背景：评估 Betaflight（GPL-3.0 开源飞控固件）对「飞行手柄」线的借鉴价值。整机架构不可搬（电机混控/PID 姿态环/OSD/GPS Rescue 领域不同），但**输入处理管线与链路语义**有直接可借鉴项。
> **许可边界：本项目已选 GPL-3.0（根目录 LICENSE）——Betaflight 代码可合法移植/跨语言翻译（保留版权头 + 标注来源即可）。**

| Betaflight 机制 | 借鉴落点 | 优先级 |
|---|---|---|
| 两阶段 Failsafe（Stage1 每通道 Hold/Set/Auto，1.5s → Stage2 程序动作；恢复需链路持续正常 500ms 才算"真实输入"） | N2 兜底演进：掉线时按键回安全态（不残留按下）+ 恢复后链路稳定 N ms 才恢复输入——防"信号时有无"按键抖动（与 TV 场景顿挫注释同源） | 计划 3 演进 |
| MSP 连续帧语义（25~50Hz 固定帧率、通道掩码、越界值钳制而非拒收、帧停 300ms 自动回退） | 计划 1 ViGEmBus：WSS `pad_state` 通道按此设计（固定速率小帧 + 新鲜度检查 + 值域钳制） | 计划 1 协议设计 |
| RC 平滑 / expo 曲线 / 死区参数化 | 触控板转摇杆质量（1.29.0 修过圆心/节流，响应曲线未参数化） | 1.29.5+ |
| Configurator 实时调参 UI（轴可视化 + 在线调参不重装） | MoVo PC 调试页形态参考 | 排队 |
