@echo off
setlocal
powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "%~dp0docker-suspend.ps1"
exit /b %ERRORLEVEL%
