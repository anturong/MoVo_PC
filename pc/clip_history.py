"""剪贴板历史：记录 PC ↔ 手机双向共享过的文字。

- 最多 16 条，新内容置顶，相同文字去重（移到最前）
- 落盘到 %APPDATA%\\MoVo PC\\clipboard_history.json，重启后仍在
- 原子写（临时文件 + os.replace），悬浮窗进程轮询读取不会读到半截
- 只增不删：不做清空接口，超出上限才淘汰最旧一条
"""

import json
import os
import threading
from datetime import datetime

MAX_ITEMS = 16

_USER_DATA = os.path.join(
    os.environ.get("APPDATA") or os.path.expanduser("~"), "MoVo PC")
HISTORY_FILE = os.path.join(_USER_DATA, "clipboard_history.json")


class ClipHistory:
    def __init__(self, path=None, limit=MAX_ITEMS):
        self.path = path or HISTORY_FILE
        self.limit = limit
        self._lock = threading.Lock()

    def load(self):
        """读取历史。文件不存在/损坏时返回空列表，绝不中断服务。"""
        try:
            with open(self.path, "r", encoding="utf-8") as f:
                data = json.load(f)
            items = data.get("items", []) if isinstance(data, dict) else data
            if not isinstance(items, list):
                return []
            return [
                it for it in items
                if isinstance(it, dict) and isinstance(it.get("text"), str)
            ][:self.limit]
        except Exception:
            return []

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

    def _write(self, items):
        try:
            os.makedirs(os.path.dirname(self.path), exist_ok=True)
            tmp = self.path + ".tmp"
            with open(tmp, "w", encoding="utf-8") as f:
                json.dump({"version": 1, "items": items},
                          f, ensure_ascii=False, indent=2)
            os.replace(tmp, self.path)
        except Exception:
            pass
