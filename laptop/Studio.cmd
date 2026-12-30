@echo off
setlocal
cd /d "%~dp0"
set "PY=%LocalAppData%\Programs\Python\Python313\python.exe"
if not exist "%PY%" set "PY=python"
set "PYTHONPATH=%~dp0lib"
if not exist "%~dp0lib\mediapipe\__init__.py" (
  "%PY%" -m pip install --target "%~dp0lib" -r requirements.txt
  if errorlevel 1 goto problem
)
"%PY%" -B studio.py
if not errorlevel 1 exit /b
:problem
echo Studio gagal dibuka. Cek pesan di atas.
pause

