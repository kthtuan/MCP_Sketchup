@echo off
setlocal EnableExtensions DisableDelayedExpansion
title AI Sketch Bridge - Cai MCP cho Windows (ChatGPT Desktop / Antigravity)
echo.
echo  AI SKETCH BRIDGE   /   SKETCHUP 2025
echo  Dang kiem tra va cai MCP cho tai khoan Windows hien tai...
echo  Tu dong dang ky cho ChatGPT Desktop, Antigravity va Claude Desktop (neu da cai).
echo  Khong can quyen Administrator. Khong sua model.
echo.

rem Uu tien che do Node.js (0 file .exe, khong bi Bitdefender / SmartScreen chan)
if exist "%~dp0node\bin\ai-sketch-bridge.mjs" (
    where node >nul 2>&1
    if not errorlevel 1 (
        echo [OK] Phat hien Node.js - cai dat che do Zero-EXE ^(khong bien dich Bridge.exe^)...
        echo.
        node "%~dp0node\bin\ai-sketch-bridge.mjs" --install
        set "RC=%ERRORLEVEL%"
        if "%RC%"=="0" echo [OK] Da nhan phan hoi truc tiep tu SketchUp.
        if "%RC%"=="2" echo Da dang ky MCP. Chua nhan duoc thong tin model ^(hay mo SketchUp va bam Start bridge^).
        if not "%RC%"=="0" if not "%RC%"=="2" echo Chua xac nhan cai dat. Xem dong LOI o tren.
        goto done
    )
    echo [LUU Y] Chua cai Node.js. Khuyen nghi cai Node.js LTS tai https://nodejs.org
    echo         de chay khong can file .exe va tranh bi Bitdefender / Antivirus chan.
    echo         Dang thu che do du phong .NET ^(Bridge.exe^)...
    echo.
)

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
