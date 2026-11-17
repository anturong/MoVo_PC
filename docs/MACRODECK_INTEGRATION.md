# MacroDeck 自定义面板（软件 C）集成说明

第五张入口卡 **MacroDeck**：导入 MacroDeck 便携包 zip，把包里的按钮渲染成手机触控键，
点击后在**已连接的 PC** 上执行对应按键。与软件 A（语音到 PC）、软件 B（电视蓝牙键盘）
并列，独立页面、独立生命周期；不占蓝牙 HID 注册、不碰 WS 单例连接。

## 一、两类导出包的区别（先分清，别拿错文件）

| 文件 | 内容 | 能否直接解析 |
|---|---|---|
| `*.macroDeckBackup`（官方全量备份） | `manifest.json`（仅 12 个元数据字段，声明 AES-256-GCM-STREAM + HKDF）+ `payload.enc`（加密的 Icons/Variables/Plugins/Profiles/Automations 全量） | ❌ 读不出 UI，需恢复密钥解密 payload |
| `*-便携包.zip`（本次采用） | `data/profiles/<uuid>.json`（明文面板）+ `data/icons/packs/<uuid>/`（webp 图标 + pack.json） | ✅ 直接解析 |

本项目以**便携包 zip** 为输入。全量加密备份暂不解析。

## 二、真实 schema（逐字段核对自「欧卡面板便携包」，macroDeckVersion 3.0.2）

```
profile.json
  ├─ layoutType = 'Grid', defaultRows=3, defaultColumns=5
  └─ folders[]
       └─ { isDefault:true, widgets[] }
            └─ widget { id, type='ActionButton', positionX, positionY, width, height,
                        data(String ← 二次 JSON 字符串), isPinned }
                 └─ data 解包 → { label, flows(String ← 三次 JSON 字符串), fontSize,
                                  textAlign, labelPosition, labelColor, backgroundColor,
                                  [stateMode, activeStateId, cycleStatesOnPress, states[], icon] }
                      ├─ flows 解包 → [ { triggerId='onShortPress', children:[ action ] } ]
                      │    └─ action { type='action', blockType='app.macro-deck.keyboard.press-key',
                      │                parameters:[ {name='combo', value:{modifiers:[], key:'E'}} ] }
                      └─ icon { type='icon-pack', reference:'<GUID>' }
                           └─ GUID 经 pack.json 的 icons[].id → data/icons/packs/<packId>/icons/<GUID>/256.webp
```

三个反直觉点（解析器的核心价值）：
1. `data` 是**二次** JSON 字符串，`flows` 是**三次** JSON 字符串——必须逐层 `jsonDecode`。
2. 事件**不在** `onClick.eventId`，而在 `flows[].children[].blockType` + `parameters`。
3. 图标文件名是 **GUID** 不是 icon 的 `name`，靠 `pack.json` 的 `icons[].id` 关联。

真实包 15 个按钮：3×5，全是 `onShortPress` + `press-key`，键为
E/L/K/F/H/`,`/`.`/P/C/B/M/R/T/I/Space；其中 8 个是多态按钮（如 P 有 关/慢/中/快 4 态）。

## 三、架构与数据流

```
便携包 zip ──file_picker──> MacroZipLoader（安全校验+解压到应用私有目录）
                              │
                              └─> MacroManifestParser → MacroPanel（不可变数据类）
                                        │
                                        └─> MacroPanelScreen（横屏 Grid 渲染 + 点击）
                                                  │
                                                  └─ onKey 回调 → home_screen._sendKey
                                                        └─ WS {type:'key',key,mods} → PC server.py
                                                              └─ input_ops.combo_for + send_combo
```

**PC 端零改动**：server.py 已有 `key` 分支。手机侧只做键名翻译（MacroDeck 的 `E`→`e`、
`Comma`→`,`、`Escape`→`esc` 等），因为 `input_ops.combo_for` 会把单个大写字母误加 shift。

**不自开 WS**：PC 的 server.py 只保留一个 `_ws`，面板页若自开连接会挤掉主页那条。
所以通过 `openMacroPanel(context, onKey: _sendKey)` 回调复用主页现有通道。

## 四、文件落点

- `lib/macro/macro_manifest.dart`：数据模型 + 宽松解析器（纯 Dart，字段缺失走默认值，未知 blockType 降级不崩）
- `lib/macro/macro_zip_loader.dart`：zip 安全校验（路径穿越 / zip bomb / 后缀白名单 / 大小上限）+ 解压 + 解析
- `lib/macro/macro_panel_screen.dart`：横屏全屏面板页（3×5 Grid、webp 图标、多态循环、按下态）
- `lib/macro/macro_mode.dart`：入口契约 `openMacroPanel`
- `lib/screens/home_screen.dart`：新增 `_sendKey` + 第五卡 `_MacroDeckEntryCard`（四卡 2×2 布局零改动）
- `test/macro_manifest_test.dart`：10 条解析单测（schema/键名映射/多态/图标/损坏降级）
- `pubspec.yaml`：新增 `archive`、`path_provider`

## 五、验收状态

- `flutter analyze`：0 issues
- 全套测试：282 passed（新增 10 + 原有 272，四卡无回归）
- 真实便携包端到端：15 个按钮全部解析正确（键名 / 多态状态数 / 图标 GUID 逐项核对）
- release APK 编译：成功，`MoVoPC-1.30.3-arm64-macro-r1.apk`（54.9 MB，versionCode 2064，SHA256 `8caf8c09…8206437`）
  - **必须走英文路径 `D:/MoVoSrcBuild` 编译**：中文路径 `D:/RAID_NAS备份/x/MoVo-Input` 会让 shader/AOT 编译报 `Could not write file ...ink_sparkle.frag`（与项目既有 AOT 中文路径坑同源）。
  - 新依赖 `path_provider` 触发 NDK 版本警告（插件要 27.0.12077973，项目配 26.3.11579264），仅为警告、构建通过；若要消除，在 `android/app/build.gradle.kts` 设 `ndkVersion = "27.0.12077973"`。

## 六、已知限制 / 后续

- 只支持 `layoutType='Grid'`；其它布局抛友好异常。
- 只翻译 `press-key`；其它 blockType（脚本/集成/变量）降级为提示，不执行。
- 只处理 `onShortPress`；长按 / 双击等触发器未映射。
- 加密全量备份（`*.macroDeckBackup`）暂不解析；若要支持需恢复密钥 + 解密 payload。
- zip 解压目前同步跑在 UI isolate；真实 6 MB 包 <1s，若上大包再切 Isolate。
- 真机交互（点击→PC 实际按键）已于 2026-11-17 验证通过，详见 `docs/MACRODECK_DEVICE_VERIFY.md`。
