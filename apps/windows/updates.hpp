#pragma once
#include <windows.h>
#include <atomic>
#include <cstdint>
#include <filesystem>
#include <functional>
#include <memory>
#include <string>

namespace updates {
struct Release {
    std::wstring tag, file, sha256;
    uint64_t size = 0;
};
struct Package {
    std::filesystem::path directory, file;
    HANDLE verified = INVALID_HANDLE_VALUE;
    ~Package();
    Package() = default;
    Package(const Package &) = delete;
    Package &operator=(const Package &) = delete;
};
using Progress = std::function<void(int)>;
Release parseRelease(const std::wstring &json, const std::wstring &current);
bool matchesInstaller(HANDLE file,const Release &release,const std::atomic_bool &cancel);
Release check(const std::wstring &current);
std::shared_ptr<Package> download(const Release &release, const std::atomic_bool &cancel, const Progress &progress);
bool launch(const Package &package, HWND owner);
}
