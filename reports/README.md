# 报告索引 · 蓝牙 HID 跨机型取证（2026-11-13 ~ 11-14）

本目录是「手机当电视/投影蓝牙键盘」这条线的全部取证记录。所有结论都来自设备侧 adb 只读实测
（`getevent -lt` / `dumpsys` / `input keyevent` 帧差比对），没有一条是照抄开源实现的推测。

| 文档 | 内容 |
|---|---|
| [蓝牙HID-阶段结论-2026-11-14](STAGE_2026-11-14_xiaomi.md) | 本阶段总结：小米键码取证、触控板结论、代码改动清单 |
| [蓝牙HID-跨机型台账](bt_hid_history.md) | 三台主机的能力对比、按键含义的实测汇总、时间线、踩过的坑、改过的外部状态与回滚方式 |
| [探针报告-小米MiTV2-49](xiaomi_MiTV2-49.md) | 小米电视的静态探测与端到端实测（含 Tab 与 DPAD 的对比） |
| [探针报告-坚果JMGO-H70](projector_JMGO_H70.md) | 坚果投影的取证与联调：描述符缓存这一问题的完整证据链、全键实测、光标实测、Menu 结论 |
| [探针报告-华为KANT-350C](huawei_KANT-350C.md) | 华为电视的对照样本（也是唯一一台触控板有反馈的机型） |
| [逆向报告-小米蓝牙飞鼠](xiaomi_airmouse_reverse.md) | 闭源小米遥控服务与 BT Remote App 的逆向分析，以及对照实验 |
| [逆向报告-坚果蓝牙遥控器(superli)](bt_rc_app_compare.md) | 坚果 H70 上闭源「蓝牙遥控器」App 的 HID 能力取证，与我们技术路线的逐项差异 |

## 三句话读懂全部

1. **键码不是猜的**：同一套 `NavScheme` 在华为 KANT-350C（Android 5.1）和小米 MiTV2-49（Android 4.3）
   上逐键实测同构；坚果 H70（Android 5.1.1）的差异不在键码，而在 HID 描述符缓存。
2. **唯一真坑是描述符缓存**：主机配对时把对端 SDP 的 `HidDescriptor` 写进
   `/data/misc/bluedroid/bt_config.xml`，此后永不重做 SDP —— 改包不生效、光标不出现、滑动冒 `KEY_F/Y/M/J`，
   全是这一个原因。用户侧等价解法：主机「忘记此设备」后重新配对。
3. **技术路线**：经典蓝牙 HID Device（`BluetoothHidDevice.registerApp`），同时注册
   Keyboard(Report 1) + Consumer(Report 2) + Mouse(Report 3) 三个集合 —— 「按键全中」和
   「返回/主页/音量」在所有接受第三方 HID 的主机上成立；「真指针」只在宿主肯给 HID 建鼠标
   输入设备的机型上成立，小米 MiTV2-49 不给，闭源 App 同样失败。
   superli 缺 Consumer、小米飞鼠缺 Mouse、Bluke 四集合被整包拒收。

## 范围（2026-11-14 定稿）

- **在范围**：配对后宿主 `dumpsys input` 能枚举出手机输入设备的一切电视 / 投影 / 盒子。
- **不在范围**：不接受第三方蓝牙 HID 的主机（宿主侧即拒，无软件解）；要求真指针光标的机型。
- **入户自检**：高级备用功能，默认关闭，入口只在「设置 > 调试」，不做首次配对强引导。

## 复现前提

- 电视/投影侧：`adb root`（投影 H70 可直接 root，小米/华为不需要 root）
- 报告里的帧差数据（像素差计数）用于判断「这个键到底有没有被宿主消费」，**像素差 ≈ 0 即未被消费**
- 图片素材在仓库外（`screenshots/` 仅保留 README 用图），设备镜像备份在 `backup/`，均不入库
