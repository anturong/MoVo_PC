# 取证坑清单（按出错阶段排列）

## A. 连不上 / 读不到

| 现象 | 根因 | 处理 |
|---|---|---|
| `adb: command not found` | Windows/Git Bash 下 adb 常不在 PATH | 写全路径：`/d/Android/Sdk/platform-tools/adb.exe` |
| `am start --es route /bt` 路由不生效、停在首页 | Git Bash 把独立参数 `/bt` 转成 `C:/Users/.../PortableGit/bt` | 整条命令加引号，或 `MSYS_NO_PATHCONV=1` |
| `uiautomator dump /sdcard/win.xml` 报路径错 | 同上，`/sdcard/...` 被改写 | `MSYS_NO_PATHCONV=1`；Flutter 页面语义不暴露给 uiautomator，改用 `screencap -p` 加屏幕方向判断 |
| `pm grant` 报 `SecurityException: ... GRANT_RUNTIME_PERMISSIONS` | ColorOS 等系统禁止 shell 授权 | 装包时用 `adb install -r -g <apk>`，一次授予全部运行时权限 |
| `INSTALL_FAILED_VERSION_DOWNGRADE` | 安装包 `versionCode` 小于机器上已装版本 | 用 `--build-number=<递增>` 出包，不改 `pubspec.yaml` |
| `adbd cannot run as root` | `ro.build.type=user` | 放弃 root 路线；只读手段足够反推（见下） |
| 读 `/vendor/usr/keylayout/*.kl`、`/sys/bus/hid/devices/*/report_descriptor` 报权限错 | SELinux（logcat 出现 `avc: denied`） | 不影响结论：`getevent -i` 的 keycode 位图 + `Generic.kl` + 内核映射足以反推 |
| 两次 adb 调用之间 daemon 被回收、连接断开 | 网络 adb 空闲回收 | 脚本内每次调用前重新 `connect`；`tv_hid_probe.py` 已内置 |

## B. 描述符缓存（最常见，且最容易误判成「码写错了」）

宿主会**永久缓存**配对时的 HID 描述符。手机端加了新集合（鼠标 / 手柄）之后，旧缓存仍然生效，
表现为「新功能完全没反应，但旧功能正常」。

| 缓存大小 | 对应集合 | 时代 |
|---|---|---|
| 111 B | 早期双集合 | 最早原型 |
| 65 B | 仅键盘 | 单集合版 |
| 90 B | 键盘 + Consumer | 「先只注册两集合」版 |
| 144 B | 键盘 + Consumer + 鼠标 | 三集合版 |
| **229 B** | 键盘 + Consumer + 鼠标 + 手柄 | 当前四集合版 |

判断：宿主侧 `report_descriptor` 字节数与代码声明不一致，就是缓存旧值。
修法（缺一不可）：

1. **两端都删配对**：只在手机侧删没用，宿主侧也要删，否则密钥不匹配永远连不上
2. 重新配对，并在配对时**手机停在键盘页前台**（显示「已注册，等待主机连接」）
3. 仍不回连时，宿主蓝牙关闭再开启（`svc bluetooth disable` / `enable`），原装遥控器会先回连，手机随后跟上

正向补充：缓存**为空**时重连会自动重走 SDP，所以「删干净」比「打补丁」可靠。

Windows 作宿主时另有一条：配对成功后必须在系统里**手动启用 HID 服务**，否则设备管理器里只有
一个无驱动节点，`bt_hid_probe.py scan` 也读不到。

## C. 假阴性：看起来通了，其实是半通

| 误判 | 为什么错 | 正确判据 |
|---|---|---|
| `getevent` 有 `EV_KEY` 输出 → 这个键可用 | 只有内核事件、宿主 UI 无变化的叫**半通**（没人消费） | 前后帧 `screencap` 像素差 > 0 |
| 原装遥控器没有某个 `KEY_*` → 手机也发不出来 | 位图只代表「这台遥控器声明了什么」，不代表系统能力 | 以实发报文 + UI 变化为准 |
| 键盘 `0x28` 是 ENTER，所以电视上等于「确认」 | 华为 / 小米上确实只出 ENTER；坚果厂商把 `key 28` 改成 `DPAD_CENTER` | 按机看 `Generic.kl`，不要跨机型推 |
| Windows 上 `GetAsyncKeyState` / 消息 `#32768` 没反应 → 键没发出 | 提权窗口、UIPI、焦点窗口不同都会让读取方收不到 | 以 HID 报文日志（`bt_hid_probe.py watch`）为准 |
| 截图差为 0 但界面其实变了 | 截图与按键时序错开、或动画中间态 | 按键后等界面稳定（≥300 ms）再截；重复三次 |

## D. 时序与采样

- `getevent -lt /dev/input/eventN` 的 N 必须从 `dumpsys input` 里按设备名拿，**不能按顺序猜**；
  插拔设备会换号
- `logcat` 是环形缓冲，长时间操作后早期日志会被冲掉；抓之前先 `logcat -c`，边操作边落盘
- 探针 `watch` 的时长要覆盖完整按下 / 抬起周期，太短会只抓到一半

## E. 手机侧：确认「我们到底发了什么」

真出问题时，需要同时拿到发送侧证据，否则无法区分「没发」和「发了没人认」：

| 手段 | 拿到什么 |
|---|---|
| App 内调试日志（设置页 → 查看调试日志） | 每次 `sendReport` 的 Report ID 与报文十六进制 |
| `adb logcat` 过滤应用日志 | 同上，带时间戳，可与 `getevent -lt` 对齐 |
| Windows 宿主 + `tools/bt_hid_probe.py watch` | 主机侧 Raw Input 收到的原始字节，不受焦点窗口影响 |

三层证据对齐后，结论才能写成「某 Report ID 的某 usage 在某宿主上是有效 / 半通 / 无效」。

## F. 现场恢复三招（宿主不回连时按顺序试）

1. 宿主蓝牙关闭再开启（`svc bluetooth disable` → `enable`）
2. 两端删除配对重新配对（手机删完，宿主也要删）
3. 配对时手机停在键盘页前台，等宿主侧状态从 `0` 变 `2`

三招都失败时，先确认没有别的 HID App 占着系统 HID 单例（Android 上 `BluetoothHidDevice` 是单例）。
