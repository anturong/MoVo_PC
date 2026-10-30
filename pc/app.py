"""MoVo PC 托盘入口：右键菜单显示状态/二维码，后台跑 WSS 服务。"""

import ctypes
import os
import subprocess
import sys
import threading

import pystray
from PIL import Image, ImageDraw, ImageOps

import server as server_module

APP_DIR = os.path.dirname(sys.executable) if getattr(sys, 'frozen', False) \
    else os.path.dirname(os.path.abspath(__file__))
# 日志写入用户可写目录（与 server.py 的数据目录一致）
_USER_DATA = os.path.join(os.environ.get("APPDATA") or os.path.expanduser("~"),
                          "MoVo PC")
LOG_FILE = os.path.join(_USER_DATA, "logs", "server.log")
# PyInstaller 打包后资源在 _internal（sys._MEIPASS），源码运行在 pc/ 目录
ICON_FILE = os.path.join(getattr(sys, '_MEIPASS', os.path.dirname(
    os.path.abspath(__file__))), "app_new.ico")
# 安装器（Inno Setup）靠这个命名互斥量检测运行中的旧版本
MUTEX_NAME = "MoVoPC-Mutex"


def _create_app_mutex():
    """创建进程互斥量，持有至进程退出（供安装器检测）。"""
    if sys.platform == "win32":
        try:
            ctypes.windll.kernel32.CreateMutexW(None, False, MUTEX_NAME)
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
        self.server = server_module.TextServer(
            on_log=lambda _m: None, on_status=self._on_status)
        self.icon = pystray.Icon(
            "movo-pc",
            icon=ICON_IDLE,
            title="MoVo PC — 未启动",
            menu=pystray.Menu(
                pystray.MenuItem(lambda _i: self._status_text(), None,
                                 enabled=False),
                pystray.MenuItem(lambda _i: self._addr_text(), None,
                                 enabled=False),
                pystray.Menu.SEPARATOR,
                pystray.MenuItem("显示二维码", self.show_qr, default=True),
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

    def set_port(self, _icon=None, _item=None):
        threading.Thread(target=self._port_dialog, daemon=True).start()

    def _port_dialog(self):
        import tkinter as tk
        from tkinter import simpledialog

        root = tk.Tk()
        root.withdraw()
        root.attributes("-topmost", True)
        port = simpledialog.askinteger(
            "MoVo PC — 设置端口",
            f"当前端口：{self.server.port}\n"
            "输入新的端口号 (1024~65535)：\n"
            "修改后需在手机上重新扫码连接。",
            parent=root, minvalue=1024, maxvalue=65535,
            initialvalue=self.server.port)
        root.destroy()
        if port and port != self.server.port:
            self.server.change_port(port)
            _update_firewall_rule(port)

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

    def show_qr(self, _icon=None, _item=None):
        threading.Thread(target=self._qr_window, daemon=True).start()

    def _qr_window(self):
        import tkinter as tk

        import qrcode
        from PIL import ImageTk

        url = f"https://{self.server.ip}:{self.server.port}"
        img = qrcode.make(url).resize((280, 280))
        root = tk.Tk()
        root.title("MoVo PC — 扫码连接")
        root.resizable(False, False)
        photo = ImageTk.PhotoImage(img)
        label = tk.Label(root, image=photo)
        label.image = photo
        label.pack(padx=16, pady=(16, 8))
        tk.Label(root, text=url, font=("Segoe UI", 12)).pack(pady=(0, 16))
        root.attributes("-topmost", True)
        root.mainloop()

    def open_log(self, _icon=None, _item=None):
        if not os.path.exists(LOG_FILE):
            os.makedirs(os.path.dirname(LOG_FILE), exist_ok=True)
            open(LOG_FILE, "a", encoding="utf-8").close()
        if sys.platform == "win32":
            os.startfile(LOG_FILE)
        else:
            subprocess.Popen(["xdg-open", LOG_FILE])

    def quit(self, _icon=None, _item=None):
        try:
            self.server.stop()
        except Exception:
            pass
        self.icon.stop()

    def run(self):
        self.server.start()
        self.icon.run()


if __name__ == "__main__":
    from multiprocessing import freeze_support
    freeze_support()  # 音频输出子进程（PyInstaller 冻结环境必需）
    _create_app_mutex()
    TrayApp().run()
