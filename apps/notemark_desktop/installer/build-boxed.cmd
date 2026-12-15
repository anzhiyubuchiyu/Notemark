@echo off
REM Build the single-file Notemark executable with PowerShell 7.
REM The .ps1 files are UTF-8 without BOM and contain Chinese text; Windows
REM PowerShell 5.1 cannot parse them, so pwsh is required.
setlocal
set "PWSH=pwsh"
if exist "%ProgramFiles%\PowerShell\7\pwsh.exe" set "PWSH=%ProgramFiles%\PowerShell\7\pwsh.exe"
"%PWSH%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0build-boxed.ps1" %*
set "CODE=%errorlevel%"
if "%CODE%"=="9009" (
  echo PowerShell 7 ^(pwsh^) was not found on PATH.
  echo Install it with: winget install --id Microsoft.PowerShell -e
)
exit /b %CODE%
