@echo off
rem Wrapper so the scanner runs even when the PowerShell execution policy blocks .ps1 files.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0check-secrets.ps1" %*
exit /b %ERRORLEVEL%
