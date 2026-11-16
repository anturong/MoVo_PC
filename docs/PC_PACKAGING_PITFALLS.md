# MoVo PC 打包·安装·部署：踩坑全集（2026-11-16 定稿）

> 反复踩过的坑，一次性钉死。出 PC 包前**先读这份**，出完**必须走验证清单**。
> 配套可复用技能：`~/.workbuddy/skills/movo-pc-release/`（SKILL.md + build_pc.ps1 + verify_pc.ps1）。

## 一、七个坑（全部真实发生过）

| # | 现象 | 根因 | 正确做法 |
|---|---|---|---|
| 1 | exe 起来了但 `ModuleNotFoundError` / 桥接静默不可用 | PyInstaller 的 `hiddenimports` 是**显式清单**，新模块（如 `virtual_pad`/`vgamepad`）不加进去就不打包 | 新增 Python 模块必须同时加 `hiddenimports` + `collect_all('<pkg>')` 收二进制 DLL |
| 2 | ISCC 报 `Source file "dist\MoVo PC\config.json" does not exist` → aborted | dist 是全新构建，没有用户数据模板 | 打包前把 `pc/config.json` 和 `pc/data/cert.pem + key.pem` 复制进 `dist\MoVo PC\` |
| 3 | **`Failed to load Python DLL ...python310.dll`**，应用打不开 | 安装时 MoVo PC 进程还活着 → `_internal` 文件被锁 → 安装半截写入（exe 换了、DLL 没写全） | 安装前 `Stop-Process -Name "MoVo PC" -Force`，确认进程为 0 再装 |
| 4 | 用户开起来"还是旧版本" | ① Program Files 没升级（安装向导被取消/没走完）；② 跑的是 `dist` 里的新包但快捷方式指向 Program Files 的旧包 | 用 `/SILENT -Verb RunAs` 静默升级；装完验证 Program Files exe 时戳 |
| 5 | 新包打出来了但用户实际用的没变 | **打包 ≠ 部署**：只出 dist/安装包，没执行安装 | 收尾动作必须是"安装到 Program Files + 验证三件套"，dist 只是中间产物 |
| 6 | 构建卡死/exit 255 | 中文路径 + 宿主注入的 Tcl/Tk 变量 | 只在 `D:\PCBuild` 构建；`env -u TCL_LIBRARY -u TK_LIBRARY -u _PYI_APPLICATION_HOME_DIR -u TCL_ROOT` |
| 7 | 分不清装的是哪版 | 托盘/关于页不显示版本 | 已修：托盘菜单首行 `MoVo PC v<版本>` + 悬浮标题带版本（app.py，2026-11-16） |

## 二、标准流程（一步不能省）

```powershell
# 0. 关进程（锁文件 = 坑 3 的直接原因）
Stop-Process -Name "MoVo PC" -Force -ErrorAction SilentlyContinue

# 1. 同步源码到构建目录（spec 必须同步——坑 1）
cp pc/app.py pc/server.py pc/virtual_pad.py pc/version.txt "D:/PCBuild/"
cp "pc/MoVo PC.spec" "D:/PCBuild/"

# 2. 补齐 dist 模板（坑 2）
cp pc/config.json "D:/PCBuild/dist/MoVo PC/config.json"   # 目录已存在时

# 3. PyInstaller（约 5 分钟）
cd D:\PCBuild
env -u TCL_LIBRARY -u TK_LIBRARY -u _PYI_APPLICATION_HOME_DIR -u TCL_ROOT `
  "C:\Users\41456\AppData\Local\Programs\Python\Python310\python.exe" -m PyInstaller "MoVo PC.spec" --noconfirm

# 4. ISCC（约 3 分钟）→ D:\PCBuild\installer\MoVoPC-Setup-<版本>.exe
& "C:\Users\41456\AppData\Local\Programs\Inno Setup 6\ISCC.exe" "D:\PCBuild\installer.iss"

# 5. 静默升级安装（用户只点一次 UAC）
Start-Process "D:\PCBuild\installer\MoVoPC-Setup-1.27.1.exe" -ArgumentList "/SILENT" -Verb RunAs

# 6. 验证三件套（坑 4/5 的照妖镜）
(Get-Item "C:\Program Files (x86)\MoVo PC\MoVo PC.exe").LastWriteTime
Test-Path "C:\Program Files (x86)\MoVo PC\_internal\python310.dll"
(Get-Content "C:\Program Files (x86)\MoVo PC\version.txt" | Select-String Number)
```

## 三、升级安装语义（用户明确要求）

- **停旧实例 → 覆盖程序文件 → 原有数据原样保留**
- 数据位置：`%APPDATA%\MoVo PC`（config.json / logs / clipboard_history.json / ui_state.json / data）
- 安装器对用户数据用 `onlyifdoesntexist` 语义（installer.iss 已配），升级不动用户配置
- 装完从**桌面快捷方式**启动（路径不变，指向升级后的 Program Files 程序）

## 四、验收清单（全绿才算交付）

- [ ] Program Files exe 时戳 = 本次构建时间
- [ ] `_internal\python310.dll` 存在（半截安装的照妖镜）
- [ ] `version.txt` 版本号 = 本次升的版本
- [ ] 托盘菜单首行显示 `MoVo PC v<版本>`
- [ ] `%APPDATA%\MoVo PC\logs\server.log` 有「服务已启动」；手柄桥接批次还需「🎮 手柄桥接已就绪」
- [ ] 用户数据仍在（端口/配对/剪贴板历史）

## 五、ViGEmBus 版本坑（2026-11-16 实测，计划 1 收口时踩到）

| 现象 | 根因 | 正确做法 |
|---|---|---|
| 虚拟 X360 在设备管理器/PnP 显示 `OK / CM_PROB_NONE`，但 **joy.cpl 看不到、XInput 四槽全空、按键无响应** | **ViGEmBus 1.17.333（2020）在 Win10 19041+/Win11 上的已知缺陷**：设备节点能枚举，XUSB 协议不通，XInput 永远读不到 | 驱动装 **1.21.442+**（本机驱动仓库里正好有 oem8.inf）：`pnputil /add-driver C:/Windows/INF/oem8.inf /install`（管理员）→ **重启**才替换 ViGEmBus.sys |

- 判断"驱动是否真生效"：`(Get-Item C:/Windows/System32/drivers/ViGEmBus.sys).VersionInfo.FileVersion` 必须 ≥ 1.21.442
- XInput 验证脚本（不依赖 joy.cpl）：
  ```python
  import ctypes
  x = ctypes.windll.xinput1_4
  class PAD(ctypes.Structure):
      _fields_ = [('pk', ctypes.c_ulong), ('btn', ctypes.c_ushort), ('lt', ctypes.c_ubyte),
                  ('rt', ctypes.c_ubyte), ('lx', ctypes.c_short), ('ly', ctypes.c_short),
                  ('rx', ctypes.c_short), ('ry', ctypes.c_short)]
  st = PAD()
  for i in range(4):
      print(i, x.XInputGetState(i, ctypes.byref(st)))
  ```
  应用启动后应有新槽位出现（8BitDo 等物理手柄可能在 idx0）
- Win11 的「设备和打印机」面板不列虚拟 XInput 设备——看不到 ≠ 不存在，用 XInput API 或设备管理器判定
- 手机端"桥接"生效前提：**App 与 PC 的 WSS 已连接**（PC 日志「📱 手机已连接」）+ 设置页「手柄走 PC 桥接」开启；两者缺一，报文静默回落蓝牙（logcat `sendReport id=4` 成批出现 = 还在走蓝牙）
