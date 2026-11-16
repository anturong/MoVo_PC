# -*- mode: python ; coding: utf-8 -*-
from PyInstaller.utils.hooks import collect_all

datas = [('app_new.ico', '.'), ('version.txt', '.'), ('models', 'models')]
binaries = []
hiddenimports = ['server', 'input_ops', 'cert', 'numpy', 'sounddevice', 'df', 'df.enhance', 'df.deepfilternet3',
                 'clip_history', 'ui_state', 'virtual_pad', 'vgamepad']
# 注意：PySide6 不进主 exe（见 ClipWindow.spec），避免 Qt 与 torch 的打包冲突
tmp_ret = collect_all('df')
datas += tmp_ret[0]; binaries += tmp_ret[1]; hiddenimports += tmp_ret[2]
# vgamepad：ViGEm 客户端 DLL 在包内，collect_all 连二进制一起收（计划 1 手柄桥接）
try:
    tmp_ret = collect_all('vgamepad')
    datas += tmp_ret[0]; binaries += tmp_ret[1]; hiddenimports += tmp_ret[2]
except Exception:
    pass  # vgamepad 未安装时打包照常，桥接运行期降级

# tkinter：二维码 / 端口 / 日志三个窗口要用。宿主注入 TCL_LIBRARY、TK_LIBRARY 时
# hook-tkinter 会误判 "installation is broken" 并排除整个 tkinter，且该结论会被
# build 缓存复用（warn 文件只剩 "missing module named tkinter"），打包版一启动就
# ModuleNotFoundError。这里显式收集模块 / C 扩展 / tcl-tk 数据，不依赖该 hook。
import os
import sys as _sys
hiddenimports += ['tkinter', 'tkinter.ttk', 'tkinter.font', 'tkinter.messagebox',
                  'tkinter.filedialog', 'tkinter.scrolledtext', '_tkinter']
_dll_dir = os.path.join(_sys.base_prefix, 'DLLs')
for _dll in ('_tkinter.pyd', 'tcl86t.dll', 'tk86t.dll'):
    if os.path.isfile(os.path.join(_dll_dir, _dll)):
        binaries.append((os.path.join(_dll_dir, _dll), '.'))
_tcl_root = os.path.join(_sys.base_prefix, 'tcl')
if os.path.isdir(_tcl_root):
    for _name in os.listdir(_tcl_root):
        _p = os.path.join(_tcl_root, _name)
        if os.path.isdir(_p):
            datas.append((_p, os.path.join('tcl', _name)))


a = Analysis(
    ['app.py'],
    pathex=[],
    binaries=binaries,
    datas=datas,
    hiddenimports=hiddenimports,
    hookspath=[],
    hooksconfig={},
    runtime_hooks=[],
    excludes=[],
    noarchive=False,
    optimize=0,
)
pyz = PYZ(a.pure)

exe = EXE(
    pyz,
    a.scripts,
    [],
    exclude_binaries=True,
    name='MoVo PC',
    debug=False,
    bootloader_ignore_signals=False,
    strip=False,
    upx=True,
    console=False,
    disable_windowed_traceback=False,
    argv_emulation=False,
    target_arch=None,
    codesign_identity=None,
    entitlements_file=None,
    icon=['app_new.ico'],
)
coll = COLLECT(
    exe,
    a.binaries,
    a.datas,
    strip=False,
    upx=True,
    upx_exclude=[],
    name='MoVo PC',
)
