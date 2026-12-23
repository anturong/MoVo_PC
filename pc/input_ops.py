"""文字粘贴与按键注入（Windows）。"""

import ctypes
import threading
import time
from ctypes import wintypes

import keyboard

_CF_UNICODETEXT = 13
_GMEM_MOVEABLE = 0x0002

# Remote-toolbar key ids → keyboard module key names.
_KEY_ALIASES = {
    "esc": "esc", "tab": "tab", "enter": "enter", "backspace": "backspace",
    "delete": "delete", "left": "left", "up": "up", "down": "down",
    "right": "right", "home": "home", "end": "end",
    "pgup": "page up", "pgdn": "page down",
}

# Punctuation addressed by its unshifted base key when a modifier is held.
_SHIFTED_BASE = {
    "!": "1", "@": "2", "#": "3", "$": "4", "%": "5", "^": "6",
    "&": "7", "*": "8", "(": "9", ")": "0", "_": "-", "+": "=",
    "{": "[", "}": "]", "|": "\\", ":": ";", '"': "'", "<": ",",
    ">": ".", "?": "/", "~": "`",
}


def combo_for(key, mods):
    name = _KEY_ALIASES.get(key, key)
    mods = list(mods)
    if len(name) == 1 and name.isupper():
        name = name.lower()
        if "shift" not in mods:
            mods.append("shift")
    if len(name) == 1 and name in _SHIFTED_BASE:
        name = _SHIFTED_BASE[name]
        if "shift" not in mods:
            mods.append("shift")
    return "+".join([*mods, name])


def _clipboard_get_text():
    u32 = ctypes.WinDLL("user32", use_last_error=True)
    k32 = ctypes.WinDLL("kernel32", use_last_error=True)
    u32.OpenClipboard.argtypes = [wintypes.HWND]
    u32.OpenClipboard.restype = wintypes.BOOL
    u32.GetClipboardData.argtypes = [wintypes.UINT]
    u32.GetClipboardData.restype = ctypes.c_void_p
    u32.CloseClipboard.restype = wintypes.BOOL
    k32.GlobalLock.argtypes = [ctypes.c_void_p]
    k32.GlobalLock.restype = ctypes.c_void_p
    k32.GlobalUnlock.argtypes = [ctypes.c_void_p]
    if not u32.OpenClipboard(None):
        return None
    try:
        h = u32.GetClipboardData(_CF_UNICODETEXT)
        if not h:
            return None
        p = k32.GlobalLock(h)
        if not p:
            return None
        try:
            return ctypes.wstring_at(p)
        finally:
            k32.GlobalUnlock(h)
    finally:
        u32.CloseClipboard()


def _clipboard_set_text(text):
    u32 = ctypes.WinDLL("user32", use_last_error=True)
    k32 = ctypes.WinDLL("kernel32", use_last_error=True)
    u32.OpenClipboard.argtypes = [wintypes.HWND]
    u32.OpenClipboard.restype = wintypes.BOOL
    u32.EmptyClipboard.restype = wintypes.BOOL
    u32.SetClipboardData.argtypes = [wintypes.UINT, ctypes.c_void_p]
    u32.SetClipboardData.restype = ctypes.c_void_p
    u32.CloseClipboard.restype = wintypes.BOOL
    k32.GlobalAlloc.argtypes = [wintypes.UINT, ctypes.c_size_t]
    k32.GlobalAlloc.restype = ctypes.c_void_p
    k32.GlobalLock.argtypes = [ctypes.c_void_p]
    k32.GlobalLock.restype = ctypes.c_void_p
    k32.GlobalUnlock.argtypes = [ctypes.c_void_p]
    data = (text + "\0").encode("utf-16-le")
    if not u32.OpenClipboard(None):
        return False
    try:
        if not u32.EmptyClipboard():
            return False
        h = k32.GlobalAlloc(_GMEM_MOVEABLE, len(data))
        if not h:
            return False
        p = k32.GlobalLock(h)
        if not p:
            return False
        try:
            ctypes.memmove(p, data, len(data))
        finally:
            k32.GlobalUnlock(h)
        return bool(u32.SetClipboardData(_CF_UNICODETEXT, h))
    finally:
        u32.CloseClipboard()


_paste_lock = threading.Lock()
_paste_last = 0.0


def paste_text(text):
    """经剪贴板粘贴文本；失败时退回逐字符输入。

    剪贴板是全局的，粘贴又是异步的：目标程序还没处理上一条 Ctrl+V，
    剪贴板已被下一段覆盖，就会重复最后一段、丢掉中间段。所以粘贴必须
    串行并留出间隔。
    """
    global _paste_last
    if not text:
        return
    with _paste_lock:
        gap = time.time() - _paste_last
        if gap < 0.25:
            time.sleep(0.25 - gap)
        previous = _clipboard_get_text()
        if not _clipboard_set_text(text):
            keyboard.write(text)
            _paste_last = time.time()
            return
        keyboard.press_and_release("ctrl+v")
        _paste_last = time.time()
        if previous:
            threading.Timer(
                0.6, _restore_clipboard, args=(previous, text)).start()


def _restore_clipboard(previous, text):
    with _paste_lock:
        try:
            if _clipboard_get_text() == text:
                _clipboard_set_text(previous)
        except Exception:
            pass


def clipboard_text():
    """读取当前剪贴板文本（剪贴板同步用）；失败返回 None。"""
    try:
        return _clipboard_get_text()
    except Exception:
        return None


def send_combo(combo):
    keyboard.press_and_release(combo)


# ── 鼠标注入（触控板：指针相对移动 / 滚轮 / 左右中键）────────────────────
# PC 模式没有蓝牙 HID 链路，手机触控板的指针事件只能走 WSS，由这里注入。
# 协议（与手机端约定，勿改）：{"type":"mouse","dx":float,"dy":float,
# "wheel":int,"buttons":int}；buttons 位 1=左 2=右 4=中（与 HID 习惯一致）。
#
# 关键点：手机每帧位移只有几十像素甚至 0.5 像素，int() 截断会把慢速拖动
# 整段吃掉（指针纹丝不动），所以小数余量必须跨帧累加，不能一次舍入清零。

_INPUT_MOUSE = 0
_MOUSEEVENTF_MOVE = 0x0001
_MOUSEEVENTF_LEFTDOWN = 0x0002
_MOUSEEVENTF_LEFTUP = 0x0004
_MOUSEEVENTF_RIGHTDOWN = 0x0008
_MOUSEEVENTF_RIGHTUP = 0x0010
_MOUSEEVENTF_MIDDLEDOWN = 0x0020
_MOUSEEVENTF_MIDDLEUP = 0x0040
_MOUSEEVENTF_WHEEL = 0x0800
_WHEEL_DELTA = 120

# buttons 位 → (按下标志, 抬起标志)
_BUTTON_FLAGS = {
    1: (_MOUSEEVENTF_LEFTDOWN, _MOUSEEVENTF_LEFTUP),
    2: (_MOUSEEVENTF_RIGHTDOWN, _MOUSEEVENTF_RIGHTUP),
    4: (_MOUSEEVENTF_MIDDLEDOWN, _MOUSEEVENTF_MIDDLEUP),
}


class _MOUSEINPUT(ctypes.Structure):
    _fields_ = [
        ("dx", wintypes.LONG),
        ("dy", wintypes.LONG),
        ("mouseData", wintypes.DWORD),
        ("dwFlags", wintypes.DWORD),
        ("time", wintypes.DWORD),
        ("dwExtraInfo", ctypes.c_void_p),
    ]


class _INPUT(ctypes.Structure):
    class _I(ctypes.Union):
        _fields_ = [("mi", _MOUSEINPUT)]

    _fields_ = [("type", wintypes.DWORD), ("i", _I)]


_user32 = None


def _send_input_api():
    """懒加载 user32.SendInput（声明 argtypes 以免 x64 下结构体被截断）。"""
    global _user32
    if _user32 is None:
        u32 = ctypes.WinDLL("user32", use_last_error=True)
        u32.SendInput.argtypes = [
            wintypes.UINT, ctypes.POINTER(_INPUT), ctypes.c_int]
        u32.SendInput.restype = wintypes.UINT
        _user32 = u32
    return _user32


def _mouse_input(dx=0, dy=0, data=0, flags=0):
    inp = _INPUT()
    inp.type = _INPUT_MOUSE
    inp.i.mi.dx = int(dx)
    inp.i.mi.dy = int(dy)
    # mouseData 是 DWORD，滚轮量是有符号值，先按 32 位补码塞进去
    inp.i.mi.mouseData = int(data) & 0xFFFFFFFF
    inp.i.mi.dwFlags = flags
    inp.i.mi.time = 0
    inp.i.mi.dwExtraInfo = None
    return inp


def _send_inputs(items):
    if not items:
        return 0
    arr = (_INPUT * len(items))(*items)
    try:
        return int(_send_input_api().SendInput(
            len(items), arr, ctypes.sizeof(_INPUT)))
    except Exception:
        return 0


_rem_lock = threading.Lock()
_rem_x = 0.0   # 待发的小数余量（像素）
_rem_y = 0.0
_btn_lock = threading.Lock()
_btn_mask = 0  # 已按下的键位（只在状态变化时发 down/up）


def move_mouse(dx, dy):
    """相对移动指针；小数余量跨帧累加，返回本次实际发出的整数像素。"""
    global _rem_x, _rem_y
    # 单帧异常大的跳变（如手机缩放比例换算错）钳一下，避免指针瞬移丢窗
    dx = max(-4000.0, min(4000.0, float(dx or 0)))
    dy = max(-4000.0, min(4000.0, float(dy or 0)))
    with _rem_lock:
        _rem_x += dx
        _rem_y += dy
        ix = int(_rem_x)  # 向零截断：|余量| < 1，不会累积漂移
        iy = int(_rem_y)
        _rem_x -= ix
        _rem_y -= iy
    if ix or iy:
        _send_inputs([_mouse_input(ix, iy, 0, _MOUSEEVENTF_MOVE)])
    return ix, iy


def mouse_buttons(mask):
    """按位设置按键状态 1=左 2=右 4=中；只在状态变化时发 down/up。"""
    global _btn_mask
    target = int(mask or 0) & 0x7
    with _btn_lock:
        old = _btn_mask
        _btn_mask = target
    items = []
    for bit, (down_flag, up_flag) in _BUTTON_FLAGS.items():
        was = bool(old & bit)
        now = bool(target & bit)
        if now and not was:
            items.append(_mouse_input(0, 0, 0, down_flag))
        elif was and not now:
            items.append(_mouse_input(0, 0, 0, up_flag))
    if items:
        _send_inputs(items)
    return target


def mouse_wheel(lines):
    """垂直滚轮；lines 为正=向上滚，单位=行（HID 习惯 120 一格）。"""
    try:
        steps = int(round(float(lines or 0)))
    except (TypeError, ValueError):
        return 0
    if not steps:
        return 0
    # 一次事件通常只有 ±1 行，多个行数用一条事件累加即可
    _send_inputs([_mouse_input(
        0, 0, steps * _WHEEL_DELTA, _MOUSEEVENTF_WHEEL)])
    return steps


def release_all_buttons():
    """断开/异常时兜底松开所有键，避免左键卡住变成一直拖拽。"""
    return mouse_buttons(0)


def mouse_event_payload(dx=0.0, dy=0.0, wheel=0, buttons=0):
    """鼠标消息统一入口：先移动、再滚轮、最后按键状态。

    任何一步失败都不向上抛（WS 分支只记日志），返回本次实际执行的摘要。
    """
    moved = (0, 0)
    try:
        moved = move_mouse(dx, dy)
    except Exception:
        pass
    rolled = 0
    if wheel:
        try:
            rolled = mouse_wheel(wheel)
        except Exception:
            pass
    held = 0
    try:
        held = mouse_buttons(buttons)
    except Exception:
        pass
    return {"dx": moved[0], "dy": moved[1], "wheel": rolled,
            "buttons": held}
