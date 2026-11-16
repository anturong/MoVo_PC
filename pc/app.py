"""MoVo PC 托盘入口：右键菜单显示状态/二维码，后台跑 WSS 服务。"""

import ctypes
import os
import subprocess
import sys
import threading
import time
import traceback

import pystray
from PIL import Image, ImageDraw, ImageOps

import clip_history
import configparser
import ui_state
import server as server_module
import ui_theme as ui

ui.enable_dpi()

APP_DIR = os.path.dirname(sys.executable) if getattr(sys, 'frozen', False) \
    else os.path.dirname(os.path.abspath(__file__))
# 日志写入用户可写目录（与 server.py 的数据目录一致）
_USER_DATA = os.path.join(os.environ.get("APPDATA") or os.path.expanduser("~"),
                          "MoVo PC")
LOG_FILE = os.path.join(_USER_DATA, "logs", "server.log")
APP_LOG_FILE = os.path.join(_USER_DATA, "logs", "app.log")


LOG_KEEP_DAYS = 30


def _prune_logs(days=LOG_KEEP_DAYS):
    """启动时清掉超过保留期的日志行（默认 30 天）。

    行首是 "YYYY-MM-DD"，按字符串比较即可，不用解析时间。
    """
    cutoff = time.strftime("%Y-%m-%d",
                           time.localtime(time.time() - days * 86400))
    logdir = os.path.join(_USER_DATA, "logs")
    for name in ("app.log", "clip.log", "clipboard_drag.log", "server.log"):
        path = os.path.join(logdir, name)
        try:
            if not os.path.exists(path):
                continue
            with open(path, encoding="utf-8", errors="replace") as f:
                keep = [ln for ln in f if ln[:10] >= cutoff]
            tmp = path + ".tmp"
            with open(tmp, "w", encoding="utf-8") as f:
                f.writelines(keep)
            os.replace(tmp, path)
        except Exception:
            pass


def applog(msg):
    """启动/退出/异常都记一行，排查"托盘突然没了"这种看不见的问题。"""
    try:
        os.makedirs(os.path.dirname(APP_LOG_FILE), exist_ok=True)
        line = "%s [pid %d] %s\n" % (time.strftime("%Y-%m-%d %H:%M:%S"),
                                      os.getpid(), msg)
        with open(APP_LOG_FILE, "a", encoding="utf-8") as f:
            f.write(line)
    except Exception:
        pass
# PyInstaller 打包后资源在 _internal（sys._MEIPASS），源码运行在 pc/ 目录
ICON_FILE = os.path.join(getattr(sys, '_MEIPASS', os.path.dirname(
    os.path.abspath(__file__))), "app_new.ico")
# 安装器（Inno Setup）靠这个命名互斥量检测运行中的旧版本
MUTEX_NAME = "MoVoPC-Mutex"
# 版本号单点：从 version.txt 读 [Version] Number（与 installer.iss 共用同一份）。
# 源码运行读 pc/version.txt；PyInstaller 打包后 datas 落在 _MEIPASS（_internal），
# 读随包带的那份；都读不到时回落兜底值，行为与旧硬编码保持一致。
# PC 版本独立演进，与手机端 App 版本号无关。
_FALLBACK_APP_VERSION = "1.27.0"


def _load_app_version():
    """从 version.txt 读版本号，读不到（文件缺失/格式坏）返回兜底值。"""
    candidates = []
    meipass = getattr(sys, '_MEIPASS', None)
    if meipass:
        candidates.append(os.path.join(meipass, "version.txt"))
    candidates.append(os.path.join(APP_DIR, "version.txt"))
    for path in candidates:
        try:
            parser = configparser.ConfigParser()
            parser.read(path, encoding="utf-8-sig")
            value = parser.get("Version", "Number", fallback="").strip()
            if value:
                return value
        except Exception:
            pass
    return _FALLBACK_APP_VERSION


APP_VERSION = _load_app_version()


def _create_app_mutex():
    """创建进程互斥量，持有至进程退出。

    返回 (handle, already_running)。已经有一个实例时 already_running=True——
    以前这里只创建不判断，导致桌面重复点击会起第二个实例：抢不到 18892 端口，
    还会把自己的剪贴板窗口锁在门外，用户看到的就是「打不开 / 不好用」。
    """
    if sys.platform != "win32":
        return None, False
    try:
        k32 = ctypes.WinDLL("kernel32", use_last_error=True)
        handle = k32.CreateMutexW(None, False, MUTEX_NAME)
        return handle, ctypes.get_last_error() == 183  # ERROR_ALREADY_EXISTS
    except Exception:
        return None, False


def _kill_stale_clip_windows():
    """清掉上一次运行/安装残留的剪贴板进程。

    剪贴板窗口有单实例锁（MoVoClipWindow-Singleton-v1），安装时主程序被关掉，
    但它的子进程可能活下来占着锁，新实例拉起的窗口会立刻自己退出 → 面板不出现。
    """
    if sys.platform != "win32":
        return
    # 必须用全路径：打包成无控制台的 GUI 程序后，靠 PATH 找 taskkill 会悄悄失败，
    # 结果旧面板活着占住单实例锁，新面板一起来就自杀（日志里"已有窗口实例在跑"）。
    tk = os.path.join(os.environ.get("SystemRoot", r"C://Windows"),
                      "System32", "taskkill.exe")
    for _ in range(3):
        try:
            r = subprocess.run([tk, "/F", "/T", "/IM", "MoVo 剪贴板.exe"],
                               capture_output=True, text=True,
                               encoding="utf-8", errors="replace",
                               creationflags=0x08000000, timeout=8)
            applog("清理剪贴板进程 rc=%s %s" % (r.returncode,
                                              (r.stdout or "").strip()[:120]))
        except Exception:
            applog("清理剪贴板进程异常:\n" + traceback.format_exc())
            return
        time.sleep(0.4)
        left = subprocess.run([tk, "/FI", "IMAGENAME eq MoVo 剪贴板.exe"],
                              capture_output=True, text=True, encoding="utf-8",
                              errors="replace", creationflags=0x08000000,
                              timeout=8).stdout or ""
        if "MoVo" not in left:
            applog("残留剪贴板进程已清空")
            return
    applog("残留剪贴板进程仍在，稍后由单实例接管")


def _warn_already_running():
    """已有实例时给一句提示，别让人以为点了没反应。"""
    try:
        ctypes.windll.user32.MessageBoxW(
            None,
            "MoVo PC 已经在运行了。\n\n请到任务栏右下角的托盘里操作"
            "（单击图标 = 历史剪贴板，右键 = 更多菜单）。",
            "MoVo PC", 0x00000040)
    except Exception:
        pass


def _update_firewall_rule(port):
    """以管理员权限更新防火墙放行规则（会弹一次 UAC）。"""
    if sys.platform != "win32":
        return
    cmd = (f'netsh advfirewall firewall delete rule name="MoVo PC" >nul 2>&1'
           f'& netsh advfirewall firewall add rule name="MoVo PC" '
           f'dir=in action=allow protocol=TCP localport={port}')
    try:
        subprocess.Popen(
            ["powershell", "-NoProfile", "-Command",
             f"Start-Process cmd -Verb RunAs -ArgumentList '/c {cmd}'"],
            creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
    except Exception:
        pass


def _load_tray_icon(running):
    """托盘用正式应用图标；未启动状态灰化半透明。"""
    try:
        img = Image.open(ICON_FILE).convert("RGBA")
        img = img.resize((64, 64), Image.LANCZOS)
        if not running:
            g = ImageOps.grayscale(img).convert("RGBA")
            alpha = img.getchannel("A").point(lambda a: int(a * 0.5))
            g.putalpha(alpha)
            return g
        return img
    except Exception:
        return _make_icon((40, 160, 90, 255) if running
                          else (120, 120, 120, 255))


def _make_icon(color):
    img = Image.new("RGBA", (64, 64), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    d.ellipse((4, 4, 60, 60), fill=color)
    d.rounded_rectangle((16, 18, 48, 50), radius=6, fill="white")
    d.rectangle((22, 26, 42, 29), fill=color)
    d.rectangle((22, 33, 42, 36), fill=color)
    d.rectangle((22, 40, 34, 43), fill=color)
    return img


ICON_IDLE = _load_tray_icon(False)
ICON_RUNNING = _load_tray_icon(True)


class TrayApp:
    def __init__(self):
        self._clip_proc = None          # 历史剪贴板悬浮窗子进程
        self.server = server_module.TextServer(
            on_log=lambda _m: None, on_status=self._on_status)
        self.icon = pystray.Icon(
            "movo-pc",
            icon=ICON_IDLE,
            title=f"MoVo PC v{APP_VERSION} — 未启动",
            menu=pystray.Menu(
                # 版本号常显：判断是不是新版一眼可见（用户要求，2026-11-16）
                pystray.MenuItem(lambda _i: f"MoVo PC v{APP_VERSION}", None,
                                 enabled=False),
                pystray.MenuItem(lambda _i: self._status_text(), None,
                                 enabled=False),
                pystray.MenuItem(lambda _i: self._addr_text(), None,
                                 enabled=False),
                pystray.Menu.SEPARATOR,
                pystray.MenuItem("显示二维码", self.show_qr),
                # 二维码只在第一次配对时扫一回，托盘图标点一下默认给剪贴板更顺手
                pystray.MenuItem("历史剪贴板", self._toggle_clip_window,
                                 default=True,
                                 checked=lambda i: self._clip_proc_alive()),
                pystray.MenuItem("本机播放", self._toggle_monitor,
                                 checked=lambda i: self.server.monitor),
                pystray.MenuItem("AI 降噪", self._toggle_denoise,
                                 checked=lambda i: self.server.denoise),
                pystray.MenuItem("送入虚拟声卡(CABLE)", self._toggle_cable,
                                 checked=lambda i: self.server.cable_route),
                pystray.MenuItem("设置端口…", self.set_port),
                pystray.MenuItem("打开日志", self.open_log),
                pystray.Menu.SEPARATOR,
                pystray.MenuItem("退出", self.quit),
            ),
        )

    def _toggle_monitor(self, _icon=None, _item=None):
        self.server.set_monitor(not self.server.monitor)

    def _toggle_denoise(self, _icon=None, _item=None):
        self.server.set_denoise(not self.server.denoise)

    def _toggle_cable(self, _icon=None, _item=None):
        self.server.set_cable_route(not self.server.cable_route)

    # ── 历史剪贴板悬浮窗 ──────────────────────────────────────────────

    def _clip_proc_alive(self):
        return self._clip_proc is not None and self._clip_proc.poll() is None

    def _start_clip_window(self):
        """拉起独立 Qt 悬浮窗；已在运行则什么都不做。"""
        if self._clip_proc_alive():
            return
        if getattr(sys, "frozen", False):
            # 打包版：悬浮窗是独立的单文件 exe。主程序绝不 import PySide6，
            # 否则打包时 Qt 与 DeepFilterNet 的 torch 会在隔离进程里冲突。
            args = [os.path.join(APP_DIR, "MoVo 剪贴板.exe")]
            flags = 0
        else:
            args = [sys.executable,
                    os.path.join(APP_DIR, "clipboard_window.py")]
            flags = getattr(subprocess, "CREATE_NO_WINDOW", 0)
        try:
            self._clip_proc = subprocess.Popen(
                args, cwd=APP_DIR, creationflags=flags)
        except Exception:
            self._clip_proc = None

    def _stop_clip_window(self):
        if self._clip_proc_alive():
            try:
                self._clip_proc.terminate()
            except Exception:
                pass
        self._clip_proc = None

    def _toggle_clip_window(self, _icon=None, _item=None):
        """菜单勾选/取消 = 开/关，并记住用户这次选择作为下次启动的默认值。"""
        if self._clip_proc_alive():
            self._stop_clip_window()
            ui_state.set_clip_auto_open(False)
            return
        ui_state.set_clip_auto_open(True)
        self._start_clip_window()

    # ── 设置端口 ──────────────────────────────────────────────────────

    def set_port(self, _icon=None, _item=None):
        threading.Thread(target=self._port_dialog, daemon=True).start()

    def _port_dialog(self):
        import tkinter as tk

        root = tk.Tk()
        ui.setup_root(root, "MoVo PC — 设置端口", 390, 268)
        root.attributes("-topmost", True)

        head = tk.Frame(root, bg=ui.BG)
        head.pack(fill="x", padx=ui.PAD_L, pady=(ui.PAD_L, ui.PAD_M))
        ui.label(head, "设置端口", size=15, bold=True).pack(anchor="w")
        ui.label(head, "修改后需在手机上重新扫码连接",
                 size=10, color=ui.TEXT_SUB).pack(anchor="w", pady=(2, 0))

        card = ui.surface(root, pad=ui.PAD_M)
        card.pack(fill="x", padx=ui.PAD_L)

        row1 = tk.Frame(card, bg=ui.SURFACE)
        row1.pack(fill="x")
        ui.label(row1, "当前端口", size=10, color=ui.TEXT_SUB,
                 bg=ui.SURFACE).pack(side="left")
        ui.label(row1, str(self.server.port), size=11, bold=True,
                 mono=True, bg=ui.SURFACE).pack(side="right")

        row2 = tk.Frame(card, bg=ui.SURFACE)
        row2.pack(fill="x", pady=(ui.PAD_M, 0))
        ui.label(row2, "新端口", size=10, color=ui.TEXT_SUB,
                 bg=ui.SURFACE).pack(side="left")
        var = tk.StringVar(value=str(self.server.port))
        ent = ui.entry(row2, textvariable=var, width=12, mono=True)
        ent.pack(side="right")
        ent.focus_set()
        ent.select_range(0, "end")

        err = ui.label(root, "端口范围 1024~65535", size=10,
                       color=ui.TEXT_WEAK)
        err.pack(fill="x", padx=ui.PAD_L, pady=(ui.PAD_S, 0))

        result = {"port": None}

        def _ok():
            try:
                port = int(var.get().strip())
            except ValueError:
                err.configure(text="请输入 1024~65535 之间的整数",
                              fg=ui.DANGER)
                return
            if not (1024 <= port <= 65535):
                err.configure(text="端口需在 1024~65535 之间", fg=ui.DANGER)
                return
            result["port"] = port
            root.destroy()

        btns = tk.Frame(root, bg=ui.BG)
        btns.pack(fill="x", padx=ui.PAD_L, pady=(ui.PAD_S, ui.PAD_L))
        ui.button(btns, "取消", root.destroy).pack(side="right")
        ui.button(btns, "确定", _ok, primary=True).pack(
            side="right", padx=(0, ui.PAD_S))
        root.bind("<Return>", lambda _e: _ok())
        root.bind("<Escape>", lambda _e: root.destroy())
        ui.fit_window(root, 390, 240)
        root.mainloop()

        port = result["port"]
        if port and port != self.server.port:
            self.server.change_port(port)
            _update_firewall_rule(port)

    # ── 托盘状态 ──────────────────────────────────────────────────────

    def _status_text(self):
        return "● 服务已启动" if self.server.running else "○ 服务未启动"

    def _addr_text(self):
        return f"wss://{self.server.ip}:{self.server.port}"

    def _on_status(self, running):
        try:
            self.icon.icon = ICON_RUNNING if running else ICON_IDLE
            self.icon.title = (
                f"MoVo PC — {self.server.ip}:{self.server.port}"
                if running else "MoVo PC — 未启动")
            self.icon.update_menu()
        except Exception:
            pass

    # ── 扫码连接 ──────────────────────────────────────────────────────

    def show_qr(self, _icon=None, _item=None):
        threading.Thread(target=self._qr_window, daemon=True).start()

    def _qr_window(self):
        import tkinter as tk

        import qrcode

        url = f"https://{self.server.ip}:{self.server.port}"
        root = tk.Tk()
        ui.setup_root(root, "MoVo PC — 扫码连接", 370, 500)

        head = tk.Frame(root, bg=ui.BG)
        head.pack(fill="x", padx=ui.PAD_L, pady=(ui.PAD_L, ui.PAD_M))
        left = tk.Frame(head, bg=ui.BG)
        left.pack(side="left")
        ui.label(left, "MoVo PC", size=16, bold=True).pack(anchor="w")
        ui.label(left, "扫码连接手机", size=10,
                 color=ui.TEXT_SUB).pack(anchor="w", pady=(2, 0))
        right = tk.Frame(head, bg=ui.BG)
        right.pack(side="right")
        ui.status_dot(right, self.server.running, bg=ui.BG).pack(
            side="left", padx=(0, 6))
        ui.label(right, "服务已启动" if self.server.running else "服务未启动",
                 size=10, color=ui.TEXT_SUB).pack(side="left")

        ui.divider(root).pack(fill="x", padx=ui.PAD_L)

        img = qrcode.make(url)
        photo, _w, _h = ui.qr_photo(img, box=240, parent=root)
        qr_label = tk.Label(root, image=photo, bg=ui.BG, bd=0)
        qr_label.image = photo
        qr_label.pack(pady=(ui.PAD_L, ui.PAD_M))

        addr = ui.surface(root, pad=ui.PAD_M)
        addr.pack(fill="x", padx=ui.PAD_L, pady=(0, ui.PAD_S))
        ui.label(addr, "连接地址", size=10, color=ui.TEXT_SUB,
                 bg=ui.SURFACE).pack(anchor="w")
        ui.label(addr, url, size=11, mono=True,
                 bg=ui.SURFACE).pack(anchor="w", pady=(3, 0))

        ui.label(root, "在手机 MoVo 中扫码添加机器", size=10,
                 color=ui.TEXT_WEAK).pack(pady=(ui.PAD_S, 0))

        def _copy():
            root.clipboard_clear()
            root.clipboard_append(url)

        btns = tk.Frame(root, bg=ui.BG)
        btns.pack(fill="x", padx=ui.PAD_L, pady=ui.PAD_L)
        ui.button(btns, "关闭", root.destroy).pack(side="right")
        ui.button(btns, "复制地址", _copy, primary=True).pack(
            side="right", padx=(0, ui.PAD_S))
        ui.fit_window(root, 370, 520)
        root.mainloop()

    # ── 运行日志 ──────────────────────────────────────────────────────

    def open_log(self, _icon=None, _item=None):
        threading.Thread(target=self._log_window, daemon=True).start()

    def _log_window(self):
        import tkinter as tk

        root = tk.Tk()
        ui.setup_root(root, "MoVo PC — 运行日志", 780, 520, resizable=True)

        head = tk.Frame(root, bg=ui.BG)
        head.pack(fill="x", padx=ui.PAD_L, pady=(ui.PAD_L, ui.PAD_S))
        ui.label(head, "运行日志", size=15, bold=True).pack(side="left")
        src = ui.label(head, "", size=9, color=ui.TEXT_WEAK)
        src.pack(side="left", padx=ui.PAD_M)

        frame, txt = ui.scrolled_text(root, height=20, width=88)
        frame.pack(fill="both", expand=True, padx=ui.PAD_L,
                   pady=(0, ui.PAD_S))

        def _resolve_log():
            # 打包版可能写在安装目录，用户数据目录那份才是源码版路径；
            # 两份都在时取最后写入时间最新的那份。
            installed = os.path.join(APP_DIR, "logs", "server.log")
            found = []
            for p in (LOG_FILE, installed):
                try:
                    if os.path.exists(p) and os.path.getsize(p) > 0:
                        found.append((os.path.getmtime(p), p))
                except OSError:
                    pass
            return max(found)[1] if found else LOG_FILE

        def refresh():
            path = _resolve_log()
            src.configure(text=path)
            try:
                with open(path, "r", encoding="utf-8",
                          errors="replace") as f:
                    lines = f.readlines()
                content = "".join(lines[-400:]) or "（暂无日志）"
            except Exception as e:
                content = f"读取失败：{e}"
            ui.set_text(txt, content)

        btns = tk.Frame(root, bg=ui.BG)
        btns.pack(fill="x", padx=ui.PAD_L, pady=(0, ui.PAD_L))
        ui.button(btns, "关闭", root.destroy).pack(side="right")
        ui.button(btns, "刷新", refresh, primary=True).pack(
            side="right", padx=(0, ui.PAD_S))
        refresh()
        ui.fit_window(root, 780, 480)
        root.mainloop()

    def quit(self, _icon=None, _item=None):
        if self._clip_proc_alive():
            try:
                self._clip_proc.terminate()
            except Exception:
                pass
            self._clip_proc = None
        try:
            self.server.stop()
        except Exception:
            pass
        self.icon.stop()

    def run(self):
        applog("run(): 清理残留剪贴板进程")
        _kill_stale_clip_windows()
        applog("run(): 启动 WSS 服务")
        self.server.start()
        # 首次运行预置 5 条功能说明（只写一次；放在拉起窗口之前，
        # 保证悬浮窗第一次加载就能看到，不用等 800ms 轮询）
        try:
            clip_history.seed_features_once()
        except Exception:
            pass
        # 默认开启悬浮窗；用户手动关过（X 或托盘取消勾选）就记住，
        # 下次启动不再自动弹；手动勾回来则恢复默认开启。
        if ui_state.get_clip_auto_open():
            applog("run(): 拉起剪贴板悬浮窗")
            self._start_clip_window()
        applog("run(): 进入托盘消息循环")
        try:
            self.icon.run()
        finally:
            applog("run(): 托盘消息循环结束，主进程即将退出")


if __name__ == "__main__":
    from multiprocessing import freeze_support
    freeze_support()  # 音频输出子进程（PyInstaller 冻结环境必需）
    def _hook(exc_type, exc, tb):
        applog("未捕获异常:\n" + "".join(traceback.format_exception(exc_type, exc, tb)))

    sys.excepthook = _hook
    try:
        threading.excepthook = lambda a: applog(
            "线程异常 " + str(a.thread) + ": " + "".join(
                traceback.format_exception(a.exc_type, a.exc_value, a.exc_traceback)))
    except Exception:
        pass

    _prune_logs()
    _mutex, _already = _create_app_mutex()
    applog("启动 v%s  frozen=%s 已有实例=%s" % (
        APP_VERSION, getattr(sys, "frozen", False), _already))
    if _already:
        applog("检测到已有实例，提示后退出")
        _warn_already_running()
        sys.exit(0)
    try:
        TrayApp().run()
    except BaseException:
        applog("主流程异常:\n" + traceback.format_exc())
        raise
    finally:
        applog("main() 结束")
