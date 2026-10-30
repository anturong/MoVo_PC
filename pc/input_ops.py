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
