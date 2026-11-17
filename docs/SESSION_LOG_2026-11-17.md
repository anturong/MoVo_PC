# 会话记录 2026-11-17（MacroDeck 面板全套改造 + PC 联动）

> 这份文档是**本轮对话的完整结论存档**，用于换机器/隔天接着干时快速回到上下文。
> 结论与证据在仓库内可查：代码看 `lib/macro/`、`pc/server.py`；设备验证过程看
> [`MACRODECK_DEVICE_VERIFY.md`](MACRODECK_DEVICE_VERIFY.md)；本批总览看根目录
> [`HANDOFF_2026-11-17.md`](../HANDOFF_2026-11-17.md)。
> 注意：GitHub 上只有代码和文档，**聊天窗口原文不在仓库里**（WorkBuddy 会话原文保存在本机）。

---

## 一、时间线（按讨论顺序，含你当时的判断）

| 时间 | 你提出的问题 | 处理结果 |
|---|---|---|
| 上午 | 帮我切到新的导入桌面那块 / 手机上切换 zip 包 | 面板改为按包切换；新导入包落到库首 |
| 上午 | 后导入的放哪了 / 这图标还是原来那套 / 没有显示出来 | 根因：包有 2 页、面板只渲染第 1 页，且卡片用占位图 → 补多页解析 + 真实图标缩略（`3e06235`，r13/2076） |
| 中午 | 这个设计不好 | 边缘 26px 热区压住最外列键帽 → 改划动翻页 + 边缘菜单（`9e7838d`，r14/2077） |
| 下午 | PC 端不能接收吗 / 用自己的 PC 端接收 | `launch-application` 两端打通：手机发 WS（长连接）`launch`，PC 三路启动（`321d97f`，r15/2078，PC 1.27.2） |
| 下午 | 编译要做成技能记录 | 新建技能 `~/.workbuddy/skills/movo-build`（手机/PC 打包脚本 + 提权替换 + 10 条构建约束） |
| 下午 | 这个 zip 也测一下，调用 Chrome 或 Edge 进网站 | 实测 iTab 包：搜狗翻译/豆包/夸克网盘 → PC 日志 `🚀 启动程序: msedge.exe <url>`，Edge 正常打开 |
| 下午 | iTab 包也得做分页处理 | `deck.change-folder`（切换分组）解析成面板内跳页，iTab 9 页 110 键可用（`b664f6b`，r17/2080） |
| 下午 | 你得补上日志，又断开了吧！找原因 | 真因不是 App 掉线：从工具命令 `Start-Process` 起的 PC 进程挂在命令作业对象下被回收 → 改由 explorer 拉起；PC 同时补 peer IP / 断开码 / 在线秒数 / 心跳（PC 1.27.3） |
| 傍晚 | 增加删除当前页面功能，要二次确认 | 顶栏「删页」+ 弹窗确认；多页包只写 `hiddenPages`，仅一页时改为删面板（`b664f6b`） |
| 傍晚 | 划动翻页有了，但边框菜单导航呢（附参考图） | 先做边缘热区，后你判「不用抽屉，做窄点就行」→ 改常驻左侧窄栏 |
| 傍晚 | 不是 iTab 那样有多页吗（附每页截图） | 确认按 `folders[]` 一页一页展开，页码 chip 只做指示 |
| 傍晚 | 在设置中可以切这种和翻页 | 设置项落 `MacroPageNav`：侧栏 / 划动 / 两者（默认）；入口在面板管理页顶部三 chip |
| 傍晚 | 现在不是每页自有皮肤？要单独能设置 | 加 `pageSkins{folderId: skinId}`，顶栏皮肤只作用于当前页，重启保留（`77a5746`，r20/2083） |
| 傍晚 | 图标那边自适应一下 | `_MacroKey` 改 `LayoutBuilder`：图标内边距=短边×8%（3–12dp）、字号=短边×14%（9–14dp） |
| 18:36 | 做总结 + GitHub 上传 | 生成 `HANDOFF_2026-11-17.md`，提交 `0f1ce8e`、`e6bfaab`，打标签 `v1.30.3` 并推送 |

---

## 二、本批核心结论（可直接当规格用）

### 1. 面板是多页的，页来自包里的 `folders[]`

- 包结构：`data/profiles/*.json` → `folders[]`（=页）→ `widget.data`（**二次 JSON**）→ `flows`（**三次 JSON**）。
- 动作类型三种：`press-key`（按键）、`launch-application`（启动程序）、`deck.change-folder`（跳页）。
- 皮肤在 `states[].appearance.icon.reference`；图标在 `pack.json` 的 `icons[]`（`id` / `availableSizes` / `isAnimated`）。

### 2. 翻页有两种形态，用户可切，默认两者都开

| 模式 | 值 | 行为 |
|---|---|---|
| 侧栏 | `rail` | 左侧常驻窄栏（宽 108×scale≈105dp、行高 30dp），点页名跳页；当前页左侧 3dp 竖条 |
| 划动 | `swipe` | 只靠左右划动，不显示侧栏 |
| 两者 | `both` | 默认；侧栏 + 划动都在 |

旧版本遗留值 `edge`（边缘热区）读到时自动归一为 `rail`；设置存 `macro_library/index.json` 的 `pageNav`。
`_save()` 曾只写 `currentId + entries` 把 `pageNav` 冲掉，已改读-合并-写。

### 3. 每页独立皮肤

`LibraryEntry.pageSkins{folderId: skinId}` + `skinIdForPage(folderId)` + `MacroLibrary.setPageSkin()`；
顶栏皮肤 chip 显示当前页皮肤，侧栏色块取该页皮肤发光色。实测「分组菜单」冰川蓝、「主页」熔岩橙互不影响。

### 4. 删页

多页包：写 `entries[].hiddenPages` 过滤，不动物理文件；只剩一页：文案改「删除这个面板」，`MacroLibrary.remove()` 后自动切到下一个面板。两种都走 `AlertDialog` 二次确认。

### 5. PC 启动通道（PC 1.27.2 起）

手机发 `{"type":"launch","path":"…","args":"…","admin":false}`；PC `_launch_app()`：
URI → `os.startfile`；exe/绝对路径 → `Popen`；`admin=true` → `ShellExecuteW runas`；完成后回推 `launch_ack`。
**PC 未升级时表现为「点了完全无反应、也不报错」**，排查看 PC 版本是否 ≥ 1.27.2。

### 6. PC 连接日志（1.27.3）

连上打对端 IP；断开打 `close_code + 在线秒数 + 异常 + 心跳`。此前只有一句「断开」，无法定位。

---

## 三、操作手册（换机器照着敲）

### 环境

| 项 | 值 |
|---|---|
| Flutter | `/d/flutter/bin/flutter` |
| adb | `/d/Android/Sdk/platform-tools/adb.exe`（**默认 PATH 里没有**，必须写全路径） |
| JDK | `JAVA_HOME=/d/jdk-17.0.20.1+1` |
| 手机 | PHW110 / Android 15，serial `486d21e4`（横屏点击坐标见下） |
| 源码副本 | `D:/MoVoSrcBuild`（构建在这里做） |
| 归档仓库 | `D:/RAID_NAS备份/x/MoVo-Input`（提交/推送在这里做） |
| PC 源码 | `D:/PCBuild`（打包产物 `dist/MoVo PC/`，已装目录 `C:/Program Files (x86)/MoVo PC`） |

### 手机出包（版本号必须递增，否则装不上）

```bash
cd /d/MoVoSrcBuild
JAVA_HOME=/d/jdk-17.0.20.1+1 /d/flutter/bin/flutter build apk --release \
  --target-platform android-arm64 --build-number=2084
/d/Android/Sdk/platform-tools/adb.exe -s 486d21e4 install -r \
  build/app/outputs/flutter-apk/app-release.apk
```

`INSTALL_FAILED_VERSION_DOWNGRADE` = `--build-number` 小于真机已装值（当前真机末版 **2083**），改大即可，不用改 `pubspec.yaml`。

### PC 出包与替换

```bash
cd /d/PCBuild
/d/python/python.exe -m PyInstaller "MoVo PC.spec" --noconfirm > pyi.log 2>&1
```

**输出必须重定向到文件**：接 `| tail` 之类管道会让 isolated 子进程报 `OSError: [Errno 22]`。
打包约 4.5 分钟。替换已装目录需管理员：桌面 `update-movo-pc.bat` 右键以管理员身份运行。

**启动 PC 端不要用裸 `Start-Process`**（会被命令作业对象回收，表现为「无声消失」），用：

```powershell
Start-Process explorer.exe -ArgumentList '"C:\Program Files (x86)\MoVo PC\MoVo PC.exe"'
```

### 真机点击坐标

横屏下 `input tap` / `input swipe` 的发送坐标 = 目标 x − 139（竖屏 1:1 无偏移）；
`uiautomator dump` 给出的 `bounds` 是真实坐标，不要反推。

---

## 四、版本与提交矩阵

| 项 | 值 |
|---|---|
| 手机版本名 | `1.30.3`（`pubspec.yaml` +`2063`，真机末次构建号 **2083**） |
| PC 版本 | `1.27.3`（`pc/version.txt`） |
| 标签 | `v1.30.3`（注释标签，已推） |
| 提交 | `3e06235` r13/2076 · `9e7838d` r14/2077 · `321d97f` r15/2078 · `b664f6b` r17/2080 · `77a5746` r20/2083 · `0f1ce8e`+`e6bfaab` 文档 |

---

## 五、测试与验证状态

- `flutter analyze`：0 issue。
- `flutter test`：**298 全绿**（实跑 38s）。相关用例：`test/macro_manifest_test.dart`（多页 / launch / 跳页解析）、`test/macro_library_test.dart`（每页皮肤互不影响 + 持久化）。
- 真机：r14→r20 逐版装机，多页、划动、侧栏、每页皮肤、删页确认、Edge 启动均通过。
- **当前设备状态：手机与电视都不在 adb 里**（`adb devices` 为空），要继续真机验证需先插线重连。

---

## 六、遗留项（已知未改，非本轮引入）

1. 切换面板弹层是横向 `ListView`，第 5 张卡大距离滑动被手势吃掉，需多次小幅拖动。
2. 面板管理页 2×2 卡片在横屏下第二行被裁一部分（高度按竖屏算）。
3. 面板库里残留一条测试记录「分组菜单（8 页 · 102 键）」，在管理页删除即可。

三项都属界面版式调整，改动需真机目视确认，当前无设备连接，故未在收尾时改代码。
