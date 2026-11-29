@echo off
setlocal enabledelayedexpansion
cd /d "%~dp0"

set CXX=g++
rem curl: installed in WinLibs toolchain (OpenXLSX-style). CI may override CURL_INC/CURL_MSVC env.
if not defined CURL_INC  set "CURL_INC=D:\WinLibs\mingw64\include"
if not defined CURL_MSVC set "CURL_MSVC=D:\WinLibs\mingw64\lib\curl\libcurl-msvc.lib"
set FLAGS=-std=c++17 -O2 -DUNICODE -D_UNICODE -DWINVER=0x0601 -D_WIN32_WINNT=0x0601 -D_WIN32_IE=0x0600 -municode -mwindows -static -pthread -DCURL_STATICLIB
set LIBS=-lcomctl32 -lcomdlg32 -lws2_32 -lgdi32 -luser32 -lgdiplus -ladvapi32 -lcrypt32 -lsecur32 -lbcrypt -liphlpapi -luxtheme

if not exist build mkdir build
if not exist dist mkdir dist

echo.
echo ============================================
echo    EasyCall ������ʼ...
echo ============================================
echo.

echo [1/3] ������Դ(��ʦ��/���Ҷ�ͼ��ֿ�)...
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

echo [2/3] ������ʦ��...
g++ %FLAGS% src\teacher.cpp src\ec_net.cpp src\ec_update.cpp src\ec_xlsx.cpp build\app_teacher.res -o dist\EasyCall-Teacher.exe -lcurl %LIBS%
if errorlevel 1 goto :err
if defined MT (
    "%MT%" -nologo -manifest src\app.manifest -outputresource:"dist\EasyCall-Teacher.exe;#1"
    if errorlevel 1 goto :err
)

rem updater.exe: standalone online updater spawned by Teacher/Board to download &amp; replace
if not exist src\ec_update.cpp goto :skip_updater
g++ %FLAGS% src\updater.cpp src\ec_update.cpp src\ec_net.cpp -o dist\updater.exe -lcurl %LIBS%
if errorlevel 1 goto :err
:skip_updater

echo [3/3] �����༶������...
if not exist src\wintoastlib.cpp goto :board_mingw
rem ---- ��⵽ WinToast ��: ���� Visual Studio(������ MSVC �� WRL) ----
set "MSVCDIR="
for /f "usebackq tokens=*" %%i in (`"C:\Program Files (x86)\Microsoft Visual Studio\Installer\vswhere.exe" -latest -products * -property installationPath 2^>nul`) do set "MSVCDIR=%%i"
if exist "%MSVCDIR%\VC\Auxiliary\Build\vcvars64.bat" goto :board_msvc
goto :board_mingw

:board_msvc
echo    ʹ�� MSVC ����(�� WinToast ֪ͨ)...
call "%MSVCDIR%\VC\Auxiliary\Build\vcvars64.bat" >nul
cl /nologo /utf-8 /permissive- /std:c++17 /O2 /MT /EHsc /DUNICODE /D_UNICODE /DWINVER=0x0601 /D_WIN32_WINNT=0x0A00 /D_WIN32_IE=0x0600 /DHAVE_WINTOAST /D_SILENCE_EXPERIMENTAL_COROUTINE_DEPRECATION_WARNINGS /I"%CURL_INC%" /DCURL_STATICLIB src\board.cpp src\ec_net.cpp src\ec_update.cpp src\wintoastlib.cpp src\ec_speech_winrt.cpp build\app_board.res /Fe:dist\EasyCall-Board.exe /link /SUBSYSTEM:WINDOWS "%CURL_MSVC%" user32.lib gdi32.lib comctl32.lib comdlg32.lib ws2_32.lib crypt32.lib secur32.lib bcrypt.lib iphlpapi.lib ole32.lib shell32.lib propsys.lib runtimeobject.lib advapi32.lib gdiplus.lib shlwapi.lib windowsapp.lib uxtheme.lib
if errorlevel 1 goto :err
goto :build_done

:board_mingw
echo    ʹ�� MinGW ����(δ���� WinToast)...
g++ %FLAGS% src\board.cpp src\ec_net.cpp src\ec_update.cpp build\app_board.res -o dist\EasyCall-Board.exe -lcurl %LIBS%
if errorlevel 1 goto :err

:build_done
echo.
echo ============================================
echo   �����ɹ�
echo   ��ʦ��:   dist\EasyCall-Teacher.exe
echo   ���Ҷ�:   dist\EasyCall-Board.exe
echo   ������:   dist\updater.exe
echo ============================================
echo.
if /i "%~1" NEQ "-nopause" pause
exit /b 0

:err
echo.
echo ============================================
echo   ����ʧ��, ��鿴������Ϣ
echo ============================================
echo.
if /i "%~1" NEQ "-nopause" pause
exit /b 1