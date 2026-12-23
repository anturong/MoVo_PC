"""MoVo PC 端服务：WSS 接收文字/按键，直接在本机打字。"""

import asyncio
import ctypes
import json
import multiprocessing as mp
import os
import queue
import shutil
import subprocess
import time
import socket
import ssl
import sys
import threading
from datetime import datetime

from aiohttp import web

import cert as cert_module
import clip_history
import virtual_pad

_last_pad_log = [0.0]  # pad_state 诊断日志限频时间戳（模块级）
_last_mouse_log = [0.0]  # mouse 诊断日志限频时间戳（模块级，1s 一条）
import input_ops

try:
    import numpy as np
    import sounddevice as sd
except Exception:
    np = None
    sd = None

# DeepFilterNet 推理引用（_init_denoiser 懒加载后赋值）
_torch_no_grad = None
_torch_as_tensor = None
_df_features = None
_as_complex = None

APP_DIR = os.path.dirname(sys.executable) if getattr(sys, 'frozen', False) \
    else os.path.dirname(os.path.abspath(__file__))
# 可写数据目录：%APPDATA%\MoVo PC（安装到 Program Files 时安装目录不可写）
_USER_DATA = os.path.join(os.environ.get("APPDATA") or os.path.expanduser("~"),
                          "MoVo PC")
DATA_DIR = os.path.join(_USER_DATA, "data")
LOG_DIR = os.path.join(_USER_DATA, "logs")
CONFIG_FILE = os.path.join(_USER_DATA, "config.json")


def _migrate_old_data():
    """旧版本把配置/证书写在安装目录，一次性迁移到用户数据目录。"""
    try:
        if not os.path.exists(CONFIG_FILE) \
                and os.path.isfile(os.path.join(APP_DIR, "config.json")):
            os.makedirs(_USER_DATA, exist_ok=True)
            shutil.copy2(os.path.join(APP_DIR, "config.json"), CONFIG_FILE)
        old_data = os.path.join(APP_DIR, "data")
        if os.path.isdir(old_data) and not os.path.isdir(DATA_DIR):
            shutil.copytree(old_data, DATA_DIR)
    except Exception:
        pass


_migrate_old_data()


def _audio_worker(cmd_q, targets, ready_ev):
    """音频输出子进程：把 PortAudio 原生崩溃隔离在子进程里。

    targets = [(显示名, 设备索引或None)]
    命令：None=退出，bytes=写入 48kHz int16 单声道 PCM。
    """
    streams = []
    try:
        import sounddevice as sd
        import numpy as np
        for _name, dev in targets:
            try:
                st = sd.OutputStream(samplerate=48000, channels=1,
                                     dtype="int16", blocksize=0, device=dev)
                st.start()
                streams.append(st)
            except Exception:
                pass
        ready_ev.set()
        if not streams:
            return
        while True:
            item = cmd_q.get()
            if item is None:
                break
            buf = np.frombuffer(item, dtype=np.int16).reshape(-1, 1)
            for st in streams:
                try:
                    st.write(buf)
                except Exception:
                    pass
    except Exception:
        pass
    finally:
        for st in streams:
            try:
                st.stop()
                st.close()
            except Exception:
                pass


def get_local_ip():
    """返回最适合二维码的本机局域网 IP。

    策略：枚举本机所有 IPv4，按网段打分排序，
    优先真实局域网（192.168 > 10.x > 172.16-31），
    排除回环/链路本地，避免 VPN / 虚拟网卡抢了默认路由导致二维码 IP 错误。
    """
    cfg = load_config()
    if cfg.get("ip"):
        return str(cfg["ip"])          # 手动指定的 IP 优先

    cands = set()
    try:
        for info in socket.getaddrinfo(socket.gethostname(), None, socket.AF_INET):
            cands.add(info[4][0])
    except Exception:
        pass
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    probe_ip = None
    try:
        s.connect(("8.8.8.8", 80))     # 不发包，仅取默认路由出口 IP
        probe_ip = s.getsockname()[0]
        cands.add(probe_ip)
    except Exception:
        pass
    finally:
        s.close()

    def score(ip, is_probe=False):
        if ip.startswith("127.") or ip.startswith("169.254."):
            return 99
        base = 3
        if ip.startswith("192.168."):
            base = 0                   # 家用/办公路由器最常见
        elif ip.startswith("10."):
            base = 1
        elif ip.split(".")[0] == "172" and len(ip.split(".")) > 1 \
                and ip.split(".")[1].isdigit() and 16 <= int(ip.split(".")[1]) <= 31:
            base = 2                   # 多为 VPN / 虚拟网卡
        if ip.endswith(".1"):
            base += 10                 # x.x.x.1 多为虚拟网卡网关地址
        if is_probe and base < 2:
            base -= 0.5                # 系统真实默认路由出口（非 VPN 时）加权
        return base

    ranked = sorted(cands, key=lambda ip: score(ip, ip == probe_ip))
    return ranked[0] if ranked else "127.0.0.1"


def load_config():
    try:
        with open(CONFIG_FILE, "r", encoding="utf-8") as f:
            return json.load(f)
    except Exception:
        return {}


def save_config(cfg):
    try:
        with open(CONFIG_FILE, "w", encoding="utf-8") as f:
            json.dump(cfg, f, ensure_ascii=False, indent=2)
    except Exception:
        pass


def pick_free_port(lo=30000, hi=60000):
    """在区间内随机挑一个当前空闲的 TCP 端口。"""
    import random

    for _ in range(50):
        p = random.randint(lo, hi)
        s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        try:
            s.bind(("0.0.0.0", p))
            return p
        except Exception:
            continue
        finally:
            s.close()
    return 8888


def _launch_app(path, args="", admin=False):
    """MacroDeck「启动程序」键：手机面板点一下，在 PC 上拉起对应程序。

    路径来自 MacroDeck 配置里存的本机路径，必须绝对路径且真实存在；
    也接受 `steam://rungameid/...` 这类 URI（走 ShellExecute 默认关联）。
    admin=True 用 runas 提权（会弹 UAC）。返回 (ok, 说明)。
    """
    path = (path or "").strip().strip('"')
    if not path:
        return False, "路径为空"
    args = (args or "").strip()
    is_uri = "://" in path
    try:
        if is_uri:
            # URI / 协议关联：交给 shell 的默认处理
            os.startfile(path)
            return True, "uri"
        if not os.path.isabs(path):
            return False, "只接受绝对路径"
        if not os.path.isfile(path):
            return False, "文件不存在"
        cwd = os.path.dirname(path) or None
        if admin:
            rc = ctypes.windll.shell32.ShellExecuteW(
                None, "runas", path, args or None, cwd, 1)
            return (rc > 32), "runas rc=%s" % rc
        subprocess.Popen(
            ('"%s" %s' % (path, args)) if args else ('"%s"' % path),
            cwd=cwd,
            close_fds=True,
            creationflags=getattr(subprocess, "CREATE_NEW_PROCESS_GROUP", 0),
        )
        return True, "popen"
    except Exception as e:
        return False, "%s: %s" % (type(e).__name__, e)


class TextServer:
    def __init__(self, on_log=None, on_status=None, port=None):
        self.on_log = on_log or (lambda _msg: None)
        self.on_status = on_status or (lambda _running: None)
        cfg = load_config()
        # v1.26.1：本机旧端口 18888 一次性改回 18892（手机端保存的地址）。
        # 只在没有迁移标记时执行；用户之后手动设别的端口不会再被覆盖。
        if int(cfg.get("port", 0) or 0) == 18888 \
                and not cfg.get("port_migrated_18892"):
            cfg["port"] = 18892
            cfg["port_migrated_18892"] = True
            save_config(cfg)
            self._log("🔌 端口已从 18888 恢复为 18892（与手机端一致）")
        if port:
            self.port = int(port)
        elif "port" in cfg:
            self.port = int(cfg["port"])
        else:
            # 首次运行：随机挑一个空闲端口并固化
            self.port = pick_free_port()
            cfg["port"] = self.port
            save_config(cfg)
            self._log(f"🆕 首次运行，随机端口 {self.port} 已固化到 config.json")
        self.ip = get_local_ip()
        self.running = False
        self._thread = None
        self._loop = None
        self._runner = None
        # 剪贴板同步（手机端 clipmon 开关控制）
        self._ws = None                 # 当前手机连接
        self._ws_lock = threading.Lock()
        self._clip_thread = None
        self._clip_stop = threading.Event()
        self._clip_last = None          # 上次看到的剪贴板内容
        self._suppress = set()          # 刚粘贴过的文字，避免回环推送
        self._clip_history = clip_history.ClipHistory()
        # 麦克风模式（手机当电脑麦克风/送话器）
        self.monitor = bool(cfg.get("monitor", False))    # 本机扬声器播放
        self.denoise = bool(cfg.get("denoise", True))     # AI 降噪
        self.cable_route = bool(cfg.get("cable_route", True))  # 送入 CABLE 虚拟声卡
        self._mic_active = False        # 手机是否在推流
        self._mic_buf = bytearray()     # 原始 44.1kHz int16 PCM
        self._mic_rate = 44100
        self._pump_thread = None
        self._pump_stop = threading.Event()
        # 音频输出子进程（隔离 PortAudio 原生崩溃）
        self._audio_child = None
        self._audio_q = None
        self._audio_ready = None
        self._audio_targets = None
        self._streams = []              # 打开的输出流
        self._df_model = None           # DeepFilterNet 懒加载
        self._df_state = None

    def change_port(self, new_port):
        """修改端口并重启服务（供托盘调用）。"""
        new_port = int(new_port)
        self.stop()
        self.port = new_port
        cfg = load_config()
        cfg["port"] = new_port
        save_config(cfg)
        self.start()

    def set_monitor(self, on):
        self.monitor = bool(on)
        cfg = load_config(); cfg["monitor"] = self.monitor; save_config(cfg)
        self._log(f"🔊 本机播放：{'开' if on else '关'}")
        if self._mic_active:
            self._set_mic(True, self._mic_rate)  # 重建输出流

    def set_denoise(self, on):
        self.denoise = bool(on)
        cfg = load_config(); cfg["denoise"] = self.denoise; save_config(cfg)
        self._log(f"🧹 AI 降噪：{'开' if on else '关'}")
        if self._mic_active:
            self._set_mic(True, self._mic_rate)

    def set_cable_route(self, on):
        self.cable_route = bool(on)
        cfg = load_config(); cfg["cable_route"] = self.cable_route; save_config(cfg)
        self._log(f"🎚 虚拟声卡路由：{'开' if on else '关'}")
        if self._mic_active:
            self._set_mic(True, self._mic_rate)

    def start(self):
        if self.running:
            return
        self.ip = get_local_ip()
        self._thread = threading.Thread(target=self._run, daemon=True)
        self._thread.start()

    def stop(self):
        if not self.running or not self._loop:
            return
        if self._loop.is_running():
            asyncio.run_coroutine_threadsafe(self._shutdown(), self._loop)

    def _log(self, msg):
        line = f"{datetime.now():%Y-%m-%d %H:%M:%S} {msg}"
        try:
            os.makedirs(LOG_DIR, exist_ok=True)
            with open(os.path.join(LOG_DIR, "server.log"), "a",
                      encoding="utf-8") as f:
                f.write(line + "\n")
        except Exception:
            pass
        try:
            self.on_log(msg)
        except Exception:
            pass

    def _run(self):
        self._loop = asyncio.new_event_loop()
        asyncio.set_event_loop(self._loop)
        try:
            self._loop.run_until_complete(self._serve())
            self._loop.run_forever()
        except Exception as e:
            self._log(f"❌ 服务启动失败: {e}")
            self.running = False
            self.on_status(False)
        finally:
            try:
                self._loop.close()
            except Exception:
                pass

    async def _serve(self):
        app = web.Application()
        app.router.add_get("/ws", self._handle_ws)
        app.router.add_get("/qr", self._handle_qr)
        app.router.add_get("/", self._handle_index)

        cert_file, key_file = cert_module.create(self.ip)
        ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        ctx.load_cert_chain(cert_file, key_file)

        self._runner = web.AppRunner(app)
        await self._runner.setup()
        site = web.TCPSite(self._runner, "0.0.0.0", self.port, ssl_context=ctx)
        try:
            await site.start()
        except Exception as e:
            self._log(f"❌ 端口 {self.port} 启动失败: {e}")
            self.running = False
            self.on_status(False)
            return
        self.running = True
        self._log(f"✅ 服务已启动 wss://{self.ip}:{self.port}")
        self.on_status(True)
        # 手柄桥接（计划 1）：ViGEm/vgamepad 缺失时降级，只记日志不影响其余功能
        if virtual_pad.backend.start():
            self._log("🎮 手柄桥接已就绪（ViGEm Xbox 360）")
        else:
            self._log(f"🎮 手柄桥接不可用: {virtual_pad.backend.error}")

    async def _shutdown(self):
        try:
            if self._runner:
                await self._runner.cleanup()
        except Exception:
            pass
        self.running = False
        self.on_status(False)
        self._log("⏹️ 服务已停止")
        if self._loop:
            self._loop.stop()

    # ── HTTP ──

    async def _handle_index(self, request):
        html = (
            "<html><head><meta charset='utf-8'><title>MoVo PC</title>"
            "<style>body{font-family:sans-serif;text-align:center;}"
            "img{width:280px;height:280px;}</style></head><body>"
            "<h2>MoVo PC</h2>"
            f"<p>wss://{self.ip}:{self.port}</p>"
            "<img src='/qr'></body></html>"
        )
        return web.Response(text=html, content_type="text/html")

    async def _handle_qr(self, request):
        import io

        import qrcode

        img = qrcode.make(f"https://{self.ip}:{self.port}")
        buf = io.BytesIO()
        img.save(buf, format="PNG")
        return web.Response(body=buf.getvalue(), content_type="image/png")

    # ── WebSocket ──

    async def _handle_ws(self, request):
        hb = 20  # WS 心跳秒数（aiohttp WebSocketResponse 没有 .heartbeat 属性，日志用它）
        ws = web.WebSocketResponse(heartbeat=hb)
        peer = request.remote or "?"
        t_conn = time.monotonic()
        await ws.prepare(request)
        with self._ws_lock:
            self._ws = ws
        self._log(f"📱 手机已连接（{peer}）")
        try:
            await ws.send_str(json.dumps({"type": "connected"}))
            async for msg in ws:
                if msg.type == web.WSMsgType.TEXT:
                    await self._on_message(json.loads(msg.data))
                elif msg.type == web.WSMsgType.BINARY:
                    # 麦克风模式：手机推来的 PCM 音频块
                    if self._mic_active:
                        self._mic_buf.extend(msg.data)
                        # 缓冲超 0.5 秒就丢老数据，防止延迟越积越大
                        limit = self._mic_rate  # 0.5s ≈ rate 字节(16bit)
                        if len(self._mic_buf) > limit:
                            del self._mic_buf[:len(self._mic_buf) - limit // 2]
                elif msg.type == web.WSMsgType.ERROR:
                    break
        except Exception as e:
            self._log(f"❌ 连接异常: {type(e).__name__}: {e}")
        finally:
            with self._ws_lock:
                self._ws = None
            self._clip_stop.set()
            self._set_mic(False)
            # 触控板兜底：手机在按住左键时断线（切后台/关屏）会留下一直按着的
            # 左键，桌面变成拖拽选中。断开即松开所有鼠标键。
            try:
                input_ops.release_all_buttons()
            except Exception:
                pass
            # 虚拟手柄兜底：手机断线时最后一帧可能还按着摇杆 / 按钮
            # （飞行油门推杆、云台、A 键解锁等），不归中就一直按着不放。
            try:
                virtual_pad.backend.neutral()
            except Exception:
                pass
            try:
                code = ws.close_code
            except Exception:
                code = None
            # 断开诊断：时长 + 异常对象 + heartbeat(20s) 记录，用来分辨
            # 「手机主动断」「心跳超时(1006 且时长≈20s 整数倍)」「PC 侧异常」。
            dur = time.monotonic() - t_conn
            try:
                exc = ws.exception()
            except Exception:
                exc = None
            why = f"{type(exc).__name__}: {exc}" if exc else "无异常"
            self._log(
                f"📱 手机已断开（close_code={code}，在线 {dur:.1f}s，{why}，"
                f"心跳={hb}s）"
            )
        return ws

    async def _on_message(self, data):
        t = data.get("type")
        loop = asyncio.get_running_loop()

        if t == "text":
            text = str(data.get("text") or "")
            if not text:
                return
            # 这次粘贴会临时改写剪贴板，监听线程要跳过，避免回环
            self._suppress.add(text)
            self._clip_history.add(text, "手机")
            try:
                await loop.run_in_executor(None, input_ops.paste_text, text)
                self._log(f"⌨️ 文字: {text}")
            except Exception as e:
                self._log(f"❌ 文字发送失败: {e}")
        elif t == "key":
            key = str(data.get("key") or "")
            mods = [str(m) for m in (data.get("mods") or [])]
            if not key:
                return
            combo = input_ops.combo_for(key, mods)
            try:
                await loop.run_in_executor(None, input_ops.send_combo, combo)
                self._log(f"⌨️ 按键: {combo}")
            except Exception as e:
                self._log(f"❌ 按键失败: {combo}: {e}")
        elif t == "mouse":
            # 触控板：PC 模式没有蓝牙 HID，指针/滚轮/左右中键走这条 WSS 通道。
            # 协议固定 {"type":"mouse","dx":float,"dy":float,"wheel":int,
            # "buttons":int}（buttons 位 1=左 2=右 4=中）。
            # 高频消息，异常只写日志绝不让 WS 断开（同 pad_state 的教训）。
            try:
                dx = float(data.get("dx") or 0)
                dy = float(data.get("dy") or 0)
                wheel = int(data.get("wheel") or 0)
                buttons = int(data.get("buttons") or 0)
            except (TypeError, ValueError):
                return
            _now = time.monotonic()
            if _now - _last_mouse_log[0] > 1.0:
                _last_mouse_log[0] = _now
                self._log(
                    f"🖱 mouse dx={dx:+.1f} dy={dy:+.1f} "
                    f"wheel={wheel} buttons={buttons}")
            try:
                await loop.run_in_executor(
                    None, input_ops.mouse_event_payload,
                    dx, dy, wheel, buttons)
            except Exception as e:
                self._log(f"❌ 鼠标处理异常: {type(e).__name__}: {e}")
        elif t == "launch":
            # MacroDeck launch-application：手机面板上的「启动程序」键。
            # 手机端只负责把 MacroDeck 里存的本机路径发过来，能不能启动由 PC 判定；
            # 失败原因回推 launch_ack，手机端弹提示（否则用户只能看 PC 日志）。
            path = str(data.get("path") or "")
            args = str(data.get("args") or "")
            admin = bool(data.get("admin"))
            ok, why = await loop.run_in_executor(
                None, _launch_app, path, args, admin)
            if ok:
                self._log(f"🚀 启动程序: {path} {args}".rstrip())
            else:
                self._log(f"❌ 启动失败: {path} —— {why}")
            if data.get("ack"):
                self._push({"type": "launch_ack", "ok": ok,
                            "path": path, "error": why})
        elif t == "clipmon":
            self._set_clipmon(bool(data.get("on")))
        elif t == "mic":
            self._set_mic(bool(data.get("on")),
                          int(data.get("rate") or 44100))
        elif t == "pad_state":
            # 手柄桥接（计划 1）：手机手柄页 Report 4 直通 ViGEm 虚拟手柄。
            # latest-wins：只喂最新帧，丢中间帧不影响手柄状态正确性。
            # 诊断日志（2026-11-16 排查 GUIDE 串位）：1s 内只记一条原始字节。
            b = data.get("b") or []
            _now = time.monotonic()
            if _now - _last_pad_log[0] > 1.0:
                _last_pad_log[0] = _now
                self._log("🎮 pad_state " + " ".join(f"{x:02X}" for x in b))
            # 异常绝不许炸掉 WS 连接（曾致每秒连接风暴：update 抛错 → handler
            # 异常 → aiohttp 关连接 → 手机秒级重连 → 再发 → 再炸）。异常进日志，
            # 连接保持，桥接侧下次报文自愈。
            try:
                ok = loop.run_in_executor(None, virtual_pad.backend.update, b)
                await ok
            except Exception as e:
                self._log(f"❌ pad_state 处理异常: {type(e).__name__}: {e}")
        elif t == "debug_log":
            text = str(data.get("text") or "")
            if text:
                self._log(f"[APP] {text}")
        # start / end / lang / binary：本版本不接受音频，忽略

    # ── 剪贴板同步（PC → 手机）──

    def _push(self, obj):
        """从任意线程向手机连接推一条 JSON 消息。"""
        with self._ws_lock:
            ws = self._ws
        if ws is None or ws.closed:
            return False
        loop = self._loop
        if loop is None or loop.is_closed():
            return False
        try:
            asyncio.run_coroutine_threadsafe(
                ws.send_str(json.dumps(obj, ensure_ascii=False)), loop)
            return True
        except Exception:
            return False

    def _set_clipmon(self, on):
        """手机端开关：启动/停止剪贴板监听线程。"""
        if on:
            self._clip_stop.clear()
            # 以当前剪贴板为基线，避免一打开就把旧内容推过去
            self._clip_last = input_ops.clipboard_text()
            if self._clip_thread and self._clip_thread.is_alive():
                return
            self._clip_thread = threading.Thread(
                target=self._clip_loop, daemon=True)
            self._clip_thread.start()
            self._log("📋 剪贴板同步：开")
        else:
            self._clip_stop.set()
            self._log("📋 剪贴板同步：关")

    def _clip_loop(self):
        """轮询剪贴板，内容变化即推送到手机。"""
        while not self._clip_stop.wait(0.8):
            text = input_ops.clipboard_text()
            if not text or text == self._clip_last:
                continue
            # 刚从手机粘贴过来的内容会临时进剪贴板，跳过防回环
            if text in self._suppress:
                self._suppress.discard(text)
                continue
            self._clip_last = text
            self._clip_history.add(text, "PC")
            if self._push({"type": "from_pc", "text": text}):
                preview = text[:60] + ("…" if len(text) > 60 else "")
                self._log(f"📋 剪贴板→手机: {preview}")

    # ── 麦克风模式（手机 → PC：本机扬声器 / CABLE 虚拟声卡）──

    def _init_denoiser(self):
        """懒加载 DeepFilterNet3（首次开启降噪时执行，约需数秒）。"""
        if self._df_model is not None:
            return True
        if np is None:
            return False
        try:
            # windowed 打包后 stdout/stderr 为 None，loguru 写日志会炸
            if sys.stderr is None:
                sys.stderr = open(os.devnull, "w", encoding="utf-8")
            if sys.stdout is None:
                sys.stdout = open(os.devnull, "w", encoding="utf-8")
            # torchaudio 新版移除了 backend.common，补一个 shim
            import types
            from dataclasses import dataclass

            try:
                import torchaudio.backend.common  # noqa: F401
            except ModuleNotFoundError:
                b = types.ModuleType("torchaudio.backend")
                c = types.ModuleType("torchaudio.backend.common")

                @dataclass
                class AudioMetaData:
                    sample_rate: int = 0
                    num_frames: int = 0
                    num_channels: int = 0
                    bits_per_sample: int = 0

                c.AudioMetaData = AudioMetaData
                b.common = c
                sys.modules["torchaudio.backend"] = b
                sys.modules["torchaudio.backend.common"] = c

            from df import init_df

            candidates = [
                # PyInstaller 打包后资源在 _internal（sys._MEIPASS）
                os.path.join(getattr(sys, "_MEIPASS", ""), "models",
                             "DeepFilterNet3"),
                os.path.join(APP_DIR, "models", "DeepFilterNet3"),
                os.path.join(os.path.expanduser("~"), ".cache",
                             "DeepFilterNet", "DeepFilterNet3"),
            ]
            model_dir = next(
                (p for p in candidates if p and os.path.isdir(p)), None)
            if model_dir is None:
                self._log("❌ 找不到 DeepFilterNet3 模型目录，降噪不可用")
                return False
            # 模型目录必须可写（df 库会在其中写 enhance.log）；
            # 装在 Program Files 时复制一份到用户数据目录
            probe = os.path.join(model_dir, ".wtest")
            try:
                with open(probe, "w") as f:
                    f.write("ok")
                os.remove(probe)
            except Exception:
                try:
                    local_dir = os.path.join(DATA_DIR, "models",
                                             "DeepFilterNet3")
                    if not os.path.isdir(local_dir):
                        os.makedirs(os.path.dirname(local_dir), exist_ok=True)
                        shutil.copytree(model_dir, local_dir)
                    model_dir = local_dir
                    self._log("📦 降噪模型已复制到用户数据目录（安装目录不可写）")
                except Exception as e:
                    self._log(f"⚠️ 模型目录不可写且复制失败，降噪将受限: {e}")
            self._df_model, self._df_state, _ = init_df(
                model_base_dir=model_dir, log_level="ERROR")
            self._df_model.eval()
            # 供泵线程使用的引用
            global _torch_no_grad, _torch_as_tensor, _df_features, _as_complex
            import torch
            from df.enhance import df_features as _dff
            from df.utils import as_complex as _ac

            _torch_no_grad = torch.no_grad
            _torch_as_tensor = torch.as_tensor
            _df_features = _dff
            _as_complex = _ac
            self._log("🧹 AI 降噪就绪 (DeepFilterNet3)")
            return True
        except Exception as e:
            self._log(f"❌ 降噪引擎初始化失败: {e}")
            self._df_model = None
            return False

    def _find_cable_device(self):
        """找 VB-Cable 的 'CABLE Input' 播放设备，找不到返回 None。"""
        if sd is None:
            return None
        try:
            for i, d in enumerate(sd.query_devices()):
                if (d.get("max_output_channels", 0) > 0
                        and "cable" in str(d.get("name", "")).lower()
                        and "input" in str(d.get("name", "")).lower()):
                    return i
        except Exception:
            pass
        return None

    def _start_audio_child(self, targets):
        """启动（或重启）音频输出子进程。"""
        ctx = mp.get_context("spawn")
        self._stop_audio_child()
        self._audio_targets = targets
        self._audio_q = ctx.Queue()
        self._audio_ready = ctx.Event()
        self._audio_child = ctx.Process(
            target=_audio_worker,
            args=(self._audio_q, targets, self._audio_ready),
            daemon=True)
        self._audio_child.start()
        if not self._audio_ready.wait(timeout=8):
            self._log("⚠️ 音频子进程打开输出超时")

    def _stop_audio_child(self):
        try:
            if self._audio_q is not None:
                self._audio_q.put(None)
        except Exception:
            pass
        try:
            if self._audio_child is not None:
                self._audio_child.join(timeout=2)
                if self._audio_child.is_alive():
                    self._audio_child.terminate()
        except Exception:
            pass
        self._audio_child = None
        self._audio_q = None

    def _set_mic(self, on, rate=44100):
        """手机端工作模式切换：开/关音频接收与输出路由。"""
        if not on:
            self._mic_active = False
            self._pump_stop.set()
            if self._pump_thread and self._pump_thread.is_alive():
                self._pump_thread.join(timeout=1.5)
            self._pump_thread = None
            self._stop_audio_child()
            self._streams = []
            self._mic_buf.clear()
            self._log("🎙 麦克风接收：关")
            return

        if self._mic_active and self._mic_rate == rate:
            # 仅开关项变化：重建输出流即可
            self._streams = []
        else:
            if self._mic_active:
                return
            self._mic_rate = rate
            self._mic_buf.clear()

        if sd is None or np is None:
            self._log("❌ 音频输出不可用：sounddevice 未安装")
            return

        # 决定输出目标：本机扬声器（monitor）+ CABLE 虚拟声卡
        targets = []
        if self.monitor:
            targets.append(("本机扬声器", None))
        if self.cable_route:
            cab = self._find_cable_device()
            if cab is not None:
                targets.append(("CABLE 虚拟声卡", cab))
        if not targets:
            targets.append(("本机扬声器(自动回退)", None))
            self._log("⚠️ 监听关且未装 CABLE，声音将无处输出，已自动回退本机扬声器")

        use_df = self.denoise and self._init_denoiser()

        # 记录输出设备清单（远程定位音频崩溃用）
        try:
            outs = [f"{i}:{d.get('name')}({d.get('max_output_channels')}ch)"
                    for i, d in enumerate(sd.query_devices())
                    if d.get("max_output_channels", 0) > 0]
            self._log("🔊 输出设备: " + (" | ".join(outs) if outs else "无"))
        except Exception:
            pass

        # 在子进程中打开输出流：PortAudio 原生崩溃只死子进程，主程序存活
        self._start_audio_child(targets)
        for name, dev in targets:
            self._log(f"🎙 输出→{name} (48kHz{' +降噪' if use_df else ''})")

        self._pump_stop = threading.Event()
        self._pump_thread = threading.Thread(
            target=self._pump_loop, args=(use_df,), daemon=True)
        self._pump_thread.start()
        self._mic_active = True
        self._log(f"🎙 麦克风接收：开 ({rate}Hz)")

    def _pump_loop(self, use_df):
        """泵线程：44.1k PCM → 48k 重采样 → (降噪) → 写入各输出流。"""
        hop = 480 * 32  # DF3 分块 320ms；降噪关时也用同一节奏，简单可靠
        res44 = np.zeros(0, dtype=np.float64)  # 44.1k 残余采样
        stop = self._pump_stop
        while not stop.is_set():
            need44 = int(round(hop * self._mic_rate / 48000))
            # 等够一块数据
            while (len(self._mic_buf) < need44 * 2 and not stop.is_set()):
                stop.wait(0.005)
            if stop.is_set():
                break
            raw = bytes(self._mic_buf[:need44 * 2])
            del self._mic_buf[:need44 * 2]
            chunk44 = np.frombuffer(raw, dtype=np.int16).astype(np.float64)
            if len(chunk44) < need44:
                continue
            # 线性重采样 44.1k→48k
            x = np.linspace(0, len(chunk44) - 1, hop)
            chunk48 = np.interp(x, np.arange(len(chunk44)), chunk44)
            if use_df and self._df_model is not None:
                try:
                    with _torch_no_grad():
                        spec, erb, sp = _df_features(
                            _torch_as_tensor(
                                chunk48.astype(np.float32).reshape(1, -1)),
                            self._df_state, self._df_model.nb_df)
                        enh = self._df_model(spec, erb, sp)[0]
                    cmplx = _as_complex(enh.squeeze(1))
                    out48 = np.asarray(self._df_state.synthesis(
                        cmplx.numpy()), dtype=np.float64).reshape(-1)
                except Exception as e:
                    self._log(f"❌ 降噪处理异常，本块直通: {e}")
                    out48 = chunk48
            else:
                out48 = chunk48
            out16 = np.clip(out48, -32768, 32767).astype(np.int16)
            # 子进程存活检查：PortAudio 原生崩溃只死子进程，这里自动重启
            if self._audio_child is None or not self._audio_child.is_alive():
                self._log("⚠️ 音频子进程崩溃，自动重启输出...")
                self._start_audio_child(self._audio_targets or [])
            try:
                self._audio_q.put(out16.tobytes())
            except Exception:
                pass
