@echo off
setlocal
chcp 65001 >nul
title NBT Android Auto - one click
set "PS1=%~dp0NBT-AA-Deploy.ps1"
set "PSWIN=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if not exist "%PS1%" (
    echo [ERROR] NBT-AA-Deploy.ps1 is missing next to this file.
    pause
    exit /b 1
)

echo ==========================================================
echo   1. Plug the ENET cable into the car, ignition ON.
echo   2. Double-click this file. Nothing else.
echo      It self-checks first: if anything is wrong it stops
echo      and writes NOTHING to the car.
echo   3. It asks the car address ONCE:
echo        press ENTER        = auto-detect (ENET direct)
echo        type 169.254.x.x   = use this address
echo        type IP:port       = public mapping / tunnel
echo                          e.g. 203.0.113.10:4022
echo      Then it asks the root password once. Nothing is saved.
echo ==========================================================
echo.

where pwsh >nul 2>nul
if errorlevel 1 goto use_winps
pwsh -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%PS1%" %*
goto done

:use_winps
"%PSWIN%" -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%PS1%" %*

:done
set "RC=%ERRORLEVEL%"
echo.
echo Logs: _work\logs
if not "%RC%"=="0" echo Result code: %RC%
if not defined A2I_NOPAUSE pause
exit /b %RC%
