# MoVo PC

手机当电脑的输入工具 —— Flutter 手机端 + Python PC 端，同一 WiFi 下即连即用。

## 截图

| 主页（液晶点阵屏） | 设置页 | 麦克风模式 | 蓝牙键盘页（软件 B） |
|---|---|---|---|
| ![主页](screenshots/01-home.png) | ![设置](screenshots/02-settings.png) | ![麦克风](screenshots/03-mic.png) | ![蓝牙键盘](screenshots/04-bluetooth-keyboard.png) |

## 两个软件，一个 APK

MoVo 里打包了**互不依赖的两套东西**，请分开理解：

| | 软件 A：MoVo PC | 软件 B：蓝牙键盘 |
|---|---|---|
| 用途 | 手机当电脑的输入工具（语音/文字/麦克风） | **手机当电视的蓝牙键盘** |
| 链路 | WiFi / WSS → PC 服务 | 经典蓝牙 HID → 电视 |
| 依赖 | PC 端 `server.py`、端口、IP | 无 PC、无网络、无端口 |

软件 B 是独立新增的横屏键盘页，**现有 MoVo 界面一行未改**，也不复用软件 A 的连接服务。

## 功能

> 📖 **第一次用蓝牙键盘？先看 [docs/USER_GUIDE.md](docs/USER_GUIDE.md)** —— 三个面板怎么切、Windows 必须勾选 HID 服务、三颗灯是什么意思、`Std`/`Compat` 该用哪个，都写在那里。

- **蓝牙键盘模式（软件 B）**：手机注册成经典蓝牙 HID 键盘，给电视发方向键 / 确认 / 返回 / 输入 / 音量、触控板指针与游戏手柄报文。SDP 注册**四个顶层集合、共 229B**：Keyboard(Report 1, 8B) / Consumer(2) / Mouse(3) / Gamepad(4, 14B)，即 `65+25+54+85=229`。**已配对过、且缓存里仍是旧描述符的宿主需删除配对重连**，否则主机沿用缓存的旧 SDP 描述符，新增集合不生效；若宿主缓存为空，重连会自动重走 SDP（2026-11-15 坚果投影实测，见 [BT_HID_TROUBLESHOOTING.md](docs/BT_HID_TROUBLESHOOTING.md) 3.1 / 3.2.1 / 3.2.3 节）。入口 `openBtKeyboard(context)` / 路由 `/bt`；键盘皮肤（8 套内置预设 + 自定义配色）在顶栏主题 chip 或「设置 > 键盘外观」切换。详见 [BT_KEYBOARD_NOTES.md](BT_KEYBOARD_NOTES.md)
- **文字转发**（默认模式）：手机上打字（含语音转文字），停顿自动发送，文字直接粘贴进电脑光标处
- **电脑剪贴板同步**（设置页开关）：电脑上复制的内容自动推送到手机并写入手机剪贴板，液晶屏确认显示；点历史记录一键复制
- **麦克风模式**（设置页开关）：手机变身为电脑的无线麦克风，44.1kHz PCM 流 + DeepFilterNet3 AI 降噪；声音送入 VB-CABLE 虚拟声卡，可直接被录音/会议软件当作麦克风使用（也可本机扬声器监听）
- **液晶点阵屏**：黑底绿字圆点阵显示，点大小/间距/整体缩放可调，历史记录点击复制
- **音频示波**：麦克风模式下点阵屏实时显示本机采集的音频波形，带显示自动增益，一眼看出收音是否正常
- **连接方式**：扫码（WSS 自签证书）或手动添加机器，多机器管理

## 取证报告（reports/）

跨机型（华为智慧屏 / 小米电视 / 坚果投影）的 HID 实测与逆向记录，全部索引在
**[reports/README.md](reports/README.md)**：阶段结论、跨机型台账、三份探针报告、两份逆向报告。

## 键盘码是怎么来的：电视端 adb 探析

> **这一版的导航键码不是猜的，也不是从 Bluke 源码照抄的，是用电视的 adb 只读反推出来的。**
> 完整实录见 **[ADB_KEYCODE_PROBE.md](ADB_KEYCODE_PROBE.md)**（本次提交的重点说明）。

给华为智慧屏 KANT-350C「主卧的智慧屏」开了 adb 之后，用四条命令把整条链路拆开：

```bash
adb connect 192.168.3.61:5555
adb shell dumpsys bluetooth_manager | grep -A6 'Profile: HidHostService'  # 蓝牙 HID 主机状态
adb shell dumpsys input | grep -iE 'Device|Path|KeyLayoutFile'            # 输入设备枚举
adb shell getevent -i                                                      # 遥控器的 Linux keycode 位图
adb shell cat /system/usr/keylayout/Generic.kl                            # keycode → Android 键
```

再对照 Linux 主线 `drivers/hid/hid-input.c` 的 Consumer usage 映射表，三段拼成
**HID usage → Linux `KEY_*` → Android keycode** 完整对照表（`reports/huawei_KANT-350C.md` 第 4 节）。

三个被实测推翻的猜测：

1. 「电视不充当经典蓝牙 HID 主机」→ 错，有 `HidHostService`，原装遥控器 `HDRC-BV1` 就是 `bus=0x0005` 蓝牙 HID。
2. 「Bluke 无反应是方向键/回车键码不对」→ 错。手机 MAC 在 `mInputDevices` 里是 `: 0`（配对成功但 HID 未连接），原装遥控器是 `: 2`。**HID 通道压根没建立，发什么键都不动**。
3. 「键盘箭头和 Consumer 遥控语义得试出来」→ 错。键盘 `0x4F–0x52` 与 Consumer `0x042–0x045` 在内核里都落到同一组 `DPAD_*`，**完全等价**。

另一个反直觉结论：键盘 `0x28` Enter 在这台电视只产生 `ENTER`（不是 `DPAD_CENTER`），`0x29` Esc 只产生 `ESCAPE`（不是 `BACK`）；而华为原装遥控器的位图里没有 `KEY_SELECT(353)`，确认键走的是键盘 `KEY_ENTER(28)` —— 所以「兼容」方案按这台实机 1:1 复刻。

工具已沉淀为 `tools/tv_hid_probe.py`（纯 Python + adb，**无需 root**）：
`dump` 生成报告 / `watch` 实时抓按键与 HID 状态 / `keys` 抄原装遥控器实际 keycode。
小米电视换 serial 直接复用。被 SELinux 挡住的厂商 keylayout 与 sysfs 描述符不影响结论，
因为 `getevent -i` 位图 + `Generic.kl` + 内核源码已经足够反推。

## 下载

见 [Releases](https://github.com/anturong/MoVo_PC/releases)：Windows 安装版 / 免安装绿色版 / Android arm64 APK。

Android 最新为 **v1.29.2**（`MoVoPC-1.29.2-arm64.apk`，包名 `com.movo.input`，minSdk 26）。
同一 Release 另附 `MoVoPC-1.29.2-arm64.encrypted.rar`，内容就是上面这个 APK 的加密压缩包
（仅用于分发，密码不随仓库或文档提供）。
从 v1.28 覆盖安装若提示签名不一致，先卸载旧包再装（旧包的本地记录会清空）。

> 麦克风模式需要 [VB-CABLE 虚拟声卡](https://vb-audio.com/Cable/)（第三方驱动，未随安装包分发）。
> Windows 录音软件里选 **`CABLE Output`** 作为输入设备即可。

## 组成

| 目录 | 说明 |
|---|---|
| `lib/` | Flutter 手机端（Android） |
| `pc/` | Python PC 端（托盘程序，PyInstaller 打包） |
| `screenshots/` | 手机端截图 |

## PC 端运行

```bash
cd pc
pip install -r requirements.txt
python app.py            # 托盘启动
python run_headless.py   # 无界面调试
```

配置、证书、日志、降噪模型统一写在 `%APPDATA%\MoVo PC\`（安装目录只读）。
端口首次随机生成后固化，可在托盘菜单「设置端口」修改。

PyInstaller 打包：

```bash
pyinstaller --name "MoVo PC" --icon app_new.ico --windowed \
  --add-data "app_new.ico;." \
  --hidden-import server --hidden-import input_ops --hidden-import cert \
  --hidden-import numpy --hidden-import sounddevice \
  app.py
```

## 手机端构建

```bash
/usr/bin/bash tools/build_apk.sh release
```

> 本机 Git Bash 的 `flutter` 包装脚本会拉起被安全策略拦掉的 `wsl.exe`，直接
> `flutter build apk` 会失败；脚本内部走 `/d/tools/flutter329/bin/flutter.bat` + JDK 17。
> 注意 `C:\Windows\System32` 在 PATH 里时，必须用绝对路径调 `bash`（详见交班第九、十节）。

字体（江城圆体）已随 `assets/fonts/` 附带，克隆即编。

## 通信协议（WSS，默认端口 8888）

| 消息类型 | 方向 | 内容 |
|---|---|---|
| `text` | 手机→PC | 文字，PC 端粘贴到光标处 |
| `key` | 手机→PC | 按键/组合键注入 |
| `clipmon` | 手机→PC | 剪贴板同步开/关 |
| `from_pc` | PC→手机 | PC 剪贴板推来的文字 |
| `mic` | 手机→PC | 麦克风模式开/关 + 采样率 |
| 二进制帧 | 手机→PC | PCM 16bit 单声道音频流 |
| `connected` / `partial` / `final` / `error` | 双向 | 状态与识别结果 |

## 开发文档

| 文档 | 内容 |
|---|---|
| [`docs/USER_GUIDE.md`](docs/USER_GUIDE.md) | **使用指南（面向使用者）**：四个通道分别是什么、三个面板怎么切、Android TV / Windows 两条连接路径、Windows 必须手动勾选 HID 服务、顶栏控件对照、三颗灯的语义、`Std`/`Compat` 差异、常见问题速查 |
| [`docs/ROADMAP.md`](docs/ROADMAP.md) | **当前进度与后续计划**（最新）：进度总览、计划 2 已闭环结论、计划 3 下一步 N1–N5、XInput 桥接设计、真机待补测统一清单、待评估项 |
| [`docs/BT_HID_TROUBLESHOOTING.md`](docs/BT_HID_TROUBLESHOOTING.md) | **蓝牙 HID 排障手册**：症状对照表、三层取证法、描述符缓存（111B/65B/90B/144B/229B）的成因、修法与「缓存为空自动重走 SDP」正向补充（3.2.3）、Windows 服务未启用与 SDP 缓存两个不同的坑、UI 与 adb 的坑、验收脚本、调试痕迹还原清单 |
| [`docs/MACRODECK_INTEGRATION.md`](docs/MACRODECK_INTEGRATION.md) | **MacroDeck 自定义面板（软件 C）**：两类导出包区别（加密全量备份 vs 便携包）、真实 schema 逐字段（三层 JSON / press-key / GUID 图标）、zip→解析→触控→WS key 数据流、PC 零改动原因、文件落点与验收 |
| [`BUILD_REPRODUCE.md`](BUILD_REPRODUCE.md) | 打包复现指南（**基准为 11-13 的 1.28.0 r1**，当前出包方式见文首横幅）：版本锁定 / 命令 / 验收 / 可复现边界 |
| [`HANDOFF_2026-11-17.md`](HANDOFF_2026-11-17.md) | **最新交班**：MacroDeck 面板多页 / 常驻左侧窄栏 / 每页独立皮肤 / 删页二次确认、PC 启动通道与连接日志（PC 1.27.3）、本批定位的 6 个故障与根因、298 测试全绿 |
| [`docs/SESSION_LOG_2026-11-17.md`](docs/SESSION_LOG_2026-11-17.md) | 11-17 会话结论存档：讨论时间线（含每次纠偏）、六条规格级结论、换机器照敲的操作手册（出包/装机/坐标偏移/进程拉起）、版本提交矩阵、遗留项 |
| [`docs/TRANSCRIPT_2026-11-17.md`](docs/TRANSCRIPT_2026-11-17.md) | 11-17 会话原文（用户 ↔ 助手逐条，91 条提问），已省略工具输出与压缩摘要；完整原始 jsonl 只在本机 |
| [`docs/skills/movo-tv-keycode-probe/`](docs/skills/movo-tv-keycode-probe/SKILL.md) | **技能快照：电视端蓝牙按键码取证（三码合一）**——先判 HID 通道、再用 `getevent -i` 位图 + `Generic.kl` + 内核映射反推 usage→KEY→Android、用前后帧像素差判「半通」、最后落机型适配档案；附两个探针脚本与坑清单 |
| [`HANDOFF_2026-11-15.md`](HANDOFF_2026-11-15.md) | 11-15 交班（十节）：四集合 PC 验收、三个真 bug 与故障记录、B1–B5 设备级记忆、触控板三键修复、v1.29.1 / v1.29.2 出包与真机验收 |
| [`HANDOFF_2026-11-13.md`](HANDOFF_2026-11-13.md) | 11-13 收工交班（**历史快照**，环境路径与待办均已过期）：r1 修订说明与取证记录 |
| [`pc/BUILD_NOTES.md`](pc/BUILD_NOTES.md) | 打包部署踩坑：PyInstaller / Inno Setup / 远程部署 / 发布流程速查 |
| [`pc/DEBUG_NOTES.md`](pc/DEBUG_NOTES.md) | 真实故障排障实录：服务起不来、二维码 IP 错、音频驱动崩溃、降噪失效 |

## 版本

当前 **v1.29.2**（versionCode 2037；手机端蓝牙键盘四集合描述符 229B 落地，键盘 / Consumer / 鼠标 / 手柄四通路，8 套键盘皮肤可切换，机型适配档案随 APK 内置发布；**PC 端代码本次零改动**，仍为 v1.27.0 的安装包）。

- **v1.29.2（2026-11-15）**：机型适配档案随包内置 + 自动匹配真正生效。此前 `profiles/*.md` 只在仓库里，`DeviceProfileStore.loadAll()` 只读 `shared_preferences`，用户装包后档案库为空、自动匹配形同虚设；且坚果档案 `bt_name: [JMGO, 坚果, H70]` 用前缀匹配命中不了真实蓝牙名「卧室的坚果投影」。现在 `pubspec.yaml` 声明两份实测档案为 assets，`loadAll()` = 用户导入层（prefs）在前 + 内置层在后、按 `brand::model` 去重且用户优先，**内置档绝不写回 prefs**（App 升级换档案自动生效）；`matchesDeviceName()` 改为别名子串匹配并删掉会误命中短名的反向 `startsWith`。中文 asset 路径实测：APK zip 内是 `Uri.encodeFull` 后的 ASCII 文件名，`AssetManifest.json` 键仍是中文逻辑路径，两份 md 与磁盘 sha256 逐字节一致。真机（PHW110）装机后设置页显示「已加载 2 份机型档案」，无 asset 加载报错。`flutter analyze` 干净，`flutter test` **181 条全绿**（基线 156 + 实现 10 + QA 15）。
- **v1.29.1（2026-11-15）**：两处修 bug + 出包实测。**① 触控板三颗按键改发真鼠标键**——之前「左/中/右键」一律走导航键（`ok` / `home` / `back`），PC 上点右键触发「返回」而不是上下文菜单；指针模式现在发 Report 3 的 `0x01 / 0x04 / 0x02`，方向键模式保留老电视的导航退化。**② 设备级配置记忆 B1–B5**——`legacy_host` 由全局布尔改为按蓝牙地址存 `device_overrides`，解决「给坚果开过 Compat 后换到 PC 打不出字」的串味；顶栏 chip 显示 `Std·自动 / Compat·手动`，长按可清除手动设置；换主机补 `resetLeds()`。已在 `DESKTOP-RECSLPS` 上实测：三键报文 `id=3` 的 `01 / 04 / 02` 各带抬起帧，Windows 底层鼠标钩子捕获到 `WM_RBUTTONDOWN/UP`；`applyHostOverride … legacy=false source=auto` 按主机自主生效。测试 156 条全绿。

- **2026-11-15 增量（版本号仍为 v1.29.0）**：描述符由三集合 144B 扩为**四集合 229B**（新增 Generic Desktop / Gamepad，Report 4：19 个按钮 + Hat Switch + 5 根 16 位轴，D-pad 支持 Native / Android / Web 三档，bit18 触摸板按键）；键盘主题系统（8 内置预设 + 自定义配色，shared_preferences 持久化，顶栏 chip 与设置页共用选择器）；键帽「少边」修复（板内 0.16u 虚拟边距 + `Stack` 不裁剪）。**已配对宿主需删除配对重连**。下面带日期的 144B / 三集合条目是当时的历史档案，保留不改。

- **v1.29.0（2026-11-14）**：蓝牙键盘正式进入「按键 + 遥控 + 指针」三通路可用状态，并在坚果 JMGO H70 上完整实测。
  - **描述符改回三集合**（Keyboard Report 1 / Consumer Report 2 / Mouse Report 3，共 144 字节），桌面、返回、音量、静音、播放与触控板指针重新有定义；`legacyHost` 兼容开关（顶栏 `Std`/`Compat`）保留为旧主机兜底。
  - **根因是主机缓存**：H70 配对时把 SDP 写进 `/data/misc/bluedroid/bt_config.xml`（`HidSubClass=0xC0`、111B 描述符），此后不再重做 SDP，于是「按键变成鼠标位移、光标不出现」。修法两步：`pm disable com.android.bluetooth` → 写入 144B → `pm enable` → 重启（栈活着时改文件会被内存副本写回）。用户侧等价解法是主机「忘记此设备」重新配对。
  - **实测**：投影搜索框真实打出 `1sxqwhwer`；桌面键（Consumer `0x0223`）回首页；触控板「指针」模式连续 `EV_REL REL_X/REL_Y`，左键可打开卡片详情。
  - **选主机页重做**：独立的竖屏 `BtConnectScreen`（可滚动列表 + 手动 MAC 直连 + 记住上次主机），原生侧存 `host_history`（最多 12 条），最后连上的置顶并标「上次使用」；不再先强制横屏，横屏只在键盘页切。
  - **触控板指示灯**：宿主不画光标，本地在板面给一个常驻荧光绿点（归一化跟手、按压加脉冲环），指针/方向键两种模式互不叠加；触控板默认收起。
  - **TV 键盘布局修复**：`Center > FittedBox` 在宽度受限时把板子画出父级导致右列被切，改为外层 `SizedBox` 夹死 + `BoxFit.scaleDown` + 1.5% 余量。
  - 全量排障过程与所有坑见 [`docs/BT_HID_TROUBLESHOOTING.md`](docs/BT_HID_TROUBLESHOOTING.md)。

- **v1.28.0 之后的未发布取证（2026-11-14，已并入 v1.29.0）**：小米 MiTV2-49 端到端打通并实测。电视侧把手机枚举成 `OPPO Reno10 5G`（`/dev/input/event10`），逐键验证方向 / Enter / 返回 / 主页全部产生对应 `KEY_*`。**Tab 与 Menu 的语义经实测厘清**：Tab（`0x2B` → `KEY_TAB`）在 launcher 上能**驱动焦点顺序前进**（实测 TAB×1 从「小城良方」跳到「伟大的长征」，TAB×4 跨区域跳到底部「电影」按钮），与 DPAD 的几何导航互补；Menu（`KEYCODE_MENU(82)`，走 Consumer `0x0040`）会**拉起系统工具条**（搜索/模式/一键优化/米家/信号源/设置/投屏/通知/用户反馈）。两者是不同语义，不是替代关系。**触控板改为真鼠标指针**：HID 描述符加第三个集合 Generic Desktop / Mouse（Report 3，4 字节 `buttons+REL_X+REL_Y+wheel`，描述符 144 字节，本地解析校验通过），单指滑动驱动光标、压感 0.55x–2.0x 调速度、轻点左键、长按 380 ms 拖拽、双指滚轮、落点带荧光光斑；「方向键」旧行为保留为面板可切换模式。另修 `_showPairing()` 设备列表不可滚动导致第 3 个以后设备点不到的 bug。**未实机验证**（本机无 Flutter/JDK，未出包）；电视框架虽有 `CursorInputMapper / Mode: pointer`，但向 `eventserver-Mouse` 注入 REL/BTN 无任何反应，不能代跑真实 HID 鼠标，光标行为仍需新包确认。（→ 该疑问已在 v1.29.0 的坚果 H70 实测中解决，见上一条。）

- **v1.28.0 r1（修订版，版本号仍是 1.28.0，只加修订号：versionCode 2028→2029 / +14→+15）**：在华为「主卧的智慧屏」上端到端打通后，用 adb 实测校正键码。覆盖安装 + `am force-stop` 重拉 `/bt` 后，电视 `HidHostService.mInputDevices` 里手机 MAC 从 `0` 变 `2`，枚举出 `Device 6: OPPO Reno10 5G`（`/dev/input/event5`）；`getevent -l` 证实键盘集合有效（`0007001e → KEY_1`、`0007001a → KEY_W`），而 **Consumer `0x042–0x045` 在华为这版内核里一个事件都不产生**——首版把 `getevent -i` 的能力位图误当成事件映射，方向键和触控板因此全失效。据此把默认「遥控器」逻辑改回**键盘方向 `0x4F–0x52` + 键盘 Enter `0x28` + Consumer 返回/主页**（原装遥控器同款通道），全 Consumer 方案保留为备用逻辑；Esc 改发控制器返回；触控板随方向键一起恢复；字母数字键位与 HID 描述符一个字节未动。主界面右上角「小虫子」换成蓝牙图标（点开蓝牙页并展开触控板），调试模式收进「设置 > 调试」的 Switch。**键码依据全部来自电视端 adb 只读探析**（`dumpsys bluetooth_manager` / `dumpsys input` / `getevent -il` / `Generic.kl` / 内核 `hid-input.c`），证据链见 [ADB_KEYCODE_PROBE.md](ADB_KEYCODE_PROBE.md)，r1 实测与复验命令见 [BT_KEYBOARD_NOTES.md](BT_KEYBOARD_NOTES.md)。**PC 端依旧零改动。** 待办：小米电视未实测；华为端方向键键值待现场复验。

- **v1.28.0：手机当电视的蓝牙键盘（软件 B 首版）**。独立横屏键盘页 + 弹出式触控板，右下角倒 T 方向键，三套导航报文逻辑；原生 `BluetoothHidDevice` 只注册键盘 + Consumer 两集合，带 CAPS/NUM LED 回传。键码由电视端 adb 只读探析反推，不是猜测也不是照抄 Bluke；实测报告 `reports/huawei_KANT-350C.md`，复用工具 `tools/tv_hid_probe.py`。现有 MoVo 界面与 PC 端代码一行未改。首版遗留（发布时手机 MAC 状态 `0`、端到端按键未打通）已在 r1 解决。

- v1.26：PC 端界面统一美化；新增历史剪贴板悬浮窗（16 条、可拖放到其它软件）；修复机器管理删除后复活；断线自动重连；断联原因写入日志。
- v1.26.1：PC 端版本号与手机端对齐 1.26.0；安装向导全中文 + 功能介绍横幅（5 条轮换，手写板打头）+ 左侧品牌真文字（完整保留安装进度条）；PC 端口恢复 18892 并给老配置加就地迁移；历史剪贴板默认开启且记住手动关闭、预置 5 条功能说明、固定一屏 8 条 + 滚轮平滑动效、修复跨进程拖放。
- v1.26.2：安装向导 C 位横幅按 A 方案重做——欢迎页/完成页与大图同色无缝，内页浅底配绿色竖条；文字改用静态文本渲染黑体大字，取消系统灰边与左侧白缝。
- v1.26.3：历史剪贴板修复「拖到记事本没反应」：目标回 MoveAction 也按失败兜底（原先只认 IgnoreAction）；新增 `drag_fallback.py` 三级降级（焦点控件 WM_PASTE → 抢前台 Ctrl+V → 顶层窗口 WM_PASTE），粘贴前用 `OleFlushClipboard` 让剪贴板数据真正落地；Esc 取消拖放时不误粘贴。
- v1.26.4：修 1.26.3 遗留的「兜底显示成功但记事本没字」——拖放结束时目标窗口不在前台，`hwndFocus` 为空，`WM_PASTE` 被发给了记事本顶层窗口（只有编辑控件才处理），`SendMessage` 却返回成功。改为拿不到焦点时用 `EnumChildWindows` 翻出 `Edit` 子控件直接粘贴，不再依赖抢前台。
- v1.26.9：日志体系补齐——`logs\app.log`（启动各步骤 / 单实例判断 / 异常栈 / 退出原因）、`logs\clip.log`（剪贴板窗口启动、每次拖放结果与逐步 trace、异常栈），**保留 30 天**自动清理；拖放兜底改用真实鼠标点击在落点取焦点（假点击不给键盘焦点，WM_PASTE 与 Ctrl+V 都会被吞）。
- v1.26.8：主程序加启动日志与全局异常钩子（sys.excepthook / threading.excepthook），安装脚本版本号同步。
- v1.26.7：安装链修好。`CloseApplications=no` 改成 yes（装之前让系统关掉占着 exe 的旧进程，不再 `DeleteFile code 5` 回滚）；去掉 `skipifsilent`（静默安装完自动启动，托盘图标不再消失）；主程序补单实例判断（重复点击桌面图标直接提示「已在运行」而不是起第二个实例抢端口）；启动时清掉残留的 `MoVo 剪贴板.exe`（它占着单实例锁会让新窗口起不来）。
- v1.26.6：拖放兜底真正落地。目标窗口不在前台时 `WM_PASTE` 会返回成功但一个字都不进去，改为「抢前台 → 在落点补一次点击定插入符 → WM_PASTE → 读回校验」，校验不过才退到 Ctrl+V；多行文本按落点插入而不是贴到开头。成功判据从 `SendMessage` 返回值改成读回目标文本比对。
- v1.26.5：兜底真正能粘出字——剪贴板改用 Win32 `SetClipboardData(CF_UNICODETEXT)` 同步落地，不再依赖 Qt 的 OLE 惰性渲染（拖放刚结束时取不到数据，目标只能粘出空内容）；同时修正 `GetClipboardData/GlobalAlloc` 未声明 64 位返回值导致的句柄截断（日志里 `clip=0` 的另一个原因）。

## 许可证

本项目以 [GPL-3.0](LICENSE) 发布。
