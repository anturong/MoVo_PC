"""无界面启动 MoVo-Input PC 端服务（测试用）。"""
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

import server as s  # noqa: E402

ts = s.TextServer(on_log=lambda m: print(f"[server] {m}", flush=True))
ts.start()
print(f"[runner] serving on 0.0.0.0:{ts.port}, cert IP {ts.ip}", flush=True)

try:
    while True:
        time.sleep(3600)
except KeyboardInterrupt:
    ts.stop()
