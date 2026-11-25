





#pragma once
#include <windows.h>
#include <string>




bool SpeechStart(HWND statusWnd);


void SpeechSay(const std::wstring& text);


void SpeechStop();


void SpeechShutdown();
