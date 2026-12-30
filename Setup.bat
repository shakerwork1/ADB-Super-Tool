@echo off
setlocal
set "APP_DIR=%~dp0"
set "PS_SCRIPT=%APP_DIR%setup.ps1"

if not exist "%PS_SCRIPT%" (
    echo [ERROR] setup.ps1 was not found next to Setup.bat.
    pause
    exit /b 1
)

powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%PS_SCRIPT%" %*
set "EXITCODE=%ERRORLEVEL%"
echo.
if not "%EXITCODE%"=="0" (
    echo Setup did not finish successfully ^(exit code %EXITCODE%^).
) else (
    echo Setup finished successfully.
)
pause
exit /b %EXITCODE%
