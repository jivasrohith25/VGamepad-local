@echo off
setlocal
cd /d "%~dp0"

echo [WWE Controller] Shutting down Node server...
for /f "tokens=5" %%a in ('netstat -a -n -o ^| findstr :3002') do (
    taskkill /F /PID %%a >nul 2>&1
)
for /f "tokens=5" %%a in ('netstat -a -n -o ^| findstr :3000') do (
    taskkill /F /PID %%a >nul 2>&1
)

echo [WWE Controller] Shutdown complete.
timeout /t 2 >nul
