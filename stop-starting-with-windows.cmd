@echo off
rem Undoes start-with-windows.cmd.
set "STARTUP=%APPDATA%\Microsoft\Windows\Start Menu\Programs\Startup"
if exist "%STARTUP%\APC mini.cmd" del "%STARTUP%\APC mini.cmd"
echo The APC mini will no longer start with Windows.
pause
