@echo off
rem Установщик русификатора Dungeons of Eternity. Запускает install.ps1 из этой же папки.
chcp 65001 >nul
if not exist "%~dp0install.ps1" (
  echo Сначала распакуй архив целиком: ПКМ по архиву -^> Извлечь всё. Потом запусти Установить.bat из распакованной папки.
  echo.
  pause
  exit /b 1
)
powershell -NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Minimized -File "%~dp0install.ps1"
