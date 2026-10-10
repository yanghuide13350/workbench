@echo off
setlocal
cd /d "%~dp0"
py -3.11 -m venv .venv-desktop
if errorlevel 1 goto fail
.venv-desktop\Scripts\python.exe -m pip install -r requirements-desktop.txt
if errorlevel 1 goto fail
.venv-desktop\Scripts\python.exe scripts\build_desktop.py
if errorlevel 1 goto fail
where ISCC.exe >nul 2>nul
if errorlevel 1 (
  echo Portable ZIP ready. Install Inno Setup 6 for a Setup.exe installer.
) else (
  ISCC.exe packaging\windows.iss
  if errorlevel 1 goto fail
)
explorer dist
pause
exit /b 0
:fail
echo Build failed. See the error above.
pause
exit /b 1
