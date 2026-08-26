@echo off
setlocal

pushd "%~dp0"

set "SUPERVISOR_SCRIPT=Signalling\Start-SignallingServerSupervisor.ps1"
if not exist "%SUPERVISOR_SCRIPT%" (
    echo [ERROR] Supervisor script was not found under the Signalling folder.
    echo Copy the complete Signalling folder together with this CMD file.
    popd
    pause
    exit /b 1
)

powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File ".\%SUPERVISOR_SCRIPT%" -ShowConsole %*
set EXIT_CODE=%ERRORLEVEL%

popd
if not "%EXIT_CODE%"=="0" pause
exit /b %EXIT_CODE%
