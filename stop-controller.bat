@echo off
setlocal
cd /d "%~dp0"

echo [WWE Controller] Shutting down C++ Engine and ending old Node scripts...
taskkill /IM VController.exe /F >nul 2>&1
taskkill /IM node.exe /F >nul 2>&1

echo [WWE Controller] Engine shutdown complete.
timeout /t 2 >nul
