# EasyCall 班级叫号系统

[![Build / Release](https://github.com/QuintinZong/EasyCall/actions/workflows/build.yml/badge.svg)](https://github.com/QuintinZong/EasyCall/actions/workflows/build.yml)
[![Latest Release](https://img.shields.io/github/v/release/QuintinZong/EasyCall?label=release)](https://github.com/QuintinZong/EasyCall/releases/latest)
[![Downloads](https://img.shields.io/github/downloads/QuintinZong/EasyCall/total)](https://github.com/QuintinZong/EasyCall/releases)

教师端一键叫号，班级大屏实时显示。
教师端适配 **Windows** 与 **macOS（Apple 芯片）**；教室端（大屏）适配 **Windows**。

技术栈：C++

## 下载与更新

- 首次安装：到 [Releases](https://github.com/QuintinZong/EasyCall/releases/latest) 下载
  `EasyCall-v<版本>-Windows-x86_64.zip`，解压后直接运行（无需安装）。
- macOS 教师端：下载 `EasyCall-Teacher-v<版本>-macOS-arm64.dmg`，把「EasyCall 教师端」拖进「应用程序」。
  首次打开如提示"无法验证开发者"，见 [发布流程 · macOS 签名与公证](docs/RELEASING.md#macos-签名与公证)。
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
| `src/mac/`                  | macOS 教师端源码（AppKit），`scripts/build_mac.sh` 构建 |
| `build.bat`                 | 一键重新构建(需要 MinGW-w64与拓展库) |
| `version.txt`               | 版本号与下载基地址(发布时修改, 见 [发布流程](docs/RELEASING.md)) |

## 网络模式选择

**模式一：局域网直连(同一网络/教室WiFi，无需服务器)**
1. 教室电脑运行 `EasyCall-Board.exe`(默认自动监听 25800 端口并广播自己)。
2. 教师电脑运行 `EasyCall-Teacher.exe`，选择「局域网直连」，点击【扫描教室】自动找到大屏；
   找不到时可手动输入大屏 IP(大屏顶部状态栏会显示本机 IP)。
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

- **扫描不到教室大屏**：确认两端连的是同一个路由器/WiFi；部分网络禁止广播，
  可手动输入大屏 IP；检查 Windows 防火墙是否放行 25800/25801 端口(首次运行弹窗点允许)。
- **端口被占用**：在大屏端设置里切换一个端口(教师端地址里填写 `IP:端口`)。

## 构建

本地构建：双击 `build.bat`；

Github Action构建：CI/自动调用用 `build.bat -nopause`。

需要 MinGW-w64 与 `windres`，产物输出至 `dist/`。

## 发布

发布通过 GitHub Actions 手动触发，流程详见 **[docs/RELEASING.md](docs/RELEASING.md)**：

1. 同时修改 `version.txt` 第 1 行与 `src/ec_update.h` 的 `EC_VERSION`（CI 会校验一致性）；
2. `Actions → Build / Release → Run workflow`，`create_release` 选 `true`；
3. CI 自动打 tag、创建 Release、上传 exe/zip/校验和，并回写 `versions.json`。

普通 push / PR 只编译并上传 Actions artifact，不会发布。
