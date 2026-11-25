





#include "ec_speech_winrt.h"

#include <thread>
#include <mutex>
#include <condition_variable>
#include <atomic>
#include <sstream>
#include <iomanip>

#include <winrt/base.h>
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Foundation.Collections.h>
#include <winrt/Windows.Storage.Streams.h>
#include <winrt/Windows.Media.Core.h>
#include <winrt/Windows.Media.Playback.h>
#include <winrt/Windows.Media.SpeechSynthesis.h>

using namespace winrt;
using namespace winrt::Windows::Foundation;
using namespace winrt::Windows::Media::Core;
using namespace winrt::Windows::Media::Playback;
using namespace winrt::Windows::Media::SpeechSynthesis;


#define WM_APP_SPEECH_STATUS (WM_APP + 3)

namespace {
enum class Cmd { None, Say, Stop, Quit };

std::thread g_thread;
std::mutex g_mtx;
std::condition_variable g_cv;
Cmd g_cmd = Cmd::None;
std::wstring g_pendingText;
HWND g_statusWnd = nullptr;
std::atomic<bool> g_started{false};
std::atomic<bool> g_reported{false};

void PostStatus(const std::wstring& s) {
    if (g_statusWnd) PostMessageW(g_statusWnd, WM_APP_SPEECH_STATUS, 0, (LPARAM)new std::wstring(s));
}




std::wstring HrHex(HRESULT hr) {
    std::wostringstream ss;
    ss << std::hex << std::uppercase << std::setfill(L'0') << std::setw(8) << (unsigned long)(long)hr;
    return ss.str();
}




void SpeechThread() {

    try {
        winrt::init_apartment(apartment_type::multi_threaded);
    } catch (...) {
        PostStatus(L"语音初始化失败(RoInitialize)");
        return;
    }
    try {
        SpeechSynthesizer synth;

        {
            bool picked = false;
            for (auto&& v : synth.AllVoices()) {
                std::wstring lang = v.Language().c_str();
                if (lang.rfind(L"zh", 0) == 0) { synth.Voice(v); picked = true; break; }
            }
            if (!picked) PostStatus(L"提示: 系统未安装中文语音, 将使用默认语音");
        }
        MediaPlayer player;

        for (;;) {
            Cmd c = Cmd::None;
            std::wstring text;
            {
                std::unique_lock<std::mutex> lk(g_mtx);
                g_cv.wait(lk, [] { return g_cmd != Cmd::None; });
                c = g_cmd;
                text.swap(g_pendingText);
                g_cmd = Cmd::None;
            }
            if (c == Cmd::Quit) break;
            if (c == Cmd::Stop) {

                try { player.Pause(); player.Source(nullptr); } catch (...) {}
                continue;
            }
            if (c == Cmd::Say) {

                try { player.Pause(); player.Source(nullptr); } catch (...) {}
                try {
                    SpeechSynthesisStream stream = synth.SynthesizeTextToStreamAsync(text).get();
                    if (stream) {
                        player.Source(MediaSource::CreateFromStream(stream, stream.ContentType()));
                        player.Play();
                    }
                } catch (...) {

                    if (!g_reported.exchange(true))
                        PostStatus(L"语音朗读失败(系统可能缺少语音包), 已静默跳过");
                }
            }
        }
        try { player.Source(nullptr); } catch (...) {}
    } catch (hresult_error const& e) {
        PostStatus(L"语音初始化失败(0x" + HrHex(e.code()) + L")");
    } catch (...) {
        PostStatus(L"语音初始化失败");
    }
    winrt::uninit_apartment();
}
}




bool SpeechStart(HWND statusWnd) {
    if (g_started.exchange(true)) return true;
    g_statusWnd = statusWnd;
    g_thread = std::thread(SpeechThread);
    return true;
}




void SpeechSay(const std::wstring& text) {
    {
        std::lock_guard<std::mutex> lk(g_mtx);
        g_pendingText = text;
        g_cmd = Cmd::Say;
    }
    g_cv.notify_one();
}




void SpeechStop() {
    {
        std::lock_guard<std::mutex> lk(g_mtx);
        g_cmd = Cmd::Stop;
    }
    g_cv.notify_one();
}




void SpeechShutdown() {
    if (!g_started.load()) return;
    {
        std::lock_guard<std::mutex> lk(g_mtx);
        g_cmd = Cmd::Quit;
    }
    g_cv.notify_one();
    if (g_thread.joinable()) g_thread.join();
}
