@echo off
setlocal EnableExtensions DisableDelayedExpansion
title AI Sketch Bridge - Cai MCP tu dong cho Windows (Zero-EXE)
echo.
echo  AI SKETCH BRIDGE   /   SKETCHUP 2025
echo  Dang kiem tra va tu dong cai MCP cho tai khoan Windows hien tai...
echo  Tu dong dang ky cho ChatGPT Desktop, Antigravity va Claude Desktop (neu da cai).
echo  Khong can quyen Administrator. Khong tao file .exe. Khong sua model.
echo.

if not exist "%~dp0node\bin\ai-sketch-bridge.mjs" goto unpack

set "PORTABLE_NODE=%LOCALAPPDATA%\AI-Sketch-Bridge\runtime\node\node.exe"

rem 1. Tim Node.js trong PATH, thu muc mac dinh hoac ban portable da tai
set "NODE_EXE="
for /f "delims=" %%I in ('where node 2^>nul') do (
    if not defined NODE_EXE set "NODE_EXE=%%I"
)
if not defined NODE_EXE if exist "%ProgramFiles%\nodejs\node.exe" set "NODE_EXE=%ProgramFiles%\nodejs\node.exe"
if not defined NODE_EXE if exist "%LOCALAPPDATA%\Programs\nodejs\node.exe" set "NODE_EXE=%LOCALAPPDATA%\Programs\nodejs\node.exe"
if not defined NODE_EXE if exist "%PORTABLE_NODE%" set "NODE_EXE=%PORTABLE_NODE%"

rem 2. Neu chua co Node.js -> thu winget truoc (bo qua em neu winget loi 0x8a15000f)
if not defined NODE_EXE (
    where winget >nul 2>&1
    if not errorlevel 1 (
        echo [INFO] Chua co Node.js. Dang thu cai Node.js LTS chinh chu qua winget...
        winget install -e --id OpenJS.NodeJS.LTS --accept-package-agreements --accept-source-agreements --silent >nul 2>&1
        if exist "%ProgramFiles%\nodejs\node.exe" set "NODE_EXE=%ProgramFiles%\nodejs\node.exe"
        if not defined NODE_EXE if exist "%LOCALAPPDATA%\Programs\nodejs\node.exe" set "NODE_EXE=%LOCALAPPDATA%\Programs\nodejs\node.exe"
        if not defined NODE_EXE (
            for /f "delims=" %%I in ('where node 2^>nul') do (
                if not defined NODE_EXE set "NODE_EXE=%%I"
            )
        )
    )
)

rem 3. Neu winget khong kha dung -> tu dong tai Node.js 22 LTS portable chinh chu tu nodejs.org (khong can quyen Admin, xac thuc SHA-256)
if not defined NODE_EXE (
    echo [INFO] Dang tu dong tai Node.js LTS portable chinh chu tu https://nodejs.org ...
    echo        ^(Ban ky so boi OpenJS Foundation, khong can quyen Admin, an toan voi Bitdefender^)
    powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -Command ^
      "$ErrorActionPreference='Stop'; [Net.ServicePointManager]::SecurityProtocol=[Net.SecurityProtocolType]::Tls12;" ^
      "$idx=Invoke-RestMethod 'https://nodejs.org/dist/index.json';" ^
      "$lts=$idx | Where-Object { $_.lts -and $_.version -like 'v22.*' } | Select-Object -First 1;" ^
      "if(-not $lts){ $lts=$idx | Where-Object { $_.lts } | Select-Object -First 1 };" ^
      "$ver=$lts.version; $name='node-' + $ver + '-win-x64'; $zipName=$name + '.zip';" ^
      "$base='https://nodejs.org/dist/' + $ver + '/';" ^
      "$sums=(Invoke-WebRequest ($base + 'SHASUMS256.txt') -UseBasicParsing).Content;" ^
      "$line=($sums -split '\r?\n') | Where-Object { $_ -match ('\s+' + [regex]::Escape($zipName) + '$') } | Select-Object -First 1;" ^
      "if(-not $line){ throw 'Khong tim thay SHA256 cho ' + $zipName };" ^
      "$expected=($line -split '\s+')[0].ToLower();" ^
      "$tmp=Join-Path $env:TEMP ('aisb_' + $zipName); $ext=Join-Path $env:TEMP ('aisb_ext_' + [guid]::NewGuid().ToString('N'));" ^
      "try {" ^
      "  Invoke-WebRequest ($base + $zipName) -OutFile $tmp -UseBasicParsing;" ^
      "  $actual=(Get-FileHash $tmp -Algorithm SHA256).Hash.ToLower();" ^
      "  if($actual -ne $expected){ throw 'SHA256 khong khop cho ' + $zipName };" ^
      "  Expand-Archive -Path $tmp -DestinationPath $ext -Force;" ^
      "  $dst=Join-Path $env:LOCALAPPDATA 'AI-Sketch-Bridge\runtime\node';" ^
      "  if(Test-Path $dst){ Remove-Item $dst -Recurse -Force };" ^
      "  New-Item -ItemType Directory -Path (Split-Path $dst) -Force | Out-Null;" ^
      "  Move-Item (Join-Path $ext $name) $dst;" ^
      "  Write-Host ('[OK] NODE LTS   /  Da tai va xac thuc SHA-256: ' + $ver);" ^
      "} finally { Remove-Item $tmp,$ext -Recurse -Force -ErrorAction SilentlyContinue }"
    if exist "%PORTABLE_NODE%" set "NODE_EXE=%PORTABLE_NODE%"
)

rem 4. Chay cai dat Zero-EXE bang Node.js (khong bao gio bien dich Bridge-Setup.exe)
if defined NODE_EXE (
    echo [OK] Su dung Node.js: %NODE_EXE%
    echo [OK] Cai dat che do Zero-EXE ^(khong tao Bridge-Setup.exe / Bridge.exe^)...
    echo.
    "%NODE_EXE%" "%~dp0node\bin\ai-sketch-bridge.mjs" --install
    set "RC=%ERRORLEVEL%"
    if "%RC%"=="0" echo [OK] Da cai xong va nhan phan hoi truc tiep tu SketchUp.
    if "%RC%"=="2" echo [OK] Da dang ky MCP xong. Hay mo SketchUp va bam Start bridge de bat dau.
    if not "%RC%"=="0" if not "%RC%"=="2" echo Chua xac nhan cai dat. Xem dong LOI o tren.
    goto done
)

echo [LOI] Khong tu dong tai duoc Node.js ^(kiem tra ket noi Internet^).
echo       Vui long tai Node.js LTS tai https://nodejs.org roi chay lai Cai-MCP.cmd.
set "RC=1"
goto done

:unpack
echo Hay giai nen toan bo ZIP roi chay lai Cai-MCP.cmd.
set "RC=1"
:done
echo.
pause
exit /b %RC%
