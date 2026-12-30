@echo off
setlocal
set "APP_DIR=%~dp0"
set "PS_SCRIPT=%APP_DIR%src\AdbSuperTool.ps1"

if not exist "%PS_SCRIPT%" (
    echo [ERROR] Could not find "%PS_SCRIPT%".
    echo Make sure the whole ADB-Super-Tool folder was extracted together.
    pause
    exit /b 1
)

powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%PS_SCRIPT%" %*
set "EXITCODE=%ERRORLEVEL%"

rem When the user double-clicks the launcher (no arguments) and something fails,
rem keep the window open so the error message can be read.
if "%~1"=="" if not "%EXITCODE%"=="0" pause
exit /b %EXITCODE%
