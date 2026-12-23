# -*- coding: utf-8 -*-
"""手柄桥接（计划 1）：手机 Report 4 → ViGEm 虚拟 Xbox 360 手柄。

数据流：手机手柄页 → WSS {"type":"pad_state","b":[14 字节]} → 本模块解析 →
vgamepad(ViGEm) → Windows sees "Xbox 360 Controller"。

依赖：
- ViGEmBus 驱动（用户安装，1.22.0 官方最终版）
- pip install vgamepad

降级：vgamepad 未安装 / 驱动缺失 / 初始化失败 → backend 为 None，
server 忽略 pad_state 报文，其余功能不受影响。

Report 4 布局（与 lib/bt/hid_protocol.dart 的 gamepadReport 逐字节对齐）：
  byte0-1  按钮 16 位小端（bit0=A 1=B 2=X 3=Y 4=LB 5=RB 6=LT 7=RT
           8=View/Back 9=Menu/Start 10=L3 11=R3；web 模式 12=上 13=下 14=左 15=右）
  byte2    按钮 17-19 位中的低 3 位（16=Guide 17=Share 18=Touchpad）
  byte3    低 4 位 Hat（0=上 1=右上 2=右 3=右下 4=下 5=左下 6=左 7=左上 0x0F=回中）
  byte4-13 五根 16 位小端轴：X / Y / Z(Rx) / Rx(Ry) / Rz，0..65535，中值 32767
"""

import logging
import threading

log = logging.getLogger("movo.virtual_pad")

# XUSB_BUTTON 位标志（vgamepad.XUSB_BUTTON 的数值，直接用常量避免强依赖）
_XUSB = {
    "dpad_up": 0x0001,
    "dpad_down": 0x0002,
    "dpad_left": 0x0004,
    "dpad_right": 0x0008,
    "start": 0x0010,
    "back": 0x0020,
    "left_thumb": 0x0040,
    "right_thumb": 0x0080,
    "left_shoulder": 0x0100,
    "right_shoulder": 0x0200,
    "guide": 0x0400,
    "a": 0x1000,
    "b": 0x2000,
    "x": 0x4000,
    "y": 0x8000,
}

# Report4 按钮 bit → XUSB 位（Guide=0x0400 在 byte2 低 3 位的 bit0）
_BIT_TO_XUSB = [
    (0, _XUSB["a"]), (1, _XUSB["b"]), (2, _XUSB["x"]), (3, _XUSB["y"]),
    (4, _XUSB["left_shoulder"]), (5, _XUSB["right_shoulder"]),
    (8, _XUSB["back"]), (9, _XUSB["start"]),
    (10, _XUSB["left_thumb"]), (11, _XUSB["right_thumb"]),
]
# byte2 的 bit0（= 组合按钮位 16，Guide/Xbox 键）。
# 曾误写为 bit0（与 A 撞位，按 A 会同时触发 GUIDE），2026-11-16 修正。
# byte2 的 bit0（= 组合按钮位 16，Guide/Xbox 键）。
# bit17（Share，Xbox Series 才有的键）在 X360 上不存在——映射成 View/Back，
# 让手机面板的 Share 键在 XInput 侧有实际功能（2026-11-16 用户实测反馈）。
_BIT2_TO_XUSB = [(16, _XUSB["guide"]), (17, _XUSB["back"])]

# web 模式 D-pad：Report4 按钮 bit12=上 13=下 14=左 15=右
_WEB_DPAD = [
    (12, _XUSB["dpad_up"]), (13, _XUSB["dpad_down"]),
    (14, _XUSB["dpad_left"]), (15, _XUSB["dpad_right"]),
]

# hat 值 → D-pad 位组合（HID: 0=上 1=右上 2=右 3=右下 4=下 5=左下 6=左 7=左上）
_HAT_TO_BITS = {
    0: _XUSB["dpad_up"],
    1: _XUSB["dpad_up"] | _XUSB["dpad_right"],
    2: _XUSB["dpad_right"],
    3: _XUSB["dpad_right"] | _XUSB["dpad_down"],
    4: _XUSB["dpad_down"],
    5: _XUSB["dpad_down"] | _XUSB["dpad_left"],
    6: _XUSB["dpad_left"],
    7: _XUSB["dpad_left"] | _XUSB["dpad_up"],
}

AXIS_CENTER = 32767
TRIGGER_FULL = 255


class VirtualPadBackend:
    """Report 4 → 虚拟 Xbox 360 手柄。latest-wins：只保留最新一帧（丢中间帧）。

    线程模型：asyncio 侧调 update()（非阻塞，只换最新帧）；后台线程按
    最大 ~60Hz 消费（vgamepad.update() 是同步 USB 提交，不能跑在事件循环里）。
    """

    def __init__(self):
        self._lock = threading.Lock()
        self._latest = None          # 最新 Report4 字节（list[int]）或 None
        self._stop = threading.Event()
        self._thread = None
        self._gamepad = None
        self.available = False
        self.error = ""

    # ---- 生命周期 -------------------------------------------------------

    def start(self) -> bool:
        """尝试初始化 ViGEm；失败时降级（available=False），server 照常运行。"""
        try:
            import vgamepad as vg  # noqa: 延迟导入，未安装时不影响 server 启动
        except Exception as e:
            self.error = f"vgamepad 未安装: {e}"
            log.warning("virtual_pad: %s", self.error)
            return False
        try:
            self._gamepad = vg.VX360Gamepad()
        except Exception as e:
            self.error = f"ViGEm 初始化失败（检查 ViGEmBus 驱动）: {e}"
            log.warning("virtual_pad: %s", self.error)
            return False
        self.available = True
        self._thread = threading.Thread(target=self._run, daemon=True,
                                        name="virtual-pad")
        self._thread.start()
        log.info("virtual_pad: ViGEm Xbox 360 手柄已就绪")
        return True

    def stop(self):
        self._stop.set()
        self._gamepad = None
        self.available = False

    # ---- 数据入口 -------------------------------------------------------

    # 全中位 Report4：按钮 0、Hat 回中 0x0F、五轴中值 32767。
    # 手机断线 / App 被杀 / 换机重连时喂这一帧，避免虚拟手柄一直保持最后一帧。
    NEUTRAL_REPORT = [
        0x00, 0x00, 0x00, 0x0F,
        0xFF, 0x7F, 0xFF, 0x7F, 0xFF, 0x7F, 0xFF, 0x7F, 0xFF, 0x7F,
    ]

    def neutral(self) -> None:
        """立即归中（离线兜底）：按钮全松、摇杆回中、扳机 0。

        走与 [update] 相同的 latest-wins 队列，由后台线程下一帧应用；
        标准形态（form=gamepad）下 axes 全中值 → 扳机 0、双摇杆居中。
        """
        if not self.available:
            return
        with self._lock:
            self._latest = (list(self.NEUTRAL_REPORT), "gamepad")

    def update(self, bytes_list, form="gamepad") -> bool:
        """收一帧 Report 4（14 字节 list[int]）+ 手柄形态。非阻塞，只换最新帧。

        form：'gamepad' = 标准 XInput 键位（默认，旧手机端没有该字段）；
              'flight' = 飞行手柄预设——第 5 轴槽（axes[4]）是油门，
              映射到右扳机；右摇杆 Y 位（axes[3]）归零。
        """
        if not self.available or not bytes_list or len(bytes_list) != 14:
            return False
        with self._lock:
            self._latest = (list(bytes_list), form)
        return True

    # ---- 后台消费 -------------------------------------------------------

    def _run(self):
        import time
        interval = 1.0 / 60.0
        while not self._stop.is_set():
            with self._lock:
                frame = self._latest
                self._latest = None
            if frame is not None:
                try:
                    if isinstance(frame, tuple):
                        b, form = frame
                    else:  # 兼容：旧调用方只喂字节
                        b, form = frame, "gamepad"
                    self._apply(b, form)
                except Exception as e:
                    log.warning("virtual_pad apply 失败: %s", e)
            time.sleep(interval)

    def _apply(self, b, form="gamepad"):
        g = self._gamepad
        if g is None:
            return
        buttons = b[0] | (b[1] << 8) | ((b[2] & 0x07) << 16)
        hat = b[3] & 0x0F
        axes = [b[4 + i * 2] | (b[5 + i * 2] << 8) for i in range(5)]

        # ---- 按钮 ----
        mask = 0
        for bit, flag in _BIT_TO_XUSB:
            if buttons & (1 << bit):
                mask |= flag
        for bit, flag in _BIT2_TO_XUSB:
            if buttons & (1 << bit):
                mask |= flag
        # web 模式：D-pad 在按钮位（12=上 13=下 14=左 15=右）
        dpad_mask = 0
        for bit, flag in _WEB_DPAD:
            if buttons & (1 << bit):
                dpad_mask |= flag
        # native/android 模式：D-pad 在 hat
        if hat != 0x0F:
            dpad_mask |= _HAT_TO_BITS.get(hat, 0)
        mask |= dpad_mask

        g.reset()
        if mask:
            g.press_button(button=mask)

        # ---- 轴（Report4 0..65535，中值 32767 → XInput -1..1）----
        def axis(raw):
            v = raw / 32767.5 - 1.0
            return max(-1.0, min(1.0, v))

        # 阈值：中值附近 ±2/32767 的抖动归零（触控板松手回中时的数值噪声）
        def axis_dead(raw, dead=2):
            v = axis(raw)
            return 0.0 if abs(v) < dead / 32767.5 else v

        # 符号约定差异（2026-11-16 二次标定）：只有 Y 轴与 HID/XInput 相反
        # （首次四轴全取反后用户实测画圈方向反转——镜像奇数个轴才会反转旋转方向）。
        lx = axis_dead(axes[0])
        ly = -axis_dead(axes[1])
        rx = axis_dead(axes[2])
        flight = (form == "flight")
        # 飞行手柄形态：右摇杆 Y 位归零（该位置已被油门语义接管）；
        # 油门取第 5 轴槽（axes[4]，-1..1 → 0..255 右扳机）。
        ry = 0.0 if flight else -axis_dead(axes[3])
        g.left_joystick_float(lx, ly)
        g.right_joystick_float(rx, ry)

        # ---- 扳机 ----
        if flight:
            # 飞行预设：右扳机 = 油门（模拟量，axes[4] -1..1 → 0..255）。
            lt = TRIGGER_FULL if buttons & (1 << 6) else 0
            rt = int(round((axis(axes[4]) + 1.0) / 2.0 * 255))
            rt = max(0, min(255, rt))
        else:
            # 标准形态：Report4 里 LT/RT 是按钮 bit6/7，数字量 → 满行程。
            lt = TRIGGER_FULL if buttons & (1 << 6) else 0
            rt = TRIGGER_FULL if buttons & (1 << 7) else 0
        g.left_trigger(value=lt)
        g.right_trigger(value=rt)

        g.update()


# 模块级单例：server.py 启动时 start()，pad_state 报文进来时 update()
backend = VirtualPadBackend()
