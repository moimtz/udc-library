@echo off
rem AI service of the library (same PC, 127.0.0.1:8766): classifies PDFs for the "Analyze" button and the bulk
rem import. The library works without it; "Analyze" is only enabled while this is running.
rem Loading the model takes about a minute; then each PDF takes ~30 s (more with OCR).
rem Where the work runs (CPU / GPU when free / GPU): DEVICE_MODE in ai\config.py (see ai\README.md).
rem "run_ai.bat --log" (the start-up task, no window): output to ai\logs\ai.log
rem (ai\logs\ai.log.old keeps the previous 10 MB).

rem work in the ai folder (this script lives in ai\scripts)
cd /d "%~dp0.."

set PYTHONUTF8=1
set PYTHONUNBUFFERED=1
rem the shared code (UDC notation and syntax) lives in shared\python
set "PYTHONPATH=%CD%;%CD%\..\shared\python"
set "LOG="
if /i "%~1"=="--log" (
    if not exist logs mkdir logs
    set "LOG=%CD%\logs\ai.log"
)

:loop
if defined LOG (
    if exist "%LOG%" for %%F in ("%LOG%") do if %%~zF GTR 10000000 move /y "%LOG%" "%LOG%.old" >nul
    echo ==== %DATE% %TIME% starting >> "%LOG%"
    .venv\Scripts\python.exe -m udc_ai serve >> "%LOG%" 2>&1
    echo ==== %DATE% %TIME% AI service stopped, restarting in 10 seconds >> "%LOG%"
) else (
    .venv\Scripts\python.exe -m udc_ai serve
    echo AI service stopped. Restarting in 10 seconds ^(close this window to quit^)...
)
rem ping instead of timeout: timeout fails without a console (start-up task)
ping -n 11 127.0.0.1 >nul
goto loop
