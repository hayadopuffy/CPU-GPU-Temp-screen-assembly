@echo off
setlocal
set "TASK=CpuGpuTempWidget"
set "HERE=%~dp0"

rem If the autostart task exists, start silently (no UAC prompt)
schtasks /query /tn "%TASK%" >nul 2>&1
if not errorlevel 1 (
    schtasks /run /tn "%TASK%" >nul 2>&1
    if not errorlevel 1 goto done
)

rem Otherwise start elevated once (single UAC prompt)
powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -Command "Start-Process powershell.exe -Verb RunAs -ArgumentList '-NoProfile','-ExecutionPolicy','Bypass','-WindowStyle','Hidden','-File','%HERE%CpuGpuWidget.ps1'"

:done
endlocal
