#pragma once
#include "ec_common.h"

// 当前程序版本(发新版本时同步修改仓库根目录 version.txt 第 1 行, CI 会校验两者一致)
constexpr const wchar_t* EC_VERSION = L"1.6.0";

// 比较 "v1.2.3" / "1.2.3-beta.1" 形式的版本号: >0 表示 a 更新, <0 表示 b 更新, 0 相同,
// -2 表示有一方格式非法。数字段相同时, 带 "-后缀" 的预发布版本视为更旧。
int EcVersionCompare(const std::wstring& a, const std::wstring& b);

// 在线检查: 逐个镜像尝试读取版本文件 (默认 releases/latest/download/version.txt,
// 与 exe 同属一个 Release, 资产没上传完之前不会被客户端看到)
// 版本文件格式: 第1行=最新版本号; 第2行(可选)=下载基地址(github release 目录)
// 成功且内容是合法版本号时 remote=远程版本串, 返回 true
bool EcUpdateCheck(std::wstring& remote, std::wstring& err);

// 资产(如 EasyCall-Board.exe) 在各镜像下的完整下载地址列表(末项为直连)
// base 为下载基地址(来自 version.txt 第2行或 ini 配置)
std::vector<std::wstring> EcAssetUrls(const std::wstring& base, const wchar_t* assetName);

// 从 Release 的 SHA256SUMS.txt 中取出 assetName 的 SHA-256(小写十六进制)
// 优先直连 GitHub(防止镜像同时伪造程序和校验和), 直连失败才走镜像
bool EcFetchSha256(const std::wstring& base, const wchar_t* assetName,
                   std::string& hexOut, std::wstring& err);

// 拉起同目录 updater.exe: updater.exe <本进程PID> <本exe路径> <资产名> <下载基地址>
// 成功返回 true, 调用方随后应退出程序以释放文件锁
bool EcRunUpdater(const wchar_t* assetName, std::wstring& err);
