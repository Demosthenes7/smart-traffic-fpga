@echo off
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\nativelink.ps1"
set "EDA_EXIT=%ERRORLEVEL%"
pause
exit /b %EDA_EXIT%
