"""拖放失败兜底：把文本自动粘贴到「拖放落点」那个窗口。

为什么需要：
    记事本、部分浏览器输入框、少数自绘控件不接受 OLE 文本拖放。
    QDrag.exec() 会返回 IgnoreAction（或语义可疑的 MoveAction），
    但屏幕上什么都没发生，用户以为拖过去了。

调用时机（很关键）：
    必须在 exec() 返回后、且确认鼠标左键已经松开时调用。
    Esc 取消拖放时左键仍处于按下状态，此时绝不能粘贴——否则会把
    文本打进用户根本没瞄准的窗口。

策略（由轻到重，失败即降级）：
    1. 落点窗口是本进程自己的窗口 → 直接跳过；
    2. 直接给目标线程的焦点控件发 WM_PASTE（记事本/Edit/RichEdit 都吃）；
    3. 不行就把目标窗口抢到前台，用 SendInput 发 Ctrl+V；
    4. 还不行就返回 False，交给上层提示“请按 Ctrl+V”。
"""

import ctypes
import time
from ctypes import wintypes

user32 = ctypes.WinDLL("user32", use_last_error=True)
kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
ole32 = ctypes.WinDLL("ole32")

WM_PASTE = 0x0302
GA_ROOT = 2
SMTO_ABORTIFHUNG = 0x0002

VK_CONTROL = 0x11
VK_V = 0x56
INPUT_KEYBOARD = 1
KEYEVENTF_KEYUP = 0x0002

CF_UNICODETEXT = 13


_EDIT_PREFIXES = ("EDIT", "TEXTBOX")


def _is_edit_like(cls):
    """Win32 里编辑框的类名五花八门：Edit / RichEdit20W / RichEditD2DPT /
    WindowsForms10.EDIT.app.0.xxx / TEdit …… 统一按“类名含 EDIT”判定。"""
    return any(tag in (cls or "").upper() for tag in _EDIT_PREFIXES)



class _KEYBDINPUT(ctypes.Structure):
    _fields_ = [("wVk", wintypes.WORD), ("wScan", wintypes.WORD),
                ("dwFlags", wintypes.DWORD), ("time", wintypes.DWORD),
                ("dwExtraInfo", ctypes.POINTER(ctypes.c_ulong))]


class _INPUT(ctypes.Structure):
    class _U(ctypes.Union):
        _fields_ = [("ki", _KEYBDINPUT)]

    _anonymous_ = ("u",)
    _fields_ = [("type", wintypes.DWORD), ("u", _U)]


class _GUITHREADINFO(ctypes.Structure):
    _fields_ = [("cbSize", wintypes.DWORD), ("flags", wintypes.DWORD),
                ("hwndActive", wintypes.HWND), ("hwndFocus", wintypes.HWND),
                ("hwndCapture", wintypes.HWND), ("hwndMenuOwner", wintypes.HWND),
                ("hwndMoveSize", wintypes.HWND), ("hwndCaret", wintypes.HWND),
                ("rcCaret", wintypes.RECT)]


def _class_name(hwnd):
    buf = ctypes.create_unicode_buffer(256)
    user32.GetClassNameW(hwnd, buf, 256)
    return buf.value or ""


def _title(hwnd):
    buf = ctypes.create_unicode_buffer(256)
    user32.GetWindowTextW(hwnd, buf, 256)
    return buf.value or ""


def window_at_cursor():
    """返回鼠标所在位置的顶层窗口 hwnd（没有则 0）。"""
    pt = wintypes.POINT()
    user32.GetCursorPos(ctypes.byref(pt))
    hwnd = user32.WindowFromPoint(pt)
    if not hwnd:
        return 0
    root = user32.GetAncestor(hwnd, GA_ROOT)
    return root or hwnd


def left_button_down():
    """左键是否仍按着：Esc 中途取消拖放时用它和“真的放下”区分开。"""
    return bool(user32.GetAsyncKeyState(0x01) & 0x8000)


def _clipboard_text():
    """读当前系统剪贴板的纯文本（读不到返回 None）。"""
    if not user32.OpenClipboard(None):
        return None
    try:
        handle = user32.GetClipboardData(CF_UNICODETEXT)
        if not handle:
            return None
        ptr = kernel32.GlobalLock(handle)
        if not ptr:
            return None
        try:
            return ctypes.wstring_at(ptr)
        finally:
            kernel32.GlobalUnlock(handle)
    finally:
        user32.CloseClipboard()


def flush_clipboard():
    """把本进程持有的“惰性”剪贴板数据真正写进系统剪贴板。

    Qt 只把 IDataObject 交给 OLE，数据是随用随取的：目标进程收到 WM_PASTE
    回调取数据时要反过来调回我们进程，而这时我们正卡在 SendMessage 里，
    于是谁都动不了，结果是“粘贴成功但屏幕上没字”。OleFlushClipboard 会
    让 OLE 当场把数据渲染成真实内存块，目标进程就不再需要回调我们。
    """
    try:
        return ole32.OleFlushClipboard() == 0
    except Exception:
        return False


def _focused_child(hwnd):
    """取目标窗口所属线程当前的焦点控件（记事本的编辑区就在这）。"""
    pid = wintypes.DWORD()
    tid = user32.GetWindowThreadProcessId(hwnd, ctypes.byref(pid))
    if not tid:
        return 0
    gti = _GUITHREADINFO()
    gti.cbSize = ctypes.sizeof(_GUITHREADINFO)
    if not user32.GetGUIThreadInfo(tid, ctypes.byref(gti)):
        return 0
    return gti.hwndFocus or 0


def _send_wm_paste(hwnd):
    result = ctypes.c_size_t()
    ok = user32.SendMessageTimeoutW(hwnd, WM_PASTE, 0, 0,
                                    SMTO_ABORTIFHUNG, 300,
                                    ctypes.byref(result))
    return bool(ok)


def _send_ctrl_v():
    seq = []
    for vk, up in ((VK_CONTROL, False), (VK_V, False),
                   (VK_V, True), (VK_CONTROL, True)):
        ev = _INPUT(type=INPUT_KEYBOARD)
        ev.ki.wVk = vk
        ev.ki.wScan = 0
        ev.ki.dwFlags = KEYEVENTF_KEYUP if up else 0
        seq.append(ev)
    arr = (_INPUT * len(seq))(*seq)
    sent = user32.SendInput(len(seq), arr, ctypes.sizeof(_INPUT))
    return sent == len(seq)


def _alt_tap():
    """空按一下 ALT 再抬起。系统据此认为本线程刚有键盘输入，
    从而放行 SetForegroundWindow（微软文档里的经典绕法）。"""
    for flags in (0, KEYEVENTF_KEYUP):
        ev = _INPUT(type=INPUT_KEYBOARD)
        ev.ki.wVk = 0x12          # VK_MENU
        ev.ki.wScan = 0
        ev.ki.dwFlags = flags
        user32.SendInput(1, ctypes.byref(ev), ctypes.sizeof(_INPUT))


def _force_foreground(hwnd):
    """抢前台：自己刚处理过输入，通常能成；不成再用 ALT + AttachThreadInput 兜。"""
    if user32.GetForegroundWindow() == hwnd:
        return True
    if user32.SetForegroundWindow(hwnd):
        time.sleep(0.05)
        if user32.GetForegroundWindow() == hwnd:
            return True
    _alt_tap()
    if user32.SetForegroundWindow(hwnd):
        time.sleep(0.05)
        if user32.GetForegroundWindow() == hwnd:
            return True
    fg = user32.GetForegroundWindow()
    if not fg:
        return False
    tid_fg = user32.GetWindowThreadProcessId(fg, None)
    tid_me = kernel32.GetCurrentThreadId()
    attached = user32.AttachThreadInput(tid_me, tid_fg, True)
    try:
        user32.BringWindowToTop(hwnd)
        user32.SetForegroundWindow(hwnd)
        time.sleep(0.05)
    finally:
        if attached:
            user32.AttachThreadInput(tid_me, tid_fg, False)
    return user32.GetForegroundWindow() == hwnd


def _find_edit_child(hwnd):
    """在目标窗口里翻出第一个可见的编辑控件。

    为什么需要：目标窗口不是前台时（拖放刚结束，前台还在我们面板上），
    它所属线程的 hwndFocus 是空的，`_focused_child` 拿不到东西；
    而 WM_PASTE 只有编辑控件自己会处理，发给记事本顶层窗口（Notepad 类）
    毫无反应——SendMessage 却一样返回成功，于是造成「粘贴成功但没字」。
    """
    found = []

    @ctypes.WINFUNCTYPE(wintypes.BOOL, wintypes.HWND, wintypes.LPARAM)
    def _cb(child, _lparam):
        if user32.IsWindowVisible(child) and _is_edit_like(_class_name(child)):
            found.append(child)
            return False  # 找到一个就够，停止枚举
        return True

    user32.EnumChildWindows(hwnd, _cb, 0)
    return found[0] if found else 0


def paste_into(hwnd, own_hwnds=()):
    """把系统剪贴板内容粘到 hwnd。返回 (ok, 说明字符串)。"""
    if not hwnd:
        return False, "no-target"
    if hwnd in (int(h) for h in own_hwnds):
        return False, "self"

    cls = _class_name(hwnd)
    info = f"{cls}|{_title(hwnd)[:24]}"

    # 1) 编辑控件直接吃 WM_PASTE，不打扰前台，最稳。
    #    先看目标线程的焦点控件；没有焦点（窗口不在前台）就自己翻子窗口。
    edit = _focused_child(hwnd)
    if not edit or not _is_edit_like(_class_name(edit)):
        edit = _find_edit_child(hwnd)
    if edit and _send_wm_paste(edit):
        return True, f"wm_paste:{_class_name(edit)}|{_title(hwnd)[:24]}"

    # 2) 抢前台 + Ctrl+V
    if _force_foreground(hwnd):
        time.sleep(0.06)
        if _send_ctrl_v():
            return True, f"ctrlc-v:{info}"

    # 3) 最后一搏：给顶层窗口本身发 WM_PASTE（多数窗口不处理，留作兜底）
    if _send_wm_paste(hwnd):
        return True, f"wm_paste-root:{info}"
    return False, f"failed:{info}"


def auto_paste(own_hwnds=()):
    """定位落点窗口并粘贴。返回 (ok, 说明)。"""
    hwnd = window_at_cursor()
    return paste_into(hwnd, own_hwnds)
