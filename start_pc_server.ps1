# MoVo PC tray launcher - portable, no hardcoded dev-machine paths.
# ASCII only: Windows PowerShell 5.1 reads BOM-less scripts as ANSI.
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
$pc   = Join-Path $root 'pc'
$venv = Join-Path $pc '.venv'
$py   = Join-Path $venv 'Scripts\python.exe'
$pyw  = Join-Path $venv 'Scripts\pythonw.exe'

if (-not (Test-Path -LiteralPath $py)) {
    Write-Host '[MoVo] venv missing, creating and installing dependencies...'
    $launcher = Get-Command py -ErrorAction SilentlyContinue
    if ($launcher) { & py -3.12 -m venv $venv } else { & python -m venv $venv }
    & $py -m pip install -q --upgrade pip -i https://pypi.tuna.tsinghua.edu.cn/simple
    & $py -m pip install -q -r (Join-Path $pc 'requirements.txt') -i https://pypi.tuna.tsinghua.edu.cn/simple
}

$env:PYTHONIOENCODING = 'utf-8'
Set-Location -LiteralPath $pc
Start-Process -FilePath $pyw -ArgumentList 'app.py' -WorkingDirectory $pc
Write-Host '[MoVo] tray app started (port 18892)'
