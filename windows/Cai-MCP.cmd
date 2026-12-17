@echo off
setlocal EnableExtensions DisableDelayedExpansion
title AI Sketch Bridge - Cai MCP tu dong cho Windows (Zero-EXE)
echo.
echo  AI SKETCH BRIDGE   /   SKETCHUP 2025
echo  Dang kiem tra va tu dong cai MCP cho tai khoan Windows hien tai...
echo  Tu dong dang ky cho ChatGPT Desktop, Antigravity va Claude Desktop (neu da cai).
echo  Khong sua model. Khong bien dich file .exe khi co Node.js.
echo.

if not exist "%~dp0node\bin\ai-sketch-bridge.mjs" goto fallback_dotnet

rem 1. Tim Node.js trong PATH hoac thu muc mac dinh
set "NODE_EXE="
for /f "delims=" %%I in ('where node 2^>nul') do (
    if not defined NODE_EXE set "NODE_EXE=%%I"
)
if not defined NODE_EXE if exist "%ProgramFiles%\nodejs\node.exe" set "NODE_EXE=%ProgramFiles%\nodejs\node.exe"
if not defined NODE_EXE if exist "%LOCALAPPDATA%\Programs\nodejs\node.exe" set "NODE_EXE=%LOCALAPPDATA%\Programs\nodejs\node.exe"

rem 2. Neu chua co Node.js -> tu dong cai Node.js LTS chinh chu qua winget (Windows 10/11)
if not defined NODE_EXE (
    where winget >nul 2>&1
    if not errorlevel 1 (
        echo [INFO] Chua co Node.js. Dang tu dong tai va cai Node.js LTS chinh chu qua winget...
        echo        ^(Goi da ky so boi OpenJS Foundation, an toan voi Bitdefender / SmartScreen^)
        echo.
        winget install -e --id OpenJS.NodeJS.LTS --accept-package-agreements --accept-source-agreements --silent
        if exist "%ProgramFiles%\nodejs\node.exe" set "NODE_EXE=%ProgramFiles%\nodejs\node.exe"
        if not defined NODE_EXE if exist "%LOCALAPPDATA%\Programs\nodejs\node.exe" set "NODE_EXE=%LOCALAPPDATA%\Programs\nodejs\node.exe"
        if not defined NODE_EXE (
            for /f "delims=" %%I in ('where node 2^>nul') do (
                if not defined NODE_EXE set "NODE_EXE=%%I"
            )
        )
    )
)

rem 3. Chay cai dat Zero-EXE bang Node.js
if defined NODE_EXE (
    echo [OK] Su dung Node.js: %NODE_EXE%
    echo [OK] Cai dat che do Zero-EXE ^(khong bien dich Bridge.exe^)...
    echo.
    "%NODE_EXE%" "%~dp0node\bin\ai-sketch-bridge.mjs" --install
    set "RC=%ERRORLEVEL%"
    if "%RC%"=="0" echo [OK] Da cai xong va nhan phan hoi truc tiep tu SketchUp.
    if "%RC%"=="2" echo [OK] Da dang ky MCP xong. Hay mo SketchUp va bam Start bridge de bat dau.
    if not "%RC%"=="0" if not "%RC%"=="2" echo Chua xac nhan cai dat. Xem dong LOI o tren.
    goto done
)

echo [LUU Y] Khong tu dong cai duoc Node.js qua winget.
echo         Khuyen nghi cai thu cong Node.js LTS tai https://nodejs.org roi chay lai Cai-MCP.cmd.
echo         Dang thu che do du phong .NET ^(Bridge.exe^)...
echo.

:fallback_dotnet
if not exist "%~dp0Bridge.cs" goto unpack
if not exist "%~dp0Setup.cs" goto unpack
set "CSC=%SystemRoot%\Microsoft.NET\Framework64\v4.0.30319\csc.exe"
if not exist "%CSC%" set "CSC=%SystemRoot%\Microsoft.NET\Framework\v4.0.30319\csc.exe"
if not exist "%CSC%" goto noframework
set "BUILD=%~dp0build"
if not exist "%BUILD%\" mkdir "%BUILD%"
if not exist "%BUILD%\" goto failed
"%CSC%" /nologo /codepage:65001 /target:exe /optimize+ /r:System.Web.Extensions.dll /r:System.Security.dll /out:"%BUILD%\Bridge-Setup.exe" "%~dp0Bridge.cs" "%~dp0Setup.cs"
if errorlevel 1 goto failed
"%BUILD%\Bridge-Setup.exe" --install
set "RC=%ERRORLEVEL%"
if "%RC%"=="0" echo [OK] Da nhan phan hoi truc tiep tu SketchUp.
if "%RC%"=="2" echo Da dang ky MCP. Chua nhan duoc thong tin model.
if not "%RC%"=="0" if not "%RC%"=="2" echo Chua xac nhan cai dat. Xem dong LOI o tren.
goto done
:unpack
echo Hay giai nen toan bo ZIP roi chay lai Cai-MCP.cmd.
set "RC=1"
goto done
:noframework
echo Khong tim thay Node.js hoac trinh bien dich C# cua .NET Framework tren Windows.
echo Vui long cai Node.js LTS tai https://nodejs.org roi chay lai Cai-MCP.cmd.
set "RC=1"
goto done
:failed
echo Khong tao duoc chuong trinh. Neu bi Bitdefender/Antivirus chan, hay cai Node.js LTS
echo tai https://nodejs.org roi chay lai Cai-MCP.cmd ^(khong can file .exe^).
set "RC=1"
:done
echo.
pause
exit /b %RC%
