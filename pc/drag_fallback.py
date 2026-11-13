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

WM_PASTE = 0x0302
WM_LBUTTONDOWN = 0x0201
WM_LBUTTONUP = 0x0202
MK_LBUTTON = 0x0001
WM_GETTEXT = 0x000D
WM_GETTEXTLENGTH = 0x000E
GA_ROOT = 2
SMTO_ABORTIFHUNG = 0x0002

VK_CONTROL = 0x11
VK_V = 0x56
INPUT_KEYBOARD = 1
KEYEVENTF_KEYUP = 0x0002

CF_UNICODETEXT = 13
GMEM_MOVEABLE = 0x0002

# 句柄类返回值必须显式声明成 64 位，否则 ctypes 默认按 int(32 位) 截断，
# GlobalLock 拿到的就是坏指针（表现为「剪贴板读出来是空」的假象）。
user32.GetClipboardData.restype = wintypes.HANDLE
user32.SetClipboardData.restype = wintypes.HANDLE
user32.SetClipboardData.argtypes = (wintypes.UINT, wintypes.HANDLE)
kernel32.GlobalAlloc.restype = wintypes.HGLOBAL
kernel32.GlobalAlloc.argtypes = (wintypes.UINT, ctypes.c_size_t)
kernel32.GlobalLock.restype = ctypes.c_void_p
kernel32.GlobalLock.argtypes = (wintypes.HGLOBAL,)
kernel32.GlobalUnlock.argtypes = (wintypes.HGLOBAL,)
kernel32.GlobalFree.restype = wintypes.HANDLE
kernel32.GlobalFree.argtypes = (wintypes.HGLOBAL,)
user32.SendMessageW.restype = ctypes.c_ssize_t
user32.SendMessageW.argtypes = (wintypes.HWND, wintypes.UINT,
                               ctypes.c_size_t, ctypes.c_ssize_t)
user32.WindowFromPoint.restype = wintypes.HWND
user32.WindowFromPoint.argtypes = (wintypes.POINT,)
user32.ScreenToClient.restype = wintypes.BOOL
user32.ScreenToClient.argtypes = (wintypes.HWND, ctypes.POINTER(wintypes.POINT))
user32.PostMessageW.restype = wintypes.BOOL
user32.PostMessageW.argtypes = (wintypes.HWND, wintypes.UINT,
                                ctypes.c_size_t, ctypes.c_ssize_t)
user32.GetAncestor.restype = wintypes.HWND
user32.GetAncestor.argtypes = (wintypes.HWND, wintypes.UINT)


_EDIT_PREFIXES = ("EDIT", "TEXTBOX")

_TRACE = []


def _t(msg):
    """记一句调试轨迹，由调用方 take_trace() 取走写进日志。"""
    _TRACE.append(msg)


def take_trace():
    out = " ".join(_TRACE)
    del _TRACE[:]
    return out


def _is_edit_like(cls):
    """Win32 里编辑框的类名五花八门：Edit / RichEdit20W / RichEditD2DPT /
    WindowsForms10.EDIT.app.0.xxx / TEdit …… 统一按“类名含 EDIT”判定。"""
    return any(tag in (cls or "").upper() for tag in _EDIT_PREFIXES)



class _KEYBDINPUT(ctypes.Structure):
    _fields_ = [("wVk", wintypes.WORD), ("wScan", wintypes.WORD),
                ("dwFlags", wintypes.DWORD), ("time", wintypes.DWORD),
                ("dwExtraInfo", ctypes.POINTER(ctypes.c_ulong))]


class _MOUSEINPUT(ctypes.Structure):
    _fields_ = [("dx", wintypes.LONG), ("dy", wintypes.LONG),
                ("mouseData", wintypes.DWORD), ("dwFlags", wintypes.DWORD),
                ("time", wintypes.DWORD), ("dwExtraInfo", ctypes.c_size_t)]


class _INPUT(ctypes.Structure):
    class _U(ctypes.Union):
        _fields_ = [("ki", _KEYBDINPUT), ("mi", _MOUSEINPUT)]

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


def _deep_child_at_cursor():
    """鼠标位置最深的那个子窗口。Chromium 的渲染窗口
    （Chrome_RenderWidgetHostHWND）就在这一层，它才吃 WM_PASTE。"""
    pt = wintypes.POINT()
    user32.GetCursorPos(ctypes.byref(pt))
    return user32.WindowFromPoint(pt)


def _click_in(hwnd):
    """在鼠标当前位置给 hwnd 发一次左键点击。

    作用：把插入符放到「用户松手的那个点」。抢前台之后编辑框的光标会回到
    开头，多行文本就会贴到最上面——必须先用落点这一下把 caret 定回来。
    """
    pt = wintypes.POINT()
    user32.GetCursorPos(ctypes.byref(pt))
    user32.ScreenToClient(hwnd, ctypes.byref(pt))
    lp = ((pt.y & 0xFFFF) << 16) | (pt.x & 0xFFFF)
    user32.PostMessageW(hwnd, WM_LBUTTONDOWN, MK_LBUTTON, lp)
    user32.PostMessageW(hwnd, WM_LBUTTONUP, 0, lp)
    time.sleep(0.05)


def _read_text(hwnd):
    """读编辑控件的文本，用来确认粘贴是不是真的生效了。"""
    n = user32.SendMessageW(hwnd, WM_GETTEXTLENGTH, 0, 0)
    if not n or n < 0:
        return ""
    buf = ctypes.create_unicode_buffer(int(n) + 2)
    got = user32.SendMessageW(hwnd, WM_GETTEXT, int(n) + 2,
                              ctypes.addressof(buf))
    return buf.value if got else ""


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


def set_clipboard_text(text):
    """用纯 Win32 把文本写进系统剪贴板（CF_UNICODETEXT，同步落地）。

    为什么不直接用 QApplication.clipboard().setText：
    Qt 在 Windows 上走 OLE 惰性渲染，只登记一个 IDataObject，真正的数据
    要等有人来取时才回调我们进程渲染。拖放刚结束、线程还挂在 OLE 拖放
    循环尾巴上时，这个回调要么失败要么互等，结果目标收到 WM_PASTE 也
    只能粘出空内容（日志里 clip=0 就是这个）。直接 SetClipboardData
    写成真实内存块，谁来取都能立刻拿到。
    """
    if text is None:
        text = ""
    buf = ctypes.create_unicode_buffer(text)
    size = ctypes.sizeof(buf)

    for _ in range(6):
        if user32.OpenClipboard(None):
            break
        time.sleep(0.03)
    else:
        return False
    try:
        user32.EmptyClipboard()
        handle = kernel32.GlobalAlloc(GMEM_MOVEABLE, size)
        if not handle:
            return False
        ptr = kernel32.GlobalLock(handle)
        if not ptr:
            kernel32.GlobalFree(handle)
            return False
        ctypes.memmove(ptr, buf, size)
        kernel32.GlobalUnlock(handle)
        # 成功后所有权交给系统，不能再 GlobalFree
        if not user32.SetClipboardData(CF_UNICODETEXT, handle):
            kernel32.GlobalFree(handle)
            return False
        return True
    finally:
        user32.CloseClipboard()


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
                                    SMTO_ABORTIFHUNG, 1000,
                                    ctypes.byref(result))
    return bool(ok)


def _click_real():
    """在当前光标位置发一次真实左键点击。

    PostMessage 的假点击只能挪插入符，不会让编辑框拿到键盘焦点；
    真点击才会——之后 WM_PASTE / Ctrl+V 才进得去字。
    """
    for flags in (0x0002, 0x0004):          # LEFTDOWN / LEFTUP
        ev = _INPUT(type=0)                 # INPUT_MOUSE
        ev.mi.dx = 0
        ev.mi.dy = 0
        ev.mi.mouseData = 0
        ev.mi.dwFlags = flags
        ev.mi.time = 0
        ev.mi.dwExtraInfo = 0
        arr = (_INPUT * 1)(ev)
        user32.SendInput(1, arr, ctypes.sizeof(_INPUT))
        time.sleep(0.05)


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


def paste_into(hwnd, own_hwnds=(), text=None):
    """把文本粘到 hwnd。返回 (ok, 说明字符串)。

    text 给了就先写一次剪贴板（Qt 的 OLE 惰性渲染在拖放刚结束时取不到数据，
    目标粘出来是空的，历史日志里 clip=0 就是这么来的）。

    判成功不看 SendMessage 返回值——它对谁返回都算成功（旧版本就栽在这，
    日志写 ok=True 屏幕上没字），而是：
      * 编辑控件：粘完把文本读回来比对，变了才算成；
      * 非编辑控件（浏览器 / webview）：直接给光标处的真实子窗口发
        WM_PASTE（Chromium 认这个），不行才抢前台发 Ctrl+V。
    """
    if not hwnd:
        return False, "no-target"
    if hwnd in (int(h) for h in own_hwnds):
        return False, "self"

    cls = _class_name(hwnd)
    info = f"{cls}|{_title(hwnd)[:24]}"
    _t(f"fg0={int(user32.GetForegroundWindow() == hwnd)}")

    # 1) 编辑控件：先直接发 WM_PASTE 试试（目标本来就有焦点时最快）
    edit = _focused_child(hwnd)
    if not edit or not _is_edit_like(_class_name(edit)):
        edit = _find_edit_child(hwnd)
    if edit and _is_edit_like(_class_name(edit)):
        before = _read_text(edit)
        time.sleep(0.05)          # 目标刚被拖放惊醒，先给它一拍
        if text is not None:
            set_clipboard_text(text)
        _send_wm_paste(edit)
        time.sleep(0.08)
        _t(f"p1={int(_read_text(edit) != before)}")
        if _read_text(edit) != before:
            return True, f"wm_paste:{_class_name(edit)}|{_title(hwnd)[:24]}"

        # 关键：目标窗口不是系统前台时，WM_PASTE 会返回成功但**一个字都进不去**。
        # 只能先把目标切到前台（我们刚拖完还是前台进程，这一步有权限），
        # 再试 WM_PASTE，最后退到 Ctrl+V，每步都读回校验。
        forced = _force_foreground(hwnd)
        _t(f"fg1={int(forced)}")
        if forced:
            time.sleep(0.12)
            # 先用落点那一下把插入符定到用户松手的位置（否则多行文本会贴到开头）。
            # 用真点击：假点击不给键盘焦点，后面的 WM_PASTE / Ctrl+V 全都会被吞。
            _click_real()
            if text is not None:
                set_clipboard_text(text)
            _send_wm_paste(edit)
            time.sleep(0.1)
            _t(f"p2={int(_read_text(edit) != before)}")
            if _read_text(edit) != before:
                return True, f"focus+wm_paste:{_class_name(edit)}|{_title(hwnd)[:24]}"
            if text is not None:
                set_clipboard_text(text)
            _send_ctrl_v()
            time.sleep(0.12)
            _t(f"cv={int(_read_text(edit) != before)}")
            if _read_text(edit) != before:
                return True, f"focus+ctrl-v:{_class_name(edit)}|{_title(hwnd)[:24]}"
        return False, f"failed:{info}"

    # 2) webview / 自绘控件：同样要前台。先抢前台再 Ctrl+V，
    #    光标下若是 Chromium 渲染窗口才额外补一发 WM_PASTE。
    deep = _deep_child_at_cursor()
    deep_cls = _class_name(deep) if deep else ""
    in_target = bool(deep) and user32.GetAncestor(deep, GA_ROOT) == hwnd

    forced = _force_foreground(hwnd)
    _t(f"fg2={int(forced)}")
    if forced:
        time.sleep(0.12)
        if text is not None:
            set_clipboard_text(text)
        _send_ctrl_v()
        if in_target and ("RenderWidget" in deep_cls or "Chrome" in deep_cls
                          or "WebView" in deep_cls):
            time.sleep(0.05)
            _send_wm_paste(deep)
            return True, f"ctrl-v+deep:{deep_cls}"
        return True, f"ctrl-v:{info}"
    return False, f"failed:{info}"


def auto_paste(text, own_hwnds=()):
    """定位落点窗口并粘贴。返回 (ok, 说明)。"""
    hwnd = window_at_cursor()
    return paste_into(hwnd, own_hwnds, text)
