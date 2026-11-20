@echo off
rem Windows 启动。先离开脚本目录：UNC 或开机后还没连上的网络盘会让 wsl.exe 失败。
cd /d "%USERPROFILE%" 2>nul
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0start.ps1" %*
if errorlevel 1 (
  echo.
  echo 启动未完成。请按上面的说明处理后重新运行。
  pause
)
