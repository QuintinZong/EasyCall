@echo off
rem ============================================================
rem  EasyCall 班级叫号系统 - 一键构建脚本
rem  产物输出: dist\EasyCall-Teacher.exe (教师端)
rem         dist\EasyCall-Board.exe  	  (教室端)
rem Gtihub构建：自动调用build.bat -nopause
rem  说明: 若 src\ 下存在 wintoastlib.h/.cpp, 教室端自动改用 MSVC 编译以支持 WinToast 与 WinRT 语音
rem  资源: src\app_teacher.rc / src\app_board.rc 分别携带两端各自的 exe 图标
rem ============================================================
setlocal enabledelayedexpansion
cd /d "%~dp0"

set CXX=g++
rem curl: installed in WinLibs toolchain (OpenXLSX-style). CI may override CURL_INC/CURL_MSVC env.
if not defined CURL_INC  set "CURL_INC=D:\WinLibs\mingw64\include"
if not defined CURL_MSVC set "CURL_MSVC=D:\WinLibs\mingw64\lib\curl\libcurl-msvc.lib"
set FLAGS=-std=c++17 -O2 -DUNICODE -D_UNICODE -DWINVER=0x0601 -D_WIN32_WINNT=0x0601 -D_WIN32_IE=0x0600 -municode -mwindows -static -pthread -DCURL_STATICLIB
set LIBS=-lcomctl32 -lcomdlg32 -lws2_32 -lgdi32 -luser32 -lgdiplus -ladvapi32 -lcrypt32 -lsecur32 -lbcrypt -liphlpapi

if not exist build mkdir build
if not exist dist mkdir dist

echo.
echo ============================================
echo    EasyCall 构建开始...
echo ============================================
echo.

echo [1/3] 编译资源(教师端/教室端图标分开)...
set "MT="
for /f "usebackq delims=" %%m in (`dir /b /o-n "C:\Program Files (x86)\Windows Kits\10\bin" 2^>nul`) do (
    if not defined MT if exist "C:\Program Files (x86)\Windows Kits\10\bin\%%m\x64\mt.exe" set "MT=C:\Program Files (x86)\Windows Kits\10\bin\%%m\x64\mt.exe"
)
rem MT_MODE: mt.exe available - res carries icon only, manifest embedded after link
if defined MT (
    echo 1001 ICON "icon/Teacher.ico"> build\app_teacher.rc
) else (
    copy /y src\app_teacher.rc build\app_teacher.rc >nul
)
windres build\app_teacher.rc -O coff -o build\app_teacher.res
if errorlevel 1 goto :err
windres src\app_board.rc -O coff -o build\app_board.res
if errorlevel 1 goto :err

echo [2/3] 构建教师端...
g++ %FLAGS% src\teacher.cpp src\ec_net.cpp src\ec_xlsx.cpp build\app_teacher.res -o dist\EasyCall-Teacher.exe -lcurl %LIBS%
if errorlevel 1 goto :err
if defined MT (
    "%MT%" -nologo -manifest src\app.manifest -outputresource:"dist\EasyCall-Teacher.exe;#1"
    if errorlevel 1 goto :err
)

echo [3/3] 构建班级大屏端...
if not exist src\wintoastlib.cpp goto :board_mingw
rem ---- 检测到 WinToast 库: 查找 Visual Studio(库依赖 MSVC 的 WRL) ----
set "MSVCDIR="
for /f "usebackq tokens=*" %%i in (`"C:\Program Files (x86)\Microsoft Visual Studio\Installer\vswhere.exe" -latest -products * -property installationPath 2^>nul`) do set "MSVCDIR=%%i"
if exist "%MSVCDIR%\VC\Auxiliary\Build\vcvars64.bat" goto :board_msvc
goto :board_mingw

:board_msvc
echo    使用 MSVC 构建(含 WinToast 通知)...
call "%MSVCDIR%\VC\Auxiliary\Build\vcvars64.bat" >nul
cl /nologo /utf-8 /permissive- /std:c++17 /O2 /MT /EHsc /DUNICODE /D_UNICODE /DWINVER=0x0601 /D_WIN32_WINNT=0x0A00 /D_WIN32_IE=0x0600 /DHAVE_WINTOAST /D_SILENCE_EXPERIMENTAL_COROUTINE_DEPRECATION_WARNINGS /I"%CURL_INC%" /DCURL_STATICLIB src\board.cpp src\ec_net.cpp src\wintoastlib.cpp src\ec_speech_winrt.cpp build\app_board.res /Fe:dist\EasyCall-Board.exe /link /SUBSYSTEM:WINDOWS "%CURL_MSVC%" user32.lib gdi32.lib comctl32.lib comdlg32.lib ws2_32.lib crypt32.lib secur32.lib bcrypt.lib iphlpapi.lib ole32.lib shell32.lib propsys.lib runtimeobject.lib advapi32.lib gdiplus.lib shlwapi.lib windowsapp.lib
if errorlevel 1 goto :err
goto :build_done

:board_mingw
echo    使用 MinGW 构建(未集成 WinToast)...
g++ %FLAGS% src\board.cpp src\ec_net.cpp build\app_board.res -o dist\EasyCall-Board.exe -lcurl %LIBS%
if errorlevel 1 goto :err

:build_done
echo.
echo ============================================
echo   构建成功
echo   教师端:   dist\EasyCall-Teacher.exe
echo   教室端:   dist\EasyCall-Board.exe
echo ============================================
echo.
if /i "%~1" NEQ "-nopause" pause
exit /b 0

:err
echo.
echo ============================================
echo   构建失败, 请查看错误信息
echo ============================================
echo.
if /i "%~1" NEQ "-nopause" pause
exit /b 1