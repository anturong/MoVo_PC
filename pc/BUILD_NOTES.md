# MoVo PC 打包部署踩坑笔记

> 更新：2026-10-30。环境：Win10/11 + Python 3.10 + Flutter/Gradle + Inno Setup 6 + PyInstaller

## 一、环境路径

| 项目 | 值 |
|---|---|
| Python（有依赖的） | `C:\Users\41456\AppData\Local\Programs\Python\Python310\python.exe`（WorkBuddy 自带 3.13 无依赖，别用） |
| Flutter | `D:\flutter\bin\flutter`（不在 PATH） |
| JAVA_HOME | `D:\jdk-17.0.20.1+1` |
| Inno Setup | `C:\Users\41456\AppData\Local\Programs\Inno Setup 6\ISCC.exe` |
| PC 源码 | `D:\PCBuild`；手机端 `D:\MoVoBuild` |

## 二、PyInstaller 打包

- 打包前先 `python -m py_compile server.py app.py cert.py` 语法检查，省一次 3 分钟构建
- **不要删 dist/**（会被沙箱/权限拦），先 `mv "dist/MoVo PC" "dist/MoVo PC.oldN"` 再打包
- windowed 模式下 `sys.stderr=None` 会引发 loguru 崩溃 → 已做 devnull 兜底
- df（DeepFilterNet）缺 `torchaudio.backend.common` → 已做 types.ModuleType shim（server.py）
- 冻结后资源在 `sys._MEIPASS`（模型、图标），源码运行在脚本目录 —— 两条路径都要兼容
- **df 库会在模型目录里写 enhance.log** → 装在 Program Files 必崩 → 启动前探测模型目录可写性，不可写就 copytree 到 `%APPDATA%\MoVo PC\models`（server.py `_init_denoiser`）
- **音频输出放子进程**（`multiprocessing` spawn）：PortAudio 原生崩溃（c0000005 in libportaudio64bit.dll）只死子进程，主程序检测 `child.is_alive()` 自动重启（server.py `_audio_worker`）
- 冻结环境用 multiprocessing **必须**在入口最先调 `multiprocessing.freeze_support()`（app.py `__main__`）
- **v1.26 起：Qt 与 torch 必须分开打包**。`MoVo PC.spec` 绝不收集 PySide6（否则 isolate 子进程 import torch 子模块时崩 0xC0000409）；悬浮窗用 `ClipWindow.spec` 单独打成单文件 `MoVo 剪贴板.exe`，打包后复制到 `dist/MoVo PC/`，ISCC 递归带进安装包。托盘按路径直接拉起该 exe，主程序不 import Qt。
- Flutter 构建需 `JAVA_HOME=D:\jdk-17.0.20.1+1`；若报 `NoClassDefFoundError: build_xxx$_run_closure1` → `unknown property 'android'`，真根因是 `%USERPROFILE%\.gradle\caches\jars-9` 里陈旧的脚本 jar 残缺（`proj` 变体缺 `$_run_closure1` 类），把整个 `jars-9` `mv` 成带时间戳旧名（别删）让 Gradle 重建即可。**不是** AGP/Gradle 版本冲突，不要改 wrapper 或 `groovy-dsl` 缓存（挪那两个无效）。
- **v1.26.1 悬浮窗（PySide6）两个坑**：
  - 跨进程拖放到其它软件文本框失效：只给 `drag.exec(Qt.CopyAction)` 太窄，Word/输入框常协商 `MoveAction` 直接返回 `IgnoreAction`；且 Windows OLE 需要 `setPixmap()` 的可见拖拽图像。修法 = 显式 pixmap + hotspot、`CopyAction | MoveAction`（默认 Copy）、`exec` 结果写 `%APPDATA%\MoVo PC\logs\clipboard_drag.log` 便于区分「没启动」还是「被目标拒绝」、`IgnoreAction` 时兜底写系统剪贴板 + 顶部提示。拖放期间必须冻结 800ms 轮询的 `_rebuild()`，否则 QDrag 源 widget 被 `deleteLater` 会让 DoDragDrop 崩。
  - 一屏固定 8 条做按行吸附：列表上下 margin 归零、末尾补 5px spacer，使总高 = N*(ROW_H+5)，滚动条每格正好一条；窗口高度写死，不随条数增长。滚轮用 `QPropertyAnimation` 驱动 `verticalScrollBar.value`（OutCubic 250ms），不要改 `QScrollArea` 默认滚轮。
- **v1.26.3 拖放兜底（`drag_fallback.py`）**：
  - 只兜 `IgnoreAction` 不够：记事本这类目标会回 `MoveAction` 但屏幕上什么都没发生，日志里连拖 8 次全是 `exec=DropAction.MoveAction` 而一次兜底都没触发。修法 = `IgnoreAction` 和 `MoveAction` 一并按失败处理。
  - 粘贴前先 `ole32.OleFlushClipboard()`。Qt 只把 `IDataObject` 交给 OLE，数据惰性取；目标进程收到 `WM_PASTE` 要回调我们进程，而我们正卡在 `SendMessageTimeoutW` 里，结果「返回成功但屏幕上没字」。
  - 编排顺序：目标线程焦点控件 `WM_PASTE`（记事本/Edit/RichEdit/WinForms 全吃，不打扰前台）→ 抢前台 + `SendInput` Ctrl+V → 顶层窗口 `WM_PASTE` → 全失败降级成「已复制，按 Ctrl+V」。
  - 用 `GetAsyncKeyState(VK_LBUTTON)` 区分「真的放下」和「Esc 取消」：Esc 取消时左键仍按着，此时粘贴会打进用户没瞄准的窗口。
  - **本机自动化测试的坑**：Qt 的 `w.x()` / `mapToGlobal()` 是逻辑像素，`SetCursorPos` / `GetWindowRect` 是物理像素，150% 缩放下差 1.5 倍 —— 合成鼠标全落在面板外（`WindowFromPoint` 命中 Chrome）却看起来「拖放没生效」。换算要 `GetWindowRect` 取物理矩形再按 `dpr` 折算。另外程序直接调 `_start_drag()` 时，若光标下存在有效 OLE 目标，`QDrag.exec` 的原生循环会一直挂着（`mouse_event` 结束不了它），这条只能靠真机手动拖一次确认。
- **v1.26.4 / v1.26.5 兜底真正粘出字（两次连环坑）**：
  - v1.26.4：拖放结束时目标窗口不在前台，`GetGUIThreadInfo` 拿到的 `hwndFocus` 为空，`WM_PASTE` 被发给记事本**顶层窗口**（只有编辑控件才处理），`SendMessage` 照样返回成功 → 日志假 `ok=True`。修法 = `EnumChildWindows` 翻出 `Edit` 子控件直接发。
  - v1.26.5：日志里 `clip=0` 不是打印问题，是真没数据。原因两层：① Qt 的 `clipboard().setText()` 在 Windows 上是 OLE 惰性渲染，拖放刚结束时目标来取数据会回调我们进程，而我们正卡在 `SendMessage` 里 → 粘出空；② `GetClipboardData` / `GlobalAlloc` 没声明 `restype`，ctypes 默认按 32 位 int 截断句柄，`GlobalLock` 拿到坏指针。修法 = `drag_fallback.set_clipboard_text()` 用 `OpenClipboard/EmptyClipboard/GlobalAlloc/SetClipboardData(CF_UNICODETEXT)` 同步写成真实内存块，并给所有句柄类 API 显式声明 64 位 `restype/argtypes`。`OleFlushClipboard` 那条路已废弃（Qt 不调用 `OleSetClipboard`，flus 必失败）。
  - 自动化验证口径：直接对着一个**非前台**的空白记事本调 `set_clipboard_text()` + `paste_into()`，再用 `WM_GETTEXT` 读回，能读到全文才算过。
- **PC 打包前必须清掉宿主注入的 Tcl/Tk 环境变量**：`env -u TCL_LIBRARY -u TK_LIBRARY -u _PYI_APPLICATION_HOME_DIR -u TCL_ROOT python -m PyInstaller "MoVo PC.spec" --noconfirm`。这些变量常指向 WorkBuddy 自身 PyInstaller 的临时 `_MEIxxx` 目录，会让 `hook-tkinter` 误判 `tkinter installation is broken. It will be excluded from the application`，主 exe 一启动就 `ModuleNotFoundError: No module named 'tkinter'`（源码预览不报，只有打包版暴露）。打包后检查日志里有无该 WARNING，并确认 `_internal` 里有 `_tkinter.pyd` / `tcl8.6` / `tk8.6`。

## 三、Inno Setup

- `ISCC /Q 脚本名` 会报 "more than one script filename"，直接 `ISCC installer.iss`
- Git Bash 传 `/O路径` 会被转成路径 → 加 `MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL="*"` 且引号包住整个参数
- 输出文件被正在运行的安装器锁住 → `'/OD:\PCBuild\installer\new'` 输出到别目录
- lzma2/max 压缩 684MB ≈ 3 分钟，耐心等
- **升级自动化的正确姿势**（installer.iss [Code]）：
  - 不要用 `AppMutex`（会弹"请手动关闭程序"框）；在 `PrepareToInstall` 里静默 `taskkill /IM "MoVo PC.exe" /F`
  - 整目录清空重装防旧文件残留：`RenameFile({app}, {app}_old)` → 搬回 config.json + data → `DelTree(_old)`
  - Inno Pascal **没有 DirCopy**（编译报 Unknown identifier），用"改名+搬回"方案
  - config.json / data 用 `onlyifdoesntexist`，升级不覆盖用户配置
- **程序绝不能往安装目录写东西**（config/cert/log/模型）：Program Files 普通权限写不进 → 服务起不来且无日志。全部写 `%APPDATA%\MoVo PC\`（server.py `_migrate_old_data` 做旧目录迁移）
- **v1.26.1 安装向导品牌化**：`installer.iss` 必须存成 **UTF-8 with BOM**，否则 `[Messages]` 中文按 ANSI 读会乱码；`WizardImageFile` 164×314 / `WizardSmallImageFile` 55×55 用 24 位 BMP（PNG 在部分 6.x 版本不被接受）；加 `VersionInfo*` + `AppPublisher*` 让 UAC 与文件属性有正规产品信息。**不要**为了"不像病毒"改成静默安装或去掉进度条，观感靠品牌信息解决。
- 单语言安装可用 `[Messages]` 段覆盖 `compiler:Default.isl` 的键；键名必须是 isl 里真实存在的（写错编译直接报 unknown message），事先用正则从 `Default.isl` 取一遍键名核对。

## 四、get_local_ip 选 IP（多网卡/VPN 环境）

- "连 8.8.8.8 取出口 IP" 会被 VPN/P2P 虚拟网卡劫持（如 172.16.x.x），二维码 IP 错误
- 正确做法：枚举全部 IPv4 打分 —— 192.168 > 10.x > 172.16-31（多为 VPN）> 其他；排除 127./169.254；`x.x.x.1` 降权（虚拟网关）；默认路由出口 IP 加权；支持 config.json `"ip"` 手动覆盖

## 五、SSH 远程部署（.10 ↔ .13 两台机，仅 P2P 隧道互通）

- .13 = DESKTOP-RECSLPS（192.168.3.182），本机 .10 = DESKTOP-DFJFUU4（192.168.3.200）；**两台在不同网络**，传输只能走 172.16.219.x 隧道（237MB≈3min）
- 远程默认 shell 是 cmd；**Git Bash 会吞引号**：`copy "C:\Program Files (x86)\..."` 必失败 → 用 `cd /d "带空格路径" & 操作相对文件名` 绕过
- 沙箱禁止 bash 里调 powershell/cmd → 远程只能用纯 cmd 命令（dir/type/netstat/tasklist/wevtutil/schtasks/driverquery）
- 权限：SSH 会话是 **High 完整性**（可写 Program Files）；GUI 程序要在用户桌面显示 → `schtasks /create /it /rl HIGHEST` + `/run`
- 崩溃诊断：`wevtutil qe Application /c:N /rd:true /f:text` 看 APPCRASH 的 P4 模块名
- 检查命令输出被吞时，改 `cd /d dir & type 文件` 方式重试

## 六、VB-CABLE

- **没有打进安装包**（第三方驱动，授权原因），需单独安装
- 报 "Missing inf file / cannot work from a ZIP folder" = **只传了 Setup 单文件**；必须整包解压后从目录里运行
- 静默参数 `-i -h` 不可靠；用 schtasks 弹 GUI，手点 "Install Driver"
- 装完提示重启固化；设备名特征 `CABLE Input`（server.py `_find_cable_device` 靠它匹配）
- 两台机的 **Resilio Sync 都占 127.0.0.1:8888** → 曾分别用 .10=18888 / .13=18892；**v1.26.1 起本机恢复 18892**（手机端保存的就是 18892）。老配置由 `server.py` 的一次性迁移就地改回，带 `port_migrated_18892` 标记，用户之后手改端口不会被覆盖（托盘仍可改）

## 七、GitHub 发布

- 仓库无本地 git，走 contents API（对比 git blob sha 判断哪些文件变了）
- Release 附件上限 2GB；上传走 `uploads.github.com`，HTTP 201=成功
- Flutter 瘦身：`flutter build apk --release --split-per-abi` → arm64 版 84MB→39MB

## 八、部署流程速查

```bash
# PC 端重打包（D:\PCBuild）
python310 -m py_compile server.py app.py cert.py
mv "dist/MoVo PC" "dist/MoVo PC.oldN"          # 不能删只能挪
python310 -m PyInstaller "MoVo PC.spec" --noconfirm   # ~3min
ISCC installer.iss                              # ~3min
# .13 静默升级（SSH）
scp installer/new/MoVoPC-Setup-1.26.0.exe anturong@172.16.219.13:
ssh ... 'C:\Users\anturong\MoVoPC-Setup-1.26.0.exe /VERYSILENT /NORESTART /SUPPRESSMSGBOXES'
# 本地双击安装会显示完整中文向导 + 进度条；/VERYSILENT 仅用于远程无人值守升级
# 端口配置在 %APPDATA%\MoVo PC\config.json（cd /d 进去 type 重定向）
# 启动：schtasks /run /tn MoVoStart
```

## 九、手机端

- **完整可复现步骤见仓库根目录 [`BUILD_REPRODUCE.md`](../BUILD_REPRODUCE.md)**（工具链版本表、出包命令、验收基准、可复现边界）。
- 出包命令：`flutter build apk --release --target-platform android-arm64 --build-number=<2028+修订号>`。
  `pubspec.yaml` 里的 `+15` 会被 Flutter 当成 versionCode=15，**必须显式传 `--build-number`**，否则覆盖安装报降级。
- APK 里有 `arm64-v8a / armeabi-v7a / x86 / x86_64` 四个目录不算错：`--target-platform` 只管 Flutter 引擎与
  Dart AOT，ML Kit 条码的 `libbarhopper_v3.so` 由 AAR 自带四架构；`libflutter.so`/`libapp.so` 只有 arm64。
- release 包用的是 **debug 签名**（`android/app/build.gradle.kts` 的 `signingConfig = signingConfigs.getByName("debug")`），
  所以 APK 哈希每次不同、也不能上架；验收看版本号 + 大小区间 + `aapt badging`，不要对哈希。
- **`registerApp` 签名差异（compileSdk 36 的坑）**：SDK 36 的 stub 只暴露 API 33+ 的 5 参数签名
  （`registerApp(settings, null, null, Executor, callback)`），而 API 28–32 运行时只有旧 4 参数签名，
  直接调会 `NoSuchMethodError`。`BluetoothHidController.kt` 用反射兜底，升级 SDK 时不要删这段。
- 体积基准：53.9 MB（字体 27.9 MB + arm64 so 20.4 MB + 其余 ABI 的 barhopper 14.7 MB + dex 2.3 MB）。
  低于 50 MB 多半是字体没进包，高于 60 MB 多半是多打了 Flutter 引擎。
- 版本号三处同步：`pubspec.yaml`、`lib/version.dart`（version / shortVersion / display）、`android/.../build.gradle.kts` 无需改（读 flutter.versionCode/Name）。
- 手机↔PC 协议：from_pc / clipmon / mic on-off + 二进制 PCM 帧（44.1k int16）

## 十、安装向导品牌化（v1.26.1 踩坑）

- `installer.iss` 必须存成 **UTF-8 with BOM**，否则 ISCC 按 ANSI 读中文会乱码。
- 右上角 55×55 小图位**不能只删** `WizardSmallImageFile`（删了会露出 Inno 自带图标），要在 `[Code]` 里 `WizardForm.WizardSmallBitmapImage.Visible := False` 真留白。
- 左侧大图的文字别用 PIL 烧进位图：高 DPI 下位图被放大就发虚。改用 `TNewStaticText` 真文字控件（系统字体）。
- Inno Pascal Script 的 `TNewStaticText` **没有 `Transparent` 属性**（写了直接编译报 `Unknown identifier`），且默认带白底；必须设 `Color := $0018140F`（与大图底色一致）才无缝。`Font.Name / Font.Style / Font.Color / Font.Size` 都可用。
- 欢迎页 / 完成页各有独立大图容器：`WizardBitmapImage.Parent` = `FWelcomePage`，`WizardBitmapImage2.Parent` = `FFinishedPage`，尺寸都是 336×643。要建**两套**文字控件，按 `CurPageChanged` 用 `wpWelcome` / `wpFinished` 切 `Visible`。
- 定位一律用比例（`BW * 20 div 164`、`BH * 112 div 314`），别硬编码像素，否则高 DPI 偏移。
- `ButtonBrowse` 消息键对按钮无效，直接改控件：`DirBrowseButton.Caption`、`GroupBrowseButton.Caption`。开始菜单页的英文提示对应 `SelectStartMenuFolderBrowseLabel`，误触取消的英文框对应 `ExitSetupMessage`。
- C 位横幅定时器用官方 `Examples/CodeDll.iss` 的 `SetTimer` + 内置 `CreateCallback`，`DeinitializeSetup` 里必须 `KillTimer`。
- 内容区为横幅下移后，还要**单独**下移 `WelcomeLabel2.Top` / `FinishedLabel.Top`（它们不在 `InnerNotebook` 里），否则横幅压住正文第一行露半个字。
- 进度条完整保留：所有 `Disable*Page` 均为 `no`；`/SILENT` 只跳过启动主程序，向导进度条仍在。
