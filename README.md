# MoVo PC

手机当电脑的输入工具 —— Flutter 手机端 + Python PC 端，同一 WiFi 下即连即用。

## 截图

| 主页（液晶点阵屏） | 设置页 | 麦克风模式 |
|---|---|---|
| ![主页](screenshots/01-home.png) | ![设置](screenshots/02-settings.png) | ![麦克风](screenshots/03-mic.png) |

## 功能

- **文字转发**（默认模式）：手机上打字（含语音转文字），停顿自动发送，文字直接粘贴进电脑光标处
- **电脑剪贴板同步**（设置页开关）：电脑上复制的内容自动推送到手机并写入手机剪贴板，液晶屏确认显示；点历史记录一键复制
- **麦克风模式**（设置页开关）：手机变身为电脑的无线麦克风，44.1kHz PCM 流 + DeepFilterNet3 AI 降噪；声音送入 VB-CABLE 虚拟声卡，可直接被录音/会议软件当作麦克风使用（也可本机扬声器监听）
- **液晶点阵屏**：黑底绿字圆点阵显示，点大小/间距/整体缩放可调，历史记录点击复制
- **音频示波**：麦克风模式下点阵屏实时显示本机采集的音频波形，带显示自动增益，一眼看出收音是否正常
- **连接方式**：扫码（WSS 自签证书）或手动添加机器，多机器管理

## 下载

见 [Releases](https://github.com/anturong/MoVo_PC/releases)：Windows 安装版 / 免安装绿色版 / Android arm64 APK。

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
flutter build apk --release
```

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
| [`pc/BUILD_NOTES.md`](pc/BUILD_NOTES.md) | 打包部署踩坑：PyInstaller / Inno Setup / 远程部署 / 发布流程速查 |
| [`pc/DEBUG_NOTES.md`](pc/DEBUG_NOTES.md) | 真实故障排障实录：服务起不来、二维码 IP 错、音频驱动崩溃、降噪失效 |

## 版本

当前 v1.26.9（PC 端 1.26.9；手机端 versionCode 13）。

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
