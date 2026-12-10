@echo off
rem Makes the APC mini listener start every time Windows starts, from this folder.
rem Run it again if you move the folder. Undo with stop-starting-with-windows.cmd.
set "HERE=%~dp0"
set "STARTUP=%APPDATA%\Microsoft\Windows\Start Menu\Programs\Startup"
> "%STARTUP%\APC mini.cmd" echo @echo off
>> "%STARTUP%\APC mini.cmd" echo start "APC mini" /min powershell -NoExit -NoProfile -ExecutionPolicy Bypass -File "%HERE%apc-shortcuts.ps1"
echo The APC mini will now start with Windows.
echo (Startup file: %STARTUP%\APC mini.cmd)
pause
