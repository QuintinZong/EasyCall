# EasyCall 班级叫号系统

[![Build / Release](https://github.com/QuintinZong/EasyCall/actions/workflows/build.yml/badge.svg)](https://github.com/QuintinZong/EasyCall/actions/workflows/build.yml)
[![Latest Release](https://img.shields.io/github/v/release/QuintinZong/EasyCall?label=release)](https://github.com/QuintinZong/EasyCall/releases/latest)
[![Downloads](https://img.shields.io/github/downloads/QuintinZong/EasyCall/total)](https://github.com/QuintinZong/EasyCall/releases)

教师端一键叫号，班级大屏实时显示。
教师端适配 **Windows** 与 **macOS（Apple Silicon）**；教室端（大屏）适配 **Windows**。

技术栈：C++

## 下载与更新

- 首次安装：到 [Releases](https://github.com/QuintinZong/EasyCall/releases/latest) 下载
  `EasyCall-v<version>-Windows-x86_64.zip`，解压后直接运行。
- macOS 教师端：下载 `EasyCall-Teacher-v<version>-macOS-arm64.dmg`，把「EasyCall 教师端」拖进「应用程序」。
  首次打开如提示"无法验证开发者"，见 [macOS 签名与公证](docs/RELEASING.md#macos-签名与公证)。
- 已安装旧版：程序内「检查更新」会自动下载、按 SHA-256 校验后替换，失败会自动回滚并重新打开旧版本。
  Windows 请保留同目录下的 `updater.exe`；macOS 请把 App 放在「应用程序」文件夹里（下载目录中直接运行时无法自动更新）。
- 每个 Release 都附带 `SHA256SUMS.txt`，可用 `certutil -hashfile <文件> SHA256` 校验。
- 版本元数据（版本号 / 大小 / SHA-256 / 下载地址）由 CI 在发布后写入仓库根目录的 `versions.json`。

## 文件说明

| 文件 | 说明 |
|---|---|
| `dist/EasyCall-Teacher.exe` | 教师端：导入名单、勾选叫号、发送清屏 |
| `dist/EasyCall-Board.exe`   | 班级大屏端：全屏大字显示被叫学生 |
| `dist/updater.exe`          | 在线更新器，与两端放在同一目录 |
| `src/mac/`                  | macOS 教师端源码（SwiftUI 主窗口、AppKit 控件与辅助窗口） |
| `CMakeLists.txt`            | CMake 构建脚本（Windows 与 macOS 共用） |
| `build.bat`                 | Windows 一键构建（CMake + Ninja，需要 MinGW-w64） |
| `scripts/build_mac.sh`      | macOS 打包脚本：调用 CMake 构建 `.app`，再签名并生成 dmg/zip |
| `version.txt`               | 版本号与下载基地址(发布时修改, 见 [发布流程](docs/RELEASING.md)) |

## 网络模式选择

**模式一：局域网直连(同一网络/教室WiFi，无需服务器)**
1. 教室电脑运行 `EasyCall-Board.exe`(默认自动监听 25800 端口并广播自己)。
2. 教师电脑运行 `EasyCall-Teacher.exe`，选择「局域网直连」，点击【扫描教室】自动找到大屏；

> [!TIP]
> 找不到时可手动输入大屏 IP(大屏顶部状态栏会显示本机 IP)。

3. 勾选学生 → 点击【叫号】。

~~模式二：服务器中转(教师与教室在不同网络，连接公网服务器作为跳板)~~

***(暂不公开服务器端代码，但提供该选项，如有该方面需求可自行编写或求助AI)***

## 使用流程(教师端)

1. 点【导入Excel】选择学生名单(支持 `.xlsx` 与 `.csv`)。
   表格前两列为 **学号、姓名**，第三列班级/备注可选，自动跳过表头行。
   旧版 `.xls` 请先在 Excel 中另存为 `.xlsx` 或 `.csv`。
2. 勾选一名或多名学生(支持全选/全不选/反选)，点击【叫号】。
4. 点击【发送清屏】可清空大屏当前显示。

## Excel 格式示例

| 学号 | 姓名 | 班级 |
|---|---|---|
| 114514 | 张三 | 54188班 |
| 1919810 | 李四 | 54188班 |

## 常见问题

- **扫描不到教室大屏**：确认两端连的是同一个WiFi；部分网络可能禁止广播，
  可手动输入大屏 IP；检查 Windows 防火墙是否放行 25800/25801 端口(首次运行弹窗点允许)。
- **端口被占用**：在大屏端设置里切换一个端口(教师端地址里填写 `IP:host`)。

## 构建

项目统一使用 **CMake（≥ 3.21）** 构建，需要 C++17 编译器。版本号由 `src/ec_update.h` 的 `EC_VERSION` 自动读取。

### Windows

一键构建：双击 `build.bat`（CI 调用 `build.bat -nopause`）。

手动构建：

```powershell
cmake -S . -B build -G Ninja -DCMAKE_BUILD_TYPE=Release
cmake --build build
```

产物输出至 `dist/`：`EasyCall-Teacher.exe`、`EasyCall-Board.exe`、`updater.exe`。

- 依赖：CMake、Ninja、MinGW-w64（`g++` / `windres`）。
- `build.bat` 会优先用 **MSVC** 编译班级大屏端以启用 WinToast（WinRT 通知/语音）；
  没有 Visual Studio 时自动用 MinGW 构建（无 WinToast，退回普通通知）。
- 只构建部分目标可加 `-DEC_BUILD_TEACHER=OFF`、`-DEC_BUILD_BOARD=OFF` 或 `-DEC_BUILD_UPDATER=OFF`。
- libcurl 默认自动查找；也可通过 `-DCURL_INCLUDE_DIR=... -DCURL_LIBRARY=...` 指定，
  或设置环境变量 `CURL_INC` / `CURL_MSVC`。

### macOS

```bash
ARCH=arm64 scripts/build_mac.sh      # Apple Silicon，默认
ARCH=x86_64 scripts/build_mac.sh     # Intel
ARCH=universal scripts/build_mac.sh  # 通用二进制
```

脚本内部调用 CMake 生成 `dist-mac/EasyCall 教师端.app`，然后完成签名、zip 与 dmg 打包。
只需要编译 `.app` 时可直接运行：

```bash
cmake -S . -B build-mac -DCMAKE_BUILD_TYPE=Release
cmake --build build-mac
```

需要 Xcode Command Line Tools（`xcode-select --install`）与 CMake，使用系统 libcurl。

GitHub Actions 构建：Windows 调用 `build.bat -nopause`，macOS 调用 `scripts/build_mac.sh`；
两者最终都使用仓库根目录的 `CMakeLists.txt`。

## 发布

1. 同时修改 `version.txt` 第 1 行与 `src/ec_update.h` 的 `EC_VERSION`（CI 会校验一致性）；
2. `Actions → Build / Release → Run workflow`，`create_release` 选 `true`；
3. CI 自动打 tag、创建 Release、上传 exe/zip/校验和，并回写 `versions.json`。
