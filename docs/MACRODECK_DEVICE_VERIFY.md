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
