@echo off
setlocal
set "SCRIPT_DIR=%~dp0"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT_DIR%start_backend.ps1" %*
set "EXIT_CODE=%ERRORLEVEL%"
if not "%EXIT_CODE%"=="0" (
    echo.
    echo WakilAI backend script exited with code %EXIT_CODE%.
)
echo.
if "%~1"=="" pause
exit /b %EXIT_CODE%
