# MoVo PC v1.0.9 排障实录

> 记录时间：2026-10-30 晚。两台 Windows 机器、真实用户环境下的完整故障定位过程。
> 打包/构建相关的坑见同目录 [BUILD_NOTES.md](BUILD_NOTES.md)。

## 0. 背景与拓扑

| 机器 | 主机名 | 局域网 IP | 说明 |
|---|---|---|---|
| 本机 | DESKTOP-DFJFUU4 | 192.168.3.200 | 与另一台**不同网络**，仅 P2P 隧道（172.16.219.10）互通 |
| 目标 | DESKTOP-RECSLPS | 192.168.3.182 | 装在 `C:\Program Files (x86)\MoVo PC\`，故障机 |

两台均由 Resilio Sync 占用 `127.0.0.1:8888`，因此 MoVo 端口分别定为 18888 / 18892。

手机与 PC 之间的协议：WebSocket（`from_pc` 文字 / `clipmon` 剪贴板监听 / `mic on|off` +
二进制 PCM 帧 44.1kHz int16）。

---

## 1. 托盘显示「服务未启动」

**症状**：安装完成后托盘图标灰化，菜单显示服务未启动，但进程明明在跑。
程序目录里有 `config.json`（21 字节）、`data/`、`logs/` 三个东西，但 `server.log` 是空的。

**排查路径**：

1. `netstat -ano | findstr 8888` → 端口被别的进程占（Resilio Sync，PID 不是 MoVo 的）
2. 但改端口到 18892 后**依然**起不来 → 排除端口冲突
3. 读日志：日志文件存在但 0 字节 → 说明连日志都没写出来
4. 关键推理：程序启动第一步是**生成自签证书**（`cert.py`），证书目录 = 安装目录

**根因**：程序把 `config.json` / `data/cert.pem` / `logs/` 全部写在 `sys.executable`
所在目录。装在 `C:\Program Files (x86)\` 时，普通权限进程写不进去 →
`cert.create()` 抛异常 → **服务在绑定端口之前就崩了**，而日志文件本身也写不进去，
所以现场一片空白。装在 D 盘的机器不受影响，所以这个问题只在 .13 上暴露。

**修复**（3 个文件）：
- `server.py`：`CONFIG_FILE` / `DATA_DIR` / `LOG_DIR` 全部指向 `%APPDATA%\MoVo PC\`
- `cert.py`：`CERT_DIR` 同样指向 `%APPDATA%\MoVo PC\data`
- `app.py`：`LOG_FILE` 同上
- 新增 `_migrate_old_data()`：首次启动时把安装目录里的旧 `config.json` 与 `data/`
  复制到 APPDATA，老用户升级不丢端口与配对证书

**原则**：安装目录只放只读程序文件，**一切可变数据写用户目录**。

---

## 2. 二维码里是 172.16.219.x，手机连不上

**症状**：托盘二维码显示 `wss://172.16.219.13:xxxx`，手机（192.168.3.x）当然连不上。

**根因**：`get_local_ip()` 用「UDP connect 8.8.8.8 取出口地址」的经典写法。
机器装了 P2P 组网/VPN 后，虚拟网卡抢了默认路由，出口 IP 变成隧道地址。

**修复**：枚举全部 IPv4 候选并打分，取最优：

```python
def score(ip):
    if ip.startswith("127.") or ip.startswith("169.254."): return 99
    if ip.startswith("192.168."): return 0          # 家用/办公路由器最常见
    if ip.startswith("10."):      return 1
    parts = ip.split(".")
    if parts[0] == "172" and 16 <= int(parts[1]) <= 31: return 2   # VPN / 虚拟网卡
    return 3
```

叠加两条修正：
- `x.x.x.1`（典型虚拟网卡网关，如 `192.168.232.1`）降权
- 默认路由出口 IP 加权（真实物理网卡更可能是它）

另外支持 `config.json` 里 `"ip": "192.168.3.200"` 手动覆盖，兜底。

**验证**：改动前后各跑一次 `get_local_ip()`，从 `172.16.219.13` → `192.168.232.1`
→ 最终正确选中 `192.168.3.200`。注意只加 192.168 优先还不够，**网关地址降权**是必需的。

---

## 3. 手机连上后程序闪退（最硬的一个）

**症状**：手机扫码连接成功、文字转发正常，一旦开「工作模式」（麦克风），
1~2 秒后整个程序消失，**连 Python 异常都抓不到**。

**排查路径**：

1. 程序日志：最后一条是「🎙 输出→xxx (48kHz)」，之后空白 → 死在这个调用之后
2. 换 `wevtutil qe Application /c:6 /rd:true /f:text` 看 Windows 事件日志，
   抓到两次 APPCRASH：
   ```
   21:10:47  MoVo PC.exe
   21:30:21  MoVo PC.exe
   Faulting module: libportaudio64bit.dll
   Exception code : 0xc0000005 (access violation)
   ```
3. 结论：**PortAudio 原生层访问冲突**，Python 的 try/except 完全拦不住，进程直接死

**根因**：.13 上没装 VB-CABLE，代码走「回退到本机默认输出设备」分支，
而默认设备是显示器 HDMI 音频端点，PortAudio 在该端点上开流/写入时崩。
（.10 装了 CABLE，所以从没暴露。）

**修复（三层防护）**：

1. **音频输出隔离到子进程**（`multiprocessing` spawn，`server.py::_audio_worker`）：
   子进程只负责 `OutputStream.write()`，PortAudio 崩就只死子进程；
   主程序泵线程每轮检查 `child.is_alive()`，死了自动重启子进程，WebSocket 连接不断
2. **去掉高危参数**：不再传 `latency="low"`，改用设备默认延迟
3. **打开前记录设备清单**：把 `sd.query_devices()` 里所有输出设备写日志，
   下次崩了能立刻知道崩在哪个设备上
4. 入口加 `multiprocessing.freeze_support()`（冻结环境**必须**，否则子进程无限自我复制）

**验证**：加固版在 .13 上跑通麦克风推流，进程存活；崩溃场景下主程序不再退出。

---

## 4. AI 降噪在 .13 上一直不生效

**症状**：日志里降噪初始化失败，但没写具体原因。

**根因**：`df`（DeepFilterNet）库会在**模型目录**里创建 `enhance.log`。
模型被 PyInstaller 打进 `sys._MEIPASS/models/...`（只读），装在 Program Files
的机器上写日志被拒 → 初始化异常 → 静默降级为不降噪。
（而且降噪失败的异常被捕获后只记了一句笼统的话，看不出根因。）

**修复**：`_init_denoiser()` 里先探测模型目录可写性，不可写就把整个模型目录
`copytree` 到 `%APPDATA%\MoVo PC\models\DeepFilterNet3`，之后从那里加载。
候选路径顺序：APPDATA 副本 → `_MEIPASS` → 安装目录 → `~/.cache/DeepFilterNet`。

---

## 5. VB-CABLE 安装报错

**报错原文**：
```
VBCABLE Installation Error
Missing 'inf' file or Driver package corrupted...
REM: Installation cannot work from a ZIP folder
```

**根因**：只把 `VBCABLE_Setup_x64.exe` 单个文件 scp 过去执行。
驱动包里的 `.inf` / `.sys` / `.cat` 都没跟着，安装器自然找不到。

**修复**：整个解压目录一起传（`scp -r`），再从那个目录里运行 Setup。

**另一个坑**：静默参数 `-i -h` 并不可靠，需要用计划任务把 GUI 弹到用户桌面手点：

```cmd
schtasks /create /tn VBCable /tr C:\Users\<user>\VBCABLE\VBCABLE_Setup_x64.exe ^
  /sc once /st 23:59 /it /rl HIGHEST /f
schtasks /run /tn VBCable
```

`/it` = 交互式（能显示在桌面），`/rl HIGHEST` = 提权（驱动安装需要）。

---

## 6. 远程改 config.json 老是失败

现象：`type a > b`、`copy "带空格路径"` 在 SSH 会话里全部静默失败。

**根因**：Git Bash → ssh → 远程 cmd 三层引号转义，带空格的 Windows 路径必然被吞。

**可用方案**（按可靠性排序）：

1. **8.3 短路径 + scp**（最稳）：
   ```bash
   ssh host 'cd /d "C:\Users\u\AppData\Roaming\MoVo PC" & for %I in (.) do echo %~sI'
   # 输出 C:\Users\u\AppData\Roaming\MOVOPC~1
   scp config.json host:AppData/Roaming/MOVOPC~1/config.json
   ```
2. `cd /d "带空格目录" & type 源文件 > 目标文件名`（先 cd 再用相对名）
3. 避免一切 `copy "..." "..."` 形式

---

## 7. 安装器升级时弹「请先关闭 MoVo PC」

**根因**：`installer.iss` 用了 `AppMutex=MoVoPC-Mutex`，Inno 的默认行为是
弹窗提示用户手动关，而脚本里的 `taskkill` 排在弹窗之后，永远轮不到。

**修复**：去掉 `AppMutex`，在 `PrepareToInstall` 里先静默
`taskkill /IM "MoVo PC.exe" /F`，再把安装目录整体 `RenameFile` 成 `_old`，
搬回 `config.json` + `data`，`DelTree` 掉其余旧文件（历史遗留一并清理），最后搬回。
Inno Pascal **没有 DirCopy 函数**，所以用「改名 + 搬回」而不是复制整个目录。

---

## 8. 诊断命令速查（远程 cmd 可用）

```cmd
tasklist | findstr /i movo                       :: 进程是否活着
netstat -ano | findstr LISTENING | findstr 18892 :: 服务是否真在听
wevtutil qe Application /c:6 /rd:true /f:text    :: 找 APPCRASH 的 Faulting module
driverquery | findstr /i vbaudio                 :: CABLE 驱动装了没
wmic path Win32_SoundDevice get Name /format:list :: 声卡列表
cd /d "%APPDATA%\MoVo PC\logs" & type server.log :: 应用日志
```

判读要点：
- 日志**为空但文件存在** → 权限问题（写不进去）
- 日志停在「打开输出流」之后 + 事件日志有 `libportaudio64bit.dll` → 音频端点崩
- 端口不监听但进程在 → 绑定失败（端口冲突或证书生成失败）

---

## 9. 遗留

- 安装包体积 684MB 主要来自 torch（DF3 推理依赖）。官方 DF3 有 ONNX 版本，
  换成 onnxruntime 预计可压到 ~90MB，尚未动手
- USB 直连模式（`adb reverse`）延迟更低，二期
- PC 端 AEC（播放参考信号回声消除）未做，目前靠「本机监听默认关 + CABLE 路由」规避回音
