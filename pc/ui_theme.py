"""MoVo PC 统一视觉样式（tkinter 版）。

本版只收敛配色 / 字体 / 间距 / 控件样式，不引入任何新依赖。
毛玻璃与跨进程拖放留到下一版，届时可直接复用本文件的色板 token。

约定：所有窗口都走 setup_root()，所有控件都走本模块的构造函数，
不要在业务代码里再写死颜色值。
"""

import ctypes
import tkinter as tk

# ── 色板 ──────────────────────────────────────────────────────────────
BG = "#0F1418"           # 窗口底色
SURFACE = "#182128"      # 卡片 / 面板
SURFACE_ALT = "#1E2A32"  # 次级按钮 / 输入框
BORDER = "#2C3A43"       # 描边
ACCENT = "#4ECCA3"       # 品牌绿（与手机端 LCD 主色呼应）
ACCENT_HOVER = "#63D9B4"
TEXT = "#E7EEF1"
TEXT_SUB = "#9BAAB2"
TEXT_WEAK = "#64747D"
DANGER = "#FF6B6B"
WARN = "#FFB642"
WHITE = "#FFFFFF"

FONT = "Segoe UI"
MONO = "Consolas"

# ── 间距 ──────────────────────────────────────────────────────────────
PAD_XS = 4
PAD_S = 8
PAD_M = 14
PAD_L = 20
PAD_XL = 28


def font(size=11, bold=False, mono=False):
    """统一字阶。"""
    return (MONO if mono else FONT, size, "bold" if bold else "normal")


def enable_dpi():
    """Win32 高 DPI 感知；重复调用或不支持时静默跳过。"""
    try:
        ctypes.windll.shcore.SetProcessDpiAwareness(1)
    except Exception:
        pass


def title_bar(root, title):
    """深色自绘标题栏（无边框窗口用）：可拖动、带关闭。"""
    bar = tk.Frame(root, bg=SURFACE, height=34)
    bar.pack(fill="x", side="top")
    bar.pack_propagate(False)

    lab = tk.Label(bar, text=title, font=font(10, True),
                   fg=TEXT_SUB, bg=SURFACE)
    lab.pack(side="left", padx=PAD_L)

    close = tk.Label(bar, text="×", font=(FONT, 16),
                     fg=TEXT_SUB, bg=SURFACE, cursor="hand2", padx=PAD_M)
    close.pack(side="right")
    close.bind("<Enter>", lambda _e: close.configure(fg=DANGER))
    close.bind("<Leave>", lambda _e: close.configure(fg=TEXT_SUB))
    close.bind("<Button-1>", lambda _e: root.destroy())

    state = {"x": 0, "y": 0}

    def _press(event):
        state["x"], state["y"] = event.x, event.y

    def _motion(event):
        root.geometry("+%d+%d" % (root.winfo_pointerx() - state["x"],
                                  root.winfo_pointery() - state["y"]))

    for widget in (bar, lab):
        widget.bind("<Button-1>", _press)
        widget.bind("<B1-Motion>", _motion)
    return bar


def fit_window(root, width, min_height=0):
    """控件全部 pack 完之后调用：按内容自适应高度，避免底部被裁切。"""
    root.update_idletasks()
    w = max(width, root.winfo_reqwidth())
    h = max(min_height, root.winfo_reqheight())
    sw, sh = root.winfo_screenwidth(), root.winfo_screenheight()
    x = max(0, (sw - w) // 2)
    y = max(0, (sh - h) // 3)
    root.geometry("%dx%d+%d+%d" % (w, h, x, y))


def setup_root(root, title, width, height, topmost=True, resizable=False,
               frameless=True):
    """统一窗口底色、标题、居中与置顶；默认使用深色自绘标题栏。"""
    if frameless:
        root.overrideredirect(True)
    root.title(title)
    root.configure(bg=BG)
    root.resizable(resizable, resizable)
    if topmost:
        root.attributes("-topmost", True)
    if frameless:
        title_bar(root, title)
    root.update_idletasks()
    sw, sh = root.winfo_screenwidth(), root.winfo_screenheight()
    x = max(0, (sw - width) // 2)
    y = max(0, (sh - height) // 3)
    root.geometry("%dx%d+%d+%d" % (width, height, x, y))
    return root


def surface(parent, alt=False, pad=0, border=True, bg=None):
    """带描边的卡片容器。"""
    return tk.Frame(
        parent,
        bg=bg or (SURFACE_ALT if alt else SURFACE),
        highlightthickness=1 if border else 0,
        highlightbackground=BORDER,
        highlightcolor=BORDER,
        padx=pad,
        pady=pad,
    )


def label(parent, text, size=11, bold=False, color=TEXT, mono=False,
          bg=BG, **kw):
    return tk.Label(
        parent, text=text, font=font(size, bold, mono),
        fg=color, bg=bg, **kw,
    )


def _hover(button, enter_bg, leave_bg):
    button.bind("<Enter>", lambda _e: button.configure(bg=enter_bg))
    button.bind("<Leave>", lambda _e: button.configure(bg=leave_bg))


def button(parent, text, command, primary=False, width=None, danger=False):
    """扁平按钮；primary 用品牌绿，danger 用警示红。"""
    if danger:
        bg, fg, hover = "#3A2226", DANGER, "#4A2A2F"
    elif primary:
        bg, fg, hover = ACCENT, "#0B1512", ACCENT_HOVER
    else:
        bg, fg, hover = SURFACE_ALT, TEXT, BORDER
    b = tk.Button(
        parent, text=text, command=command, font=font(10, True),
        fg=fg, bg=bg, activeforeground=fg, activebackground=hover,
        relief="flat", bd=0, cursor="hand2",
        padx=PAD_M, pady=7, highlightthickness=0,
        width=width,
    )
    _hover(b, hover, bg)
    return b


def entry(parent, textvariable=None, width=16, mono=False):
    """统一输入框。"""
    return tk.Entry(
        parent, textvariable=textvariable, width=width,
        font=font(11, mono=mono),
        fg=TEXT, bg=SURFACE_ALT, insertbackground=ACCENT,
        relief="flat", bd=0, highlightthickness=1,
        highlightbackground=BORDER, highlightcolor=ACCENT,
    )


def status_dot(parent, on, bg=SURFACE):
    """状态小圆点（Canvas，避免图片依赖）。"""
    c = tk.Canvas(parent, width=10, height=10, bg=bg,
                  highlightthickness=0)
    c.create_oval(1, 1, 9, 9, fill=ACCENT if on else TEXT_WEAK, outline="")
    return c


def divider(parent, bg=BORDER):
    return tk.Frame(parent, bg=bg, height=1)


def qr_photo(qr_img, box=280, radius=18, margin=16, parent=None):
    """把二维码合成到白色圆角卡片中，返回 (PhotoImage, 宽, 高)。

    QR 必须保持白底才能被扫；圆角只作用于外层白卡。
    调用方需持有返回的 PhotoImage 引用，否则会被 GC 掉。
    """
    from PIL import Image, ImageDraw, ImageTk

    qr = qr_img.convert("RGB").resize((box, box), Image.NEAREST)
    w = h = box + margin * 2
    card = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    d = ImageDraw.Draw(card)
    d.rounded_rectangle((0, 0, w - 1, h - 1), radius=radius, fill=WHITE)
    card.paste(qr, (margin, margin))
    photo = ImageTk.PhotoImage(card, master=parent)
    return photo, w, h


def scrolled_text(parent, height=18, width=72):
    """深色等宽日志/文本阅读区，返回 (外框, Text 控件)。"""
    frame = tk.Frame(parent, bg=SURFACE, highlightthickness=1,
                     highlightbackground=BORDER, highlightcolor=BORDER)
    sb = tk.Scrollbar(frame, bg=SURFACE, troughcolor=SURFACE,
                      relief="flat", width=10)
    txt = tk.Text(
        frame, height=height, width=width, font=font(10, mono=True),
        fg=TEXT_SUB, bg=SURFACE, insertbackground=ACCENT,
        relief="flat", bd=0, highlightthickness=0,
        wrap="none", yscrollcommand=sb.set,
    )
    sb.configure(command=txt.yview)
    sb.pack(side="right", fill="y", padx=(0, 4), pady=4)
    txt.pack(side="left", fill="both", expand=True, padx=(10, 4), pady=8)
    txt.configure(state="disabled")
    return frame, txt


def set_text(widget, content):
    """向 disabled 状态的 Text 写入内容。"""
    widget.configure(state="normal")
    widget.delete("1.0", "end")
    widget.insert("1.0", content)
    widget.configure(state="disabled")
    widget.see("end")
