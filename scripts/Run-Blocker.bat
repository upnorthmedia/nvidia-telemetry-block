@echo off
REM nvidia-telemetry-block - double-clickable launcher for non-technical users.
REM Self-elevates to Administrator, then opens the interactive menu.

net session >nul 2>&1
if %errorlevel% NEQ 0 (
    echo Requesting Administrator rights...
    powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
    exit /b
)

powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Block-NvidiaTelemetry.ps1"
pause
