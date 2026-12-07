@echo off
set "QUARTUS_EXE=D:\1Z_2026EDA\quartus\bin64\quartus.exe"
if not exist "%QUARTUS_EXE%" set "QUARTUS_EXE=D:\intelFPGA\17.1\quartus\bin64\quartus.exe"
start "" /D "%~dp0" "%QUARTUS_EXE%" "%~dp0traffic_smart_vga.qpf"
