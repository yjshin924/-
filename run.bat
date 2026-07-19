@echo off
chcp 65001 >nul
powershell -NoProfile -ExecutionPolicy Bypass -File "Master_Manager.ps1"
pause