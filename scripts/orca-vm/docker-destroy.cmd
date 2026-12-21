@echo off
setlocal
powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "%~dp0docker-destroy.ps1"
exit /b %ERRORLEVEL%
