@echo off
rem Starts the APC mini listener in a minimised window and opens the pad map in the browser.
rem Close that window (or press Ctrl+C in it) to stop.
start "APC mini" /min powershell -NoExit -NoProfile -ExecutionPolicy Bypass -File "%~dp0apc-shortcuts.ps1" -OpenEditor
