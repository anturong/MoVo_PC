# MacroDeck 真机端到端验证报告（2026-11-17）

结论：**通过**。手机点击面板按钮 → PC 端确实执行了对应按键。PC 端零改动。

## 环境

| 项 | 值 |
|---|---|
| 手机 | OPPO PHW110 / Android 15，`486d21e4`（adb USB） |
| 手机 app | `com.movo.input` versionCode **2064** / versionName 1.30.3（`MoVoPC-1.30.3-arm64-macro-r1.apk`） |
| PC | `MoVo PC.exe` v1.27 安装版，监听 `192.168.3.200:18892`（WSS） |
| 手机→PC 连通 | ping 192.168.3.200，30ms，0% 丢包 |
| 面板包 | `MacroDeck-欧卡面板-便携包-20261117-1115.zip`（6.18 MB，macroDeckVersion 3.0.2） |
| PC 日志 | `%APPDATA%\MoVo PC\logs\server.log` |

## 步骤与证据

1. 手机装 2064（原 2063），启动 app，顶栏点连接图标 → 状态变「已连接」。
   - 证据：`server.log` 出现 `📱 手机已连接`。
2. 顶栏第三图标打开「连接主机」弹层 → 五张卡片齐全，最下方为跨整行的 **MacroDeck** 卡（`导入面板 zip，把按键变成手机触控键`）。
3. 点 MacroDeck 卡 → 进入「MacroDeck 面板 / 导入 zip」页。
4. 用 adb push 把便携包 zip 推到 `/sdcard/Download/`，系统文件选择器选中导入。
   - 导入成功：页面显示「默认配置文件 / 换面板」，**3×5 共 15 个按钮**全部渲染，webp 图标 + 多态状态标签（关/开/松）正确。
5. 干净对照测试（记录点击前后日志行数）：

| 点击按钮（屏幕坐标） | 点击前日志行 | 点击后日志行 | 新增日志 |
|---|---|---|---|
| 第一个按钮 E（456,411） | 1130 | 1131 | `12:14:13 ⌨️ 按键: e` |
| 右下 P 手刹（2238,896） | 1131 | 1132 | `12:14:21 ⌨️ 按键: space` |

键名映射正确：MacroDeck `E` → `e`（`combo_for` 不会再误加 shift），`P` 手刹的 `press-key` 为 `Space` → `space`。日志中 `⌨️ 按键: xxx` 由 `pc/server.py` 的 `t == "key"` 分支打印，证明报文经 WSS 到达 PC 并调用了 `input_ops.send_combo`。

## 附带说明

- 验证期间按用户要求保持手机屏幕常亮（未发送任何锁屏/熄屏命令）。原 `screen_off_timeout=30000`，验证中被设为 `2147483647`（常亮）；**待用户通知后再恢复原值**。
- 中途日志里出现过一批 `,`/`m`/`r`/`t`/`i`/`c`/`space`/`b` 按键记录（12:12–12:13），为导入后试用阶段产生，不影响上述对照结论。
- 全程未改动 PC 端代码、未升版本号；只安装了已编译好的 2064 验证包。

## 补充（2026-11-17 12:49）：按键按下视觉反馈

用户要求按钮按下有明确视觉反馈，方案「缩放 + 发光 + 余辉」，最终实现：

- 常态：所有 15 个按钮边框**统一暗灰**（不按多态/瞬时区分），"开/关/松"等状态文字照旧由图标自带。
- 按下（`onTapDown`）：按钮 `AnimatedScale` 缩到 0.92 + 边框亮绿 `#4ECCA3` 加粗到 2.5 + 绿色外发光（blur 18）+ 背景泛绿。
- 松手（`onTapUp`）：进入 250ms 余辉态（`_glow`），高亮逐步退去；`Timer` 到点清零。短按也看得清"按到了"。
- `dart:async` 提供 Timer；`dispose()` 里 cancel 定时器防泄漏。
- 验证：analyze 0 issue；282 测试全绿；真机 2066 包截图确认——常态全暗灰、按下仅第一个按钮亮绿缩小发光，其余 14 个不变。

### 本轮出包/签名坑（重要）

- 首次用 `flutter build apk --debug` 编出的是 **Android Debug 签名**（`CN=Android Debug`），无法覆盖手机上 MoVo 签名的包，报 `INSTALL_FAILED_UPDATE_INCOMPATIBLE`。
- 正解：MacroDeck 验证包必须用 **`--release`** 构建（读 `android/key.properties` → `movo-release.jks`，签名 `CN=MoVo`），才能无损覆盖。
- 命令：`JAVA_HOME=/d/jdk-17.0.20.1+1 flutter build apk --release --target-platform android-arm64 --build-number=2066`。
- 构建副本 `D:/MoVoSrcBuild` 的 `test/` 曾落后于归档仓库（缺 5 个测试文件）导致 13 个旧测试失败；从归档 `cp -r test/.` 同步后 282 全绿。**改代码后记得同步 lib + test 两侧**。

## 补充（2026-11-17 13:55）：标头改矮 chip 行 + 按键音 + 连接状态

- **标头**：去掉 56dp 高 AppBar（`× 默认配置文件`），换成蓝牙页同款 ~30dp 矮 chip 行，单行可横向滑动。顺序：`× Close | ⇄ 切换 | 🎨皮肤名 | 连接状态 | ⚙ 设置 | 🔊`。
- **皮肤 chip**：按用户要求「换肤放他自己的这个位置」——标头内一颗显示当前皮肤名 + 发光色圆点，点开复用 _SkinSheet 选 6 套预设。
- **切换**：库内面板快速轮换（等同设当前，不进管理页）；仅 1 个面板时提示去设置导入。
- **连接状态**：读 `PadBridge.I.connected`（主页已 attach WS 通道），chip 显示「已连接/未连接」+ 绿/橙图标。
- **按键音**：发键成功后 `KeySound.tap()`，复用蓝牙页单例（共用开关/音色），标头 🔊 chip 切换开关。
- 验证：analyze 0 issue / 289 测试全绿 / release 2068 包（MoVo 签名）；**真机交互由用户自行验证**（用户明确「我验证来的，不是你」，本章节未做 adb 操作）。

## 补充（2026-11-17 14:08）：标头微调第二轮

用户验收 r5 后反馈 5 点，本轮全部处理：
- **标头顶到最上**：initState 加 `SystemChrome.setEnabledSystemUIMode(immersiveSticky)`（和蓝牙键盘页一致，隐藏状态栏/手势条），SafeArea 加 `top:false`；dispose 恢复 `edgeToEdge`。
- **震动开关（可开关 + 图标）**：标头右组加 `_vibrationChip`（Icons.vibration 手机带震动线图标，开＝亮、关＝半透明+斜杠，照蓝牙页手柄震动 chip）；状态存 `MacroHaptics.vibration` 静态单例（跨重建保持）；按按钮发键后据此决定 `HapticFeedback.mediumImpact()`（明显震动一下），关则不震。
- **皮肤弹层改单列**：`_SkinSheet` 的 Wrap 网格 → 固定高度(屏高66% clamp 220~420) `ListView.separated` 单列竖向滚动翻找；`_SkinTile` 由 96px 小方块 → 整行横向卡（左双色带预览 keyColor+glowColor + 名字 + 选中勾），照蓝牙页主题卡。
- 纠正：用户「其它那几个有图标」= 震动 chip 要有震动图标，不是皮肤卡加图标（已撤掉误加的皮肤图标映射）。
- 验证：analyze 0 issue / 289 测试全绿 / release 2069（MoVo 签名）。真机由用户自验。

## 补充（2026-11-17 14:40）：面板库 / 专用管理页 / 换肤 / 强震 / 动画图标

**面板库（持久化，原 zip 可删）**
- `lib/macro/macro_library.dart`：app 私有目录 `macro_library/`，`index.json` 存 `LibraryEntry{id,name,dir,importedAt,skinId}` + 当前面板 id。导入即解压入库、id 稳定（uuid 短码），此后与原 zip 无关。
- `macro_zip_loader.dart` 重写：支持「按 panelId 解压到指定目录」和「从已解压目录读回」两条路径，导入后不再碰原文件。

**MacroDeck 专用管理页（不动主页/蓝牙页设置）**
- `lib/macro/macro_panel_manage_screen.dart`：入口只挂 MacroDeck 标头 `⚙` chip；分页小卡展示库内面板，每卡用真实面板按钮渲染缩略预览（照主页四卡各不相同的做法），支持导入 / 移除 / 设为当前。

**换肤**
- `lib/macro/panel_skin.dart`：6 套预设（默认墨绿 / 冰川蓝 / 熔岩橙 / 霓虹紫 / 商务灰 / 极简无光），只作用当前面板（底色 + 按下发光色），皮肤 id 随面板存进 `index.json`。
- 弹层样式最终为**横排滑动卡片**（名字在上、三色预览带、底部 `>_`，选中亮边+勾），非竖向列表；「已换肤」toast 已按用户要求删除。

**强震**
- 原来用 `HapticFeedback.mediumImpact()` 太轻。新增原生 `MethodChannel("movo/haptic")`（`MainActivity.kt`）走 `Vibrator` 自定义 80ms 满幅，`VIBRATE` 权限已在 manifest 中。Dart 侧 `MacroHaptics.buzz()` 封装，受标头震动 chip 开关控制。

**动画图标（雨刷动效）**
- MacroDeck 便携包里，动画图标的 `data/icons/packs/<pack>/icons/<guid>/master.webp` 才是真动画（含 `ANIM`/`ANMF` 块），`128/256/512.webp` 只是静态封面。`pack.json` 中对应项带 `isAnimated:true` + `frameCount`。
- `macro_manifest.dart` 解析时收集 `animatedIcons`，动画图标路径改指 `master.webp`；`MacroPanel.iconIsAnimated(guid)` 供渲染层判断。
- `lib/macro/animated_webp.dart`：`AnimatedWebpIcon` 用 `ui.instantiateImageCodec` 逐帧定时播放（`Image` widget 对动画 webp 只画第一帧，必须自建播放器）。
- 实测：欧卡动效包的雨刷「慢/中/快」三态为 256×256 / 12 帧；切到「慢」后连拍 3 帧截图 md5 全不同、叶片位置逐帧变化，动效生效。「关」态本身是静态图（`isAnimated:false`），不动是正常的。

- 版本线：r1 2064 → r2/r3 按下反馈 → r4 2067 面板库+换肤 → r5 2068 矮标头+按键音 → r6 2069 顶到最上+震动 chip → r7 2070 横排皮肤卡+强震 → r8 2071 动画图标。全部 `--release` + MoVo 签名，289 测试全绿。

## 补充（2026-11-17 15:20）：图标目录名规范化 + 面板展示名

导入「桌面重绘启动 / 桌面原图启动」两个包时暴露两处会导致「导入后不像预期」的问题，r9 (2072) 已修：

**1. 图标目录名与 pack.json 的 `id` 不一致 → 图标全部缺失**
- 现象：`桌面原图启动` 包内图标目录叫 `pack_b`，而 `pack.json` 里 `id` 是 `01a1e680-…`；解析层是纯函数，只能按 `id` 拼 `data/icons/packs/<id>/icons/<guid>/…`，拼出来的路径不存在 → 15 个键全退化成文字。
- 修法：`MacroZipLoader._normalizePackDirs()` 在解压完成后，把 `data/icons/packs/<目录>` 里 `pack.json.id` 与目录名不一致的目录**改名为 id**（目标已存在则跳过，改名失败只影响图标不崩）。MacroDeck 自己导出的包两者本就来一致，这里只兜底手工改包。
- 单测：`test/macro_library_test.dart` → 「图标目录名与 pack id 不一致时，导入后仍能解析到图标文件」。

**2. 面板名恒为「默认配置文件」，多个包导入后同名分不清**
- 现象：MacroDeck 导出的 profile `name` 恒为「默认配置文件」，库里两张卡标题完全一样。
- 修法：`MacroLibrary.panelNameFromZip()` 从 zip 文件名推展示名（去 `.zip` → 去尾部 `-YYYYMMDD[-HHMM]` → 去 `MacroDeck-` 前缀），`displayName()` 只在 profile 名属于「默认/默认配置文件/面板/未命名面板/空」时改用 zip 名；profile 名本身有意义的保留原样。
- 例：`MacroDeck-桌面重绘启动-20261117.zip` → `桌面重绘启动`；`MacroDeck-欧卡面板-动效版-20261117-1339.zip` → `欧卡面板-动效版`。
- 单测：同文件「展示名」两条（去日期/前缀、泛名替换规则）。

**3. 推送包到手机的坑**
- `adb push` 中文长文件名到 `/sdcard/Download/` 会被截断成 **32 字节**（`MacroDeck-桌面重绘启动-20261117.zip` → `MacroDeck-桌面重绘启动-202`），`.zip` 后缀一起丢，文件选择器就认不出。
- 做法：推送后用 `mv` 改成短名（`MacroDeck-重绘启动.zip`），保留 `.zip` 后缀，展示名仍然正确。

- 验证：analyze 0 issue / 292 测试全绿 / release 2072（MoVo 签名）；真机导入两包后管理页分别显示 `原图启动`、`重绘启动`，缩略图与面板页 15 键图标均正常渲染。

## 补充（2026-11-17 15:35）：多文件夹 profile 只显示默认页 + launch-application 不支持

对比 `桌面重绘启动 / 桌面原图启动`（15 键）与后出的 `…-仅启动页`（9 键）三个包，结论：

**1. 这两个 9 键包是旧包的子集，不是新面板**
- 旧包 profile 有 **2 个 folder**：`Home`（`isDefault=true`，15 键，全是 `press-key`）+ `启动面板`（9 键，folder id `87211ec1`）。
- `仅启动页` 包 = 只保留 `启动面板` 那一个 folder；folder id 与 9 个 widget id（`3a4ed8b7…`）完全一致，用到的 15 个图标 GUID 也都在旧包的 40 个里（只是图片从 40 张裁到 15 张）。
- 所以旧包**内容上已包含**这两个包，重复导入只会多出两条同内容条目。

**2. 为什么手机上从没看到这 9 键**
- 当时 `MacroManifestParser.parse()` 只取 `isDefault == true` 的 folder，其余 folder 直接丢弃，所以 2 文件夹的 profile 只显示 `Home` 那一页。
- **已修（r13 / 2076，见文末「多页支持」章节）**：解析层输出全部文件夹，面板页标头出现 `1/2 页` chip，点一下切到「启动面板」页。

**3. 这 9 键的动作类型 app 不支持**
- 它们的 `blockType` 是 `app.macro-deck.keyboard.launch-application`（在 PC 上启动程序），参数 `path` 为 `chrome.exe` / `msedge.exe` / `GameViewer.exe` / `HiBitUninstaller.exe` / `vlc.exe` / `PocketNAS-PC.exe` / `steam://rungameid/2114740` / `Steam.exe` / `note-gen.exe`。
- 当前只实现 `press-key`；`MacroAction.unknown` 会在点击时弹「该按钮动作暂不支持：…」，不会发任何报文。
- 要真正可用需两条改动之一：① PC 侧 MoVo 服务新增「启动程序」指令（新增可执行命令面，需重新划安全边界）；② 在 MacroDeck 里把这些键改成发组合键。

## 补充（2026-11-17 15:40）：顶栏「切换」改卡片弹层（r10 / 2073）

- 原实现是「点一下轮换到下一个面板」，用户要求改成与皮肤弹层同款的横排卡片，便于挑选。
- `_PanelSheet` + `_PanelTile`：横向滑动卡片，一张 = 一个面板；卡片配色取该面板**自己的皮肤**（底色 / 键色 / 发光色），中间是键位缩略网格（固定 5 列、最多 3 行、按 `keyCount` 填充），底部 `>_` + `键数`；当前面板亮边 + 勾。
- 点卡片 → `Navigator.pop(entry)` → `lib.setCurrent` + 重新 `load` + 清空多态按钮状态，toast「已切换：名称」；点当前卡片不动作。
- 库为空时提示先去「设置」导入。
- 真机验证：弹层显示 4 张卡（默认配置文件 ×2 / 原图启动 / 重绘启动），点「重绘启动」后关闭弹层、面板切到重绘版、15 键正常渲染。
- 顺带清理：此前几次导入重试造成的重复条目（原图启动 ×2、重绘启动 ×2）已在管理页删除，库内恢复 4 条。

## 补充（2026-11-17 15:52）：多页支持 + 切换卡片真实图标缩略（r13 / 2076）

用户导入「桌面原图启动 / 重绘启动」后反馈「图没变」「小样和界面中全没有」——这 9 个启动键藏在 profile 第 2 个 folder 里，整条链路只读第 1 页。

**1. 解析层输出全部文件夹**
- 新增 `MacroManifestParser.parsePages(profileRaw, packRaws) -> List<MacroPanel>`，每个 `folders[]` 一页，**默认页提到第 0 页**，其余保持原顺序；`parse()` 保留为 `parsePages(...).first`（旧语义不变，既有测试无需改）。
- `MacroLoadedPanel` 新增 `pages` / `allPages` / `pageCount`；`panel` 仍是默认页，旧调用（渲染入口、缩略图）不必改。
- `MacroZipLoader._parseDir` 改为返回 `List<MacroPanel>`，两处 `MacroLoadedPanel` 构造同时传 `panel: pages.first, pages: pages`。

**2. 每页行列按坐标推断**
- profile 只有全局 `defaultColumns`（5），但「启动面板」是 3×3。解析时取该页 `max(positionX)+1` / `max(positionY)+1` 作为列/行；`max >= 1` 且 `<= 12` 才采用，否则回退全局值（防止全挤在 x=0 时排成 1 列或溢出）。

**3. 标头页码 chip**
- `_loaded.pageCount > 1` 时在皮肤 chip 后出现 `1/2 页`，点一下 `_nextPage()`：循环切页 + `_stateIndex.clear()`（换页后多态键状态按新页重建）+ `KeySound.tap()` + toast「第 2/2 页 · 启动面板」。
- 切面板 / 导入 / 管理页返回时 `_pageIndex` 归零。

**4. 单态键的图标回退（关键坑）**
- 这 9 个 `launch-application` 键 `stateMode=false`、`data.icon` 为空，图标全在 `states[0].appearance.icon` 里。原 `_MacroKey` 用 `w.stateMode && w.states.isNotEmpty` 判定是否取 state，导致整页 9 键**图标全空**。
- 改为 `w.states.isNotEmpty` 即取（`stateIndex` 仍按多态推进），label 用 `state.label` 非空才覆盖 `w.label`。教训：**只要有 states 就要读 states[0]，与 stateMode 无关**。

**5. 切换弹层卡片改真实图标缩略**
- `_PanelTile` 原来画的是纯色小胶囊网格（`_miniGrid`），与面板真实外观无关，用户看不出区别。
- 改为 `_thumb()`：按该页 `columns` 排真实按钮图标（`loaded.iconAbsolutePath` → `Image.file`），读不到才退化成色块；底行计数多页时显示 `2 页 · 24 键`。
- `_PanelSheet` 改 `StatefulWidget`，`initState` 一次性 `library.load(entry.id)` 预读，避免每帧重读磁盘。

**6. 验证**
- analyze 0 issue；测试 292 → **293 全绿**（新增 `parsePages` 多页用例：2 页、默认页排第一、第 2 页 9 键、`columns=3`、`parse()` 仍只取默认页）。
- 真机：2074 装 → 面板页出现 `1/2 页`，切页后 9 键显示但图标空（定位到上面第 4 条）→ 2075 修图标 → 2076 修 3×3。最终第 2 页 3×3 九宫格，Chrome / Edge / 蝴蝶 / 回收站 / VLC / PocketNAS / 人脸 / Steam / note-gen 全部渲染。

## r14（2077）：翻页改成「划动 / 边缘菜单」，去掉挡键的白提示条

用户反馈：第 2 页底行被一条白色横条压住、页码只能点 chip 循环翻、"这个设计不好"，要求「划动翻页或者边框选择菜单，允许用户设置」。

**1. 三种翻页方式，用户可选（`MacroPageNav`）**
- `swipe` 滑动翻页 / `edge` 边缘菜单 / `both` 两者都开（默认）。存在 `macro_library/index.json` 顶层 `pageNav` 字段，跨面板共用，重启保留（`MacroLibrary.pageNav()/setPageNav()`）。
- 滑动：多页且 `canSwipe` 时主体换 `PageView.builder` + `PageController`，`onPageChanged` 同步 `_pageIndex` 并 `_stateIndex.clear()`。`GridView` 设 `NeverScrollableScrollPhysics`，横划交给 PageView。
- 边缘菜单：`canEdge` 时左右各叠一条 26px 宽、120 高的透明热区（很淡的 chevron），点一下弹「页面」弹层。

**2. 顶栏页码 chip 改为入口**
- 仍是 `1/2 页` 指示，点击改为 `_openPageSheet()`：列出所有页（序号 + 页名 + 键数，点一页即跳）+ 底部「翻页方式」三选一 + 一句说明。

**3. 去掉了白色横条（根因）**
- 那条不是组件，是 `_toast('第 N/M 页 · 页名')` 的 SnackBar：默认主题浅色、贴底铺满、压住第 3 行。翻页不再弹提示（标头页码已经能看见），`_toast` 统一改深色 floating（`#202A33` 96% + 圆角 + 12px 边距 + 1.4s），即使其它提示也不再挡满底边。

**4. 其它**
- `_resetPageView()`：换面板 / 重新导入 / 管理页返回后把 PageView 拉回第 0 页，避免停在上一份包的页码。
- 单页面板不走 PageView，边缘热区也不出现（`pageCount < 2` 直接返回原 body）。

**5. 验证**
- analyze 0 issue；测试 **293 全绿**；真机 2077：左划到第 2 页（`2/2 页`）、三行 9 键完整可见无遮挡、点右边缘弹出「页面」弹层（Home 15 键 / 启动面板 9 键 + 翻页方式）。切面板弹层里「原图启动」2 页 · 24 键可正常选中。

## r15（2078）+ PC 1.27.2：launch-application 真正落地（桌面快捷启动可用）

上一版这 9 个键点了只弹「该按钮动作暂不支持」。根因不是 PC 收不到，而是**手机端压根没发**——`launch-application` 被归到 `MacroAction.unknown`；同时 PC 端 `server.py` 只有 text / key 等分支，也没有启动程序的通道。两端都补上：

**1. 手机端解析（`macro_manifest.dart`）**
- `MacroAction` 新增 `launchPath` / `launchArgs` / `launchAdmin` 与工厂 `MacroAction.launch(...)`，`blockType = app.macro-deck.keyboard.launch-application`。
- 参数名照 MacroDeck：`path` / `arguments` / `RunAsAdmin`（`StartMethod`、`SyncButtonState` 忽略，PC 端不需要）。
- `isLaunch` 额外要求路径非空：空路径退化成 `unknown`，**绝不发空路径给 PC**。
- `isUnknown => !isPressKey && !isLaunch`，所以新包不再弹「不支持」。

**2. 手机端发送（`macro_mode.dart` + `home_screen.dart`）**
- `openMacroPanel` 多一个 `onLaunch` 回调；主页 `_sendLaunch` 发 WS `{"type":"launch","path":..,"args":..,"admin":..}`，复用主页已有连接（不新开 WS）。
- 反馈：按键音 + 强震 + 深色浮条「叫 PC 启动：chrome.exe」。

**3. PC 端执行（`pc/server.py`，1.27.2）**
- 新增顶层 `_launch_app(path, args, admin)`：
  - 含 `://` 的当 URI → `os.startfile`（`steam://rungameid/2114740` 这种键就吃这条）
  - 否则必须绝对路径 + `os.path.isfile` 存在 → `subprocess.Popen('"exe" args', cwd=exe 所在目录)`
  - `admin=True` → `ShellExecuteW(..., "runas", ...)`，会弹 UAC
  - 失败返回原因（路径为空 / 非绝对路径 / 文件不存在 / 异常）
- 新增 `elif t == "launch"` 分支：`run_in_executor` 里跑，日志打 `🚀 启动程序` 或 `❌ 启动失败: <path> —— <原因>`；`ack=true` 时回推 `launch_ack`。

**4. 版本**
- PC 端 `version.txt` 1.27.1 → 1.27.2；手机端 build-number 2078。
- PC 是打包 exe，**必须替换 `C:/Program Files (x86)\MoVo PC\MoVo PC.exe` 并重启进程**才生效（普通权限写不进，需要管理员）。

**5. 验证要点**
- 真机：第 2 页点 Chrome 键 → PC 上 Chrome 起来 + PC 日志 `🚀 启动程序: C:/Program Files\Google\Chrome\Application\chrome.exe`。
- 若 PC 端仍是 1.27.1，手机端点了不会有任何反应（旧 server 把未知 type 直接忽略、不报错），所以两端要一起更新。

## r16/r17（2079/2080）+ PC 1.27.3：分组包跳页、删页、连接日志

### 1. iTab 分组包（9 folder）真正可用
- `app.macro-deck.deck.change-folder`（「切换文件夹」）以前落到 unknown，点菜单键只弹「暂不支持」。
- 新增 `MacroAction.folderJump(folderId)`：不发给 PC，只在面板内 `_goPage(index)` 跳页；
  `MacroPanel` 增加 `folderId`（= profile.folders[].id），跳页键据此在 `allPages` 里定位。
- 实测 iTab 包：`1/9 页` 分组菜单（8 键）→ 点「主页」跳到 `2/9 页`（15 键），图标与文字都正常。

### 2. launch-application 实测
- 点「搜狗翻译」→ PC 日志 `🚀 启动程序: ...msedge.exe https://fanyi.sogou.com/text`，Edge 打开目标站。
- 「豆包」「夸克网盘」同样走通（带 `?channel=` / `#/list/share` 这类参数与锚点）。

### 3. 删页（顶栏「删页」chip，二次确认）
- 多页：弹窗「删除这一页？] → 记到 `index.json` 的 `entries[].hiddenPages`（folderId 列表），
  `MacroLibrary.load()` 过滤被隐藏的页；zip 与原包不动，其它页保留。
- **只有一页时**：标题改成「删除这个面板？」，正文写明「唯一一页，删除后整个面板从库移除」，
  确认后 `remove(id)`，自动切到剩下第一个面板（没有就回空态）。
- 顺带修掉 `_save()` 只写 currentId+entries 导致 `pageNav` 被冲掉的 bug（改为合并写）。

### 4. 连接断开的真实原因（用户问「又断开了吧」）
- **不是手机断**，是 PC 端进程被杀：从工具命令里 `Start-Process` 拉起的进程会挂在该命令的作业对象下，
  命令结束后被一起回收，日志里既没有「手机已断开」也没有崩溃事件。
- 可靠办法：`Start-Process explorer.exe -ArgumentList '"...\MoVo PC.exe"'`，父进程是 explorer，脱离作业对象；
  实测稳定（17:33 起连续在线 30 分钟以上）。
- 日志补齐（1.27.3）：连接记 `（<peer IP>）`；断开记 `close_code + 在线秒数 + 异常类型 + 心跳间隔`，
  一眼能分辨「手机主动断」「心跳超时（1006 且时长≈20s 整数倍）」「PC 侧异常」。

### 5. 已知小问题
- 面板管理页在横屏下是 2×2 卡片，第二行会被屏幕裁掉，只能看到第一行；
  测试删除单页面板时产生了一份重复的「分组菜单（8 页 · 102 键）」条目，需在管理页手动 × 掉。

## r18–r20（2081/2082/2083）：常驻窄侧栏替代边缘热区、每页独立皮肤、图标自适应

### 1. 边缘热区整套删掉，改成左侧常驻窄栏
- 删 `_withPageEdges` / `_edgeTab`（26px 透明热区）与 `_openPageSheet`（底部页面弹层）——用户反馈「找不到、形态也不对」。
- 新增 `_PageRail`：宽 108×scale（约 105dp）、行高 30dp，竖排全部页名，点一条 `_goPage` 跳页；
  当前页：左侧 3dp 竖条 + 浅底 + 白字；其余页：色块 + 70% 白字。
- 主体改成 `Row(rail, Expanded(body))`，**键位网格自动让出侧栏宽度**（不是浮层遮挡），
  5 列时每格仍约 171×165dp。
- 页码 chip 保留但改成纯指示（不再可点），删页/设置在右侧不变。

### 2. 页面导航三选一，放在「设置 → 面板管理」顶部
- `MacroPageNav` 移到独立文件 `lib/macro/macro_page_nav.dart`：`rail`（常驻侧栏）/ `swipe`（划动翻页）/ `both`（侧栏 + 划动）。
- 旧值 `edge` 读到时归一为 `rail`（`normalize`），老 index.json 不会失效。
- 管理页顶部加一行「页面导航」三个 chip，点选即存 `pageNav`，返回面板立即生效。

### 3. 每页独立皮肤（用户：要单独能设置）
- `LibraryEntry` 新增 `pageSkins: {folderId: skinId}`，`skinIdForPage(folderId)`：
  本页设过用本页的，否则回退面板默认 `skinId`；`MacroLibrary.setPageSkin(id, folderId, skinId)`。
- 顶栏皮肤 chip 显示**当前页**的皮肤；换肤只写当前页（单页面板仍写面板默认）。
- 侧栏每条左侧色块取**该页皮肤的发光色**——iTab 实测：分组菜单=冰川蓝、主页=熔岩橙、其余=默认，互不影响、重启保留。

### 4. 图标/文字自适应
- `_MacroKey` 用 `LayoutBuilder` 取键帽短边：图标内边距 = 短边×0.08（3~12dp），
  有文字时底部再让出 `labelSize`；字号 = 短边×0.14（9~14dp），不再固定 13。
- 侧栏占宽后键变窄，图标/文字自动缩，不裁不压。

### 5. 实测（iTab 9 页 · 110 键）
- 侧栏 9 条一次全显示、无滚动；`CG模型下载` 完整显示不截断；点「主页」→ `2/9 页` 5×3 十五键。
- 每页皮肤：分组菜单设冰川蓝 → 主页仍是商务灰 → 主页设熔岩橙 → 回分组菜单仍是冰川蓝，侧栏色块跟着变。
- 298 项单测全绿（新增「每页皮肤互不影响 + 持久化」用例）。

### 6. 顺带发现的缺陷（未改）
- 「切换面板」弹层是横向 ListView，5 个面板时第 5 张在最右、需要多次小幅拖动才能滑出
  （一次性大距离滑动会被弹层手势吃掉，滑不动），面板多时不易发现。
- 管理页 2×2 卡片第二行在横屏仍被裁（此前已知），这次只在顶部加了导航设置行，未动卡片高度。
