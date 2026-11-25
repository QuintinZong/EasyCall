
#pragma once
#include <string>
#include <vector>

struct XRow {
    std::wstring id;
    std::wstring name;
    std::wstring cls;
};


bool ImportSpreadsheet(const std::wstring& path, std::vector<XRow>& out, std::wstring& err);
