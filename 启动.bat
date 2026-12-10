@echo off
chcp 65001 >nul
setlocal
set "APP=%~dp0GIFStudio.ps1"
set "PS=powershell"

if not exist "%APP%" (
  echo 找不到 GIFStudio.ps1，请确认它和本文件在同一个文件夹里。
  pause
  exit /b 1
)

if "%~1"=="" (
  %PS% -NoProfile -ExecutionPolicy Bypass -File "%APP%"
) else (
  %PS% -NoProfile -ExecutionPolicy Bypass -File "%APP%" -Open "%~1"
)

if errorlevel 1 (
  echo.
  echo 程序异常退出，上面是错误信息。
  pause
)
endlocal
