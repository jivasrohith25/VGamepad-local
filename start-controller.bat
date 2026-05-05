@echo off
setlocal
cd /d "%~dp0"

echo [WWE Controller] Stopping old engine instances...
taskkill /IM VController.exe /F >nul 2>&1
taskkill /IM node.exe /F >nul 2>&1

echo [WWE Controller] Launching Native Background Engine...
start "" "VController.exe"

echo [WWE Controller] Engine loaded in background natively. Dashboard should open automatically!
timeout /t 2 >nul
