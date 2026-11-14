#!/usr/bin/env python3
"""电视侧 HID 探针（ADB 版，无需 root、无需抓包、无需配对遥控器到 PC）。

用途：软件 B（手机当电视的蓝牙键盘）现场适配。读出目标电视
  1) 是不是经典蓝牙 HID 主机、当前已枚举哪些 HID 输入设备；
  2) 自带遥控器暴露了哪些 Linux keycode；
  3) Generic.kl 把哪些 keycode 映射成 DPAD / CENTER / BACK / HOME；
  4) 手机作为 HID 设备的连接状态（0=未连接、2=已连接）。

用法：
  python tv_hid_probe.py dump 192.168.3.61:5555            # 打印静态报告
  python tv_hid_probe.py dump 192.168.3.61:5555 --out r.md # 存成 Markdown
  python tv_hid_probe.py watch 192.168.3.61:5555 60        # 60s 内抓按键+HID状态变化
  python tv_hid_probe.py keys 192.168.3.61:5555 30         # 只抓按键（getevent -l）

小米电视只要开了 adb 并把 serial 换掉，同一条命令再跑一遍即可。
"""

from __future__ import annotations

import argparse
import os
import re
import shutil
import subprocess
import sys
import threading
import time
from typing import Dict, List, Optional, Tuple

# Linux input.h 中与电视遥控相关的 keycode（十六进制 = 十进制）
KEY_NAMES: Dict[int, str] = {
    0x001: "KEY_ESC",
    0x00E: "KEY_BACKSPACE",
    0x01C: "KEY_ENTER",
    0x066: "KEY_HOME",
    0x067: "KEY_UP",
    0x068: "KEY_PAGEUP",
    0x069: "KEY_LEFT",
    0x06A: "KEY_RIGHT",
    0x06B: "KEY_END",
    0x06C: "KEY_DOWN",
    0x06F: "KEY_DELETE",
    0x071: "KEY_MUTE",
    0x072: "KEY_VOLUMEDOWN",
    0x073: "KEY_VOLUMEUP",
    0x09E: "KEY_BACK",
    0x0A0: "KEY_MEDIA_PLAY_PAUSE",
    0x0AC: "KEY_HOMEPAGE",
    0x0E0: "KEY_BRIGHTNESS_DOWN",
    0x0E1: "KEY_BRIGHTNESS_UP",
    0x161: "KEY_SELECT",
}

# Linux drivers/hid/hid-input.c 的标准映射（host 侧内核，与手机发什么无关）
# HID usage -> Linux keycode -> 电视 Generic.kl -> Android keycode
EXPECTED: List[Tuple[str, str, int, str, str]] = [
    ("键盘 0x52 UpArrow",    "0x0052", 0x067, "KEY_UP / 103",       "DPAD_UP"),
    ("键盘 0x51 DownArrow",  "0x0051", 0x06C, "KEY_DOWN / 108",     "DPAD_DOWN"),
    ("键盘 0x50 LeftArrow",  "0x0050", 0x069, "KEY_LEFT / 105",     "DPAD_LEFT"),
    ("键盘 0x4F RightArrow", "0x004F", 0x06A, "KEY_RIGHT / 106",    "DPAD_RIGHT"),
    ("键盘 0x28 Enter",      "0x0028", 0x01C, "KEY_ENTER / 28",     "ENTER（非 DPAD_CENTER）"),
    ("键盘 0x29 Esc",        "0x0029", 0x001, "KEY_ESC / 1",        "ESCAPE（不是 BACK）"),
    ("键盘 0x2A Backspace",  "0x002A", 0x00E, "KEY_BACKSPACE / 14", "DEL"),
    ("Consumer 0x042 MenuUp",    "0x0042", 0x067, "KEY_UP / 103",       "DPAD_UP"),
    ("Consumer 0x043 MenuDown",  "0x0043", 0x06C, "KEY_DOWN / 108",     "DPAD_DOWN"),
    ("Consumer 0x044 MenuLeft",  "0x0044", 0x069, "KEY_LEFT / 105",     "DPAD_LEFT"),
    ("Consumer 0x045 MenuRight", "0x0045", 0x06A, "KEY_RIGHT / 106",    "DPAD_RIGHT"),
    ("Consumer 0x041 MenuPick",  "0x0041", 0x161, "KEY_SELECT / 353",   "DPAD_CENTER"),
    ("Consumer 0x223 AC Home",   "0x0223", 0x0AC, "KEY_HOMEPAGE / 172", "HOME"),
    ("Consumer 0x224 AC Back",   "0x0224", 0x09E, "KEY_BACK / 158",     "BACK"),
    ("Consumer 0x0E9 Vol+",      "0x00E9", 0x073, "KEY_VOLUMEUP / 115", "VOLUME_UP"),
    ("Consumer 0x0EA Vol-",      "0x00EA", 0x072, "KEY_VOLUMEDOWN / 114", "VOLUME_DOWN"),
    ("Consumer 0x0E2 Mute",      "0x00E2", 0x071, "KEY_MUTE / 113",     "VOLUME_MUTE"),
    ("Consumer 0x0CD PlayPause", "0x00CD", 0x0A0, "KEY_PLAYPAUSE / 164", "MEDIA_PLAY_PAUSE"),
    ("Consumer 0x06F Bright+",   "",       -1, "Generic.kl key usage", "BRIGHTNESS_UP"),
    ("Consumer 0x070 Bright-",   "",       -1, "Generic.kl key usage", "BRIGHTNESS_DOWN"),
]

ADB_CANDIDATES = [
    "adb",
    os.path.expandvars(r"%LOCALAPPDATA%\Android\Sdk\platform-tools\adb.exe"),
    os.path.expandvars(r"%LOCALAPPDATA%\Android\platform-tools\adb.exe"),
    r"D:\Android\Sdk\platform-tools\adb.exe",
    r"C:\Users\41456\AppData\Local\Android\Sdk\platform-tools\adb.exe",
    r"D:\platform-tools\adb.exe",
]


def find_adb() -> str:
    for c in ADB_CANDIDATES:
        p = shutil.which(c) if not os.path.isabs(c) else (c if os.path.isfile(c) else None)
        if p:
            return p
    raise SystemExit("未找到 adb.exe，请把 Android SDK platform-tools 路径加到 ADB_CANDIDATES")


ADB = find_adb()


def sh(serial: str, cmd: str, timeout: int = 40) -> str:
    try:
        r = subprocess.run(
            [ADB, "-s", serial, "shell", cmd],
            capture_output=True, text=True, encoding="utf-8", errors="replace",
            timeout=timeout,
        )
        return (r.stdout or "") + (("\n[stderr] " + r.stderr) if r.stderr.strip() else "")
    except subprocess.TimeoutExpired:
        return "[timeout]"
    except Exception as e:  # noqa: BLE001
        return "[error] %s" % e


def parse_key_bitmap(text: str) -> List[dict]:
    """从 getevent -i 输出解析每台设备的 bus 与 KEY (0001) 位图。

    bus=0x0005 表示 BUS_BLUETOOTH，即真正的蓝牙 HID 遥控器。
    """
    out: List[dict] = []
    cur: Optional[dict] = None
    bus = ""
    collecting = False
    for line in text.splitlines():
        m = re.match(r"\s*bus:\s*([0-9a-fA-F]+)", line)
        if m:
            bus = m.group(1).lower()
            continue
        m = re.match(r'\s*name:\s*"([^"]+)"', line)
        if m:
            cur = {"name": m.group(1), "bus": bus, "codes": []}
            out.append(cur)
            bus = ""
            collecting = False
            continue
        if "KEY (0001):" in line:
            collecting = True
            tail = line.split("KEY (0001):", 1)[1]
            if cur is not None:
                cur["codes"].extend(int(x, 16) for x in re.findall(r"\b[0-9a-fA-F]{4}\b", tail))
            continue
        if collecting:
            if re.match(r"^\s{8,}[0-9a-fA-F]{4}(\s+[0-9a-fA-F]{4})*\s*$", line):
                if cur is not None:
                    cur["codes"].extend(int(x, 16) for x in re.findall(r"\b[0-9a-fA-F]{4}\b", line))
            else:
                collecting = False
    return out


def hid_input_state(serial: str) -> str:
    s = sh(serial, "dumpsys bluetooth_manager | grep -A8 'Profile: HidHostService'", 45)
    return s.strip()


def dump(serial: str) -> str:
    props = sh(serial, "getprop | grep -iE 'ro.product.model|ro.product.brand|ro.build.version.release|ro.build.version.sdk|ro.build.version.emui|ro.build.display.id|ro.build.type|ro.debuggable'")
    bt = sh(serial, "dumpsys bluetooth_manager | grep -iE 'enabled:|state: ON|address:|name:|Profile: HidHostService|Profile: HidDeviceService|Bonded devices'", 45)
    inp = sh(serial, "dumpsys input | grep -iE 'Devices:|Classes:|Path:|KeyLayoutFile:|KeyCharacterMapFile:|ConfigurationFile:|Device [0-9-]+:'", 45)
    ev = sh(serial, "getevent -i", 45)
    kl_usage = sh(serial, "grep -n 'usage' /system/usr/keylayout/Generic.kl")
    kl_nav = sh(serial, "grep -nE 'key (1|14|28|102|103|104|105|106|108|113|114|115|158|164|172|224|225|353) ' /system/usr/keylayout/Generic.kl")
    kl_vendor = sh(serial, "ls -l /vendor/usr/keylayout/ /system/usr/keylayout/ 2>/dev/null")
    hidsys = sh(serial, "ls -l /sys/bus/hid/devices/ 2>&1")
    whoami = sh(serial, "id")

    devs = parse_key_bitmap(ev)
    bt_devs = [d for d in devs if d["bus"] == "0005"]
    # 只拿真正的蓝牙 HID 遥控器做判定，避免把虚拟键盘的 766 个 KEY 混进来
    supported = {c for d in bt_devs for c in d["codes"]}
    lines: List[str] = []
    add = lines.append
    add("# 电视 HID 适配报告")
    add("")
    add("- 设备 serial: `%s`" % serial)
    add("- 采集时间: %s" % time.strftime("%Y-%m-%d %H:%M:%S"))
    add("")
    add("## 1. 系统 / 蓝牙")
    add("```")
    add(props.strip())
    add("```")
    add("```")
    add(bt.strip())
    add("```")
    add("")
    add("## 2. 已枚举的输入设备（bus=0x0005 即蓝牙 HID）")
    add("```")
    add(inp.strip())
    add("```")
    add("```")
    add(hidsys.strip())
    add("```")
    add("")
    add("## 3. 遥控器暴露的 Linux keycode")
    add("")
    add("蓝牙 HID 设备（bus=0x0005）：**%s**" % (
        ", ".join(d["name"] for d in bt_devs) or "未发现",
    ))
    add("")
    for d in devs:
        codes = d["codes"]
        interesting = sorted(c for c in codes if c in KEY_NAMES)
        add("- **%s** (bus=%s)：%d 个 KEY，遥控相关 %d 个 → %s" % (
            d["name"], d["bus"] or "?", len(codes), len(interesting),
            ", ".join("%s(%d)" % (KEY_NAMES[c], c) for c in interesting) or "无",
        ))
    add("")
    add("## 4. 本机实际映射表（Linux hid-input.c + 本机 Generic.kl）")
    add("")
    add("| 我们发的 HID usage | 按下时的报文 | 内核 KEY_* | 本机 Generic.kl → Android | 蓝牙遥控器声明该 KEY |")
    add("|---|---|---|---|---|")
    for label, usage, keycode, kname, android in EXPECTED:
        raw = ""
        if usage:
            v = int(usage, 16)
            raw = ("`ID=1  00 00 %02X 00 00 00 00 00`" % v) if label.startswith("键盘") \
                else ("`ID=2  %02X %02X`" % (v & 0xFF, v >> 8))
        hit = "—" if keycode < 0 else ("✅" if keycode in supported else "—")
        add("| %s | %s | %s | %s | %s |" % (label, raw or "—", kname, android, hit))
    add("")
    add("## 5. Generic.kl 关键行")
    add("```")
    add("# 所有 usage 直接映射\n" + kl_usage.strip())
    add("\n# 导航 / 媒体 keycode 映射\n" + kl_nav.strip())
    add("```")
    add("")
    add("## 6. 厂商 keylayout 文件（可能 SELinux 不可读）")
    add("```")
    add(kl_vendor.strip()[:2000])
    add("```")
    add("")
    add("## 7. HID 主机侧设备状态（0=未连接 / 2=已连接）")
    add("```")
    add(hid_input_state(serial))
    add("```")
    add("")
    add("## 8. shell 权限")
    add("```")
    add(whoami.strip())
    add("```")
    add("")
    add("## 结论模板（据实填写）")
    add("")
    add("- 电视蓝牙栈有 `HidHostService` → 支持经典蓝牙 HID 主机。")
    add("- 若手机 MAC 在 `mInputDevices` 里是 `: 0`，说明配对成功但 HID 通道没建立；"
        "此时**所有键都无效**，与键码无关。两端忘记重配、并卸载其它 HID app 后重试。")
    add("- 手机填上表第 4 节的 usage 即可；`0x0041/0x0042-45/0x0223/0x0224` 需描述符 "
        "Logical Maximum ≥ 0x03FF（我们的 Consumer 集合已满足）。")
    return "\n".join(lines) + "\n"


def keys(serial: str, seconds: int, also_state: bool = True) -> None:
    stop = threading.Event()

    def poll_state() -> None:
        prev = ""
        while not stop.is_set():
            cur = hid_input_state(serial)
            cur_clean = "\n".join(x.strip() for x in cur.splitlines() if ":" in x and " : " in x)
            if cur_clean != prev:
                print("\n[HID 状态变化] %s\n%s\n" % (time.strftime("%H:%M:%S"), cur), flush=True)
                prev = cur_clean
            stop.wait(3)

    if also_state:
        threading.Thread(target=poll_state, daemon=True).start()

    p = subprocess.Popen(
        [ADB, "-s", serial, "shell", "getevent", "-l"],
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
        text=True, encoding="utf-8", errors="replace", bufsize=1,
    )
    deadline = time.time() + seconds
    print("监听 %d 秒：请按电视自带遥控器 / 手机蓝牙键盘的方向键、确认、返回、音量键…" % seconds, flush=True)
    try:
        assert p.stdout is not None
        while time.time() < deadline:
            line = p.stdout.readline()
            if not line:
                if p.poll() is not None:
                    break
                time.sleep(0.05)
                continue
            if "KEY_" in line or "EV_KEY" in line:
                print("[%s] %s" % (time.strftime("%H:%M:%S"), line.rstrip()), flush=True)
    finally:
        stop.set()
        try:
            p.terminate()
        except Exception:  # noqa: BLE001
            pass
    print("监听结束。", flush=True)


def main() -> None:
    ap = argparse.ArgumentParser(description="电视侧 HID 适配探针")
    ap.add_argument("mode", choices=["dump", "watch", "keys"])
    ap.add_argument("serial", help="adb serial，如 192.168.3.61:5555")
    ap.add_argument("seconds", nargs="?", type=int, default=60)
    ap.add_argument("--out", help="dump 模式输出 Markdown 路径")
    a = ap.parse_args()

    if a.mode == "dump":
        text = dump(a.serial)
        if a.out:
            os.makedirs(os.path.dirname(os.path.abspath(a.out)), exist_ok=True)
            with open(a.out, "w", encoding="utf-8") as f:
                f.write(text)
            print("已写出 %s (%d 字节)" % (a.out, len(text.encode("utf-8"))))
        else:
            sys.stdout.write(text)
    elif a.mode == "watch":
        keys(a.serial, a.seconds, also_state=True)
    else:
        keys(a.serial, a.seconds, also_state=False)


if __name__ == "__main__":
    main()
