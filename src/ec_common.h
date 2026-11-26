
#pragma once

#define WIN32_LEAN_AND_MEAN
#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>
#include <shellapi.h>
#include <string>
#include <vector>
#include <cstdint>


std::wstring U8W(const std::string& s);
std::string  WU8(const std::wstring& s);


std::wstring ExeDirW();
std::wstring IniFileW();
std::wstring IniGet(const wchar_t* sec, const wchar_t* key, const std::wstring& def);
void        IniSet(const wchar_t* sec, const wchar_t* key, const std::wstring& val);
std::wstring NowTimeW();
std::string  NowStampMs();


constexpr unsigned short EC_TCP_PORT    = 25800;
constexpr unsigned short EC_UDP_DISC_PORT = 25801;
constexpr uint32_t EC_FRAME_MAX = 1048576;
constexpr const wchar_t* EC_DEFAULT_RELAY = L"";

bool EcNetStart();
void EcNetStop();


bool        TcpSendFrame(SOCKET s, const std::string& payload);
std::string TcpRecvFrame(SOCKET s, int timeoutMs, bool* ok);



std::string BuildCallPayload(const std::wstring& place, const std::wstring& teacher,
                             const std::vector<std::wstring>& items, std::string* callIdOut);
std::vector<std::string> SplitLines(const std::string& s);
std::vector<std::string> SplitTabs(const std::string& s);
int ParseFrames(const std::string& body, std::vector<std::string>& out);
long long HttpSeqFromHeader(const std::string& hdr);


struct BoardInfo { std::wstring name, ip; unsigned short port; };
int  DiscoverBoards(std::vector<BoardInfo>& out, int waitMs);
void UdpBroadcastPresence(const std::wstring& name, unsigned short port);
std::vector<std::wstring> LocalIPv4s();


bool HttpPostForm(const std::wstring& url, const std::string& bodyUtf8,
                  std::string& respUtf8, std::wstring& err, int timeoutSec,
                  std::string* respHdr = nullptr);
bool HttpGet(const std::wstring& url, std::string& respUtf8, std::wstring& err,
             int timeoutSec, std::string* respHdr = nullptr);
std::string UrlEncode(const std::string& s);
void HttpAbortCurrent();


std::string JsonEscape(const std::string& s);
std::string JsonStrVal(const std::string& obj, const char* key);


bool SavePng32(const std::wstring& path, const uint8_t* bgra, int w, int h);





HICON MakeTrayIcon(bool teacher);
