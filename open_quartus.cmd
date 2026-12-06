@echo off
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\prepare.ps1"
if errorlevel 1 (pause & exit /b 1)
start "" /D "D:\EDA-work\traffic_smart" "D:\1Z_2026EDA\quartus\bin64\quartus.exe" "D:\EDA-work\traffic_smart\traffic_smart.qpf"
