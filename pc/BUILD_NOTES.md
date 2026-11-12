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
- Flutter 构建需 `JAVA_HOME=D:\jdk-17.0.20.1+1`；若报 `NoClassDefFoundError: build_xxx$_run_closure1`，是 `%USERPROFILE%\.gradle\caches\8.10.2\groovy-dsl` 脚本缓存损坏，把它 `mv` 成带时间戳的旧名（别删）让 Gradle 重建即可。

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
- 两台机的 **Resilio Sync 都占 127.0.0.1:8888** → 端口已改：.10=18888，.13=18892（托盘可改）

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
scp installer/new/MoVoPC-Setup-1.0.10.exe anturong@172.16.219.13:
ssh ... 'C:\Users\anturong\MoVoPC-Setup-1.0.10.exe /VERYSILENT /NORESTART /SUPPRESSMSGBOXES'
# 端口配置在 %APPDATA%\MoVo PC\config.json（cd /d 进去 type 重定向）
# 启动：schtasks /run /tn MoVoStart
```

## 九、手机端

- APK 路径 `D:\MoVoBuild\build\app\outputs\flutter-apk\app-arm64-v8a-release.apk`
- 版本号三处同步：`pubspec.yaml` + `lib/version.dart`（version/shortVersion）
- 手机↔PC 协议：from_pc / clipmon / mic on-off + 二进制 PCM 帧（44.1k int16）
