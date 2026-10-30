@echo off
chcp 65001 >nul
cd /d "%~dp0"

if not exist ".venv\Scripts\python.exe" (
    echo [MoVo] 创建虚拟环境...
    python -m venv .venv || goto :err
)

echo [MoVo] 安装依赖...
".venv\Scripts\python.exe" -m pip install -q --upgrade pip -i https://pypi.tuna.tsinghua.edu.cn/simple
".venv\Scripts\python.exe" -m pip install -q -r requirements.txt -i https://pypi.tuna.tsinghua.edu.cn/simple || goto :err

echo [MoVo] 启动托盘程序...
start "" ".venv\Scripts\pythonw.exe" app.py
exit /b 0

:err
echo.
echo [MoVo] 启动失败，请检查上面的报错。
pause
exit /b 1
