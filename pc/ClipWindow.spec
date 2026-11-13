# -*- mode: python ; coding: utf-8 -*-
"""历史剪贴板悬浮窗：独立单文件 exe。

主程序（MoVo PC.spec）刻意不收集 PySide6 —— Qt 的 DLL 与 DeepFilterNet
依赖的 torch 一起进 PyInstaller 的 isolate 子进程会崩（0xC0000409）。
这里单独打一个不含 torch 的 Qt 程序，托盘按需拉起，互不影响。
"""

a = Analysis(
    ['clipboard_window.py'],
    pathex=[],
    binaries=[],
    datas=[],
    hiddenimports=['clip_history', 'ui_state', 'drag_fallback', 'PySide6.QtCore',
                   'PySide6.QtGui', 'PySide6.QtWidgets', 'shiboken6'],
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
    a.binaries,
    a.datas,
    [],
    name='MoVo 剪贴板',
    debug=False,
    bootloader_ignore_signals=False,
    strip=False,
    upx=True,
    upx_exclude=[],
    runtime_tmpdir=None,
    console=False,
    disable_windowed_traceback=False,
    argv_emulation=False,
    target_arch=None,
    codesign_identity=None,
    entitlements_file=None,
    icon=['app_new.ico'],
)
