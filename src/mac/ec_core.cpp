#include "ec_core.h"

#include <arpa/inet.h>
#include <curl/curl.h>
#include <errno.h>
#include <fcntl.h>
#include <netdb.h>
#include <netinet/in.h>
#include <poll.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <unistd.h>

#include <cctype>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <ctime>
#include <utility>

namespace ec {

// ================== 通用工具 ==================

std::vector<std::string> SplitLines(const std::string& s) {
    std::vector<std::string> out;
    std::string cur;
    for (char c : s) {
        if (c == '\n') { if (!cur.empty() || !out.empty()) out.push_back(cur); cur.clear(); }
        else if (c != '\r') cur += c;
    }
    if (!cur.empty()) out.push_back(cur);
    return out;
}

std::vector<std::string> SplitTabs(const std::string& s) {
    std::vector<std::string> out;
    std::string cur;
    for (char c : s) {
        if (c == '\t') { out.push_back(cur); cur.clear(); }
        else cur += c;
    }
    out.push_back(cur);
    return out;
}

int ParseFrames(const std::string& body, std::vector<std::string>& out) {
    out.clear();
    size_t pos = 0;
    while (pos + 4 <= body.size()) {
        uint32_t len = ((uint32_t)(uint8_t)body[pos] << 24) | ((uint32_t)(uint8_t)body[pos + 1] << 16) |
                       ((uint32_t)(uint8_t)body[pos + 2] << 8) | (uint32_t)(uint8_t)body[pos + 3];
        pos += 4;
        if (len == 0 || len > FRAME_MAX || pos + len > body.size()) break;
        out.push_back(body.substr(pos, len));
        pos += len;
    }
    return (int)out.size();
}

long long HttpSeqFromHeader(const std::string& hdr) {
    std::string h = hdr;
    for (auto& c : h) c = (char)tolower((unsigned char)c);
    size_t p = h.find("x-easycall-seq:");
    if (p == std::string::npos) return 0;
    p += 15;
    while (p < h.size() && h[p] == ' ') p++;
    long long v = 0;
    while (p < h.size() && isdigit((unsigned char)h[p])) { v = v * 10 + (h[p] - '0'); p++; }
    return v;
}

std::string UrlEncode(const std::string& s) {
    static const char* hex = "0123456789ABCDEF";
    std::string out;
    for (unsigned char c : s) {
        if (isalnum(c) || c == '-' || c == '_' || c == '.' || c == '~') out += (char)c;
        else { out += '%'; out += hex[c >> 4]; out += hex[c & 15]; }
    }
    return out;
}

std::string Trim(const std::string& s) {
    size_t a = s.find_first_not_of(" \t\r\n");
    if (a == std::string::npos) return std::string();
    size_t b = s.find_last_not_of(" \t\r\n");
    return s.substr(a, b - a + 1);
}

std::string NowTime() {
    time_t t = time(nullptr);
    struct tm lt;
    localtime_r(&t, &lt);
    char buf[16];
    snprintf(buf, sizeof buf, "%02d:%02d:%02d", lt.tm_hour, lt.tm_min, lt.tm_sec);
    return buf;
}

std::string NowStampMs() {
    using namespace std::chrono;
    return std::to_string(duration_cast<milliseconds>(steady_clock::now().time_since_epoch()).count());
}

// ================== HTTP ==================

namespace {
struct Sink {
    std::string* body;
    std::string* hdr;
    const std::atomic<bool>* abort;
    FILE* file;
    const std::function<void(int)>* progress;
    int lastPct;
};

size_t WriteCb(char* p, size_t s, size_t n, void* u) {
    Sink* k = (Sink*)u;
    size_t t = s * n;
    if (k->file) return fwrite(p, 1, t, k->file) == t ? t : 0;
    if (k->body->size() + t > FRAME_MAX) return 0;
    k->body->append(p, t);
    return t;
}

size_t HeaderCb(char* p, size_t s, size_t n, void* u) {
    Sink* k = (Sink*)u;
    if (k->hdr) k->hdr->append(p, s * n);
    return s * n;
}

int ProgressCb(void* u, curl_off_t dlt, curl_off_t dl, curl_off_t, curl_off_t) {
    Sink* k = (Sink*)u;
    if (k->abort && k->abort->load()) return 1;
    if (k->progress && *k->progress && dlt > 0) {
        int pct = (int)(dl * 100 / dlt);
        if (pct != k->lastPct) { k->lastPct = pct; (*k->progress)(pct); }
    }
    return 0;
}

void CommonOpts(CURL* c, const std::string& url, Sink* sink, long timeoutSec) {
    curl_easy_setopt(c, CURLOPT_URL, url.c_str());
    curl_easy_setopt(c, CURLOPT_USERAGENT, "EasyCall/1.0 (macOS)");
    curl_easy_setopt(c, CURLOPT_ACCEPT_ENCODING, "");
    curl_easy_setopt(c, CURLOPT_FOLLOWLOCATION, 1L);
    curl_easy_setopt(c, CURLOPT_MAXREDIRS, 5L);
    curl_easy_setopt(c, CURLOPT_CONNECTTIMEOUT, 8L);
    curl_easy_setopt(c, CURLOPT_TIMEOUT, timeoutSec);
    curl_easy_setopt(c, CURLOPT_NOSIGNAL, 1L);
    curl_easy_setopt(c, CURLOPT_WRITEFUNCTION, WriteCb);
    curl_easy_setopt(c, CURLOPT_WRITEDATA, sink);
    curl_easy_setopt(c, CURLOPT_HEADERFUNCTION, HeaderCb);
    curl_easy_setopt(c, CURLOPT_HEADERDATA, sink);
    curl_easy_setopt(c, CURLOPT_XFERINFOFUNCTION, ProgressCb);
    curl_easy_setopt(c, CURLOPT_XFERINFODATA, sink);
    curl_easy_setopt(c, CURLOPT_NOPROGRESS, 0L);
}

bool Finish(CURL* c, CURLcode rc, std::string& err) {
    long code = 0;
    curl_easy_getinfo(c, CURLINFO_RESPONSE_CODE, &code);
    if (rc == CURLE_ABORTED_BY_CALLBACK) err = "网络请求已中断";
    else if (rc != CURLE_OK) err = std::string("网络请求失败(curl ") + std::to_string((int)rc) + ": " +
                                   curl_easy_strerror(rc) + ")";
    else if (code >= 400) err = "服务器返回错误(HTTP " + std::to_string(code) + ")";
    return err.empty();
}
}  // namespace

bool HttpRequest(const char* verb, const std::string& url, const std::string& body,
                 std::string& resp, std::string& err, int timeoutSec,
                 std::string* respHdr, const std::atomic<bool>* abort) {
    resp.clear();
    err.clear();
    if (url.rfind("http://", 0) != 0 && url.rfind("https://", 0) != 0) {
        err = "地址格式错误(需以 http:// 或 https:// 开头)";
        return false;
    }
    CURL* c = curl_easy_init();
    if (!c) { err = "curl 初始化失败"; return false; }
    Sink sink = { &resp, respHdr, abort, nullptr, nullptr, -1 };
    CommonOpts(c, url, &sink, timeoutSec);
    curl_slist* headers = nullptr;
    if (strcmp(verb, "POST") == 0) {
        headers = curl_slist_append(nullptr, "Content-Type: application/x-www-form-urlencoded");
        curl_easy_setopt(c, CURLOPT_POST, 1L);
        curl_easy_setopt(c, CURLOPT_COPYPOSTFIELDS, body.c_str());
        curl_easy_setopt(c, CURLOPT_HTTPHEADER, headers);
    }
    CURLcode rc = curl_easy_perform(c);
    bool ok = Finish(c, rc, err);
    curl_slist_free_all(headers);
    curl_easy_cleanup(c);
    return ok;
}

// ================== 版本 ==================

static bool ParseVer(const std::string& s, std::vector<int>& out, bool* pre) {
    out.clear();
    *pre = false;
    size_t i = 0;
    if (i < s.size() && (s[i] == 'v' || s[i] == 'V')) i++;
    if (i >= s.size()) return false;
    int cur = -1;
    for (; i <= s.size(); i++) {
        char ch = i < s.size() ? s[i] : '.';
        if (ch == '-' && cur >= 0 && i + 1 < s.size()) { out.push_back(cur); *pre = true; return true; }
        if (ch >= '0' && ch <= '9') {
            if (cur < 0) cur = 0;
            if (cur > 100000) return false;
            cur = cur * 10 + (ch - '0');
        } else if (ch == '.') {
            if (cur < 0) return false;
            out.push_back(cur);
            cur = -1;
        } else {
            return false;
        }
    }
    return !out.empty();
}

int VersionCompare(const std::string& a, const std::string& b) {
    std::vector<int> va, vb;
    bool pa, pb;
    if (!ParseVer(a, va, &pa) || !ParseVer(b, vb, &pb)) return -2;
    size_t n = va.size() > vb.size() ? va.size() : vb.size();
    for (size_t i = 0; i < n; i++) {
        int x = i < va.size() ? va[i] : 0, y = i < vb.size() ? vb[i] : 0;
        if (x != y) return x > y ? 1 : -1;
    }
    if (pa != pb) return pa ? -1 : 1;
    return 0;
}

// ================== 套接字 ==================

namespace {
void NoSigPipe(int s) {
#ifdef SO_NOSIGPIPE
    int one = 1;
    setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof one);
#endif
}

bool SendAll(int s, const char* buf, size_t n) {
    while (n > 0) {
        ssize_t r = send(s, buf, n, 0);
        if (r < 0 && errno == EINTR) continue;
        if (r <= 0) return false;
        buf += r;
        n -= (size_t)r;
    }
    return true;
}

bool SendFrame(int s, const std::string& p) {
    if (s < 0 || p.empty() || p.size() > FRAME_MAX) return false;
    uint32_t net = htonl((uint32_t)p.size());
    return SendAll(s, (const char*)&net, 4) && SendAll(s, p.data(), p.size());
}

// 每 500ms 醒来检查一次 stop, 总共最多等 timeoutMs
bool RecvAll(int s, char* buf, size_t n, int timeoutMs, const std::atomic<bool>& stop) {
    size_t done = 0;
    int waited = 0;
    while (done < n) {
        if (stop.load()) return false;
        struct pollfd pfd = { s, POLLIN, 0 };
        int r = poll(&pfd, 1, 500);
        if (r < 0 && errno == EINTR) continue;
        if (r < 0) return false;
        if (r == 0) {
            waited += 500;
            if (waited >= timeoutMs) return false;
            continue;
        }
        ssize_t got = recv(s, buf + done, n - done, 0);
        if (got < 0 && errno == EINTR) continue;
        if (got <= 0) return false;
        done += (size_t)got;
        waited = 0;
    }
    return true;
}

std::string RecvFrame(int s, int timeoutMs, const std::atomic<bool>& stop, bool* ok) {
    *ok = false;
    uint32_t net = 0;
    if (!RecvAll(s, (char*)&net, 4, timeoutMs, stop)) return std::string();
    uint32_t len = ntohl(net);
    if (len == 0 || len > FRAME_MAX) return std::string();
    std::string p(len, 0);
    if (!RecvAll(s, &p[0], len, timeoutMs, stop)) return std::string();
    *ok = true;
    return p;
}

void SleepInterruptible(int ms, const std::atomic<bool>& stop) {
    for (int t = 0; t < ms && !stop.load(); t += 100) usleep(100 * 1000);
}
}  // namespace

// ================== 协议 ==================

std::string JsonEscape(const std::string& s) {
    std::string out;
    for (char c : s) {
        switch (c) {
        case '\\': out += "\\\\"; break;
        case '"': out += "\\\""; break;
        case '\n': out += "\\n"; break;
        case '\r': out += "\\r"; break;
        case '\t': out += "\\t"; break;
        default:
            if ((unsigned char)c < 0x20) {
                char b[8];
                snprintf(b, sizeof b, "\\u%04x", (unsigned)c);
                out += b;
            } else {
                out += c;
            }
        }
    }
    return out;
}

std::string BuildCallPayload(const std::string& place, const std::string& teacher,
                             const std::vector<Student>& items, bool withCls) {
    std::string out = "CALL\n" + NowStampMs() + "\n" + place + "\n" + teacher + "\n";
    for (auto& s : items) out += s.id + "\t" + s.name + "\t" + (withCls ? s.cls : std::string()) + "\n";
    return out;
}

int DiscoverBoards(std::vector<BoardInfo>& out, int waitMs) {
    int sd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
    if (sd < 0) return 0;
    int one = 1;
    setsockopt(sd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
#ifdef SO_REUSEPORT
    setsockopt(sd, SOL_SOCKET, SO_REUSEPORT, &one, sizeof one);
#endif
    sockaddr_in sa;
    memset(&sa, 0, sizeof sa);
    sa.sin_family = AF_INET;
    sa.sin_port = htons(UDP_DISC_PORT);
    sa.sin_addr.s_addr = htonl(INADDR_ANY);
    if (bind(sd, (sockaddr*)&sa, sizeof sa) != 0) { close(sd); return 0; }
    auto deadline = std::chrono::steady_clock::now() + std::chrono::milliseconds(waitMs);
    char buf[2048];
    while (std::chrono::steady_clock::now() < deadline) {
        struct pollfd pfd = { sd, POLLIN, 0 };
        if (poll(&pfd, 1, 200) <= 0) continue;
        sockaddr_in from;
        socklen_t fl = sizeof from;
        ssize_t n = recvfrom(sd, buf, sizeof buf - 1, 0, (sockaddr*)&from, &fl);
        if (n <= 0) continue;
        std::vector<std::string> t = SplitTabs(std::string(buf, (size_t)n));
        if (t.size() < 3 || t[0] != "EASYCALL_DISC") continue;
        int port = atoi(t[1].c_str());
        if (port <= 0 || port > 65535) continue;
        char ip[64] = {0};
        inet_ntop(AF_INET, &from.sin_addr, ip, sizeof ip);
        bool dup = false;
        for (auto& e : out) if (e.ip == ip && e.port == port) dup = true;
        if (!dup) out.push_back({ t[2], ip, (unsigned short)port });
    }
    close(sd);
    return (int)out.size();
}

// ================== TeacherNet ==================

// 一条到大屏的 TCP 连接; 由 shared_ptr 持有, 最后一个使用者释放时才 close,
// 这样接收线程和发送方并发使用时不会遇到 fd 被提前关闭、编号被复用的问题
struct TeacherNet::Conn {
    int fd;
    std::mutex sendMtx;
    explicit Conn(int f) : fd(f) {}
    ~Conn() { close(fd); }
};

TeacherNet::TeacherNet(TeacherEvents ev) : ev_(std::move(ev)) {}
TeacherNet::~TeacherNet() { Stop(); }

void TeacherNet::Start() {
    stop_.store(false);
    tRecv_ = std::thread(&TeacherNet::RecvThread, this);
    tPresence_ = std::thread(&TeacherNet::PresenceThread, this);
    tFetch_ = std::thread(&TeacherNet::FetchThread, this);
}

void TeacherNet::Stop() {
    stop_.store(true);
    fetchAbort_.store(true);
    CloseLan();
    if (tRecv_.joinable()) tRecv_.join();
    if (tPresence_.joinable()) tPresence_.join();
    if (tFetch_.joinable()) tFetch_.join();
}

void TeacherNet::SetConfig(const NetConfig& in) {
    NetConfig c = in;
    if (!c.base.empty() && c.base.back() != '/') c.base += '/';
    bool relayChanged, hostChanged;
    {
        std::lock_guard<std::mutex> lk(cfgMtx_);
        relayChanged = c.relay != cfg_.relay || c.base != cfg_.base || c.room != cfg_.room;
        hostChanged = Trim(c.lanHost) != Trim(cfg_.lanHost);
        cfg_ = c;
    }
    // 切到中转或换了大屏地址: 断开旧的直连, 下次发送时按新地址重连
    if (c.relay || hostChanged) CloseLan();
    if (relayChanged) {
        chatSeq_.store(0);
        fetchAbort_.store(true);   // 打断正在进行的长轮询, 用新配置重新拉取
        if (ev_.onPresence) ev_.onPresence(-1);
    }
}

NetConfig TeacherNet::Config() {
    std::lock_guard<std::mutex> lk(cfgMtx_);
    return cfg_;
}

bool TeacherNet::LanConnected() {
    std::lock_guard<std::mutex> lk(connMtx_);
    return conn_ != nullptr;
}

void TeacherNet::CloseLan() {
    std::shared_ptr<Conn> c;
    {
        std::lock_guard<std::mutex> lk(connMtx_);
        c.swap(conn_);
    }
    if (c) {
        shutdown(c->fd, SHUT_RDWR);   // 唤醒接收线程; 真正 close 在 Conn 析构
        if (ev_.onLanState) ev_.onLanState(false);
    }
}

bool TeacherNet::Connect(const std::string& hostPortIn, std::string& err) {
    std::string hp = Trim(hostPortIn);
    size_t sp = hp.find_first_of(" \t");   // 去掉扫描结果后面的 "  (名称)"
    if (sp != std::string::npos) hp = hp.substr(0, sp);
    std::string host = hp;
    int port = TCP_PORT;
    size_t c = hp.rfind(':');
    if (c != std::string::npos) {
        std::string ps = hp.substr(c + 1);
        if (!ps.empty() && ps.find_first_not_of("0123456789") == std::string::npos) {
            host = hp.substr(0, c);
            port = atoi(ps.c_str());
        }
    }
    if (host.empty()) { err = "请先填写教室端IP地址"; return false; }
    if (port <= 0 || port > 65535) { err = "端口无效"; return false; }

    addrinfo hints;
    memset(&hints, 0, sizeof hints);
    hints.ai_family = AF_INET;
    hints.ai_socktype = SOCK_STREAM;
    addrinfo* res = nullptr;
    if (getaddrinfo(host.c_str(), nullptr, &hints, &res) != 0 || !res) {
        err = "无法解析地址: " + host;
        return false;
    }
    sockaddr_in sa = *(sockaddr_in*)res->ai_addr;
    sa.sin_port = htons((uint16_t)port);
    freeaddrinfo(res);

    int s = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    if (s < 0) { err = "创建套接字失败"; return false; }
    NoSigPipe(s);
    int fl = fcntl(s, F_GETFL, 0);
    fcntl(s, F_SETFL, fl | O_NONBLOCK);
    int r = connect(s, (sockaddr*)&sa, sizeof sa);
    if (r != 0) {
        if (errno != EINPROGRESS) { close(s); err = "连接失败"; return false; }
        struct pollfd pfd = { s, POLLOUT, 0 };
        if (poll(&pfd, 1, 3000) <= 0) {
            close(s);
            err = "连接超时: 请确认教室端已启动且与本机处于同一局域网";
            return false;
        }
        int soerr = 0;
        socklen_t sl = sizeof soerr;
        getsockopt(s, SOL_SOCKET, SO_ERROR, &soerr, &sl);
        if (soerr != 0) {
            close(s);
            err = "连接被拒绝(教室端未监听端口 " + std::to_string(port) + ")";
            return false;
        }
    }
    fcntl(s, F_SETFL, fl & ~O_NONBLOCK);
    {
        std::lock_guard<std::mutex> lk(connMtx_);
        conn_ = std::make_shared<Conn>(s);
    }
    if (ev_.onLanState) ev_.onLanState(true);
    return true;
}

bool TeacherNet::Send(const std::string& payload, std::string& err) {
    NetConfig c = Config();
    if (c.relay) {
        if (c.base.empty()) { err = "请先填写服务器地址(如 http://IP:host/)"; return false; }
        if (c.room.empty()) { err = "请先填写房间号(与班级大屏端一致)"; return false; }
        std::string body = "room=" + UrlEncode(c.room) + "&data=" + UrlEncode(payload);
        std::string resp;
        if (!HttpRequest("POST", c.base + "push.php", body, resp, err, 12)) return false;
        if (resp.find("OK") == std::string::npos) { err = "服务器返回异常: " + resp; return false; }
        return true;
    }
    std::shared_ptr<Conn> conn;
    {
        std::lock_guard<std::mutex> lk(connMtx_);
        conn = conn_;
    }
    if (!conn) {
        if (Trim(c.lanHost).empty()) { err = "请先点击[扫描教室]或手动填写教室端IP地址"; return false; }
        if (!Connect(c.lanHost, err)) return false;
        std::lock_guard<std::mutex> lk(connMtx_);
        conn = conn_;
        if (!conn) { err = "连接已断开"; return false; }
    }
    bool ok;
    {
        std::lock_guard<std::mutex> lk(conn->sendMtx);
        ok = SendFrame(conn->fd, payload);
    }
    if (!ok) {
        CloseLan();
        err = "发送失败, 与教室端的连接已断开";
    }
    return ok;
}

bool TeacherNet::IsOwnChat(const std::string& id) {
    std::lock_guard<std::mutex> lk(idMtx_);
    for (auto& s : sentChatIds_) if (s == id) return true;
    return false;
}

bool TeacherNet::SendChat(const std::string& teacher, const std::string& raw, std::string& err) {
    std::string t = Trim(raw);
    if (t.empty()) { err = "内容为空"; return false; }
    std::string id = NowStampMs();
    {
        std::lock_guard<std::mutex> lk(idMtx_);
        sentChatIds_.push_back(id);
        while (sentChatIds_.size() > 64) sentChatIds_.erase(sentChatIds_.begin());
    }
    return Send("CHAT\n" + id + "\n" + teacher + "\n" + t, err);
}

bool TeacherNet::SendNotify(const std::string& teacher, const std::string& raw, std::string& err) {
    std::string t = Trim(raw);
    if (t.empty()) { err = "内容为空"; return false; }
    return Send("NOTIFY\n" + NowStampMs() + "\n" + teacher + "\n" + t, err);
}

void TeacherNet::Ping() {
    if (Config().relay) return;
    std::shared_ptr<Conn> conn;
    {
        std::lock_guard<std::mutex> lk(connMtx_);
        conn = conn_;
    }
    if (!conn) return;
    bool ok;
    {
        std::lock_guard<std::mutex> lk(conn->sendMtx);
        ok = SendFrame(conn->fd, "PING");
    }
    if (!ok) CloseLan();
}

void TeacherNet::RecvThread() {
    while (!stop_.load()) {
        std::shared_ptr<Conn> conn;
        {
            std::lock_guard<std::mutex> lk(connMtx_);
            conn = conn_;
        }
        if (!conn) { SleepInterruptible(400, stop_); continue; }
        bool ok = false;
        std::string f = RecvFrame(conn->fd, 30000, stop_, &ok);
        if (!ok) {
            bool notify = false;
            {
                std::lock_guard<std::mutex> lk(connMtx_);
                if (conn_ == conn) { conn_.reset(); notify = true; }
            }
            if (notify && ev_.onLanState) ev_.onLanState(false);
            continue;
        }
        std::vector<std::string> lines = SplitLines(f);
        if (lines.size() >= 3 && lines[0] == "CHAT" && !IsOwnChat(lines[1])) {
            std::string text;
            for (size_t i = 3; i < lines.size(); i++) { if (i > 3) text += "\n"; text += lines[i]; }
            if (ev_.onChat) ev_.onChat(lines[2], text);
        }
        // 其他帧(PONG 等)忽略
    }
}

void TeacherNet::PresenceThread() {
    while (!stop_.load()) {
        NetConfig c = Config();
        if (c.relay && !c.base.empty() && !c.room.empty()) {
            std::string resp, err;
            long sec = -1;
            if (HttpRequest("GET", c.base + "presence.php?room=" + UrlEncode(c.room), "", resp, err, 8,
                            nullptr, &stop_))
                sec = atol(resp.c_str());
            if (ev_.onPresence) ev_.onPresence(sec);
        }
        SleepInterruptible(6000, stop_);
    }
}

void TeacherNet::FetchThread() {
    while (!stop_.load()) {
        NetConfig c = Config();
        if (!c.relay || c.base.empty() || c.room.empty()) { SleepInterruptible(2000, stop_); continue; }
        fetchAbort_.store(false);
        std::string resp, hdr, err;
        std::string url = c.base + "fetch.php?room=" + UrlEncode(c.room) + "&after=" + std::to_string(chatSeq_.load());
        if (HttpRequest("GET", url, "", resp, err, 32, &hdr, &fetchAbort_)) {
            long long seq = HttpSeqFromHeader(hdr);
            if (seq > 0) chatSeq_.store(seq);
            std::vector<std::string> frames;
            ParseFrames(resp, frames);
            for (auto& fr : frames) {
                std::vector<std::string> lines = SplitLines(fr);
                if (lines.size() >= 3 && lines[0] == "CHAT" && !IsOwnChat(lines[1])) {
                    std::string text;
                    for (size_t i = 3; i < lines.size(); i++) { if (i > 3) text += "\n"; text += lines[i]; }
                    if (ev_.onChat) ev_.onChat(lines[2], text);
                }
            }
        } else if (!stop_.load() && !fetchAbort_.load()) {
            SleepInterruptible(3000, stop_);
        }
    }
}

bool TeacherNet::TestServer(std::string& msg, std::string& err) {
    NetConfig c = Config();
    if (c.base.empty()) { err = "请先在右侧填写服务器地址(如 http://IP:host/)"; return false; }
    if (c.room.empty()) { err = "请先填写房间号"; return false; }
    std::string resp;
    std::string body = "room=" + UrlEncode(c.room) + "&data=" + UrlEncode("PING");
    if (!HttpRequest("POST", c.base + "push.php", body, resp, err, 10)) return false;
    msg = "服务器可达, 消息已写入房间[" + c.room + "]\n响应: " + resp;
    std::string pr, e2;
    if (HttpRequest("GET", c.base + "presence.php?room=" + UrlEncode(c.room), "", pr, e2, 6)) {
        long sec = atol(pr.c_str());
        msg += sec >= 0 && sec <= 25 ? "\n教室大屏: 在线" : "\n教室大屏: 离线(请确认大屏端已运行且房间号一致)";
    }
    return true;
}

// ================== SHA-256(自带实现, 不依赖系统库) ==================

namespace {
struct Sha256 {
    uint32_t h[8] = { 0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
                      0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19 };
    uint8_t buf[64];
    size_t bufLen = 0;
    uint64_t total = 0;

    static uint32_t Rotr(uint32_t x, int n) { return (x >> n) | (x << (32 - n)); }

    void Block(const uint8_t* p) {
        static const uint32_t k[64] = {
            0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
            0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
            0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
            0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
            0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
            0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
            0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
            0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2 };
        uint32_t w[64];
        for (int i = 0; i < 16; i++)
            w[i] = (uint32_t)p[i * 4] << 24 | (uint32_t)p[i * 4 + 1] << 16 | (uint32_t)p[i * 4 + 2] << 8 | p[i * 4 + 3];
        for (int i = 16; i < 64; i++) {
            uint32_t s0 = Rotr(w[i - 15], 7) ^ Rotr(w[i - 15], 18) ^ (w[i - 15] >> 3);
            uint32_t s1 = Rotr(w[i - 2], 17) ^ Rotr(w[i - 2], 19) ^ (w[i - 2] >> 10);
            w[i] = w[i - 16] + s0 + w[i - 7] + s1;
        }
        uint32_t a = h[0], b = h[1], c = h[2], d = h[3], e = h[4], f = h[5], g = h[6], hh = h[7];
        for (int i = 0; i < 64; i++) {
            uint32_t S1 = Rotr(e, 6) ^ Rotr(e, 11) ^ Rotr(e, 25);
            uint32_t ch = (e & f) ^ (~e & g);
            uint32_t t1 = hh + S1 + ch + k[i] + w[i];
            uint32_t S0 = Rotr(a, 2) ^ Rotr(a, 13) ^ Rotr(a, 22);
            uint32_t mj = (a & b) ^ (a & c) ^ (b & c);
            uint32_t t2 = S0 + mj;
            hh = g; g = f; f = e; e = d + t1; d = c; c = b; b = a; a = t1 + t2;
        }
        h[0] += a; h[1] += b; h[2] += c; h[3] += d; h[4] += e; h[5] += f; h[6] += g; h[7] += hh;
    }

    void Update(const uint8_t* p, size_t n) {
        total += n;
        while (n > 0) {
            size_t take = 64 - bufLen < n ? 64 - bufLen : n;
            memcpy(buf + bufLen, p, take);
            bufLen += take; p += take; n -= take;
            if (bufLen == 64) { Block(buf); bufLen = 0; }
        }
    }

    std::string HexDigest() {
        uint64_t bits = total * 8;
        uint8_t pad = 0x80;
        Update(&pad, 1);
        uint8_t zero = 0;
        while (bufLen != 56) Update(&zero, 1);
        uint8_t len[8];
        for (int i = 0; i < 8; i++) len[i] = (uint8_t)(bits >> (56 - 8 * i));
        Update(len, 8);
        static const char* hex = "0123456789abcdef";
        std::string out;
        for (uint32_t v : h)
            for (int s = 28; s >= 0; s -= 4) out += hex[(v >> s) & 15];
        return out;
    }
};
}  // namespace

std::string FileSha256(const std::string& path) {
    FILE* f = fopen(path.c_str(), "rb");
    if (!f) return std::string();
    Sha256 s;
    std::vector<uint8_t> buf(1 << 16);
    size_t n;
    while ((n = fread(buf.data(), 1, buf.size(), f)) > 0) s.Update(buf.data(), n);
    bool bad = ferror(f) != 0;
    fclose(f);
    return bad ? std::string() : s.HexDigest();
}

// ================== 在线更新 ==================

namespace {
std::vector<std::string> Mirrors(const UpdateSettings& us, bool directFirst) {
    std::vector<std::string> out;
    std::string cur;
    auto flush = [&] {
        cur = Trim(cur);
        if (!cur.empty()) { if (cur.back() != '/') cur += '/'; out.push_back(cur); }
        cur.clear();
    };
    for (char c : us.mirrors) { if (c == ',') flush(); else cur += c; }
    flush();
    if (directFirst) out.insert(out.begin(), std::string());
    else out.push_back(std::string());
    return out;
}

std::string NormBase(std::string b) {
    b = Trim(b);
    if (b.empty()) b = "https://github.com/QuintinZong/EasyCall/releases/latest/download/";
    if (b.back() != '/') b += '/';
    return b;
}
}  // namespace

bool UpdateCheck(const UpdateSettings& us, std::string& remote, std::string& base, std::string& err) {
    remote.clear();
    err = "网络不可用";
    for (const std::string& m : Mirrors(us, false)) {
        std::string resp, e;
        if (!HttpRequest("GET", m + us.versionUrl, "", resp, e, 6)) { err = e; continue; }
        std::vector<std::string> lines = SplitLines(resp);
        std::string v = lines.empty() ? std::string() : Trim(lines[0]);
        if (VersionCompare(v, "0") == -2) { err = "版本文件内容无效"; continue; }
        remote = v;
        std::string b = us.downloadBase;
        // 第 2 行只接受 github.com, 防止镜像把程序和校验和一起指到别处
        if (b.empty() && lines.size() >= 2 && Trim(lines[1]).rfind("https://github.com/", 0) == 0)
            b = Trim(lines[1]);
        base = NormBase(b);
        err.clear();
        return true;
    }
    return false;
}

bool UpdateDownloadVerified(const UpdateSettings& us, const std::string& baseIn,
                            const std::string& asset, const std::string& sumsName,
                            const std::string& outPath, std::string& err,
                            const std::function<void(int)>& progress) {
    std::string base = NormBase(baseIn);
    // 1. 校验和: 直连优先
    std::string want;
    err = "无法获取校验和";
    for (const std::string& m : Mirrors(us, true)) {
        std::string resp, e;
        if (!HttpRequest("GET", m + base + sumsName, "", resp, e, 8)) { err = "无法获取校验和: " + e; continue; }
        for (const std::string& line : SplitLines(resp)) {
            if (line.size() < 66) continue;
            std::string h = line.substr(0, 64);
            for (auto& c : h) c = (char)tolower((unsigned char)c);
            if (h.find_first_not_of("0123456789abcdef") != std::string::npos) continue;
            std::string name = Trim(line.substr(64));
            if (!name.empty() && name[0] == '*') name.erase(0, 1);
            if (name == asset) { want = h; break; }
        }
        if (!want.empty()) break;
        err = sumsName + " 中没有 " + asset;
    }
    if (want.empty()) return false;

    // 2. 逐镜像下载 + 校验
    for (const std::string& m : Mirrors(us, false)) {
        FILE* f = fopen(outPath.c_str(), "wb");
        if (!f) { err = "无法创建临时文件: " + outPath; return false; }
        CURL* c = curl_easy_init();
        if (!c) { fclose(f); err = "curl 初始化失败"; return false; }
        std::string dummy;
        Sink sink = { &dummy, nullptr, nullptr, f, &progress, -1 };
        CommonOpts(c, m + base + asset, &sink, 600);
        if (progress) progress(0);
        CURLcode rc = curl_easy_perform(c);
        std::string e;
        bool ok = Finish(c, rc, e);
        curl_easy_cleanup(c);
        fclose(f);
        if (ok) {
            if (FileSha256(outPath) == want) { err.clear(); return true; }
            e = "文件校验失败(SHA-256 不匹配, 镜像可能返回了错误页面)";
        }
        err = e;
        unlink(outPath.c_str());
    }
    return false;
}

}  // namespace ec
