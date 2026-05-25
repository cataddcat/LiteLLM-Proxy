@echo off
REM ============================================================
REM  Local LLM Failover Proxy — boot LiteLLM on port 4000
REM ============================================================

setlocal EnableDelayedExpansion
cd /d "%~dp0"

REM --- Force UTF-8 on stdout (avoids cp1252 crash on banner) --
set PYTHONIOENCODING=utf-8
set PYTHONUTF8=1

REM --- Activate venv ------------------------------------------
if not exist ".venv\Scripts\activate.bat" (
    echo [ERROR] .venv not found. Run from this dir:
    echo   uv venv --python 3.12
    echo   .venv\Scripts\Activate.ps1
    echo   uv pip install "litellm[proxy]^>=1.55.0"
    exit /b 1
)
call ".venv\Scripts\activate.bat"

REM --- Load .env ----------------------------------------------
if not exist ".env" (
    echo [ERROR] .env not found. Copy .env.example to .env and fill in keys.
    exit /b 1
)
for /f "usebackq eol=# tokens=1,* delims==" %%A in (".env") do (
    set "%%A=%%B"
)

REM --- Launch -------------------------------------------------
echo.
echo Starting LiteLLM proxy on http://localhost:4000 ...
echo Press Ctrl+C to stop.
echo.
litellm --config config.yaml --host 127.0.0.1 --port 4000

endlocal
