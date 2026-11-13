"""UI 状态持久化：主程序与历史剪贴板悬浮窗共用的轻量开关。

刻意不写进 config.json —— 那份由服务进程整文件覆盖写（server.save_config），
两个进程同时写会互相抹掉字段。这里单独一个 ui_state.json，原子写，
主配置一个字节都不碰。
"""

import json
import os

_USER_DATA = os.path.join(
    os.environ.get("APPDATA") or os.path.expanduser("~"), "MoVo PC")
STATE_FILE = os.path.join(_USER_DATA, "ui_state.json")


def _read():
    try:
        with open(STATE_FILE, "r", encoding="utf-8") as f:
            data = json.load(f)
        return data if isinstance(data, dict) else {}
    except Exception:
        return {}


def _write(data):
    try:
        os.makedirs(os.path.dirname(STATE_FILE), exist_ok=True)
        tmp = STATE_FILE + ".tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump(data, f, ensure_ascii=False, indent=2)
        os.replace(tmp, STATE_FILE)
    except Exception:
        pass


def get_clip_auto_open():
    """悬浮窗是否随主程序自动打开。首次安装默认 True。"""
    return bool(_read().get("clip_auto_open", True))


def set_clip_auto_open(value):
    """记住用户手动关闭（False）或手动勾选回来（True）。"""
    d = _read()
    d["clip_auto_open"] = bool(value)
    _write(d)
