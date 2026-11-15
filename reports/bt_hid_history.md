# 蓝牙 HID 历史记录（截至 2026-11-14 17:00）

本文件是**跨设备的蓝牙/HID 联调台账**：谁和谁配对过、每台主机的 HID 行为、踩过的坑、改过什么。
新增机型时在这里追加一行，不要另开文件。

---

## 1. 测试手机（唯一信源）

| 项 | 值 |
|---|---|
| 机型 | OPPO Reno10 5G（PHW110，序列号 `486d21e4`） |
| 系统 | Android 14 |
| 蓝牙 MAC | `D4:BA:FA:A3:6A:92`（HID 设备侧 UniqueId 显示为字节反序 `92:6A:A3:FA:BA:D4`） |
| 我们的 App | `com.movo.input`，已装 v1.28.0 / versionCode 2029（旧包，配对弹层不可滚动） |
| 无线 adb | `192.168.3.220:5555`（会变，重连看 `dumpsys` ） |
| 冲突 App | `dev.arnv.bluke`（Bluke）、`com.android.superli.btremote` —— 都可能抢 HID 设备注册，测试前 `am force-stop` |

## 2. 手机已配对设备（13 台，2026-11-14 09:03 快照）

| # | 名称 | 地址 | 类型 | 备注 |
|---|---|---|---|---|
| 1 | 8BitDo Pro 2 | E4:17:D8:DF:70:64 | BR/EDR | 手柄 |
| 2 | BT4.0 Mouse | FE:B6:0F:15:05:13 | LE | 低功耗鼠标 |
| 3 | 8BitDo Pro 2 | E4:17:D8:39:72:12 | BR/EDR | 手柄（第二只） |
| 4 | 华为畅享 50z | 40:DC:A5:63:ED:ED | DUAL | 手机 |
| 5 | 小米家庭音响 | 10:48:B1:5F:CF:39 | BR/EDR | 主机 |
| 6 | DESKTOP-SSR2G7F | 00:1F:81:00:02:50 | BR/EDR | PC |
| 7 | **客厅的小米电视** | `10:48:B1:80:BA:DB` | BR/EDR | **主机①** |
| 8 | BETOP T6 | 0B:23:52:83:C8:7D | BR/EDR | 手柄 |
| 9 | IN 糖(80:55) | 38:D2:CA:DD:FD:B0 | BR/EDR | 未知 |
| 10 | **卧室的坚果投影** | `A0:9D:C1:E3:9B:99` | BR/EDR | **主机② 坚果 JMGO H70** |
| 11 | HUAWEI MatePad 11 | 64:61:40:DB:59:00 | BR/EDR | 平板 |
| 12 | 主卧的智慧屏 | C4:2B:44:04:72:66 | DUAL | 主机③（待测） |
| 13 | vivo Pad3 Pro | 98:2F:86:13:2E:F7 | DUAL | 平板 |

> `bondedDevices` 返回的是 `Set`，**App 里的列表顺序不固定**，不能靠位置索引；
> 旧包配对弹层用不可滚动 `Column`，13 个条目会溢出屏幕点不到（临时解法见第 5 节）。

## 3. 主机侧能力与实测结论

| 主机 | 系统 | HID 主机 | Tab | DPAD | Menu | Consumer | 光标 | root |
|---|---|---|---|---|---|---|---|---|
| 小米 MiTV2-49（192.168.3.106） | Android 4.3 / 内核 3.1.10 | ✅ | ✅ | ✅ | ✅ 拉系统工具条 | ✅ | ❌ 闭源飞鼠也无效 | ❌ |
| 华为 KANT-350C（192.168.3.61） | — | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ 有莹光/压感反馈 | ❌ |
| **坚果 JMGO H70（192.168.3.25）** | Android 5.1.1 / 3.14.29 | ✅ | ✅ | ✅ | **❌ 系统不消费** | ✅ | ✅ **实测出箭头光标** | ✅ |

三台的 `Generic.kl` 都命中同一套映射（`key 15 TAB` / `key 28 DPAD_CENTER` / Consumer `0x224→KEY_BACK`），
**`kNavSchemes` 一套通吃，不需要按机型建键码表**。

### 3.1 但有几个 keycode 语义不同（2026-11-14 晚补测，详见 `reports/keyboard_matrix_2026-11-14.md`）

| Linux KEY | ① 小米 4.3 | ② 华为 10 | ③ 坚果 5.1.1 | ④ 手机 14 | 影响 |
|---|---|---|---|---|---|
| `28` 回车 | `ENTER` | `ENTER` | **`DPAD_CENTER`** | `ENTER` | 坚果上 Enter 天然是"确认" |
| `102` 键盘 Home | **`HOME`** | `MOVE_HOME` | `MOVE_HOME` | `MOVE_HOME` | 键盘 `0x4A` 只有 4.3 老机真回桌面 |
| `127` 菜单(0x65) | `MENU` | — | `MENU` | `MENU` | 坚果系统不消费 MENU（82/176/256/187/84 全 0 像素） |
| `70` ScrollLock | — | — | **`MIC_KEY`** | `SCROLL_LOCK` | 坚果把 Scroll 改成了麦克风键，另两处是死键 |
| `217` Search | — | — | `SEARCH` | `SEARCH` | 映射在，但宿主 App 不处理（小电电视实测不回焦点） |

补充结论：`PrtSc`(SYSRQ) / `Pause`(BREAK) / `PgUp` / `PgDn` / `End`(MOVE_END) / 亮度±
在电视/投影上**都是死键**（有 keycode 无行为）；`Scroll Lock` 只在坚果上被改成 `MIC_KEY`；
"回桌面"必须走 Consumer `0x0223`。

## 4. 时间线（11-13 → 11-14）

| 时间 | 事件 |
|---|---|
| 11-13 | 小米电视配对成功，HID 通道建立；发现触控板无光标 |
| 11-14 07:4x | 小米端到端实测：Tab 跨区跳焦成立、Menu 拉系统工具条、光标三层证据判定不可行 |
| 11-14 08:1x | 逆向小米遥控服务（uinput 伪造设备）+ 小米 BT Remote App（描述符无鼠标源，同样失效） |
| 11-14 08:19 | 坚果 H70 接入，root 直通，静态探针 `reports/projector_JMGO_H70.md` |
| 11-14 08:36–08:54 | 坚果 13 个分区全量备份 `backup/JMGO_H70_1.0.71/`（1.88GB→569MB） |
| 11-14 09:03 | 坚果 HID 联调开始：设置里"连接"按钮无效 → 改 App 主动连接 → 通道打通 |
| 11-14 09:07 | **发现按键全部错乱**（Tab → `REL_Y +43`） |
| 11-14 09:12 | 定位到 `bt_config.xml` 里 2023 年缓存的 `HidDescriptor`（111B，鼠标集合在前） |
| 11-14 09:20 | 清掉缓存 → 描述符变回 90B → Tab/Down/Back 全部正确 |
| 11-14 09:26 | 用老描述符复现 → **投影渲染出真鼠标箭头光标**（548,382 处） |
| 11-14 09:30 | 恢复干净配置，手机显示参数复原，连接保持正常 |
| 11-14 09:20–09:35 | 全键实测：Tab / ↑↓←→ / 确认 / 返回 / 主页 全部命中；Menu 在系统层注入 `82/176/256/187/84` 均无反应 |
| 11-14 17:00 | 坚果 `Generic.kl` 补采：`key 127 MENU` / `key 107 MOVE_END` / **`key 70 MIC_KEY`（厂商改键）**；`SEARCH`/`VOICE_ASSIST` 注入后前台不变，`volume_music` 不随音量键变化 → 汇总进 `reports/keyboard_matrix_2026-11-14.md` |

## 4.1 键语义实测汇总（坚果 H70，实测报文）

| 按键 | MSC_SCAN | 内核 KEY | |
|---|---|---|---|
| Tab | `0007002b` | KEY_TAB | ✅ |
| ↑ ↓ ← → | `00070052 / 51 / 50 / 4f` | KEY_UP/DOWN/LEFT/RIGHT | ✅ |
| 确认（触控板） | `00070028` | KEY_ENTER | ✅ |
| 返回 | `000c0224` | KEY_BACK | ✅ |
| 主页 | `000c0223` | KEY_HOMEPAGE | ✅ |
| Menu | — | 系统不消费 | ❌ 该机隐藏 |

> 注意：v1.28.0 的「确认」和底部箭头实际走**键盘**报文（0x28 / 0x52–0x4F），
> 不是 `kNavRemote` 里的 Consumer 0x0041–0x0045；Consumer 通道只被返回/主页用到。
> 详见 `reports/projector_JMGO_H70.md` 9.6。

## 4.2 闭源 App（superli）能力对照 —— 同一通道，各缺一半

`com.android.superli.btremote` v1.1.0，dex 里只有 `BluetoothHidDevice` + `registerApp`，
无 socket / uinput / GATT → **与我们同一条技术路线**。差别全在描述符：

- 它：`Report 1 = Mouse(4B: buttons+dx+dy+wheel)`、`Report 2 = Keyboard(8B)`，**无 Consumer**
- 我们 v1.28.0：`Report 1 = Keyboard`、`Report 2 = Consumer(16bit)`，无 Mouse
- 我们新代码：再加 `Report 3 = Mouse`

实测（坚果，111B 描符下）：

| 能力 | 它 | 我们 |
|---|---|---|
| 光标 | ✅ 主机建 `mouse0` | ❌（v1.28.0）/ ✅（新代码） |
| 触控 | `REL_X/Y` 固定 7–12px，50–90Hz | 阈值发方向键 / 压感调速 |
| 左右中键 | `BTN_LEFT/RIGHT/MIDDLE` | 左键+长按拖拽 |
| 滚轮 | `REL_WHEEL`（按下先送中键） | 双指滚轮 |
| 方向/OK | Kbd 0x52–4F / 0x28 | 同 |
| 返回 | ❌ 发成 `0x28` Enter | ✅ Consumer 0x0224 → KEY_BACK |
| 主页 | ❌ 无 | ✅ Consumer 0x0223 |
| 音量/静音/信源/菜单 | ❌ 全部哑键（无 Consumer 集合） | ✅ 小米类有效 |

**结论：它赢在鼠标集合，我们赢在 Consumer 集合；三集合齐上才是正解。**
另注：2023-09-16 那份 111B 缓存逐字节等于它的描述符，此前所有"按 Tab 变位移/滑动冒字母"
都源于此（`Report 1` 被两边分别当鼠标/键盘）。详见 `reports/bt_rc_app_compare.md`。

## 5. 踩过的坑（按影响排序）

### 5.1 主机永久缓存 HID 描述符（影响最大）

详见 `reports/projector_JMGO_H70.md` 第 9 节。要点：

- 位置：`/data/misc/bluedroid/bt_config.xml` → 设备块内 `HidDescriptor` / `HidAttrMask` / `Hid*` 共 10 行。
- 行为：**配对时写一次，之后永不更新**；重启蓝牙 / 重启机器都还在。
- 后果：换 App、改描述符、加 Mouse 集合全部不生效，报文按旧描述符解析 → 键乱码、无光标。
- 现场处置：删这 10 行 + `kill -9 com.android.bluetooth` 让栈重载（不用解绑，link key 保留）。
- 用户侧处置：**主机端「忘记此设备」再重新配对**（等价效果，不需要 root）。

**2026-11-14 18:38 复现与再处置（v1.29 装完后再次踩到）**

清过缓存后重装 App 又复发，因为每次手机侧重新 `registerApp` + 投影发起连接时，
投影都会把当时的宿主解析结果再写回 `bt_config.xml`。这次抓到的原始字段：

```xml
<N13 Tag="HidAttrMask" Type="int">23</N13>
<N14 Tag="HidSubClass" Type="int">192</N14>          <!-- 0xC0 = Combo -->
<N15 Tag="HidAppId" Type="int">2</N15>
...
<N22 Tag="HidDescriptor" Type="binary">05010902a1010901a1008501...c0</N22>  <!-- 111B，鼠标集合在前 -->
```

- 与此同时手机侧日志是 `sdp name=MoVo Keyboard subclass=0x40 desc=65B ... registerApp accepted=true`，
  两边完全对不上 —— 说明**投影根本不读我们 SDP 里的描述符，只认自己缓存的那份**。
- 复现链（可重复）：手机上点按键 → `sendReport id=1 len=8 00 00 16 ...`（S = 0x16）
  → 投影 `getevent` 得到 `EV_REL REL_Y 00000016`，值等于键码，一一对应。
- 处置命令（投影 `adb root` 后）：

```bash
adb -s <pj> pull /data/misc/bluedroid/bt_config.xml   # 先备份
# 删掉设备块里 Tag="Hid*" 的 10 行（HidAttrMask / HidSubClass / HidAppId /
# HidVendorId / HidProductId / HidVersion / HidCountryCode /
# HidSSRMaxLatency / HidSSRMinTimeout / HidDescriptor）
adb -s <pj> push bt_config.xml.clean /data/local/tmp/bt_new.xml
adb -s <pj> shell "cp /data/local/tmp/bt_new.xml /data/misc/bluedroid/bt_config.xml \
  && chown bluetooth:net_bt_stack /data/misc/bluedroid/bt_config.xml \
  && chmod 660 /data/misc/bluedroid/bt_config.xml"
adb -s <pj> shell "kill -9 \$(ps | grep com.android.bluetooth | grep -v grep | awk '{print \$2}')"
```

  进程被框架拉起后重连，`/sys/class/hidraw/hidraw0/device/report_descriptor` 从 **111B 变回 65B**
  （= 我们注册的那份纯键盘），`HidSubClass` 也不再写回 0xC0。

- 备份：`backup/jmgo_btcfg2/bt_config.xml.orig`（原始 79014B）/ `.clean`（清理版 80228B）。
- App 侧兜底：新增 `legacyHost` 兼容开关（顶栏 `Std`/`Compat`），把键盘报文改写成
  `id=2` 的 2 字节 `[修饰键, 键码]`，实测投影收到 `KEY_S` / `KEY_RIGHT`。
  这条路不需要 root，适合用户手上没有 adb 的机器；代价是 Consumer 键失效。

### 5.2 厂商设置里的"连接"按钮不可信

坚果 `com.jmgo.setting.x` 点已配对设备的"连接"→ `CachedBluetoothDevice: Preferred profiles = 0` → 弹窗销毁，
**不发任何 HID 请求**。必须由手机侧 `BluetoothHidDevice.connect()` 发起。

### 5.3 无线 adb 每次工具调用会回收 daemon

所有 adb 操作必须**在同一次调用内 `adb connect` + 操作**，否则报 `device not found`。

### 5.4 旧包配对弹层不可滚动

v1.28.0 的 `_showPairing()` 是普通 `Column`，13 台设备溢出屏外点不到。
临时解法：`wm size 2560x1600` + `wm density 120` + `user_rotation 1`，13 行全部可见（行距 48px，
坚果在第 10 行，点击坐标约 `(1150, 1344)`）；测完 `wm size reset; wm density reset` 复原。
根治：源码已改为 `ListView` + 72% 限高，等能打包时更新。

### 5.5 安卓 5.1 shell 的坑

- `svc bluetooth` 不存在（只有 power/data/wifi/usb）；
- `dd` 不认 `bs=1M`，只认字节数；
- `restorecon` 不存在（但这台 `getenforce` = Disabled，无所谓）。

### 5.6 描述符缓存：改完必须让协议栈「冷启动」（2026-11-14 补测）
之前把 `bt_config.xml` 的 `HidDescriptor` 从 111B 改成 65B 就生效了，于是误以为「改文件 + 重连」就行。
把三集合描述符（144B）照同样套路写进去后，重连仍被枚举成 65B，且文件在重启栈的瞬间被写回旧值。
原因：**栈活着的时候改文件没用，退出/启动时会用内存里的副本覆盖它**。可靠顺序只有两种：

```bash
# 方式 A（推荐）：停栈 → 改文件 → 启栈 → 重启整机最省事
adb shell pm disable com.android.bluetooth     # 进程真的退出，不再覆盖
adb push bt_config.144.xml /data/misc/bluedroid/bt_config.xml
adb shell "chown bluetooth:net_bt_stack /data/misc/bluedroid/bt_config.xml; chmod 660 /data/misc/bluedroid/bt_config.xml"
adb shell pm enable com.android.bluetooth
adb shell reboot                               # 开机后蓝牙自启，读到的就是 144B

# 方式 B：`kill -9 <pid>` 之后立刻改、立刻重启，赌它没来得及 flush（不可靠，踩过一次）
```

开机后判定标准（缺一不可）：
1. `hidraw0/device/report_descriptor` = **144** 字节；
2. `/proc/bus/input/devices` 里该手机条目 `Handlers=` 含 **`mouse0`**，且有 `REL=143`；
3. 手机 `logcat -s MoVoHid` 里 `sendReport id=2 / id=3` 不再被宿主丢弃。

2026-11-14 19:33 实测（坚果 H70，三集合 144B）：
- 键盘：投影搜索框真实打出 `1sxqwhwer`；
- 桌面键（Consumer 0x0223）→ 回到首页；
- 触控板「指针」模式：`getevent` 收到连续 `EV_REL REL_X/REL_Y`，左键点击能打开卡片详情页。

## 6. 本次改动过的外部状态（可回滚）

| 对象 | 改动 | 备份 / 复原方式 |
|---|---|---|
| 坚果 `bt_config.xml` | ① 删 10 行 `Hid*`（第一轮）② 写入 144B 三集合描述符（最终态） | 原始备份 `backup/jmgo_btcfg2/bt_config.xml.orig`（79014B）；中间态 `.clean`；144B 版 `bt_config.144.xml`、`bt_config.live144.xml` |
| 坚果蓝牙服务 | 多次 `kill -9` / `pm disable` + `pm enable` + `reboot` | 收工复核：`pm list packages -e | grep bluetooth` 有包、`pidof` 有进程、`bluetooth_on=1` |
| 坚果临时文件 | `/data/local/tmp/ev*.txt`、`bt_*.xml` 取证副本、`logo.img`（32MB 分区 dd 副本）、`/sdcard/*.png`+`*.xml` | 2026-11-14 20:20 已全部删除（临时目录只剩 `adbhelper_server.apk`/`scrcpy_server.apk`/`icons`） |
| 手机显示 | `wm size 2560x1600 / 2412x1500`、`wm density 240/160/120`、`user_rotation 0/1`、`accelerometer_rotation 0` | 已 `wm size reset; wm density reset`，旋转改回 `1`/`0` |
| 手机息屏与常亮 | `screen_off_timeout 2147483647`、`stay_on_while_plugged_in 7` | 已复原：`screen_off_timeout=1800000`（30 分钟，首次改动前读到的原值）、`stay_on_while_plugged_in=15`（原值） |
| 手机调试文件 | `/sdcard/*.xml` uiautomator dump **157 个**（11-09~11-14 累积）、`/data/local/tmp/*.png|*.xml` **33 个** | 2026-11-14 20:20 已清空（删除前逐类校验过内容均为 `<hierarchy>` dump / 调试截图） |
| 布局边界 / 动画缩放 | 只**读过**未改：`debug.layout=false`、三个动画缩放 `0/0/0`（会话首次读取即为 0，非本次调试所致） | 无需复原；如需恢复动画：`settings put global window_animation_scale 1`（另两个同名替换） |
| 手机无线调试 | 调试期间开启（`adb_wifi_enabled=1`），收工置 `0` | 已关闭：`settings put global adb_wifi_enabled 0`，手机随即从 `adb devices` 消失（需 USB 线才能再接回） |
| 坚果网络 adb | `service.adb.tcp.port=5555` 仅本次开机有效（`persist.adb.tcp.port` 为空） | 非持久化，重启投影即消失；未主动关（关了就无法再远程取证） |
| 手机安装包 | 旧 `com.movo.input` v1.28.0（签名 `ff8fe87a`）与 `.dev` 调试包（`8eaa4310`）签名冲突 | 两者均已卸载，重装正式版 `com.movo.input` v1.29.0（versionCode 2035）；旧包本地记录随之清空 |
| 坚果分区 | 无（只读 dd） | — |

## 7. 待办

> 以下是 11-14 取证当时的待办；**当前有效的后续计划见
> [`docs/ROADMAP.md`](../docs/ROADMAP.md)**「下一步（N1–N5）」与「待补测（真机，统一清单）」。

- [x] 坚果上测 Menu 键 → **结论：系统不消费 MENU（82/176/256/187/84 全无反应），该机隐藏此键**
- [x] 通用性范围定稿 → **不在范围**：宿主不接受第三方蓝牙 HID 的机型、要求真指针光标的机型；
  **在范围**：配对后 `dumpsys input` 能枚举出手机输入设备的一切主机（详见 `BT_KEYBOARD_NOTES.md` §适用范围）
- [x] 入户自检定稿 → **高级备用功能，默认关闭**，入口只放「设置 > 调试」，不做首次配对强引导
- [x] 主卧的智慧屏（C4:2B:44:04:72:66）→ **就是华为 KANT-350C**，已补测（`reports/huawei_KANT-350C.md`），三台主机凑齐
- [x] 坚果上验 Report 3 真指针 → **2026-11-14 通过**：144B 三集合描述符 + 指针模式，REL_X/REL_Y 与左键均生效（见 §5.6）
- [ ] 把"描述符缓存"写进 App 的配对引导文案（现有提示正确，但缺原因解释）；并把描述符版本编进设备名
- [ ] 按键位能力分支：`menu` 仅对小米类机型显示；坚果用长按确认代替
- [ ] 坚果 X3 救砖：等用户提供机身标签批次与通电表现，走 U 盘强刷路线

