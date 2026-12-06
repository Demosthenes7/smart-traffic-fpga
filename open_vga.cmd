@echo off
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\prepare.ps1"
if errorlevel 1 exit /b 1
set "QUARTUS_EXE=D:\intelFPGA\17.1\quartus\bin64\quartus.exe"
if not exist "%QUARTUS_EXE%" set "QUARTUS_EXE=D:\1Z_2026EDA\quartus\bin64\quartus.exe"
start "" /D "D:\EDA-work\traffic_smart" "%QUARTUS_EXE%" "D:\EDA-work\traffic_smart\traffic_smart_vga.qpf"
