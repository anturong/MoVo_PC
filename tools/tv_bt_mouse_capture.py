#!/usr/bin/env python3
"""抓取「真实蓝牙鼠标」在 Android TV 上的完整证据链。

用途：验证电视是否把外接 HID 鼠标当指针设备、画不画光标，并把真实鼠标的
HID 能力（REL/ABS/BTN 位图、report descriptor）取回来，作为 hid_codes.dart /
BluetoothHidController.kt 的对照依据。

相比 tv_hid_probe.py 的差别：那个探的是「电视原生遥控器 / 已接入 HID 键盘」，
本脚本专门定位「外接鼠标类设备」，并额外抓 report_descriptor 与 idc 配置。

用法（先让电视和鼠标配对成功、鼠标能动）：
    python tools/tv_bt_mouse_capture.py <电视IP>:5555
    python tools/tv_bt_mouse_capture.py 192.168.3.106:5555 --out reports/bt_mouse.md

抓完会引导你做 15 秒动作（移动 / 左键 / 右键 / 滚轮），期间持续 `getevent -l`。
注意：本机每次 adb 调用之间 daemon 可能被回收，脚本内部会自己 connect。
"""

from __future__ import annotations

import argparse
import os
import re
import subprocess
import sys
import time
from pathlib import Path

ADB_CANDIDATES = [
    os.environ.get("ADB", ""),
    os.path.expandvars(r"%LOCALAPPDATA%\Android\platform-tools\adb.exe"),
    r"C:\Users\anturong\AppData\Local\Android\platform-tools\adb.exe",
    "adb",
]

# 电视自带的虚拟设备，不是我们要找的外接鼠标
VIRTUAL_NAMES = (
    "eventserver-",
    "MiSensor",
    "mstr_apm",
    "widi_hid",
    "XIAOMI Smart TV IR Receiver",
    "小米语音触控遥控器",
)


def find_adb() -> str:
    for c in ADB_CANDIDATES:
        if c and (c == "adb" or os.path.isfile(c)):
            return c
    sys.exit("找不到 adb，可设环境变量 ADB 指向 adb.exe")


class Adb:
    def __init__(self, adb: str, serial: str) -> None:
        self.adb = adb
        self.serial = serial

    def raw(self, *args: str, timeout: int = 120) -> tuple[str, int]:
        p = subprocess.run([self.adb, *args], capture_output=True, timeout=timeout)
        return p.stdout.decode("utf-8", "replace").replace("\r", ""), p.returncode

    def sh(self, cmd: str, timeout: int = 120) -> str:
        out, _ = self.raw("-s", self.serial, "shell", cmd, timeout=timeout)
        return out

    def connect(self) -> None:
        self.raw("connect", self.serial, timeout=30)
        out, _ = self.raw("devices", timeout=30)
        if self.serial not in out:
            sys.exit(f"连接失败：{self.serial}\n{out}")


def parse_devices(getevent_i: str) -> list[dict]:
    """把 `getevent -i` 拆成设备列表。"""
    devices: list[dict] = []
    cur: dict | None = None
    for line in getevent_i.splitlines():
        m = re.match(r"add device \d+: (/dev/input/event\d+)", line)
        if m:
            cur = {"path": m.group(1), "name": "", "bus": "", "rel": [], "abs": [], "key": [], "raw": [line]}
            devices.append(cur)
            continue
        if cur is None:
            continue
        cur["raw"].append(line)
        s = line.strip()
        nm = re.match(r'name:\s+"(.*)"', s)
        if nm:
            cur["name"] = nm.group(1)
            continue
        bus = re.match(r"bus:\s+([0-9a-f]{4})", s)
        if bus:
            cur["bus"] = bus.group(1)
            continue
        rel = re.match(r"REL \(0002\):(.*)", s)
        if rel:
            cur["rel"] += rel.group(1).split()
            continue
        ab = re.match(r"ABS \(0003\):(.*)", s)
        if ab:
            # 只取轴号，忽略 value/min/max 细节
            cur["abs"] += re.findall(r"\b([0-9a-f]{4})\b\s*:", ab.group(1))
            continue
        kk = re.match(r"KEY \(0001\):(.*)", s)
        if kk:
            cur["key"] += kk.group(1).split()
    return devices


def is_mouse(d: dict) -> bool:
    """有 REL_X/REL_Y + 左键 → 鼠标类。排除电视自带虚拟设备。"""
    if any(v in d["name"] for v in VIRTUAL_NAMES):
        return False
    return "0000" in d["rel"] and "0001" in d["rel"] and "0110" in d["key"]


def block_for(dumpsys_input: str, dev_name: str, dev_path: str) -> str:
    """从 dumpsys input 里抠出该设备对应的段落（InputDevice + Input Reader 两处）。"""
    lines = dumpsys_input.splitlines()
    out: list[str] = []
    for i, line in enumerate(lines):
        if dev_name in line or dev_path in line:
            lo = max(0, i - 1)
            hi = min(len(lines), i + 22)
            out.append("\n".join(lines[lo:hi]))
    return "\n...\n".join(out)


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("serial", help="电视 adb 地址，如 192.168.3.106:5555")
    ap.add_argument("--out", default="reports/bt_mouse_capture.md")
    ap.add_argument("--listen", type=int, default=15, help="抓事件秒数，默认 15")
    args = ap.parse_args()

    adb = Adb(find_adb(), args.serial)
    adb.connect()
    print(f"已连接 {args.serial}")

    print("读取输入设备能力...")
    ge_i = adb.sh("getevent -i")
    devices = parse_devices(ge_i)
    mice = [d for d in devices if is_mouse(d)]

    print(f"共 {len(devices)} 个输入设备，其中鼠标类 {len(mice)} 个：")
    for d in devices:
        mark = "  ← 鼠标" if d in mice else ""
        print(f"  {d['path']}  bus={d['bus']}  {d['name']}{mark}")

    if not mice:
        print("\n没找到外接鼠标类设备。请确认：")
        print("  1. 鼠标已在电视蓝牙设置里配对并连接（不是只在手机侧配对）；")
        print("  2. 鼠标能真的在电视上动；")
        print("  3. 若是 USB 接收器鼠标，插在电视 USB 口上。")
        print("\n参考：当前所有设备的能力位图已打印在下面，便于人工核对。")
        for d in devices:
            print(f"\n--- {d['path']} {d['name']} ---")
            print("\n".join(d["raw"]))
        return

    target = mice[0]
    print(f"\n目标鼠标：{target['path']}  {target['name']}")

    print("读取 dumpsys input ...")
    dumpsys = adb.sh("dumpsys input")
    blk = block_for(dumpsys, target["name"], target["path"])

    print("读取 sysfs / report_descriptor ...")
    sysfs = adb.sh(f"ls -l /sys/class/input/{Path(target['path']).name}/device/")
    uevent = adb.sh(f"cat /sys/class/input/{Path(target['path']).name}/device/uevent")
    # hidraw 的 report descriptor：真实鼠标最容易拿到原始描述符的入口
    hidraw = adb.sh("ls /sys/class/hidraw/")
    rd = ""
    for h in hidraw.split():
        info = adb.sh(f"cat /sys/class/hidraw/{h}/device/uevent")
        if target["name"].split()[0][:6].lower() in info.lower():
            rd = adb.sh(f"cat /sys/class/hidraw/{h}/device/report_descriptor")
            if rd.strip():
                rd = " ".join(f"{b:02X}" for b in rd.encode("latin-1"))
                break

    print(f"\n>>> 请在接下来 {args.listen} 秒内操作电视上的鼠标：")
    print("    ① 慢慢左右上下移动  ② 单击左键  ③ 单击右键  ④ 滚轮上下")
    print("    注意看电视屏幕上是否出现光标/指针箭头（可以用手机拍照记下来）\n")

    log_path = "/data/local/tmp/bt_mouse_ge.txt"
    cmd = (
        f"getevent -lt {target['path']} > {log_path} 2>&1 & GP=$!; "
        f"sleep {args.listen}; kill $GP; cat {log_path}"
    )
    events = adb.sh(cmd, timeout=args.listen + 60)

    print("抓取完成，截图电视当前画面...")
    shot = "/data/local/tmp/bt_mouse_shot.png"
    adb.sh(f"screencap -p {shot}")
    local_png = Path(args.out).with_suffix(".png")
    local_png.parent.mkdir(parents=True, exist_ok=True)
    adb.raw("-s", args.serial, "pull", shot, str(local_png), timeout=120)
    print(f"截图已存：{local_png}（看有没有光标）")

    out = Path(args.out)
    out.parent.mkdir(parents=True, exist_ok=True)
    lines = [
        "# 真实蓝牙鼠标抓取报告",
        "",
        f"- 目标设备：`{target['path']}`  name=`{target['name']}`  bus=`{target['bus']}`",
        f"- 抓取时间：{time.strftime('%Y-%m-%d %H:%M:%S')}",
        f"- 抓取时长：{args.listen}s",
        "",
        "## 1. 能力位图（getevent -i）",
        "",
        "```",
        "\n".join(target["raw"]),
        "```",
        "",
        f"- REL 轴：{target['rel']}",
        f"- ABS 轴：{target['abs']}",
        f"- KEY 位：{target['key']}",
        "",
        "## 2. dumpsys input（Sources / CursorInputMapper / idc）",
        "",
        "```",
        blk,
        "```",
        "",
        "## 3. sysfs",
        "",
        "```",
        sysfs,
        "uevent:",
        uevent,
        "```",
        "",
        "## 4. report_descriptor（若 SELinux 允许）",
        "",
        "```",
        rd or "（未取到：SELinux 拒绝或 hidraw 不可见）",
        "```",
        "",
        "## 5. 实际事件序列",
        "",
        "```",
        events or "（未捕获到事件）",
        "```",
        "",
        "## 6. 电视画面",
        "",
        f"![screenshot]({local_png.name})",
        "",
    ]
    out.write_text("\n".join(lines), encoding="utf-8")
    print(f"\n报告已写：{out}")
    print("\n关键看点：")
    print("  - 第 5 节里 REL_X/REL_Y 的数值幅度 → 对应我们压感映射的速度基准")
    print("  - 第 5 节 BTN_LEFT down/up 的时序 → 对应轻点/长按阈值")
    print("  - 第 3 节 uevent 里的 HID_ID → 厂商/产品 id，可决定 idc 是否走 Generic")
    print("  - 截图里有没有光标 → 决定我们的鼠标集合有没有意义")


if __name__ == "__main__":
    main()
