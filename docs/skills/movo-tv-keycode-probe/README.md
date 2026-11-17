# 技能快照：movo-tv-keycode-probe

这里是「电视端蓝牙按键码取证（三码合一）」技能的**只读快照**，便于在 GitHub 上查阅与带走。

- 活跃本体（WorkBuddy 自动加载的位置）：`~/.workbuddy/skills/movo-tv-keycode-probe/`
- 本目录内容与本体一致：`SKILL.md` + `references/` + `assets/` + `scripts/`

## 在另一台机器上启用

```bash
# 1. 克隆仓库后，把本目录复制成用户级技能
mkdir -p ~/.workbuddy/skills
cp -r docs/skills/movo-tv-keycode-probe ~/.workbuddy/skills/

# 2. 确认脚本可用（自动寻找 adb，找不到会在报错里提示加路径）
python ~/.workbuddy/skills/movo-tv-keycode-probe/scripts/tv_hid_probe.py --help
```

## 与仓库正文的关系

| 本快照里的文件 | 仓库里的来源文档 |
|---|---|
| `SKILL.md` 第 2–4 步 | `ADB_KEYCODE_PROBE.md`（电视端 adb 取证实录） |
| `references/code-map.md` | `reports/keyboard_matrix_2026-11-14.md` + `reports/huawei_KANT-350C.md` |
| `references/pitfalls.md` | `docs/BT_HID_TROUBLESHOOTING.md` + `ADB_KEYCODE_PROBE.md` 第 6 节 |
| `assets/profile-template.md` | `profiles/TEMPLATE.md` |
| `scripts/tv_hid_probe.py` | `tools/tv_hid_probe.py` |
| `scripts/tv_bt_mouse_capture.py` | `tools/tv_bt_mouse_capture.py` |

改了仓库里的源文档或工具后，需要同步回本快照与用户级本体，避免三处漂移。
