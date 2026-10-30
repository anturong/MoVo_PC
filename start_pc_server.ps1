$ErrorActionPreference = 'Stop'
$src = 'D:/RAID_NAS备份/x/MoVo-PC/src'
Set-Location -LiteralPath $src
$env:PYTHONIOENCODING = 'utf-8'
& 'C:/Users/41456/AppData/Local/Programs/Python/Python310/python.exe' start_server.py
