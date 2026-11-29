# 发布流程

本仓库的 CI / 发布流程参考 [Ghost-Downloader-3](https://github.com/XiaoYouChR/Ghost-Downloader-3) 的思路：
**手动触发 + 自动打 tag/建 Release + 构建产物直传 Release + 生成 versions.json 回写仓库**。
产物：Windows x86_64（教师端 + 教室端 + 更新器）与 macOS arm64（教师端 .app，dmg/zip）。

## 1. 版本号的唯一来源

| 位置 | 内容 | 谁读取 |
| --- | --- | --- |
| `version.txt` 第 1 行 | 最新版本号，如 `1.6.0` | 程序内「检查更新」 |
| `version.txt` 第 2 行 | 下载基地址，如 `https://github.com/QuintinZong/Easycall/releases/latest/download/` | 更新器拼接资产名（只接受 `https://github.com/` 开头） |
| `src/ec_update.h` 的 `EC_VERSION` | 编译进程序的当前版本号 | 界面上显示、与远程版本比较 |

`prepare` job 会强制校验三者一致，不一致直接失败，避免"发了新版但程序还认为自己是旧版"。
**发版前必须同时修改 `version.txt` 第 1 行和 `src/ec_update.h`。**

> 客户端读取的是 **Release 资产**里的 `releases/latest/download/version.txt`，不是仓库 `main` 分支上的文件。
> `finalize` 在所有平台的资产都上传完之后，才上传 `version.txt` 并把草稿 Release 正式发布。
> 所以推送 `main` 不会提前通知用户；客户端也不会遇到"提示有新版本，下载到的却是旧文件"的情况。
> 只有被标记为 latest 的 Release 才会被自动更新推送。

## 2. 一次性配置

- 仓库 `Settings → Actions → General → Workflow permissions` 选择 **Read and write permissions**
  （workflow 里已声明 `contents: write`，但组织策略可能把它降级为只读）。
- 不需要任何额外 secrets。
- 标签 `🔍needs-info`、`✅confirmed`、`⏰stale`、`⏸️blocked-upstream` 若不存在，GitHub 会在首次添加时自动创建。

## 3. 发一个新版本

1. 修改版本号（两处），提交并推送到 `main`。
2. 打开 `Actions → Build / Release → Run workflow`：
   - 分支选 `main`；
   - `create_release` 选 `true`；
   - 运行。
3. 流水线会自动完成：
   - **prepare**：校验版本 → 找到上一个 Release（用于生成变更日志对比链接）→ 创建 `vX.Y.Z` tag 与**草稿** Release（更新说明由 `scripts/gen_release_notes.py` 按 Conventional Commits 归类生成）。
   - **build-windows**：MSYS2/MinGW + MSVC 编译 → 校验产物 → 生成 zip 与 `SHA256SUMS.txt` → 上传到草稿。
   - **build-macos**：`macos-14`（Apple 芯片）上运行 `scripts/build_mac.sh` → 生成 `.app`、dmg、zip 与 `SHA256SUMS-macOS.txt` → 启动冒烟测试 → 上传到草稿。
   - **finalize**：两个平台都成功后，下载资产并生成 `versions.json` 提交回默认分支，最后上传 `version.txt`、正式发布（stable 同时设为 latest）。
4. 到 Releases 页面检查更新说明、资产是否齐全，必要时用 `gh release edit` 修改说明。

日常 push / PR 只执行 `prepare`（读版本）和 `build-windows`（编译 + 上传 Actions artifact，保留 14 天），**不会创建 Release**。

## 4. Release 资产清单

| 资产 | 说明 |
| --- | --- |
| `EasyCall-Teacher.exe` | 教师端 |
| `EasyCall-Board.exe` | 大屏端 |
| `updater.exe` | 在线更新器，必须与两端放在同一目录 |
| `EasyCall-vX.Y.Z-Windows-x86_64.zip` | 完整压缩包（两个 exe + updater + README） |
| `SHA256SUMS.txt` | 上述 Windows 文件的 SHA-256，**`updater.exe` 用它校验下载结果，缺失则拒绝更新** |
| `EasyCall-Teacher-macOS-arm64.zip` | macOS 教师端在线更新包（资产名固定） |
| `EasyCall-Teacher-vX.Y.Z-macOS-arm64.dmg` | macOS 教师端安装镜像（首次安装） |
| `SHA256SUMS-macOS.txt` | macOS 文件的 SHA-256，Mac 端在线更新用它校验 |
| `version.txt` | 版本文件，所有资产就绪后由 finalize 最后上传 |

**单独上传三个 exe 是必须的**：`updater.exe` 通过
`https://github.com/QuintinZong/Easycall/releases/latest/download/<资产名>`
直接下载对应文件覆盖自身，资产名就是程序里写死的 `EasyCall-Teacher.exe` / `EasyCall-Board.exe`，
改名会让自动更新 404。

## 5. 预发布

版本号含 `-`（如 `1.6.0-beta.1`）时，`prepare` 会自动以 **prerelease** 发布：

- 不会被标记为 latest，因此 `releases/latest/download/` 仍指向稳定版，**不会推送给线上用户**；
- 仍会生成 tag、Release 与 `versions.json`（`channel: "prerelease"`），可直接下载测试。

版本比较支持 `-后缀`：`1.6.0-beta.1` 比 `1.6.0` 旧，所以装了预发布版的机器在正式版发布后会收到更新。

## 6. 失败与回滚

- **构建失败**：Release 可能已经建好但为空。修复后重新 `Run workflow`（`create_release=true`），
  tag/Release 已存在时会被复用，资产以 `--clobber` 覆盖上传，不会产生脏数据。
- **上传了错误的版本**：
  ```bash
  gh release delete vX.Y.Z --yes --cleanup-tag
  ```
  然后把 `version.txt` 和 `EC_VERSION` 改回上一版本并提交。因为 latest 会指回旧版本，
  用户端不会再收到该版本的更新（已经升级的用户需手动安装旧版）。
- **只补传资产**：重新 `Run workflow`，或本地 `gh release upload vX.Y.Z <文件> --clobber`。

## 7. 本地构建

```bat
build.bat
```

需要 MinGW-w64（含 `windres`）与 curl 静态库，产物输出至 `dist/`。
CI 中额外用 MSVC 编译大屏端以启用 WinToast 通知；本地无 Visual Studio 时自动退化为 MinGW 构建。

macOS 教师端（在 Mac 上）：

```bash
xcode-select --install            # 只需一次
bash scripts/build_mac.sh         # 默认 arm64；ARCH=x86_64 / ARCH=universal 可选
open "dist-mac/EasyCall 教师端.app"
```

产物在 `dist-mac/`：`.app`、`EasyCall-Teacher-vX.Y.Z-macOS-arm64.dmg`、`EasyCall-Teacher-macOS-arm64.zip`。
使用系统自带 libcurl，无需 Homebrew。

### macOS 签名与公证

- 默认只做 **ad-hoc 签名**（`codesign -s -`），Apple 芯片上能运行，但用户第一次打开会提示"无法验证开发者"：
  - macOS 14 及以前：在 Finder 中右键 → 打开；
  - macOS 15 及以后：先双击一次，再到「系统设置 → 隐私与安全性」点"仍要打开"；
  - 或终端执行 `xattr -dr com.apple.quarantine "/Applications/EasyCall 教师端.app"`。
- 在线更新用 curl 下载，不带隔离属性，所以**之后的自动更新不会再弹这个提示**。
- 想彻底去掉提示，需要 Apple Developer 账号（99 美元/年）：设置 `MAC_SIGN_IDENTITY="Developer ID Application: ..."` 后再构建，
  然后用 `xcrun notarytool submit <dmg> --wait` 和 `xcrun stapler staple <dmg>` 完成公证。
  在 CI 里需要把证书（p12）和 App Store Connect API Key 放进 secrets。
- 首次运行时 macOS 15+ 会弹出「允许查找本地网络上的设备」，必须选**允许**，否则无法扫描/直连教室大屏。

## 8. 工作流一览

| 文件 | 作用 |
| --- | --- |
| `build.yml` | 编译 Windows + macOS / 发布（手动触发发版） |
| `stale.yml` | 标记并关闭长期无活动的 issue / PR，`🔍needs-info` 超 10 天无回复关闭 |
| `title-check.yml` | 标题过于空泛时留言提醒并打 `🔍needs-info` |
| `auto-confirmed.yml` | 维护者回复后自动加 `✅confirmed`、移除 `🔍needs-info` |

## 9. 为什么没有做 hdiff 差分包

Ghost-Downloader-3 的产物是数百 MB 的目录树，需要 HDiffPatch 差量更新；
EasyCall 的单个 exe 只有 1~2 MB，`updater.exe` 全量下载更快也更简单。
如果将来产物明显变大，可以照 GD3 的做法增加：

1. 下载上一版本的 zip，用 `hdiffz` 生成 `patch-Windows-x86_64-<旧>-to-<新>.hdiff`；
2. 随包附带 `hpatchz.exe`；
3. 在 `versions.json` 里增加 `patches` 字段，并让 `updater.cpp` 先尝试差分下载。
