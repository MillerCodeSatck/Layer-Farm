@echo off
setlocal
title Layer Farm P1

set "GODOT=D:\godot\Godot_v4.7.2-stable_win64.exe"
set "GAME=%~dp0"
if "%GAME:~-1%"=="\" set "GAME=%GAME:~0,-1%"

if not exist "%GODOT%" (
  echo [ERROR] Godot not found: %GODOT%
  echo Edit this file and fix the GODOT= line.
  pause
  exit /b 1
)

echo Starting Layer Farm P1 ...
start "" "%GODOT%" --path "%GAME%"

