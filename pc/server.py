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


class TextServer:
    def __init__(self, on_log=None, on_status=None, port=None):
        self.on_log = on_log or (lambda _msg: None)
        self.on_status = on_status or (lambda _running: None)
        self.port = port or int(load_config().get("port", 8888))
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
        # 麦克风模式（手机当电脑麦克风）
        self._mic_stream = None         # sounddevice 播放流
        self._mic_buf = bytearray()     # 待播放 PCM 字节缓冲
        self._mic_rate = 44100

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
                    if self._mic_stream is not None:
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

    # ── 麦克风模式（手机 → PC 扬声器）──

    def _set_mic(self, on, rate=44100):
        """手机端工作模式切换：开/关扬声器播放流。"""
        if not on:
            if self._mic_stream is not None:
                try:
                    self._mic_stream.stop()
                    self._mic_stream.close()
                except Exception:
                    pass
                self._mic_stream = None
                self._mic_buf.clear()
                self._log("🎙 麦克风播放：关")
            return
        if self._mic_stream is not None:
            return
        if sd is None or np is None:
            self._log("❌ 麦克风播放不可用：sounddevice 未安装")
            return
        try:
            self._mic_rate = rate
            self._mic_buf.clear()
            stream = sd.OutputStream(
                samplerate=rate,
                channels=1,
                dtype="int16",
                blocksize=0,
                callback=self._mic_callback)
            stream.start()
            self._mic_stream = stream
            self._log(f"🎙 麦克风播放：开 ({rate}Hz)")
        except Exception as e:
            self._mic_stream = None
            self._log(f"❌ 麦克风播放启动失败: {e}")

    def _mic_callback(self, outdata, frames, time_info, status):
        """播放回调：从缓冲取 PCM，不够就补静音。"""
        need = frames * 2  # int16 = 2 字节/采样
        buf = self._mic_buf
        if len(buf) < need:
            outdata[:] = np.zeros((frames, 1), dtype="int16")
            return
        chunk = np.frombuffer(bytes(buf[:need]), dtype=np.int16)
        del buf[:need]
        outdata[:] = chunk.reshape(-1, 1)
