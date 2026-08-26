@echo off
setlocal
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0Prepare-SignallingServerPortablePackage.ps1" -PackageRoot "%~dp0"
if errorlevel 1 (
    echo.
    echo Failed to prepare the portable signalling server package.
    pause
    exit /b 1
)
echo.
echo Portable signalling server package is ready.
pause
