@echo off
setlocal enabledelayedexpansion
cd /d "%~dp0"

rem ============================================================
rem  EasyCall Windows build wrapper (CMake + Ninja)
rem  - Teacher / updater: MinGW-w64 (static)
rem  - Board: MSVC when WinToast + Visual Studio are available
rem           (WinRT toast/speech), otherwise MinGW fallback
rem  Manual build:
rem    cmake -S . -B build -G Ninja -DCMAKE_BUILD_TYPE=Release
rem    cmake --build build
rem ============================================================

if not defined CURL_INC  set "CURL_INC=D:\WinLibs\mingw64\include"
if not defined CURL_MSVC set "CURL_MSVC=D:\WinLibs\mingw64\lib\curl\libcurl-msvc.lib"

where cmake >nul 2>nul || goto :no_cmake
where ninja >nul 2>nul || goto :no_ninja

if not exist dist mkdir dist

echo.
echo ============================================
echo    EasyCall build started
echo ============================================
echo.

rem ---- detect Visual Studio (for Board/WinToast) ----
set "MSVCDIR="
for /f "usebackq tokens=*" %%i in (`"C:\Program Files (x86)\Microsoft Visual Studio\Installer\vswhere.exe" -latest -products * -property installationPath 2^>nul`) do set "MSVCDIR=%%i"
set "HAVE_MSVC=0"
set "HAVE_WINTOAST=0"
if exist src\wintoastlib.cpp set "HAVE_WINTOAST=1"
if exist "%MSVCDIR%\VC\Auxiliary\Build\vcvars64.bat" if "%HAVE_WINTOAST%"=="1" set "HAVE_MSVC=1"

if "%HAVE_MSVC%"=="1" (
    echo [1/2] MinGW: Teacher + updater
    cmake -S . -B build -G Ninja -DCMAKE_BUILD_TYPE=Release ^
        -DCMAKE_CXX_COMPILER=g++ -DCMAKE_RC_COMPILER=windres ^
        -DEC_BUILD_BOARD=OFF
    if errorlevel 1 goto :err
    cmake --build build
    if errorlevel 1 goto :err

    echo [2/2] MSVC: Board with WinToast
    call "%MSVCDIR%\VC\Auxiliary\Build\vcvars64.bat" >nul
    cmake -S . -B build-msvc -G Ninja -DCMAKE_BUILD_TYPE=Release ^
        -DCMAKE_CXX_COMPILER=cl -DCMAKE_RC_COMPILER=rc ^
        -DCURL_INCLUDE_DIR="%CURL_INC%" -DCURL_LIBRARY="%CURL_MSVC%" ^
        -DEC_BUILD_TEACHER=OFF -DEC_BUILD_UPDATER=OFF -DEC_BUILD_BOARD=ON
    if errorlevel 1 goto :err
    cmake --build build-msvc
    if errorlevel 1 goto :err
) else (
    echo [1/1] MinGW: Teacher + Board + updater without WinToast
    cmake -S . -B build -G Ninja -DCMAKE_BUILD_TYPE=Release ^
        -DCMAKE_CXX_COMPILER=g++ -DCMAKE_RC_COMPILER=windres
    if errorlevel 1 goto :err
    cmake --build build
    if errorlevel 1 goto :err
)

echo.
echo ============================================
echo   Build succeeded
echo   Teacher : dist\EasyCall-Teacher.exe
echo   Board   : dist\EasyCall-Board.exe
echo   Updater : dist\updater.exe
echo ============================================
echo.
if /i "%~1" NEQ "-nopause" pause
exit /b 0

:no_cmake
echo [ERROR] CMake not found in PATH. Install CMake 3.21+ first.
goto :err
:no_ninja
echo [ERROR] Ninja not found in PATH. Install Ninja first.
goto :err
:err
echo.
echo ============================================
echo   Build failed, check the messages above
echo ============================================
echo.
if /i "%~1" NEQ "-nopause" pause
exit /b 1
