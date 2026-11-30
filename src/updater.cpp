// EasyCall 更新器: 由教师端/大屏端在用户点击"立即更新"时拉起
// 用法: updater.exe <父进程PID> <目标exe完整路径> <资产名> <下载基地址> [--elevated]
// 流程: 等父进程退出 -> 取 SHA-256 -> 逐镜像下载 <目标>.new 并校验 -> 改名替换(旧 -> .old)
//       -> 重启新版本。任何一步失败都会回滚并重新拉起旧版本, 保证教室大屏不会"黑着"。
#include "ec_common.h"
#include "ec_update.h"
#include <curl/curl.h>
#include <commctrl.h>
#include <bcrypt.h>
#include <cerrno>
#include <cstdio>
#include <memory>
#include <thread>

#define WM_UPD_PROG (WM_APP + 1)   // wp: 0-100 下载进度
#define WM_UPD_STAT (WM_APP + 2)   // lp: new std::wstring 状态文本; wp=1 表示失败

static HWND g_hwnd = nullptr, g_stat = nullptr, g_prog = nullptr;
static HFONT g_font = nullptr;
static DWORD g_parentPid = 0;
static std::wstring g_target, g_asset, g_dlBase;
static bool g_elevated = false;   // 已经是 runas 重新拉起的实例, 不再重复提权
static int g_lastPct = -1;



static int ProgCb(void*, curl_off_t dlt, curl_off_t dl, curl_off_t, curl_off_t) {
    if (dlt > 0) {
        int pct = (int)(dl * 100 / dlt);
        if (pct != g_lastPct) {   // curl 回调非常频繁, 只在百分比变化时通知界面
            g_lastPct = pct;
            PostMessageW(g_hwnd, WM_UPD_PROG, (WPARAM)pct, 0);
        }
    }
    return 0;
}



// 文件 SHA-256(小写十六进制), 失败返回空串
static std::string FileSha256(const std::wstring& path) {
    std::string out;
    FILE* f = _wfopen(path.c_str(), L"rb");
    if (!f) return out;
    BCRYPT_ALG_HANDLE alg = nullptr;
    BCRYPT_HASH_HANDLE h = nullptr;
    if (BCryptOpenAlgorithmProvider(&alg, BCRYPT_SHA256_ALGORITHM, nullptr, 0) == 0 &&
        BCryptCreateHash(alg, &h, nullptr, 0, nullptr, 0, 0) == 0) {
        std::vector<unsigned char> buf(1 << 16);
        size_t n;
        bool ok = true;
        while ((n = fread(buf.data(), 1, buf.size(), f)) > 0)
            if (BCryptHashData(h, buf.data(), (ULONG)n, 0) != 0) { ok = false; break; }
        unsigned char dig[32];
        if (ok && !ferror(f) && BCryptFinishHash(h, dig, sizeof dig, 0) == 0) {
            static const char* hex = "0123456789abcdef";
            for (unsigned char c : dig) { out += hex[c >> 4]; out += hex[c & 15]; }
        }
    }
    if (h) BCryptDestroyHash(h);
    if (alg) BCryptCloseAlgorithmProvider(alg, 0);
    fclose(f);
    return out;
}



// 下载结果基本检查: 必须是 PE 文件(镜像出错时常返回 200 + HTML 页面)
static bool LooksLikeExe(const std::wstring& path) {
    FILE* f = _wfopen(path.c_str(), L"rb");
    if (!f) return false;
    char mz[2] = {};
    bool ok = fread(mz, 1, 2, f) == 2 && mz[0] == 'M' && mz[1] == 'Z';
    fseek(f, 0, SEEK_END);
    long size = ftell(f);
    fclose(f);
    return ok && size > 64 * 1024;
}



static size_t WriteCb(void* p, size_t s, size_t n, void* f) {
    size_t want = s * n;
    return fwrite(p, 1, want, (FILE*)f) == want ? want : 0;
}



static bool DownloadOne(const std::wstring& url, const std::wstring& path, std::wstring& err,
                        bool* accessDenied) {
    FILE* f = _wfopen(path.c_str(), L"wb");
    if (!f) {
        if (accessDenied) *accessDenied = (errno == EACCES);
        err = L"无法创建临时文件: " + path;
        return false;
    }
    CURL* c = curl_easy_init();
    if (!c) {
        fclose(f);
        DeleteFileW(path.c_str());
        err = L"curl 初始化失败";
        return false;
    }
    std::string u = WU8(url);
    curl_easy_setopt(c, CURLOPT_URL, u.c_str());
    curl_easy_setopt(c, CURLOPT_USERAGENT, "EasyCall-Updater");
    curl_easy_setopt(c, CURLOPT_ACCEPT_ENCODING, "");
    curl_easy_setopt(c, CURLOPT_FOLLOWLOCATION, 1L);
    curl_easy_setopt(c, CURLOPT_MAXREDIRS, 5L);
    curl_easy_setopt(c, CURLOPT_CONNECTTIMEOUT, 10L);
    curl_easy_setopt(c, CURLOPT_TIMEOUT, 600L);
    curl_easy_setopt(c, CURLOPT_NOSIGNAL, 1L);
    curl_easy_setopt(c, CURLOPT_WRITEFUNCTION, WriteCb);
    curl_easy_setopt(c, CURLOPT_WRITEDATA, f);
    curl_easy_setopt(c, CURLOPT_XFERINFOFUNCTION, ProgCb);
    curl_easy_setopt(c, CURLOPT_NOPROGRESS, 0L);
    CURLcode rc = curl_easy_perform(c);
    long code = 0;
    curl_easy_getinfo(c, CURLINFO_RESPONSE_CODE, &code);
    curl_easy_cleanup(c);
    fclose(f);
    if (rc == CURLE_OK && code >= 200 && code < 300) return true;
    DeleteFileW(path.c_str());
    if (rc != CURLE_OK)
        err = L"网络错误(curl " + std::to_wstring((int)rc) + L")";
    else
        err = L"服务器返回 HTTP " + std::to_wstring(code);
    return false;
}



static void PostStat(const wchar_t* text, bool fail) {
    PostMessageW(g_hwnd, WM_UPD_STAT, fail ? 1 : 0, (LPARAM)new std::wstring(text));
}



// 重新拉起目标程序(成功时是新版本, 失败回滚后是旧版本)
static void RelaunchTarget() {
    ShellExecuteW(nullptr, L"open", g_target.c_str(), nullptr, nullptr, SW_SHOWNORMAL);
}



// 目录不可写(如装在 Program Files 下)时, 以管理员身份重新运行自己
static bool RelaunchElevated() {
    if (g_elevated) return false;
    wchar_t self[MAX_PATH] = {};
    if (!GetModuleFileNameW(nullptr, self, MAX_PATH)) return false;
    std::wstring args = L"0 \"" + g_target + L"\" " + g_asset + L" " + g_dlBase + L" --elevated";
    SHELLEXECUTEINFOW sei;
    memset(&sei, 0, sizeof sei);
    sei.cbSize = sizeof sei;
    sei.lpVerb = L"runas";
    sei.lpFile = self;
    sei.lpParameters = args.c_str();
    sei.nShow = SW_SHOWNORMAL;
    return ShellExecuteExW(&sei) != FALSE;
}



static void Fail(const std::wstring& msg) {
    RelaunchTarget();   // 主程序已经退出了, 失败也要把旧版本拉起来
    PostStat((msg + L"\n\n已恢复为当前版本。").c_str(), true);
}



static void Worker() {
    // 1. 等待父进程退出(需要释放 exe 文件锁), 最多 20 秒
    if (g_parentPid) {
        HANDLE h = OpenProcess(SYNCHRONIZE, FALSE, g_parentPid);
        if (h) {
            WaitForSingleObject(h, 20000);
            CloseHandle(h);
        }
    }

    // 2. 先取官方校验和: 拿不到就不更新, 绝不运行未经校验的程序
    PostStat(L"正在获取校验信息...", false);
    std::string wantSha;
    std::wstring err;
    if (!EcFetchSha256(g_dlBase, g_asset.c_str(), wantSha, err)) {
        Fail(L"更新失败: " + err);
        return;
    }

    // 3. 逐个镜像下载到 <目标>.new, 每个都校验, 不通过就换下一个镜像
    PostStat(L"正在下载新版本...", false);
    std::wstring tmp = g_target + L".new";
    bool ok = false;
    for (const std::wstring& u : EcAssetUrls(g_dlBase, g_asset.c_str())) {
        g_lastPct = -1;
        PostMessageW(g_hwnd, WM_UPD_PROG, 0, 0);
        bool denied = false;
        if (!DownloadOne(u, tmp, err, &denied)) {
            if (denied) {
                if (RelaunchElevated()) {   // 由管理员实例接手, 本实例直接退出
                    PostMessageW(g_hwnd, WM_CLOSE, 0, 0);
                    return;
                }
                Fail(L"没有写入权限: 请把 EasyCall 放到可写目录, 或以管理员身份运行");
                return;
            }
            continue;
        }
        if (!LooksLikeExe(tmp)) {
            err = L"下载内容不是有效的程序文件(镜像可能返回了错误页面)";
        } else if (FileSha256(tmp) != wantSha) {
            err = L"文件校验失败(SHA-256 不匹配)";
        } else {
            ok = true;
            break;
        }
        DeleteFileW(tmp.c_str());
    }
    if (!ok) {
        Fail(L"下载失败, 请稍后重试或手动下载\n" + err);
        return;
    }

    // 4. 替换: 旧 exe -> .old, .new -> 旧名 (运行中的 exe 不能覆写, 但可以改名)
    PostStat(L"正在替换文件...", false);
    std::wstring oldf = g_target + L".old";
    DeleteFileW(oldf.c_str());
    if (!MoveFileExW(g_target.c_str(), oldf.c_str(), MOVEFILE_REPLACE_EXISTING)) {
        DeleteFileW(tmp.c_str());
        Fail(L"替换文件失败: 程序可能仍在运行或被杀毒软件占用");
        return;
    }
    if (!MoveFileExW(tmp.c_str(), g_target.c_str(), MOVEFILE_REPLACE_EXISTING)) {
        MoveFileExW(oldf.c_str(), g_target.c_str(), MOVEFILE_REPLACE_EXISTING);   // 回滚
        DeleteFileW(tmp.c_str());
        Fail(L"替换文件失败: 新文件无法写入");
        return;
    }

    // 5. 重启新版本(.old 由新版本启动时清理)
    RelaunchTarget();
    PostMessageW(g_hwnd, WM_CLOSE, 0, 0);
}



static LRESULT CALLBACK UpdWndProc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
    switch (msg) {
    case WM_CREATE:
        g_stat = CreateWindowExW(0, L"STATIC", L"正在准备更新...",
                                 WS_CHILD | WS_VISIBLE, 24, 24, 320, 20,
                                 hwnd, (HMENU)1, nullptr, nullptr);
        g_prog = CreateWindowExW(0, PROGRESS_CLASSW, L"",
                                 WS_CHILD | WS_VISIBLE | PBS_SMOOTH, 24, 52, 320, 18,
                                 hwnd, (HMENU)2, nullptr, nullptr);
        SendMessageW(g_prog, PBM_SETRANGE, 0, MAKELPARAM(0, 100));
        SendMessageW(g_stat, WM_SETFONT, (WPARAM)g_font, TRUE);
        std::thread(Worker).detach();
        return 0;
    case WM_UPD_PROG:
        SendMessageW(g_prog, PBM_SETPOS, (WPARAM)wp, 0);
        return 0;
    case WM_UPD_STAT: {
        std::unique_ptr<std::wstring> t((std::wstring*)lp);
        if (g_stat) SetWindowTextW(g_stat, t->c_str());
        if (wp == 1) {
            MessageBoxW(hwnd, t->c_str(), L"EasyCall 更新", MB_ICONERROR);
            DestroyWindow(hwnd);
        }
        return 0;
    }
    case WM_DESTROY:
        PostQuitMessage(0);
        return 0;
    }
    return DefWindowProcW(hwnd, msg, wp, lp);
}



int WINAPI wWinMain(HINSTANCE hInst, HINSTANCE, LPWSTR, int) {
    int argc = 0;
    LPWSTR* argv = CommandLineToArgvW(GetCommandLineW(), &argc);
    if (argv && argc >= 4) {
        g_parentPid = (DWORD)_wtoi(argv[1]);
        g_target = argv[2];
        g_asset = argv[3];
        for (int i = 4; i < argc; i++) {
            if (wcscmp(argv[i], L"--elevated") == 0) g_elevated = true;
            else if (i == 4) g_dlBase = argv[i];
        }
    }
    if (argv) LocalFree(argv);
    if (g_target.empty() || g_asset.empty()) {
        MessageBoxW(nullptr, L"参数错误\nupdater.exe <PID> <目标exe路径> <资产名> [下载基地址]",
                    L"EasyCall 更新", MB_ICONERROR);
        return 1;
    }

    EcNetStart();   // 初始化 winsock / curl
    INITCOMMONCONTROLSEX ice;
    ice.dwSize = sizeof ice;
    ice.dwICC = ICC_STANDARD_CLASSES | ICC_BAR_CLASSES;
    InitCommonControlsEx(&ice);

    g_font = CreateFontW(-14, 0, 0, 0, FW_NORMAL, 0, 0, 0, DEFAULT_CHARSET,
                         OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY,
                         DEFAULT_PITCH, L"Segoe UI");

    WNDCLASSW wc;
    memset(&wc, 0, sizeof wc);
    wc.lpfnWndProc = UpdWndProc;
    wc.hInstance = hInst;
    wc.hCursor = LoadCursorW(nullptr, IDC_ARROW);
    wc.hbrBackground = (HBRUSH)(COLOR_BTNFACE + 1);
    wc.lpszClassName = L"EasyCallUpdaterWnd";
    RegisterClassW(&wc);

    int w = 384, h = 150;
    g_hwnd = CreateWindowExW(WS_EX_DLGMODALFRAME, L"EasyCallUpdaterWnd", L"EasyCall 正在更新",
                             WS_POPUP | WS_CAPTION,
                             (GetSystemMetrics(SM_CXSCREEN) - w) / 2,
                             (GetSystemMetrics(SM_CYSCREEN) - h) / 2,
                             w, h, nullptr, nullptr, hInst, nullptr);
    if (!g_hwnd) return 1;
    ShowWindow(g_hwnd, SW_SHOWNORMAL);
    SetForegroundWindow(g_hwnd);

    MSG m;
    while (GetMessageW(&m, nullptr, 0, 0) > 0) {
        TranslateMessage(&m);
        DispatchMessageW(&m);
    }
    if (g_font) DeleteObject(g_font);
    return 0;
}
