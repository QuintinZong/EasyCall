// EasyCall 教师端(macOS) —— 与界面无关的协议 / 网络 / 更新逻辑, 纯 C++17 + POSIX + libcurl
// 协议与 Windows 端 teacher.cpp / ec_net.cpp 保持一致, 现有的教室大屏无需任何改动即可连接。
#pragma once
#include <atomic>
#include <cstdint>
#include <functional>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

namespace ec {

constexpr unsigned short TCP_PORT = 25800;
constexpr unsigned short UDP_DISC_PORT = 25801;
constexpr uint32_t FRAME_MAX = 1048576;

// ---------- 通用工具(UTF-8) ----------
std::vector<std::string> SplitLines(const std::string& s);
std::vector<std::string> SplitTabs(const std::string& s);
int ParseFrames(const std::string& body, std::vector<std::string>& out);
long long HttpSeqFromHeader(const std::string& hdr);
std::string UrlEncode(const std::string& s);
std::string JsonEscape(const std::string& s);
std::string Trim(const std::string& s);
std::string NowTime();      // HH:MM:SS
std::string NowStampMs();   // 毫秒时间戳, 用作消息 ID

// libcurl 请求; abort 非空且变为 true 时中断
bool HttpRequest(const char* verb, const std::string& url, const std::string& body,
                 std::string& resp, std::string& err, int timeoutSec,
                 std::string* respHdr = nullptr, const std::atomic<bool>* abort = nullptr);

// ---------- 版本 ----------
// >0 a 更新, <0 b 更新, 0 相同, -2 格式非法; 数字段相同时带 "-后缀" 的预发布更旧
int VersionCompare(const std::string& a, const std::string& b);

// ---------- 协议 ----------
struct Student { std::string id, name, cls; };

// CALL\n<id>\n<地点>\n<教师>\n<学号\t姓名\t班级>...
std::string BuildCallPayload(const std::string& place, const std::string& teacher,
                             const std::vector<Student>& items, bool withCls);

struct BoardInfo { std::string name, ip; unsigned short port; };
// 监听 UDP 25801 收集教室大屏的广播, 阻塞 waitMs 毫秒
int DiscoverBoards(std::vector<BoardInfo>& out, int waitMs);

// ---------- 教师端网络 ----------
struct NetConfig {
    bool relay = false;
    std::string lanHost;   // "IP" 或 "IP:端口", 后面可带 "  (名称)"
    std::string base;      // 中转服务器地址, 以 / 结尾
    std::string room;
};

struct TeacherEvents {
    // 以下回调都在后台线程触发, 界面层自行切回主线程
    std::function<void(const std::string& sender, const std::string& text)> onChat;
    std::function<void(long presenceSec)> onPresence;   // 中转模式下大屏最近心跳距今秒数, -1 未知
    std::function<void(bool connected)> onLanState;
};

class TeacherNet {
public:
    explicit TeacherNet(TeacherEvents ev);
    ~TeacherNet();
    void Start();
    void Stop();

    void SetConfig(const NetConfig& c);   // 切换模式/房间后会重置聊天拉取进度
    NetConfig Config();

    // 发送一帧给大屏(直连模式按需自动连接, 最多等 3 秒); 阻塞, 不要在主线程调用
    bool Send(const std::string& payload, std::string& err);
    bool SendChat(const std::string& teacher, const std::string& text, std::string& err);
    bool SendNotify(const std::string& teacher, const std::string& text, std::string& err);
    void Ping();   // 直连模式心跳(大屏 40 秒收不到数据会断开)
    void CloseLan();
    bool LanConnected();

    // 测试中转服务器: 成功时 msg 为结果描述
    bool TestServer(std::string& msg, std::string& err);

private:
    struct Conn;
    bool Connect(const std::string& hostPort, std::string& err);
    void RecvThread();
    void PresenceThread();
    void FetchThread();
    bool IsOwnChat(const std::string& id);

    TeacherEvents ev_;
    std::mutex cfgMtx_, connMtx_, idMtx_;
    NetConfig cfg_;
    std::shared_ptr<Conn> conn_;
    std::vector<std::string> sentChatIds_;
    std::atomic<bool> stop_{false}, fetchAbort_{false};
    std::atomic<long long> chatSeq_{0};
    std::thread tRecv_, tPresence_, tFetch_;
};

// ---------- 在线更新 ----------
struct UpdateSettings {
    std::string mirrors = "https://gh-proxy.com/,https://v4.gh-proxy.org/,https://ghfast.top/,";
    std::string versionUrl = "https://github.com/QuintinZong/EasyCall/releases/latest/download/version.txt";
    std::string downloadBase;   // 为空时取版本文件第 2 行, 再为空用默认值
};

// 检查最新版本; 成功时 remote=版本号, base=下载基地址
bool UpdateCheck(const UpdateSettings& us, std::string& remote, std::string& base, std::string& err);

// 下载 <base><asset> 到 outPath 并用 <base><sumsName> 中的 SHA-256 校验
// progress(0..100) 在后台线程调用
bool UpdateDownloadVerified(const UpdateSettings& us, const std::string& base,
                            const std::string& asset, const std::string& sumsName,
                            const std::string& outPath, std::string& err,
                            const std::function<void(int)>& progress);

std::string FileSha256(const std::string& path);

}  // namespace ec
