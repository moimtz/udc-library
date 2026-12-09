@echo off
rem AI service of the library (same PC, 127.0.0.1:8766): classifies PDFs for the "Analyze" button and the bulk
rem import. The library works without it; "Analyze" is only enabled while this is running.
rem Loading the model takes about a minute; then each PDF takes ~30 s (more with OCR).
rem Where the work runs (CPU / GPU when free / GPU): DEVICE_MODE in ai\config.py (see ai\README.md).
rem "run_ai.bat --log" (the start-up task, no window): output to ai\logs\ai.log
rem (ai\logs\ai.log.old keeps the previous 10 MB).

rem work in the ai folder (this script lives in ai\scripts)
cd /d "%~dp0.."

rem ---- Settings you may want to change ---------------------------------
rem Where the work runs (see ai\README.md, "CPU or GPU"):
rem   cpu   never use the graphics card (default).
rem   auto  use the GPU only while nobody else does; needs PyTorch with CUDA and nvidia-ml-py.
rem   gpu   use the GPU whenever there is one.
set UDC_AI_DEVICE=cpu
rem For auto: tune with what nvidia-smi shows on this PC (empty = the value in ai\config.py).
rem   memory other programs may use before the GPU counts as busy (desktop alone: ~0.5-1.5 GB)
set UDC_AI_GPU_OTHERS_MAX_GB=
rem   memory always left free for the PC's owner, besides ours
set UDC_AI_GPU_MIN_FREE_GB=
rem   the most GPU memory the AI takes
set UDC_AI_GPU_MAX_MEMORY_GB=
rem   % of GPU use by others above which the GPU counts as busy
set UDC_AI_GPU_BUSY_UTILIZATION=
rem   1 = also give way to any other process on the card; leave it empty (0) on Windows,
rem   where the desktop's own processes (dwm.exe...) are always listed
set UDC_AI_GPU_YIELD_TO_PROCESSES=
rem This PC's own values go in scripts\run_ai.local.bat (not in git, so "git pull" never clashes with them):
rem the same "set ..." lines, which win over the ones above.
if exist "%~dp0run_ai.local.bat" call "%~dp0run_ai.local.bat"
rem ----------------------------------------------------------------------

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
