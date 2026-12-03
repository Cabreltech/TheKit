@echo off
title TheKit
cd /d "%~dp0"
if exist "%~dp0TheKit.ps1" (
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0TheKit.ps1"
) else if exist "%~dp0Toolkit\TheKit.ps1" (
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0Toolkit\TheKit.ps1"
) else (
    echo TheKit.ps1 not found.
    pause
    exit /b 1
)
if errorlevel 1 pause
