"""历史剪贴板悬浮窗（PySide6 独立进程）。

由托盘菜单启动：`MoVo PC.exe --clipboard-window`（源码运行时为
`python app.py --clipboard-window`）。独立进程是为了让 Qt 独占主线程事件
循环，不与 pystray 的 Win32 消息循环抢主线程。

交互：
- 按住条目拖到 Word / 浏览器 / 任意文本框：QDrag + text/plain，走 Windows
  OLE 拖放，跨进程原生可用（拖拽预览图 + 放宽 drop actions + 失败兜底复制）
- 单击条目：写入系统剪贴板（顶部给出「已复制」反馈）
- 鼠标中键滚轮：一屏固定 8 条，平滑滚动浏览全部 16 条历史
- 拖标题栏移动窗口，位置自动记忆；点 × 关闭进程

数据来自 clip_history.py 落盘的 JSON，每 800ms 轮询一次；服务进程写、
本进程只读，互不干扰。窗口高度固定，不随历史条数增长。

下一版毛玻璃：本窗口已用 WA_TranslucentBackground + 自绘圆角背景，
只需在 _apply_acrylic() 里启用 DWM 亚克力即可，不必重做界面。
"""

import os
import sys
import time
import traceback
from datetime import datetime

from PySide6.QtCore import (QAbstractAnimation, QEasingCurve, QMimeData,
                            QPoint, QPropertyAnimation, QSettings, Qt,
                            QTimer, QVariantAnimation)
from PySide6.QtGui import (QColor, QCursor, QDrag, QFont, QFontMetrics,
                           QPainter, QPen, QPixmap)
from PySide6.QtWidgets import (QApplication, QFrame, QGraphicsOpacityEffect,
                              QHBoxLayout, QLabel, QPushButton, QScrollArea,
                              QVBoxLayout, QWidget)

from clip_history import FEATURE_SOURCE, ClipHistory
import drag_fallback
import ui_state

# 与本版 PC 界面统一的设计 token
BG = "#E80F1418"          # 窗口底（AARRGGBB，半透明）
CARD = "#182128"
CARD_HOVER = "#22313B"
ACCENT = "#4ECCA3"
TEXT = "#E6EDF0"
MUTED = "#7C8B93"
BORDER = "#2B3A43"
DANGER = "#E06C75"

FONT_UI = "Microsoft YaHei UI"
FONT_MONO = "Consolas"

WIDTH = 348
ROW_H = 48
ROW_STEP = ROW_H + 5
VISIBLE_ROWS = 8          # 一屏固定 8 条，16 条靠滚轮浏览
LIST_H = VISIBLE_ROWS * ROW_STEP   # 424：可视区恰好 8 行，绝不露半行
FIXED_H = 38 + 26 + LIST_H
SCROLL_MS = 250           # 滚轮缓动时长


def _mix(c1, c2, t):
    """QColor 线性插值，用于悬停/进入动效。"""
    t = max(0.0, min(1.0, float(t)))
    return QColor(round(c1.red() + (c2.red() - c1.red()) * t),
                  round(c1.green() + (c2.green() - c1.green()) * t),
                  round(c1.blue() + (c2.blue() - c1.blue()) * t),
                  round(c1.alpha() + (c2.alpha() - c1.alpha()) * t))


def _drag_log(msg):
    """拖放 / 启动 / 异常全部落盘，避免"窗口突然没了"只能靠猜。"""
    try:
        d = os.path.join(os.environ.get("APPDATA") or os.path.expanduser("~"),
                         "MoVo PC", "logs")
        os.makedirs(d, exist_ok=True)
        with open(os.path.join(d, "clip.log"), "a",
                  encoding="utf-8") as f:
            f.write(f"{datetime.now():%Y-%m-%d %H:%M:%S} [{os.getpid()}] {msg}\n")
    except Exception:
        pass


class HistoryRow(QFrame):
    """一条历史记录：可单击复制，也可按住拖到其它程序。"""

    def __init__(self, index, item, on_copy, on_drag_state, parent=None):
        super().__init__(parent)
        self.text = item.get("text", "")
        self._is_feature = item.get("source") == FEATURE_SOURCE
        self._on_copy = on_copy
        self._on_drag_state = on_drag_state
        self._drag_start = None
        self._dragged = False
        self._hover_t = 0.0
        self._flash_t = 0.0
        self.setFixedHeight(ROW_H)
        self.setCursor(Qt.PointingHandCursor)
        self.setAttribute(Qt.WA_StyledBackground, False)

        self._hover_anim = QVariantAnimation(self)
        self._hover_anim.setDuration(160)
        self._hover_anim.setEasingCurve(QEasingCurve.OutCubic)
        self._hover_anim.valueChanged.connect(self._set_hover)

        lay = QHBoxLayout(self)
        lay.setContentsMargins(12, 5, 10, 5)
        lay.setSpacing(10)

        num = QLabel(f"{index:02d}")
        num.setFixedWidth(22)
        num.setFont(QFont(FONT_MONO, 10))
        num.setStyleSheet(
            f"color:{ACCENT if self._is_feature else MUTED};"
            "background:transparent;")
        lay.addWidget(num)

        col = QVBoxLayout()
        col.setSpacing(1)
        preview = self.text.replace("\n", " ⏎ ").replace("\r", " ").strip()
        if not preview:
            preview = "(空白)"
        # 按像素宽度省略，避免长文本被右边界硬裁切
        ui_font = QFont(FONT_UI, 10)
        title = QLabel(QFontMetrics(ui_font).elidedText(
            preview, Qt.ElideRight, 250))
        title.setFont(ui_font)
        title.setStyleSheet(f"color:{TEXT};background:transparent;")
        title.setToolTip(self.text[:400])
        col.addWidget(title)

        meta = QLabel(f"{item.get('time', '')}   ·   {item.get('source', '')}"
                      f"   ·   {len(self.text)} 字")
        meta.setFont(QFont(FONT_UI, 8))
        meta.setStyleSheet(f"color:{MUTED};background:transparent;")
        col.addWidget(meta)
        lay.addLayout(col, 1)

        grip = QLabel("⠿")
        grip.setFont(QFont(FONT_UI, 13))
        grip.setStyleSheet(f"color:{BORDER};background:transparent;")
        lay.addWidget(grip)

    def _set_hover(self, value):
        self._hover_t = float(value)
        self.update()

    def _set_flash(self, value):
        self._flash_t = float(value)
        self.update()

    def paintEvent(self, _event):
        p = QPainter(self)
        p.setRenderHint(QPainter.Antialiasing)
        p.setBrush(_mix(QColor(CARD), QColor(CARD_HOVER), self._hover_t))
        glow = max(self._hover_t, self._flash_t)
        # 预置的功能说明常驻一圈淡绿描边，与真实剪贴板一眼分开
        if self._is_feature:
            glow = max(glow, 0.35)
        p.setPen(QPen(_mix(QColor(BORDER), QColor(ACCENT), glow), 1))
        p.drawRoundedRect(1, 1, self.width() - 2, self.height() - 2, 8, 8)
        p.end()

    def enterEvent(self, _event):
        self._hover_anim.stop()
        self._hover_anim.setStartValue(self._hover_t)
        self._hover_anim.setEndValue(1.0)
        self._hover_anim.start()
        super().enterEvent(_event)

    def leaveEvent(self, _event):
        self._hover_anim.stop()
        self._hover_anim.setStartValue(self._hover_t)
        self._hover_anim.setEndValue(0.0)
        self._hover_anim.start()
        super().leaveEvent(_event)

    def _drag_pixmap(self):
        """Windows OLE 拖放必须有可见拖拽图像，否则 DoDragDrop 常被目标忽略。"""
        w, h = 214, 34
        pm = QPixmap(w, h)
        pm.fill(Qt.transparent)
        p = QPainter(pm)
        p.setRenderHint(QPainter.Antialiasing)
        p.setBrush(QColor("#F0182128"))
        p.setPen(QPen(QColor(ACCENT), 1))
        p.drawRoundedRect(1, 1, w - 2, h - 2, 7, 7)
        preview = QFontMetrics(QFont(FONT_UI, 9)).elidedText(
            self.text.replace("\n", " ").strip()[:40] or "(空白)",
            Qt.ElideRight, w - 24)
        p.setFont(QFont(FONT_UI, 9))
        p.setPen(QColor(TEXT))
        p.drawText(12, 22, preview)
        p.end()
        return pm

    def _start_drag(self):
        drag = QDrag(self)
        mime = QMimeData()
        mime.setText(self.text)
        drag.setMimeData(mime)
        pix = self._drag_pixmap()
        drag.setPixmap(pix)
        drag.setHotSpot(QPoint(12, pix.height() // 2))

        # 放宽 actions：不少目标（Word / 输入框）只协商 MoveAction，
        # 只给 CopyAction 会直接返回 IgnoreAction；默认仍用 CopyAction。
        self._on_drag_state(True)
        try:
            result = drag.exec(Qt.CopyAction | Qt.MoveAction, Qt.CopyAction)
        finally:
            self._on_drag_state(False)
        _drag_log(f"exec={result} chars={len(self.text)} "
                  f"formats={','.join(mime.formats())}")
        try:
            self._handle_drop_result(result)
        except Exception:
            _drag_log("兜底粘贴异常:\n" + traceback.format_exc())

    def _handle_drop_result(self, result):
        """目标没吃下拖放时兜底：写剪贴板 + 直接把 Ctrl+V 打进落点窗口。

        IgnoreAction = 明确拒绝；MoveAction 对只读源毫无意义——记事本这类
        目标会回它但屏上什么都没发生，所以一并当失败处理。
        抽成独立方法便于单测（不依赖真实 OLE 拖放）。
        """
        if result not in (Qt.IgnoreAction, Qt.MoveAction):
            return
        # Esc 取消拖放时左键还按着，此时粘贴会打进用户没瞄准的窗口
        if drag_fallback.left_button_down():
            _drag_log("cancel: 左键仍按下（Esc 取消），不粘贴")
            return

        text = self.text
        # 落点现在就取：拖放结束后鼠标可能已经移开
        target = drag_fallback.window_at_cursor()
        # 必须用 Win32 直接写：Qt 的 OLE 惰性渲染在拖放刚结束时取不到数据，
        # 目标收到 WM_PASTE 也只会粘出空内容（历史日志里 clip=0 全是这个）。
        wrote = drag_fallback.set_clipboard_text(text)
        ok, info = drag_fallback.paste_into(
            target, [int(self.window().winId())], text)
        _drag_log(f"fallback ok={ok} {info} wrote={wrote} "
                  f"clip={len(drag_fallback._clipboard_text() or '')} "
                  f"trace[{drag_fallback.take_trace()}]")
        self._on_copy(text, prefix="拖放未生效，已自动粘贴：" if ok
                      else "拖放未生效，已复制，按 Ctrl+V：")

    def mousePressEvent(self, event):
        if event.button() == Qt.LeftButton:
            self._drag_start = event.position().toPoint()
            self._dragged = False
        super().mousePressEvent(event)

    def mouseMoveEvent(self, event):
        if (self._drag_start is not None
                and (event.position().toPoint() - self._drag_start).manhattanLength() > 8
                and not self._dragged):
            self._dragged = True
            self._start_drag()
            self._drag_start = None
            return
        super().mouseMoveEvent(event)

    def mouseReleaseEvent(self, event):
        if (event.button() == Qt.LeftButton and self._drag_start is not None
                and not self._dragged):
            QApplication.clipboard().setText(self.text)
            self._on_copy(self.text)
        self._drag_start = None
        super().mouseReleaseEvent(event)


class TitleBar(QFrame):
    """自绘标题栏：按住可拖动整个无边框窗口。"""

    def __init__(self, window, parent=None):
        super().__init__(parent)
        self._win = window
        self._drag_pos = None

    def mousePressEvent(self, event):
        if event.button() == Qt.LeftButton:
            self._drag_pos = (event.globalPosition().toPoint()
                              - self._win.frameGeometry().topLeft())
        super().mousePressEvent(event)

    def mouseMoveEvent(self, event):
        if self._drag_pos is not None and event.buttons() & Qt.LeftButton:
            self._win.move(event.globalPosition().toPoint() - self._drag_pos)
        super().mouseMoveEvent(event)


class SmoothScrollArea(QScrollArea):
    """滚轮一格一条，用 QPropertyAnimation 缓动，不再生硬跳格。"""

    def __init__(self, parent=None):
        super().__init__(parent)
        self._target = 0
        self._anim = QPropertyAnimation(self.verticalScrollBar(), b"value", self)
        self._anim.setDuration(SCROLL_MS)
        self._anim.setEasingCurve(QEasingCurve.OutCubic)

    def wheelEvent(self, event):
        delta = event.angleDelta().y()
        if not delta or getattr(self.window(), "_dragging", False):
            event.ignore()
            return
        sb = self.verticalScrollBar()
        base = (self._target if self._anim.state() == QAbstractAnimation.Running
                else sb.value())
        step = ROW_STEP if delta < 0 else -ROW_STEP
        self._target = max(sb.minimum(), min(sb.maximum(), base + step))
        self._anim.stop()
        self._anim.setStartValue(sb.value())
        self._anim.setEndValue(self._target)
        self._anim.start()
        event.accept()


class ClipWindow(QWidget):
    def __init__(self):
        super().__init__()
        self._history = ClipHistory()
        self._signature = None
        self._dragging = False
        self._settings = QSettings("MoVo", "ClipboardWindow")

        self.setWindowTitle("MoVo · 历史剪贴板")
        self.setWindowFlags(Qt.FramelessWindowHint | Qt.WindowStaysOnTopHint
                            | Qt.Tool)
        self.setAttribute(Qt.WA_TranslucentBackground, True)
        self.setFixedSize(WIDTH, FIXED_H)   # 高度固定，不随条数增长

        outer = QVBoxLayout(self)
        outer.setContentsMargins(0, 0, 0, 0)
        outer.setSpacing(0)

        self._title = TitleBar(self)
        self._title.setFixedHeight(38)
        tl = QHBoxLayout(self._title)
        tl.setContentsMargins(12, 0, 8, 0)
        tl.setSpacing(8)
        dot = QLabel("●")
        dot.setFont(QFont(FONT_UI, 9))
        dot.setStyleSheet(f"color:{ACCENT};background:transparent;")
        tl.addWidget(dot)
        name = QLabel("历史剪贴板")
        name.setFont(QFont(FONT_UI, 10, QFont.Bold))
        name.setStyleSheet(f"color:{TEXT};background:transparent;")
        tl.addWidget(name)
        self._count = QLabel("")
        self._count.setFont(QFont(FONT_UI, 8))
        self._count.setStyleSheet(f"color:{MUTED};background:transparent;")
        tl.addWidget(self._count)
        tl.addStretch(1)
        pin = QLabel("置顶")
        pin.setFont(QFont(FONT_UI, 8))
        pin.setStyleSheet(f"color:{MUTED};background:transparent;")
        tl.addWidget(pin)
        close = QPushButton("×")
        close.setFixedSize(26, 24)
        close.setCursor(Qt.PointingHandCursor)
        close.setStyleSheet(
            f"QPushButton{{color:{MUTED};background:transparent;border:none;"
            f"font:15px '{FONT_UI}';}}"
            f"QPushButton:hover{{color:{DANGER};background:#33FFFFFF;"
            f"border-radius:5px;}}")
        close.clicked.connect(QApplication.instance().quit)
        tl.addWidget(close)
        outer.addWidget(self._title)

        self._scroll = SmoothScrollArea()
        self._scroll.setWidgetResizable(True)
        self._scroll.setHorizontalScrollBarPolicy(Qt.ScrollBarAlwaysOff)
        self._scroll.setStyleSheet(
            "QScrollArea{background:transparent;border:none;}"
            "QScrollBar:vertical{background:transparent;width:5px;margin:2px;}"
            f"QScrollBar::handle:vertical{{background:{BORDER};"
            "border-radius:2px;min-height:22px;}"
            "QScrollBar::add-line:vertical,QScrollBar::sub-line:vertical"
            "{height:0px;}")
        self._list_host = QWidget()
        self._list_host.setStyleSheet("background:transparent;")
        self._list = QVBoxLayout(self._list_host)
        # 上下不留 margin，末尾补 5px spacer：列表总高恰为 N*ROW_STEP，
        # 滚动条最大值 = (N-8)*ROW_STEP，滚轮一格一条、按行吸附，不露半行
        self._list.setContentsMargins(10, 0, 10, 0)
        self._list.setSpacing(5)
        self._scroll.setWidget(self._list_host)
        outer.addWidget(self._scroll, 1)

        foot = QLabel("滚轮浏览   ·   拖到文本框（不支持拖放的自动粘贴）   ·   单击复制")
        foot.setFixedHeight(26)
        foot.setAlignment(Qt.AlignCenter)
        foot.setFont(QFont(FONT_UI, 8))
        foot.setStyleSheet(f"color:{MUTED};background:transparent;")
        outer.addWidget(foot)

        self._hint = QLabel("")
        self._hint.setFixedHeight(0)
        self._hint.setAlignment(Qt.AlignCenter)
        self._hint.setFont(QFont(FONT_UI, 9))
        self._hint.setStyleSheet(
            f"color:{ACCENT};background:transparent;")
        outer.addWidget(self._hint)

        self._restore_pos()
        self._rebuild()
        self._timer = QTimer(self)
        self._timer.timeout.connect(self._poll)
        self._timer.start(800)

    # ── 下一版毛玻璃接入点 ──
    # def _apply_acrylic(self):
    #     用 ctypes 调 user32.SetWindowCompositionAttribute，
    #     ACCENT_ENABLE_ACRYLICBLURBEHIND + 渐变色，配合已有的
    #     WA_TranslucentBackground 即得亚克力模糊；本版先不启用。

    def paintEvent(self, _event):
        p = QPainter(self)
        p.setRenderHint(QPainter.Antialiasing)
        p.setBrush(QColor(BG))
        p.setPen(QPen(QColor(BORDER), 1))
        p.drawRoundedRect(1, 1, self.width() - 2, self.height() - 2, 12, 12)
        p.end()

    def _restore_pos(self):
        pos = self._settings.value("pos")
        if isinstance(pos, QPoint):
            self.move(pos)
        else:
            screen = QApplication.primaryScreen().availableGeometry()
            self.move(screen.right() - WIDTH - 24, screen.top() + 90)

    def closeEvent(self, event):
        self._settings.setValue("pos", self.pos())
        self._settings.sync()
        # 只有用户主动关窗口才会走到这里；主程序退出用的是 terminate
        # 强杀（不发 WM_CLOSE），所以不会把「正常退出」误记成手动关闭。
        ui_state.set_clip_auto_open(False)
        super().closeEvent(event)

    def _set_dragging(self, on):
        self._dragging = bool(on)

    def _on_copy(self, text, prefix="已复制："):
        preview = text.replace("\n", " ")[:24]
        self._hint.setText(f"{prefix}{preview}")
        self._hint.setFixedHeight(20)
        QTimer.singleShot(1600, lambda: (
            self._hint.setText(""), self._hint.setFixedHeight(0)))

    def _poll(self):
        # 拖放期间绝不重建列表：QDrag 的源 widget 被删会让 DoDragDrop 崩
        if self._dragging:
            return
        items = self._history.load()
        sig = [(it.get("text"), it.get("ts")) for it in items]
        if sig != self._signature:
            self._rebuild(items)

    def _animate_enter(self, row):
        """新条目置顶淡入 + 描边高亮回落。"""
        if row is None:
            return
        eff = QGraphicsOpacityEffect(row)
        eff.setOpacity(0.0)
        row.setGraphicsEffect(eff)
        anim = QPropertyAnimation(eff, b"opacity", row)
        anim.setDuration(280)
        anim.setEasingCurve(QEasingCurve.OutCubic)
        anim.setStartValue(0.0)
        anim.setEndValue(1.0)
        def _clear_effect():
            try:
                row.setGraphicsEffect(None)
            except RuntimeError:
                pass            # 轮询期间条目已被重建
        anim.finished.connect(_clear_effect)
        anim.start()
        row._enter_anim = anim          # 持有引用，防止被 GC 提前回收

        flash = QVariantAnimation(row)
        flash.setDuration(420)
        flash.setEasingCurve(QEasingCurve.OutCubic)
        flash.setStartValue(1.0)
        flash.setEndValue(0.0)
        flash.valueChanged.connect(row._set_flash)
        flash.start()
        row._flash_anim = flash

    def _rebuild(self, items=None):
        items = self._history.load() if items is None else items
        new_sig = [(it.get("text"), it.get("ts")) for it in items]
        old_first = self._signature[0] if self._signature else None
        self._signature = new_sig
        self._count.setText(f"共 {len(items)} 条")

        while self._list.count():
            row = self._list.takeAt(0)
            w = row.widget()
            if w is not None:
                w.deleteLater()

        first = None
        if not items:
            empty = QLabel("暂无剪贴板记录\n复制一段文字，或从手机发送，即会出现在这里")
            empty.setAlignment(Qt.AlignCenter)
            empty.setFont(QFont(FONT_UI, 10))
            empty.setStyleSheet(f"color:{MUTED};background:transparent;")
            empty.setFixedHeight(120)
            self._list.addWidget(empty)
        else:
            for i, item in enumerate(items, 1):
                row = HistoryRow(i, item, self._on_copy, self._set_dragging)
                self._list.addWidget(row)
                if i == 1:
                    first = row
        spacer = QWidget()
        spacer.setFixedHeight(5)
        spacer.setStyleSheet("background:transparent;")
        self._list.addWidget(spacer)

        # 只在「第一条真的换了」时淡入，避免轮询抖动反复闪
        if first is not None and (old_first is None or new_sig[0] != old_first):
            def _enter_later():
                try:
                    self._animate_enter(first)
                except RuntimeError:
                    pass            # 800ms 内又来一条，旧 row 已 deleteLater
            QTimer.singleShot(0, _enter_later)


_MUTEX_HANDLE = None


def _acquire_single_instance():
    """避免主程序重启后残留旧窗口 + 新窗口重叠。句柄活到进程退出。"""
    global _MUTEX_HANDLE
    if sys.platform != "win32":
        return True
    try:
        import ctypes
        k = ctypes.windll.kernel32
        _MUTEX_HANDLE = k.CreateMutexW(
            None, False, "MoVoClipWindow-Singleton-v1")
        return k.GetLastError() != 183      # ERROR_ALREADY_EXISTS
    except Exception:
        return True


def _prune_clip_log(days=30):
    """剪贴板日志同样只留 30 天。"""
    try:
        d = os.path.join(os.environ.get("APPDATA") or os.path.expanduser("~"),
                         "MoVo PC", "logs")
        path = os.path.join(d, "clip.log")
        if not os.path.exists(path):
            return
        cutoff = datetime.fromtimestamp(
            time.time() - days * 86400).strftime("%Y-%m-%d")
        with open(path, encoding="utf-8", errors="replace") as f:
            keep = [ln for ln in f if ln[:10] >= cutoff]
        tmp = path + ".tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            f.writelines(keep)
        os.replace(tmp, path)
    except Exception:
        pass


def _kill_other_windows():
    """杀掉除自己以外的同名进程（上一次运行/安装残留的孤儿面板）。

    孤儿面板没有窗口也占着单实例锁，新面板一起来就自杀——用户看到的就是
    "点了托盘但面板不出现"。这里用 EnumProcesses + TerminateProcess 精确按
    PID 干掉，不用 taskkill（它会连自己一起杀）。
    """
    if sys.platform != "win32":
        return 0
    try:
        import ctypes
        from ctypes import wintypes
        k32 = ctypes.WinDLL("kernel32", use_last_error=True)
        psapi = ctypes.WinDLL("psapi", use_last_error=True)
        me = os.getpid()

        buf = (wintypes.DWORD * 4096)()
        need = wintypes.DWORD()
        if not psapi.EnumProcesses(ctypes.byref(buf), ctypes.sizeof(buf),
                                   ctypes.byref(need)):
            return 0
        count = need.value // ctypes.sizeof(wintypes.DWORD)

        PROCESS_TERMINATE = 0x0001
        PROCESS_QUERY_LIMITED = 0x1000
        killed = 0
        for i in range(count):
            pid = buf[i]
            if not pid or pid == me:
                continue
            h = k32.OpenProcess(PROCESS_TERMINATE | PROCESS_QUERY_LIMITED,
                                False, pid)
            if not h:
                continue
            try:
                name = ctypes.create_unicode_buffer(1024)
                size = wintypes.DWORD(1024)
                if not k32.QueryFullProcessImageNameW(h, 0, name,
                                                      ctypes.byref(size)):
                    continue
                if os.path.basename(name.value).lower() != "movo 剪贴板.exe":
                    continue
                if k32.TerminateProcess(h, 0):
                    killed += 1
            finally:
                k32.CloseHandle(h)
        return killed
    except Exception:
        _drag_log("清理同名进程异常:\n" + traceback.format_exc())
        return 0


def main():
    _prune_clip_log()
    _drag_log("剪贴板窗口进程启动")
    if not _acquire_single_instance():
        n = _kill_other_windows()
        _drag_log("单实例锁被占，已清理其它窗口进程 %d 个，重试获取" % n)
        time.sleep(0.5)
        if not _acquire_single_instance():
            _drag_log("重试仍被占用，本进程退出")
            return 0

    sys.excepthook = lambda t, v, tb: _drag_log(
        "未捕获异常:\n" + "".join(traceback.format_exception(t, v, tb)))
    try:
        app = QApplication(sys.argv)
        app.setQuitOnLastWindowClosed(True)
        app.setFont(QFont(FONT_UI, 9))
        win = ClipWindow()
        win.show()
        _drag_log("窗口已显示，进入事件循环")
        code = app.exec()
        _drag_log(f"事件循环结束 code={code}")
        return code
    except BaseException:
        _drag_log("主流程异常:\n" + traceback.format_exc())
        raise


if __name__ == "__main__":
    sys.exit(main())
