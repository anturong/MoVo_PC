"""剪贴板历史：记录 PC ↔ 手机双向共享过的文字。

- 最多 16 条，新内容置顶，相同文字去重（移到最前）
- 落盘到 %APPDATA%\\MoVo PC\\clipboard_history.json，重启后仍在
- 原子写（临时文件 + os.replace），悬浮窗进程轮询读取不会读到半截
- 只增不删：不做清空接口，超出上限才淘汰最旧一条
- 顶层 features_seeded 标志：功能说明只在首次运行时预置一次
"""

import json
import os
import threading
from datetime import datetime

MAX_ITEMS = 16

# 功能说明：预置成 5 条真实历史记录（能复制、能拖放），手写板排第一。
# 顺序与安装向导 C 位横幅一致。
FEATURE_SOURCE = "功能说明"
FEATURE_TEXTS = [
    "手机当手写板，手写直接上屏",
    "手机变电脑输入法 / 无线麦克风",
    "共享剪贴板：手机与 PC 双向同步",
    "16 条历史剪贴板，可拖到其它软件",
    "局域网 WSS 加密，断线自动重连",
]

_USER_DATA = os.path.join(
    os.environ.get("APPDATA") or os.path.expanduser("~"), "MoVo PC")
HISTORY_FILE = os.path.join(_USER_DATA, "clipboard_history.json")


class ClipHistory:
    def __init__(self, path=None, limit=MAX_ITEMS):
        self.path = path or HISTORY_FILE
        self.limit = limit
        self._lock = threading.Lock()

    def _read_raw(self):
        """读取整个 JSON 对象（含 features_seeded 标志）。"""
        try:
            with open(self.path, "r", encoding="utf-8") as f:
                data = json.load(f)
            return data if isinstance(data, dict) else {}
        except Exception:
            return {}

    def load(self):
        """读取历史。文件不存在/损坏时返回空列表，绝不中断服务。"""
        data = self._read_raw()
        items = data.get("items", []) if isinstance(data, dict) else data
        if not isinstance(items, list):
            return []
        return [
            it for it in items
            if isinstance(it, dict) and isinstance(it.get("text"), str)
        ][:self.limit]

    def add(self, text, source="PC"):
        """追加一条（去重置顶），返回最新列表。"""
        if not text or not isinstance(text, str):
            return None
        now = datetime.now()
        entry = {
            "text": text,
            "time": now.strftime("%m-%d %H:%M"),
            "ts": now.timestamp(),
            "source": source,
        }
        with self._lock:
            items = [it for it in self.load() if it.get("text") != text]
            items.insert(0, entry)
            items = items[:self.limit]
            self._write(items)
        return items

    def _write(self, items, seeded=None):
        """原子写。seeded 未指定时沿用文件里已有的标志，绝不被 add 抹掉。"""
        try:
            if seeded is None:
                seeded = bool(self._read_raw().get("features_seeded"))
            os.makedirs(os.path.dirname(self.path), exist_ok=True)
            tmp = self.path + ".tmp"
            with open(tmp, "w", encoding="utf-8") as f:
                json.dump({"version": 2, "features_seeded": bool(seeded),
                           "items": items},
                          f, ensure_ascii=False, indent=2)
            os.replace(tmp, self.path)
        except Exception:
            pass

    def seed_features_once(self):
        """首次运行把 5 条功能说明预置进历史，只写一次。

        用户之后复制真实内容会把说明按正常历史规则顶掉；即使 5 条全部
        被挤出 16 条，也不会在下次启动时重新冒出来。
        """
        with self._lock:
            raw = self._read_raw()
            if raw.get("features_seeded"):
                return False
            items = raw.get("items", [])
            if not isinstance(items, list):
                items = []
            now = datetime.now()
            # 倒序插入：置顶写入，倒序才能让 FEATURE_TEXTS[0] 排在最前
            for text in reversed(FEATURE_TEXTS):
                items = [it for it in items if not (
                    isinstance(it, dict) and it.get("text") == text)]
                items.insert(0, {
                    "text": text,
                    "time": now.strftime("%m-%d %H:%M"),
                    "ts": now.timestamp(),
                    "source": FEATURE_SOURCE,
                })
            self._write(items[:self.limit], seeded=True)
        return True


def seed_features_once(path=None):
    """模块级便捷入口，供主程序启动时调用一次。"""
    return ClipHistory(path).seed_features_once()
