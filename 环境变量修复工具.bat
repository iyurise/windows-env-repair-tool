@echo off
setlocal
chcp 65001 >nul
title Windows 环境变量修复工具

set "SCRIPT=%~dp0EnvironmentRepair.ps1"
set "POWERSHELL=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
set "MODE=%~1"
if not defined MODE set "MODE=Interactive"

if not exist "%SCRIPT%" (
    echo [错误] 未找到 EnvironmentRepair.ps1
    echo 请保持 BAT 与 PS1 文件位于同一文件夹。
    pause
    exit /b 1
)

if not exist "%POWERSHELL%" (
    echo [错误] 未找到 Windows PowerShell 5.1。
    pause
    exit /b 1
)

"%POWERSHELL%" -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT%" -Mode "%MODE%"

if errorlevel 1 (
    echo.
    echo 工具异常退出，请查看 logs 文件夹中的日志。
    pause
)

endlocal
