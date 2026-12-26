#pragma once
#include <windows.h>
#include <atomic>
#include <cstdint>
#include <filesystem>
#include <functional>
#include <memory>
#include <optional>
#include <string>
#include <string_view>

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
struct InstallerInfo {
    uint64_t size;
    std::string checksum;
};
using InspectInstaller = std::function<std::optional<InstallerInfo>(const std::wstring &url)>;
std::wstring releasePage(std::wstring_view tag = {});
Release resolveRelease(std::wstring_view page, std::wstring_view current, const InspectInstaller &inspect);
bool matchesInstaller(HANDLE file,const Release &release,const std::atomic_bool &cancel);
Release check(std::wstring_view current, const std::atomic_bool &cancel = false);
std::shared_ptr<Package> download(const Release &release, const std::atomic_bool &cancel, const Progress &progress);
bool launch(const Package &package, HWND owner);
}
