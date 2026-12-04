@echo off
chcp 65001 >nul
setlocal
cd /d "%~dp0"
set PY=offline\python\python.exe
if not exist "%PY%" set PY=python
echo.
echo   CarPlay audio activation
echo   ------------------------
echo   Plug the ENET cable, ignition ON.
echo.

set "HOST=%~1"
if "%HOST%"=="" set /p HOST=Car IP  [ENTER = 169.254.199.99 , or IP:port] :
if "%HOST%"=="" set "HOST=169.254.199.99"
set "PORT=22"
for /f "tokens=1,2 delims=:" %%a in ("%HOST%") do (
    set "HOSTIP=%%a"
    if not "%%b"=="" set "PORT=%%b"
)
if not "%HOSTIP%"=="" set "HOST=%HOSTIP%"
echo   -> %HOST% : %PORT%
echo.

set "CODE=%~2"
if "%CODE%"=="" set /p CODE=Code: 
if "%CODE%"=="" goto :eof
set "CID=%~3"
set "IDARG="
if not "%CID%"=="" set "IDARG=--id %CID%"
echo.

rem root 密码：命令行第 4 个参数 > 环境变量 A2I_PASSWORD > 交互输入（不回显、不落盘、不写进脚本）
set "PWD=%~4"
if "%PWD%"=="" if defined A2I_PASSWORD set "PWD=%A2I_PASSWORD%"
if "%PWD%"=="" set /p PWD=root password: 
if "%PWD%"=="" (
    echo   [ERROR] 没填 root 密码，什么都不会写进车机。
    goto :eof
)
rem 密码不打印、不进日志，只原样传给 python
"%PY%" assets\a2i_activate.py --ip "%HOST%" --port %PORT% --password "%PWD%" --code "%CODE%" %IDARG%
echo.
if not defined A2I_NOPAUSE pause
