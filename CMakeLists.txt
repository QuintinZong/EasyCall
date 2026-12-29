cmake_minimum_required(VERSION 3.21)

# 版本号唯一来源: src/ec_update.h 里的 EC_VERSION (CI 会校验它与 version.txt 一致)
file(READ "${CMAKE_CURRENT_SOURCE_DIR}/src/ec_update.h" EC_UPDATE_HEADER)
if(NOT EC_UPDATE_HEADER MATCHES "EC_VERSION[ \t]*=[ \t]*L\"([^\"]+)\"")
    message(FATAL_ERROR "无法从 src/ec_update.h 读取 EC_VERSION")
endif()
set(EC_VERSION "${CMAKE_MATCH_1}")

if(APPLE)
    # 必须在 project() 之前设置部署目标
    set(CMAKE_OSX_DEPLOYMENT_TARGET "11.0" CACHE STRING "最低 macOS 版本")
    project(EasyCall LANGUAGES CXX OBJCXX)
else()
    project(EasyCall LANGUAGES CXX)
endif()

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

if(POLICY CMP0091)
    cmake_policy(SET CMP0091 NEW)   # MSVC 运行时库通过 CMAKE_MSVC_RUNTIME_LIBRARY 选择
endif()
set(CMAKE_MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>")

option(EC_BUILD_TEACHER "构建 Windows 教师端" ON)
option(EC_BUILD_BOARD   "构建 Windows 班级大屏端" ON)
option(EC_BUILD_UPDATER "构建 Windows 在线更新器" ON)

# 设置单配置/多配置生成器一致的可执行文件输出目录
function(ec_set_runtime_output target dir)
    set_target_properties(${target} PROPERTIES
        RUNTIME_OUTPUT_DIRECTORY           "${dir}"
        RUNTIME_OUTPUT_DIRECTORY_DEBUG     "${dir}"
        RUNTIME_OUTPUT_DIRECTORY_RELEASE   "${dir}"
        RUNTIME_OUTPUT_DIRECTORY_RELWITHDEBINFO "${dir}"
        RUNTIME_OUTPUT_DIRECTORY_MINSIZEREL "${dir}")
endfunction()

if(WIN32)
    enable_language(RC)

    if(NOT (EC_BUILD_TEACHER OR EC_BUILD_BOARD OR EC_BUILD_UPDATER))
        message(FATAL_ERROR "至少需要启用一个 Windows 构建目标")
    endif()

    # CI 会通过环境变量提供静态 libcurl 的位置; 也可以在命令行传
    # -DCURL_INCLUDE_DIR=... -DCURL_LIBRARY=...
    if(DEFINED ENV{CURL_INC} AND NOT CURL_INCLUDE_DIR)
        set(CURL_INCLUDE_DIR "$ENV{CURL_INC}" CACHE PATH "libcurl include 目录")
    endif()
    if(MSVC AND DEFINED ENV{CURL_MSVC} AND NOT CURL_LIBRARY)
        set(CURL_LIBRARY "$ENV{CURL_MSVC}" CACHE FILEPATH "libcurl 静态库")
    endif()
    find_package(CURL REQUIRED)
    # 不直接使用 CURL::libcurl: FindCURL 在 Windows 上会混入 pkg-config 找到的
    # 另一套 libcurl(例如 MinGW 静态库), 与指定的 CURL_LIBRARY 冲突。
    add_library(ec_curl UNKNOWN IMPORTED)
    set_target_properties(ec_curl PROPERTIES
        IMPORTED_LOCATION "${CURL_LIBRARY}"
        INTERFACE_INCLUDE_DIRECTORIES "${CURL_INCLUDE_DIR}"
        INTERFACE_COMPILE_DEFINITIONS "CURL_STATICLIB")

    # .rc 只放图标, 清单统一在链接后用 Windows SDK 的 mt.exe 嵌入:
    # - MinGW 的 ld 会自动链接 default-manifest.o, 与 .rc 里的清单冲突;
    # - MSVC 由 CMake 传入 /MANIFEST:EMBED, 与 .rc 里的清单也会冲突。
    set_source_files_properties(src/app_teacher.rc src/app_board.rc PROPERTIES
        COMPILE_DEFINITIONS "EC_RC_NO_MANIFEST")
    set(EC_MT "")
    if(MSVC)
        set(EC_MT "${CMAKE_MT}")
    endif()
    if(NOT EC_MT)
        find_program(EC_MT NAMES mt)
    endif()
    if(NOT EC_MT)
        file(GLOB EC_SDK_BIN_DIRS LIST_DIRECTORIES true
            "C:/Program Files (x86)/Windows Kits/10/bin/*")
        list(SORT EC_SDK_BIN_DIRS COMPARE NATURAL ORDER DESCENDING)
        foreach(_dir IN LISTS EC_SDK_BIN_DIRS)
            if(EXISTS "${_dir}/x64/mt.exe")
                set(EC_MT "${_dir}/x64/mt.exe")
                break()
            endif()
        endforeach()
    endif()
    if(NOT EC_MT)
        message(WARNING "未找到 mt.exe, 产物将不包含 app.manifest")
    endif()

    set(EC_WIN_LIBS
        comctl32 comdlg32 ws2_32 gdi32 user32 gdiplus advapi32
        crypt32 secur32 bcrypt iphlpapi uxtheme)
    if(MSVC)
        # WinToast / WinRT 语音所需(MinGW 不使用)
        list(APPEND EC_WIN_LIBS ole32 shell32 propsys runtimeobject shlwapi windowsapp)
    endif()

    # 所有目标共同的部分: 字符集、静态链接、资源文件搜索路径
    function(ec_configure_win_target target)
        target_compile_definitions(${target} PRIVATE
            UNICODE _UNICODE
            WINVER=0x0601 _WIN32_IE=0x0600
            CURL_STATICLIB)
        target_include_directories(${target} PRIVATE
            "${CMAKE_SOURCE_DIR}/src"
            "${CMAKE_SOURCE_DIR}")
        target_link_libraries(${target} PRIVATE ec_curl ${EC_WIN_LIBS})

        if(MSVC)
            target_compile_options(${target} PRIVATE /utf-8 /permissive- /EHsc)
        else()
            target_compile_options(${target} PRIVATE -pthread)
            target_link_options(${target} PRIVATE -static -pthread -municode)
        endif()
        if(EC_MT)
            add_custom_command(TARGET ${target} POST_BUILD
                COMMAND "${EC_MT}" -nologo -manifest "${CMAKE_SOURCE_DIR}/src/app.manifest"
                        "-outputresource:$<TARGET_FILE:${target}>;#1"
                VERBATIM)
        endif()
        ec_set_runtime_output(${target} "${CMAKE_SOURCE_DIR}/dist")
    endfunction()

    if(EC_BUILD_TEACHER)
        add_executable(EasyCall-Teacher WIN32
            src/teacher.cpp
            src/ec_net.cpp
            src/ec_update.cpp
            src/ec_xlsx.cpp
            src/app_teacher.rc)
        target_compile_definitions(EasyCall-Teacher PRIVATE _WIN32_WINNT=0x0601)
        ec_configure_win_target(EasyCall-Teacher)
    endif()

    if(EC_BUILD_UPDATER)
        add_executable(updater WIN32
            src/updater.cpp
            src/ec_update.cpp
            src/ec_net.cpp)
        target_compile_definitions(updater PRIVATE _WIN32_WINNT=0x0601)
        ec_configure_win_target(updater)
    endif()

    if(EC_BUILD_BOARD)
        set(EC_BOARD_SOURCES
            src/board.cpp
            src/ec_net.cpp
            src/ec_update.cpp
            src/app_board.rc)
        set(EC_BOARD_HAS_WINTOAST OFF)

        # WinToast 依赖 MSVC 的 WRL / WinRT, MinGW 下自动退回普通通知
        if(MSVC AND EXISTS "${CMAKE_SOURCE_DIR}/src/wintoastlib.cpp")
            list(APPEND EC_BOARD_SOURCES
                src/wintoastlib.cpp
                src/ec_speech_winrt.cpp)
            set(EC_BOARD_HAS_WINTOAST ON)
        endif()

        add_executable(EasyCall-Board WIN32 ${EC_BOARD_SOURCES})
        if(MSVC)
            target_compile_definitions(EasyCall-Board PRIVATE _WIN32_WINNT=0x0A00)
        else()
            target_compile_definitions(EasyCall-Board PRIVATE _WIN32_WINNT=0x0601)
        endif()
        ec_configure_win_target(EasyCall-Board)

        if(EC_BOARD_HAS_WINTOAST)
            target_compile_definitions(EasyCall-Board PRIVATE
                HAVE_WINTOAST
                _SILENCE_EXPERIMENTAL_COROUTINE_DEPRECATION_WARNINGS)
        endif()
    endif()

elseif(APPLE)
    find_package(CURL REQUIRED)
    find_library(COCOA_FRAMEWORK Cocoa REQUIRED)

    # build_mac.sh 会传入与 CMAKE_OSX_ARCHITECTURES 对应的值;
    # 直接 cmake 构建时按当前架构推断, 供在线更新资产名使用
    if(NOT EC_MAC_ARCH)
        if(CMAKE_OSX_ARCHITECTURES)
            list(LENGTH CMAKE_OSX_ARCHITECTURES EC_ARCH_COUNT)
            if(EC_ARCH_COUNT GREATER 1)
                set(EC_MAC_ARCH "universal")
            else()
                set(EC_MAC_ARCH "${CMAKE_OSX_ARCHITECTURES}")
            endif()
        else()
            execute_process(COMMAND uname -m OUTPUT_VARIABLE EC_MAC_ARCH
                            OUTPUT_STRIP_TRAILING_WHITESPACE)
        endif()
    endif()

    set(EC_MAC_OUTPUT_DIR "${CMAKE_SOURCE_DIR}/dist-mac"
        CACHE PATH "macOS .app 输出目录")

    # Info.plist 里的 @VERSION@ 来自 src/ec_update.h
    set(VERSION "${EC_VERSION}")
    configure_file("${CMAKE_SOURCE_DIR}/src/mac/Info.plist.in"
                   "${CMAKE_CURRENT_BINARY_DIR}/Info.plist" @ONLY)

    # Compile Swift separately so Makefiles and universal builds remain supported.
    execute_process(COMMAND xcrun --find swiftc OUTPUT_VARIABLE EC_SWIFTC
                    OUTPUT_STRIP_TRAILING_WHITESPACE COMMAND_ERROR_IS_FATAL ANY)
    execute_process(COMMAND xcrun --sdk macosx --show-sdk-path OUTPUT_VARIABLE EC_SDK
                    OUTPUT_STRIP_TRAILING_WHITESPACE COMMAND_ERROR_IS_FATAL ANY)
    get_filename_component(EC_SWIFT_BIN "${EC_SWIFTC}" DIRECTORY)
    set(EC_ARCHS ${CMAKE_OSX_ARCHITECTURES})
    if(NOT EC_ARCHS)
        set(EC_ARCHS "${EC_MAC_ARCH}")
    endif()
    set(EC_OBJECTS "")
    foreach(arch IN LISTS EC_ARCHS)
        set(obj "${CMAKE_CURRENT_BINARY_DIR}/TeacherView-${arch}.o")
        add_custom_command(OUTPUT "${obj}"
            COMMAND "${EC_SWIFTC}" -parse-as-library -O -sdk "${EC_SDK}"
                -target "${arch}-apple-macosx${CMAKE_OSX_DEPLOYMENT_TARGET}"
                -emit-object "${CMAKE_CURRENT_SOURCE_DIR}/src/mac/TeacherView.swift" -o "${obj}"
            DEPENDS src/mac/TeacherView.swift VERBATIM)
        list(APPEND EC_OBJECTS "${obj}")
    endforeach()
    set(EC_UI "${CMAKE_CURRENT_BINARY_DIR}/TeacherView-${EC_MAC_ARCH}-linked.o")
    add_custom_command(OUTPUT "${EC_UI}" COMMAND xcrun lipo -create ${EC_OBJECTS} -output "${EC_UI}"
                       DEPENDS ${EC_OBJECTS} VERBATIM)
    set_source_files_properties("${EC_UI}" PROPERTIES EXTERNAL_OBJECT TRUE)
    add_executable(EasyCall-Teacher MACOSX_BUNDLE
        "${EC_UI}"
        src/mac/teacher_mac.mm
        src/mac/ec_core.cpp
        src/ec_xlsx.cpp)

    set_source_files_properties(src/mac/teacher_mac.mm PROPERTIES
        COMPILE_OPTIONS "-fobjc-arc")

    target_compile_definitions(EasyCall-Teacher PRIVATE
        EC_VERSION_STR="${EC_VERSION}"
        EC_MAC_ARCH="${EC_MAC_ARCH}")
    target_link_directories(EasyCall-Teacher PRIVATE
        "${EC_SWIFT_BIN}/../lib/swift/macosx" "${EC_SDK}/usr/lib/swift")
    target_link_libraries(EasyCall-Teacher PRIVATE
        "-framework SwiftUI"
        CURL::libcurl
        ${COCOA_FRAMEWORK}
        iconv)
    ec_set_runtime_output(EasyCall-Teacher "${EC_MAC_OUTPUT_DIR}")

    set_target_properties(EasyCall-Teacher PROPERTIES
        MACOSX_BUNDLE_BUNDLE_NAME "EasyCall 教师端"
        MACOSX_BUNDLE_GUI_IDENTIFIER "io.github.quintinzong.easycall.teacher"
        MACOSX_BUNDLE_INFO_PLIST "${CMAKE_CURRENT_BINARY_DIR}/Info.plist"
        MACOSX_BUNDLE_ICON_FILE "AppIcon")

    # 用 icon/Teacher.png 生成 AppIcon.icns 并放进 .app
    if(EXISTS "${CMAKE_SOURCE_DIR}/icon/Teacher.png")
        set(EC_ICONSET "${CMAKE_CURRENT_BINARY_DIR}/AppIcon.iconset")
        set(EC_ICNS "${CMAKE_CURRENT_BINARY_DIR}/AppIcon.icns")
        file(REMOVE_RECURSE "${EC_ICONSET}")
        file(MAKE_DIRECTORY "${EC_ICONSET}")
        foreach(s 16 32 128 256 512)
            math(EXPR d "${s} * 2")
            execute_process(COMMAND sips -z ${s} ${s}
                "${CMAKE_SOURCE_DIR}/icon/Teacher.png"
                --out "${EC_ICONSET}/icon_${s}x${s}.png"
                RESULT_VARIABLE _sips_rc OUTPUT_QUIET ERROR_QUIET)
            execute_process(COMMAND sips -z ${d} ${d}
                "${CMAKE_SOURCE_DIR}/icon/Teacher.png"
                --out "${EC_ICONSET}/icon_${s}x${s}@2x.png"
                RESULT_VARIABLE _sips_rc2 OUTPUT_QUIET ERROR_QUIET)
        endforeach()
        execute_process(COMMAND iconutil -c icns "${EC_ICONSET}" -o "${EC_ICNS}"
            RESULT_VARIABLE _iconutil_rc OUTPUT_QUIET ERROR_QUIET)
        if(EXISTS "${EC_ICNS}")
            set_source_files_properties("${EC_ICNS}" PROPERTIES
                MACOSX_PACKAGE_LOCATION Resources
                GENERATED TRUE)
            target_sources(EasyCall-Teacher PRIVATE "${EC_ICNS}")
        else()
            message(WARNING "生成 AppIcon.icns 失败, 将使用默认图标")
        endif()
    endif()

else()
    message(FATAL_ERROR "EasyCall 只支持 Windows 与 macOS 构建")
endif()
