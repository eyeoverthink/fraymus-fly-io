@echo off
setlocal
powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "%~dp0docker-base-snapshot.ps1"
exit /b %ERRORLEVEL%
