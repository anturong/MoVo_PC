"""历史剪贴板悬浮窗（PySide6 独立进程）。

由托盘菜单启动：`MoVo PC.exe --clipboard-window`（源码运行时为
`python app.py --clipboard-window`）。独立进程是为了让 Qt 独占主线程事件
循环，不与 pystray 的 Win32 消息循环抢主线程。

交互：
- 按住条目拖到 Word / 浏览器 / 任意文本框：QDrag + text/plain，走 Windows
  OLE 拖放，跨进程原生可用
- 单击条目：写入系统剪贴板（顶部给出「已复制」反馈）
- 拖标题栏移动窗口，位置自动记忆；点 × 关闭进程

数据来自 clip_history.py 落盘的 JSON，每 800ms 轮询一次；服务进程写、
本进程只读，互不干扰。

下一版毛玻璃：本窗口已用 WA_TranslucentBackground + 自绘圆角背景，
只需在 _apply_acrylic() 里启用 DWM 亚克力即可，不必重做界面。
"""

import sys

from PySide6.QtCore import QMimeData, QPoint, QSettings, Qt, QTimer
from PySide6.QtGui import (QColor, QCursor, QDrag, QFont, QFontMetrics,
                           QPainter, QPen)
from PySide6.QtWidgets import (QApplication, QFrame, QHBoxLayout, QLabel,
                              QPushButton, QScrollArea, QVBoxLayout, QWidget)

from clip_history import MAX_ITEMS, ClipHistory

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
MIN_H = 218
MAX_H = 560


class HistoryRow(QFrame):
    """一条历史记录：可单击复制，也可按住拖到其它程序。"""

    def __init__(self, index, item, on_copy, parent=None):
        super().__init__(parent)
        self.text = item.get("text", "")
        self._on_copy = on_copy
        self._drag_start = None
        self._dragged = False
        self._hover = False
        self.setFixedHeight(ROW_H)
        self.setCursor(Qt.PointingHandCursor)
        self.setAttribute(Qt.WA_StyledBackground, False)

        lay = QHBoxLayout(self)
        lay.setContentsMargins(12, 5, 10, 5)
        lay.setSpacing(10)

        num = QLabel(f"{index:02d}")
        num.setFixedWidth(22)
        num.setFont(QFont(FONT_MONO, 10))
        num.setStyleSheet(f"color:{MUTED};background:transparent;")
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

    def paintEvent(self, _event):
        p = QPainter(self)
        p.setRenderHint(QPainter.Antialiasing)
        color = QColor(CARD_HOVER if self._hover else CARD)
        p.setBrush(color)
        p.setPen(QPen(QColor(ACCENT if self._hover else BORDER), 1))
        p.drawRoundedRect(1, 1, self.width() - 2, self.height() - 2, 8, 8)
        p.end()

    def enterEvent(self, _event):
        self._hover = True
        self.update()

    def leaveEvent(self, _event):
        self._hover = False
        self.update()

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
            drag = QDrag(self)
            mime = QMimeData()
            mime.setText(self.text)
            drag.setMimeData(mime)
            drag.setHotSpot(QPoint(10, 10))
            drag.exec(Qt.CopyAction)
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


class ClipWindow(QWidget):
    def __init__(self):
        super().__init__()
        self._history = ClipHistory()
        self._signature = None
        self._settings = QSettings("MoVo", "ClipboardWindow")

        self.setWindowTitle("MoVo · 历史剪贴板")
        self.setWindowFlags(Qt.FramelessWindowHint | Qt.WindowStaysOnTopHint
                            | Qt.Tool)
        self.setAttribute(Qt.WA_TranslucentBackground, True)
        self.setFixedWidth(WIDTH)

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

        self._scroll = QScrollArea()
        self._scroll.setWidgetResizable(True)
        self._scroll.setHorizontalScrollBarPolicy(Qt.ScrollBarAlwaysOff)
        self._scroll.setStyleSheet(
            "QScrollArea{background:transparent;border:none;}"
            "QScrollBar:vertical{background:transparent;width:6px;margin:2px;}"
            f"QScrollBar::handle:vertical{{background:{BORDER};"
            "border-radius:3px;min-height:24px;}"
            "QScrollBar::add-line:vertical,QScrollBar::sub-line:vertical"
            "{height:0px;}")
        self._list_host = QWidget()
        self._list_host.setStyleSheet("background:transparent;")
        self._list = QVBoxLayout(self._list_host)
        self._list.setContentsMargins(10, 2, 10, 6)
        self._list.setSpacing(5)
        self._list.addStretch(1)
        self._scroll.setWidget(self._list_host)
        outer.addWidget(self._scroll, 1)

        foot = QLabel("按住条目拖到任意文本框   ·   单击复制")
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
        super().closeEvent(event)

    def _on_copy(self, text):
        preview = text.replace("\n", " ")[:24]
        self._hint.setText(f"已复制：{preview}")
        self._hint.setFixedHeight(20)
        QTimer.singleShot(1600, lambda: (
            self._hint.setText(""), self._hint.setFixedHeight(0)))

    def _poll(self):
        items = self._history.load()
        sig = [(it.get("text"), it.get("ts")) for it in items]
        if sig != self._signature:
            self._rebuild(items)

    def _rebuild(self, items=None):
        items = self._history.load() if items is None else items
        self._signature = [(it.get("text"), it.get("ts")) for it in items]
        self._count.setText(f"{len(items)} / {MAX_ITEMS}")

        while self._list.count():
            row = self._list.takeAt(0)
            w = row.widget()
            if w is not None:
                w.deleteLater()

        if not items:
            empty = QLabel("暂无剪贴板记录\n复制一段文字，或从手机发送，即会出现在这里")
            empty.setAlignment(Qt.AlignCenter)
            empty.setFont(QFont(FONT_UI, 10))
            empty.setStyleSheet(f"color:{MUTED};background:transparent;")
            empty.setFixedHeight(120)
            self._list.addWidget(empty)
        else:
            for i, item in enumerate(items, 1):
                self._list.addWidget(HistoryRow(i, item, self._on_copy))
        self._list.addStretch(1)

        h = 38 + 26 + min(len(items), 9) * (ROW_H + 5) + 14
        self.setFixedHeight(max(MIN_H, min(MAX_H, h)))


def main():
    app = QApplication(sys.argv)
    app.setQuitOnLastWindowClosed(True)
    app.setFont(QFont(FONT_UI, 9))
    win = ClipWindow()
    win.show()
    return app.exec()


if __name__ == "__main__":
    sys.exit(main())
