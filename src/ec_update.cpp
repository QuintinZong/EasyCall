#include "ec_update.h"



// ================== ini 配置 ==================
// [update]
//   mirrors      逗号分隔的镜像前缀(末尾留空项=直连兜底), 例: https://gh-proxy.com/,https://ghfast.top/,
//   version_url  版本文件地址(默认 Release 资产 version.txt, 前面自动拼镜像前缀)
//   download_base 下载基地址(github release 地址, 前面自动拼镜像前缀)
//   autocheck    启动时自动检查(1/0)



static std::wstring TrimCopy(std::wstring s) {
    size_t a = s.find_first_not_of(L" \t\r\n");
    if (a == std::wstring::npos) return std::wstring();
    size_t b = s.find_last_not_of(L" \t\r\n");
    return s.substr(a, b - a + 1);
}



// 解析 "v1.2.3" / "1.2.3-beta.1": 数字段写入 out, 是否带 "-预发布后缀" 写入 pre
static bool ParseVer(const std::wstring& s, std::vector<int>& out, bool* pre = nullptr) {
    out.clear();
    if (pre) *pre = false;
    size_t i = 0;
    if (i < s.size() && (s[i] == L'v' || s[i] == L'V')) i++;
    if (i >= s.size()) return false;
    int cur = -1;
    for (; i <= s.size(); i++) {
        wchar_t ch = (i < s.size()) ? s[i] : L'.';
        if (ch == L'-' && cur >= 0 && i + 1 < s.size()) {   // 预发布后缀: 只要求非空
            out.push_back(cur);
            if (pre) *pre = true;
            return true;
        }
        if (ch >= L'0' && ch <= L'9') {
            if (cur < 0) cur = 0;
            if (cur > 100000) return false;
            cur = cur * 10 + (int)(ch - L'0');
        } else if (ch == L'.') {
            if (cur < 0) return false;
            out.push_back(cur);
            cur = -1;
        } else {
            return false;
        }
    }
    return !out.empty();
}



int EcVersionCompare(const std::wstring& a, const std::wstring& b) {
    std::vector<int> va, vb;
    bool pa = false, pb = false;
    if (!ParseVer(a, va, &pa) || !ParseVer(b, vb, &pb)) return -2;
    size_t n = va.size() > vb.size() ? va.size() : vb.size();
    for (size_t i = 0; i < n; i++) {
        int x = i < va.size() ? va[i] : 0;
        int y = i < vb.size() ? vb[i] : 0;
        if (x != y) return x > y ? 1 : -1;
    }
    if (pa != pb) return pa ? -1 : 1;   // 1.6.0-beta < 1.6.0
    return 0;
}



// directFirst=true 时直连放在最前(用于校验和), 否则镜像优先、直连兜底
static std::vector<std::wstring> MirrorList(bool directFirst = false) {
    std::wstring m = IniGet(L"update", L"mirrors",
                             L"https://gh-proxy.com/,https://v4.gh-proxy.org/,https://ghfast.top/,");
    std::vector<std::wstring> out;
    std::wstring cur;
    for (wchar_t c : m) {
        if (c == L',' || c == L'，') {
            cur = TrimCopy(cur);
            if (!cur.empty()) {
                if (cur.back() != L'/') cur += L'/';
                out.push_back(cur);
            }
            cur.clear();
        } else {
            cur += c;
        }
    }
    cur = TrimCopy(cur);
    if (!cur.empty()) {
        if (cur.back() != L'/') cur += L'/';
        out.push_back(cur);
    }
    if (directFirst) out.insert(out.begin(), L"");
    else out.push_back(L"");   // 直连兜底
    return out;
}



static std::wstring VersionUrlBase() {
    return IniGet(L"update", L"version_url",
                  L"https://github.com/QuintinZong/EasyCall/releases/latest/download/version.txt");
}






static std::wstring g_dlBaseFromVersionFile;   // version.txt 第2行提供的下载基地址



static std::wstring DownloadBase() {
    std::wstring b = IniGet(L"update", L"download_base", L"");
    if (b.empty()) b = g_dlBaseFromVersionFile;
    if (b.empty()) b = L"https://github.com/QuintinZong/EasyCall/releases/latest/download";
    b = TrimCopy(b);
    if (!b.empty() && b.back() != L'/') b += L'/';
    return b;
}



bool EcUpdateCheck(std::wstring& remote, std::wstring& err) {
    remote.clear();
    err.clear();
    std::wstring base = VersionUrlBase();
    std::wstring lastErr = L"网络不可用";
    for (const std::wstring& m : MirrorList()) {
        std::string resp;
        std::wstring e;
        if (HttpGet(m + base, resp, e, 6)) {
            std::vector<std::string> lines = SplitLines(resp);
            std::wstring v;
            if (!lines.empty()) v = TrimCopy(U8W(lines[0]));
            std::vector<int> dummy;
            if (ParseVer(v, dummy)) {
                remote = v;
                // 第2行(可选): 下载基地址。只接受 github.com, 防止镜像把程序和校验和一起指到别处
                if (lines.size() >= 2) {
                    std::wstring b = TrimCopy(U8W(lines[1]));
                    if (b.rfind(L"https://github.com/", 0) == 0)
                        g_dlBaseFromVersionFile = b;
                }
                return true;
            }
            e = L"版本文件内容无效";
        }
        if (!e.empty()) lastErr = e;
    }
    err = lastErr;
    return false;
}



std::vector<std::wstring> EcAssetUrls(const std::wstring& base, const wchar_t* assetName) {
    std::vector<std::wstring> out;
    std::wstring b = TrimCopy(base.empty() ? DownloadBase() : base);
    if (!b.empty() && b.back() != L'/') b += L'/';
    std::wstring asset = assetName;
    for (const std::wstring& m : MirrorList()) out.push_back(m + b + asset);
    return out;
}



static std::string HexLower(const std::string& s) {
    std::string o;
    for (char c : s) o += (char)((c >= 'A' && c <= 'F') ? c - 'A' + 'a' : c);
    return o;
}



bool EcFetchSha256(const std::wstring& base, const wchar_t* assetName,
                   std::string& hexOut, std::wstring& err) {
    hexOut.clear();
    err.clear();
    std::wstring b = TrimCopy(base.empty() ? DownloadBase() : base);
    if (!b.empty() && b.back() != L'/') b += L'/';
    std::string want = WU8(assetName);
    std::wstring lastErr = L"网络不可用";
    for (const std::wstring& m : MirrorList(true)) {
        std::string resp;
        std::wstring e;
        if (!HttpGet(m + b + L"SHA256SUMS.txt", resp, e, 8)) {
            if (!e.empty()) lastErr = e;
            continue;
        }
        // 每行: <64位十六进制>  <文件名>   (sha256sum 格式, 文件名前可能带 '*')
        for (const std::string& line : SplitLines(resp)) {
            if (line.size() < 66) continue;
            std::string h = HexLower(line.substr(0, 64));
            if (h.find_first_not_of("0123456789abcdef") != std::string::npos) continue;
            size_t p = 64;
            while (p < line.size() && (line[p] == ' ' || line[p] == '\t' || line[p] == '*')) p++;
            std::string name = line.substr(p);
            while (!name.empty() && (name.back() == ' ' || name.back() == '\r')) name.pop_back();
            if (name == want) {
                hexOut = h;
                return true;
            }
        }
        lastErr = L"SHA256SUMS.txt 中没有 " + std::wstring(assetName);
    }
    err = L"无法获取校验和: " + lastErr;
    return false;
}



bool EcRunUpdater(const wchar_t* assetName, std::wstring& err) {
    err.clear();
    std::wstring upd = ExeDirW() + L"updater.exe";
    if (GetFileAttributesW(upd.c_str()) == INVALID_FILE_ATTRIBUTES) {
        err = L"未找到 updater.exe, 请下载完整发行包";
        return false;
    }
    wchar_t exe[MAX_PATH] = {};
    if (!GetModuleFileNameW(nullptr, exe, MAX_PATH)) {
        err = L"无法获取本程序路径";
        return false;
    }
    std::wstring cmd = L"\"" + upd + L"\" " + std::to_wstring(GetCurrentProcessId()) +
                       L" \"" + exe + L"\" " + assetName + L" " + DownloadBase();
    std::vector<wchar_t> buf(cmd.begin(), cmd.end());
    buf.push_back(L'\0');
    STARTUPINFOW si;
    memset(&si, 0, sizeof si);
    si.cb = sizeof si;
    PROCESS_INFORMATION pi;
    memset(&pi, 0, sizeof pi);
    if (CreateProcessW(nullptr, buf.data(), nullptr, nullptr, FALSE,
                       0, nullptr, nullptr, &si, &pi)) {
        CloseHandle(pi.hProcess);
        CloseHandle(pi.hThread);
        return true;
    }
    err = L"启动 updater.exe 失败";
    return false;
}
