"""MoVo PC 端服务：WSS 接收文字/按键，直接在本机打字。"""

import asyncio
import json
import os
import queue
import socket
import ssl
import sys
import threading
from datetime import datetime

from aiohttp import web

import cert as cert_module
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
DATA_DIR = os.path.join(APP_DIR, "data")
LOG_DIR = os.path.join(APP_DIR, "logs")
CONFIG_FILE = os.path.join(APP_DIR, "config.json")


def get_local_ip():
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        s.connect(("8.8.8.8", 80))
        return s.getsockname()[0]
    except Exception:
        return "127.0.0.1"
    finally:
        s.close()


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


class TextServer:
    def __init__(self, on_log=None, on_status=None, port=None):
        self.on_log = on_log or (lambda _msg: None)
        self.on_status = on_status or (lambda _running: None)
        cfg = load_config()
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
        # 麦克风模式（手机当电脑麦克风/送话器）
        self.monitor = bool(cfg.get("monitor", False))    # 本机扬声器播放
        self.denoise = bool(cfg.get("denoise", True))     # AI 降噪
        self.cable_route = bool(cfg.get("cable_route", True))  # 送入 CABLE 虚拟声卡
        self._mic_active = False        # 手机是否在推流
        self._mic_buf = bytearray()     # 原始 44.1kHz int16 PCM
        self._mic_rate = 44100
        self._pump_thread = None
        self._pump_stop = threading.Event()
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
        ws = web.WebSocketResponse(heartbeat=20)
        await ws.prepare(request)
        with self._ws_lock:
            self._ws = ws
        self._log("📱 手机已连接")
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
            self._log(f"❌ 连接异常: {e}")
        finally:
            with self._ws_lock:
                self._ws = None
            self._clip_stop.set()
            self._set_mic(False)
            self._log("📱 手机已断开")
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
        elif t == "clipmon":
            self._set_clipmon(bool(data.get("on")))
        elif t == "mic":
            self._set_mic(bool(data.get("on")),
                          int(data.get("rate") or 44100))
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

    def _set_mic(self, on, rate=44100):
        """手机端工作模式切换：开/关音频接收与输出路由。"""
        if not on:
            self._mic_active = False
            self._pump_stop.set()
            if self._pump_thread and self._pump_thread.is_alive():
                self._pump_thread.join(timeout=1.5)
            self._pump_thread = None
            for st in self._streams:
                try:
                    st.stop(); st.close()
                except Exception:
                    pass
            self._streams = []
            self._mic_buf.clear()
            self._log("🎙 麦克风接收：关")
            return

        if self._mic_active and self._mic_rate == rate:
            # 仅开关项变化：重建输出流即可
            for st in self._streams:
                try:
                    st.stop(); st.close()
                except Exception:
                    pass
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
        try:
            for name, dev in targets:
                st = sd.OutputStream(samplerate=48000, channels=1,
                                     dtype="int16", blocksize=0,
                                     latency="low", device=dev)
                st.start()
                self._streams.append(st)
                self._log(f"🎙 输出→{name} (48kHz{' +降噪' if use_df else ''})")
        except Exception as e:
            self._log(f"❌ 输出流启动失败: {e}")
            for st in self._streams:
                try:
                    st.stop(); st.close()
                except Exception:
                    pass
            self._streams = []
            return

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
            for st in self._streams:
                try:
                    st.write(out16.reshape(-1, 1))
                except Exception:
                    pass
