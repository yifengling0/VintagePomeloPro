@echo off
setlocal
if /i not "%~nx1"=="re3demo.exe" exit /b 2
if not exist "%~dp0x64\d3d11.dll" exit /b 3
if not exist "%~dp0x64\dxgi.dll" exit /b 3
if not exist "%~dp0dxvk.conf" exit /b 3

rem Keep explicit user choices. The wildcard also covers Steam's full DLL path.
set "rules=HKCU\Software\Wine\AppDefaults\re3demo.exe\DllOverrides"
call :disableOverlay gameoverlayrenderer64
if errorlevel 1 exit /b 4
call :disableOverlay *gameoverlayrenderer64
if errorlevel 1 exit /b 4

set "WINEHUA_D3D_BACKEND=dxvk_legacy"
set "WINEHUA_DXVK_ROOT=/storage/Users/currentUser/Download/com.vintage.pomelopro/compat-profiles/re3demo-direct"
set "VPP_RE3_RG16_TEST=1"
set "DXVK_WINEHUA_SINGLE_GPU_WORK=1"
set "DXVK_CONFIG_FILE=%~dp0dxvk.conf"
set "WINEDLLOVERRIDES=d3d11,dxgi=n,b"
%* -dx11
exit /b %errorlevel%

:disableOverlay
reg query "%rules%" /v "%~1" >nul 2>&1
if not errorlevel 1 exit /b 0
reg add "%rules%" /v "%~1" /t REG_SZ /d "" /f >nul
exit /b %errorlevel%
