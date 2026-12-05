## macOS 签名与公证

构建统一使用仓库根目录的 `CMakeLists.txt`：Windows 运行 `build.bat`，macOS 运行
`ARCH=arm64 scripts/build_mac.sh`（详见 [README · 构建](../README.md#构建)）。

- 默认只做 **ad-hoc 签名**（`codesign -s -`），Apple 芯片上能运行，但用户第一次打开会提示"无法验证开发者"：
  - macOS 14 及以前：在 Finder 中右键 → 打开；
  - macOS 15 及以后：先双击一次，再到「系统设置 → 隐私与安全性」点"仍要打开"；
  - 或终端执行 `xattr -dr com.apple.quarantine "/Applications/EasyCall 教师端.app"`。
- 在线更新用 curl 下载，不带隔离属性，所以**之后的自动更新不会再弹这个提示**。
- 想彻底去掉提示，需要 Apple Developer 账号（99 美元/年）：设置 `MAC_SIGN_IDENTITY="Developer ID Application: ..."` 后再构建，
  然后用 `xcrun notarytool submit <dmg> --wait` 和 `xcrun stapler staple <dmg>` 完成公证。
  在 CI 里需要把证书（p12）和 App Store Connect API Key 放进 secrets。
- 首次运行时 macOS 15+ 会弹出「允许查找本地网络上的设备」，必须选**允许**，否则无法扫描/直连教室大屏。
