#!/usr/bin/env python3
"""打包环境自检（换机器复现前先跑这个）。

用法：
    python tools/check_build_env.py

按 BUILD_REPRODUCE.md 的版本表逐项检查；只读，不改任何东西。
退出码 0 = 可以开工；1 = 有 FAIL 必须先解决（WARN 可继续）。
"""

from __future__ import annotations

import os
import re
import shutil
import socket
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
results: list[tuple[str, str, str]] = []  # (level, item, detail)

PASS, WARN, FAIL = "PASS", "WARN", "FAIL"


def add(level: str, item: str, detail: str) -> None:
    results.append((level, item, detail))


def run(cmd: list[str], timeout: int = 60) -> str:
    try:
        p = subprocess.run(
            cmd,
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="replace",
            timeout=timeout,
        )
        return (p.stdout or "") + (p.stderr or "")
    except Exception as exc:  # noqa: BLE001
        return f"<error: {exc}>"


def first_existing(*candidates: str | os.PathLike | None) -> Path | None:
    for c in candidates:
        if not c:
            continue
        p = Path(c)
        if p.exists():
            return p
    return None


def check_python() -> None:
    v = sys.version_info
    if (v.major, v.minor) == (3, 10):
        add(PASS, "Python", f"{v.major}.{v.minor}.{v.micro}")
    else:
        add(
            FAIL,
            "Python",
            f"当前 {v.major}.{v.minor}.{v.micro}，PC 打包必须 3.10.x "
            f"(例如 %LOCALAPPDATA%\\Programs\\Python\\Python310\\python.exe)",
        )


def check_java() -> None:
    home = os.environ.get("JAVA_HOME")
    if not home or not Path(home).exists():
        cand = first_existing(
            "D:/jdk-17.0.20.1+1",
            "C:/Program Files/Eclipse Adoptium/jdk-17",
            "C:/Program Files/Java/jdk-17",
        )
        if cand and (cand / "bin" / "java.exe").exists():
            add(WARN, "JAVA_HOME", f"未设置；找到了 {cand}，记得 export JAVA_HOME={cand}")
        else:
            add(FAIL, "JAVA_HOME", "未设置或路径不存在（需要 JDK 17）")
        return
    out = run([str(Path(home) / "bin" / "java.exe"), "-version"])
    m = re.search(r'version "([^"]+)"', out)
    ver = m.group(1) if m else "?"
    if ver.startswith("17"):
        add(PASS, "JAVA_HOME", f"{home} ({ver})")
    else:
        add(FAIL, "JAVA_HOME", f"{home} 是 {ver}，需要 17.x")


def check_flutter() -> None:
    exe = shutil.which("flutter")
    if not exe:
        cand = first_existing(
            "D:/flutter/bin/flutter.bat",
            "C:/flutter/bin/flutter.bat",
            Path.home() / "flutter/bin/flutter.bat",
        )
        exe = str(cand) if cand else None
    if not exe:
        add(FAIL, "Flutter", "未找到 flutter（PATH 里没有，常见路径也没有）")
        return
    out = run([exe, "--version"], timeout=120)
    m = re.search(r"Flutter\s+([\d.]+)", out)
    ver = m.group(1) if m else "?"
    if ver == "3.29.2":
        add(PASS, "Flutter", f"{ver} @ {exe}")
    elif ver == "?":
        add(WARN, "Flutter", f"无法解析版本 @ {exe}")
    else:
        add(WARN, "Flutter", f"{ver}（基准是 3.29.2，版本不同请留意构建差异）")


def check_android_sdk() -> None:
    sdk = first_existing(
        os.environ.get("ANDROID_HOME"),
        os.environ.get("ANDROID_SDK_ROOT"),
        Path(os.environ.get("LOCALAPPDATA", "")) / "Android/Sdk",
        "D:/Android/Sdk",
    )
    if not sdk:
        add(FAIL, "Android SDK", "未找到（设 ANDROID_HOME 或在 Android Studio 里装）")
        return
    aapts = sorted((sdk / "build-tools").glob("*/aapt.exe")) if (sdk / "build-tools").exists() else []
    if not aapts:
        add(FAIL, "Android SDK", f"{sdk} 下没有 build-tools/*/aapt.exe")
        return
    add(PASS, "Android SDK", f"{sdk}（build-tools: {', '.join(p.parent.name for p in aapts[-3:])}）")


def check_inno() -> None:
    exe = first_existing(
        Path(os.environ.get("LOCALAPPDATA", "")) / "Programs/Inno Setup 6/ISCC.exe",
        "C:/Program Files (x86)/Inno Setup 6/ISCC.exe",
        "C:/Program Files/Inno Setup 6/ISCC.exe",
    )
    if exe:
        add(PASS, "Inno Setup", str(exe))
    else:
        add(FAIL, "Inno Setup", "未找到 ISCC.exe（需要 Inno Setup 6）")


def check_fonts() -> None:
    fonts = ROOT / "assets" / "fonts"
    need = ["JiangChengYuanTi-400W.ttf", "JiangChengYuanTi-500W.ttf", "FusionPixel-12px.ttf"]
    missing = [f for f in need if not (fonts / f).exists()]
    if missing:
        add(FAIL, "字体", f"缺 {', '.join(missing)}（缺字体 APK 会掉到 ~26 MB 且界面字体回退）")
    else:
        size = sum((fonts / f).stat().st_size for f in need) / 1024 / 1024
        add(PASS, "字体", f"3 个 ttf 齐（{size:.1f} MB）")


def check_version() -> None:
    pub = ROOT / "pubspec.yaml"
    if not pub.exists():
        add(FAIL, "pubspec", "找不到 pubspec.yaml")
        return
    m = re.search(r"^version:\s*(\S+)", pub.read_text(encoding="utf-8"), re.M)
    if not m:
        add(FAIL, "pubspec", "没有 version 字段")
        return
    ver = m.group(1)
    add(
        WARN,
        "版本号",
        f"pubspec version={ver}；注意 +N 会被 Flutter 当 versionCode，"
        f"出包必须显式 --build-number（约定 2028+修订号）",
    )


def check_proxy() -> None:
    gp = ROOT / "android" / "gradle.properties"
    if not gp.exists():
        add(WARN, "Gradle 代理", "没有 android/gradle.properties")
        return
    text = gp.read_text(encoding="utf-8", errors="replace")
    ports = re.findall(r"^systemProp\.https\.proxyPort=(\d+)", text, re.M)
    if not ports:
        add(PASS, "Gradle 代理", "未配置代理（直连）")
        return
    port = int(ports[0])
    ok = False
    try:
        with socket.create_connection(("127.0.0.1", port), timeout=0.5):
            ok = True
    except OSError:
        ok = False
    if ok:
        add(PASS, "Gradle 代理", f"127.0.0.1:{port} 可连")
    else:
        add(
            WARN,
            "Gradle 代理",
            f"gradle.properties 写死 127.0.0.1:{port} 但连不上——"
            f"缓存齐全时可能仍能构建，换机器/首次构建必须先删掉那 4 行 systemProp.* "
            f"或改成实际端口（本机历史实际是 9283）",
        )


def check_artifacts() -> None:
    apk = ROOT / "build/app/outputs/flutter-apk/app-release.apk"
    exe = sorted((ROOT / "pc" / "installer").glob("MoVoPC-Setup-*.exe")) if (ROOT / "pc" / "installer").exists() else []
    if apk.exists():
        mb = apk.stat().st_size / 1024 / 1024
        if mb > 60:
            add(
                WARN,
                "已有 APK",
                f"{apk.name} {mb:.1f} MB，超过 60 MB —— 可能是没带 "
                f"--target-platform android-arm64 的全 ABI 包，会被下一次构建覆盖，别拿它发布",
            )
        else:
            add(PASS, "已有 APK", f"{apk.name} {mb:.1f} MB")
    else:
        add(WARN, "已有 APK", "本仓库目录下没有构建产物（正常，构建后才出现）")
    if exe:
        add(PASS, "已有 PC 包", f"{exe[-1].name} {exe[-1].stat().st_size / 1024 / 1024:.1f} MB")
    else:
        add(WARN, "已有 PC 包", "pc/installer 下没有 Setup exe（构建后才出现）")


def main() -> int:
    print(f"仓库：{ROOT}\n")
    check_python()
    check_java()
    check_flutter()
    check_android_sdk()
    check_inno()
    check_fonts()
    check_version()
    check_proxy()
    check_artifacts()

    width = max(len(i) for _, i, _ in results)
    for level, item, detail in results:
        print(f"[{level}] {item.ljust(width)}  {detail}")

    fails = sum(1 for lv, _, _ in results if lv == FAIL)
    warns = sum(1 for lv, _, _ in results if lv == WARN)
    print(f"\n结果：{len(results) - fails - warns} PASS / {warns} WARN / {fails} FAIL")
    if fails:
        print("先解决 FAIL 再打包；对照 BUILD_REPRODUCE.md 第二节的版本表。")
        return 1
    print("可以开工：ALSO 见 BUILD_REPRODUCE.md 第三、四节的完整命令。")
    return 0


if __name__ == "__main__":
    sys.exit(main())
