@echo off
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\build.ps1"
set "EDA_EXIT=%ERRORLEVEL%"
pause
exit /b %EDA_EXIT%
