@echo off
REM nvidia-telemetry-block - double-clickable launcher for a Procmon capture.
REM Self-elevates to Administrator, then runs a 3-minute capture.

net session >nul 2>&1
if %errorlevel% NEQ 0 (
    echo Requesting Administrator rights...
    powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
    exit /b
)

powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Capture-NvidiaTraffic.ps1" -Seconds 180
pause
