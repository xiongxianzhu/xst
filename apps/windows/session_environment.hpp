#pragma once
#include "remote.hpp"
#include "settings.hpp"
#include <wincred.h>
#include <winhttp.h>
#include <algorithm>
#include <map>
#include <sstream>
#pragma comment(lib, "winhttp.lib")

namespace session_environment {
inline std::wstring credentialName(const std::wstring &endpoint, const std::wstring &ref) {
    GUID id{};
    if (ref.size() != 36 || ref.find(L'\0') != ref.npos ||
        FAILED(CLSIDFromString((L"{" + ref + L"}").c_str(), &id)) ||
        endpoint.empty() || endpoint == L"off" || !validTerminalProxy(endpoint))
        return {};
    return L"xst/terminal-proxy/" + endpoint + L"#" + ref;
}

inline void wipe(std::wstring &value) {
    SecureZeroMemory(value.data(), value.size() * sizeof(wchar_t));
    value.clear();
}

inline bool validField(const std::wstring &value, int maxBytes) {
    if (value.empty() || value.size() > size_t(maxBytes) || value.find_first_of(L"\r\n\0", 0, 3) != value.npos)
        return false;
    int bytes = WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, value.data(), int(value.size()), nullptr, 0, nullptr, nullptr);
    return bytes > 0 && bytes <= maxBytes;
}

inline void appendEncoded(std::wstring &out, const std::wstring &value) {
    auto bytes = utf8(value);
    constexpr wchar_t hex[] = L"0123456789ABCDEF";
    for (unsigned char c : bytes) {
        if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') ||
            c == '-' || c == '.' || c == '_' || c == '~') {
            out += wchar_t(c);
        } else {
            out += L'%';
            out += hex[c >> 4];
            out += hex[c & 15];
        }
    }
    SecureZeroMemory(bytes.data(), bytes.size());
}
} // namespace session_environment

// Unsaved input takes precedence. A blank password can reuse only this exact binding.
inline std::wstring terminalProxyPassword(const Values &previous, const std::wstring &endpoint, const std::wstring &user,
                                          const std::wstring &password, std::wstring &resolved) {
    using namespace session_environment;
    wipe(resolved);
    if (!validTerminalProxy(endpoint)) return L"代理地址无效。";
    if (user.empty() && password.empty()) return {};
    if (endpoint.empty() || endpoint == L"off" || user.empty()) return L"请同时填写代理账号和密码。";
    const bool socks = endpoint.starts_with(L"socks5://");
    if (!validField(user, 255)) return L"代理账号不能换行，最长 255 个 UTF-8 字节。";
    if (!socks && user.find(L':') != user.npos) return L"HTTP 代理账号不能包含冒号。";
    const int limit = socks ? 255 : 1022;
    if (!password.empty()) {
        if (!validField(password, limit))
            return L"代理密码不能换行。SOCKS5 最长 255 字节，HTTP 和 HTTPS 最长 1022 字节。";
        resolved = password;
        return {};
    }
    if (previous.at(L"terminal-proxy") != endpoint || previous.at(L"terminal-proxy-user") != user)
        return L"请填写代理密码。";
    auto name = credentialName(endpoint, previous.at(L"terminal-proxy-ref"));
    PCREDENTIALW record{};
    if (!name.empty() && CredReadW(name.c_str(), CRED_TYPE_GENERIC, 0, &record)) {
        if (record->UserName && user == record->UserName && record->CredentialBlobSize &&
            record->CredentialBlobSize % sizeof(wchar_t) == 0) {
            resolved.resize(record->CredentialBlobSize / sizeof(wchar_t));
            memcpy(resolved.data(), record->CredentialBlob, record->CredentialBlobSize);
        }
        if (record->CredentialBlobSize) SecureZeroMemory(record->CredentialBlob, record->CredentialBlobSize);
        CredFree(record);
        if (validField(resolved, limit)) return {};
        wipe(resolved);
    }
    return L"无法读取终端代理凭据，请在设置中重新输入密码。";
}

inline std::wstring saveTerminalProxy(const Values &previous, const std::wstring &endpoint, const std::wstring &user,
                                      const std::wstring &password, const std::function<std::wstring(const Values &)> &save) {
    using namespace session_environment;
    const bool manual = !endpoint.empty() && endpoint != L"off";
    std::wstring account = manual ? user : L"";
    std::wstring resolved, ref, created;
    auto error = manual ? terminalProxyPassword(previous, endpoint, account, password, resolved) : std::wstring{};
    if (!error.empty()) return error;
    wipe(resolved);
    auto old = credentialName(previous.at(L"terminal-proxy"), previous.at(L"terminal-proxy-ref"));
    if (!account.empty() && password.empty()) {
        ref = previous.at(L"terminal-proxy-ref");
    } else if (!account.empty()) {
        GUID id{};
        wchar_t guid[40]{};
        if (FAILED(CoCreateGuid(&id)) || !StringFromGUID2(id, guid, 40)) return L"无法创建终端代理凭据。";
        ref.assign(guid + 1, 36);
        created = credentialName(endpoint, ref);
        CREDENTIALW record{};
        record.Type = CRED_TYPE_GENERIC;
        record.TargetName = created.data();
        record.UserName = account.data();
        record.Persist = CRED_PERSIST_LOCAL_MACHINE;
        record.CredentialBlob = reinterpret_cast<LPBYTE>(const_cast<wchar_t *>(password.data()));
        record.CredentialBlobSize = DWORD(password.size() * sizeof(wchar_t));
        if (created.empty() || !CredWriteW(&record, 0)) return L"无法保存终端代理凭据。";
    }
    error = save({{L"terminal-proxy", endpoint}, {L"terminal-proxy-user", account}, {L"terminal-proxy-ref", ref}});
    // Persist the reference before retiring the previous credential. Roll back on save failure.
    if (!error.empty()) {
        if (!created.empty()) CredDeleteW(created.c_str(), CRED_TYPE_GENERIC, 0);
    } else if (!old.empty() && (account.empty() || !created.empty())) {
        CredDeleteW(old.c_str(), CRED_TYPE_GENERIC, 0);
    }
    return error;
}

namespace session_environment {
// Empty replacements remove a variable. An empty set inherits the process block unchanged.
using Changes = std::map<std::wstring, std::wstring>;

inline Changes proxyChanges(const std::wstring &mode, std::wstring servers = {}, std::wstring bypass = {}) {
    if (mode == L"off")
        return {{L"http_proxy", {}}, {L"https_proxy", {}}, {L"all_proxy", {}}, {L"no_proxy", {}}};
    if (!mode.empty())
        return {{L"http_proxy", mode}, {L"https_proxy", mode}, {L"all_proxy", mode}};

    // In "https=host:port", https names the destination protocol, not the proxy transport.
    std::wstring http, https, socks, common;
    std::replace(servers.begin(), servers.end(), L';', L' ');
    std::wistringstream fields(servers);
    for (std::wstring field; fields >> field;) {
        auto split = field.find(L'=');
        auto protocol = split == field.npos ? L"" : field.substr(0, split);
        auto address = split == field.npos ? field : field.substr(split + 1);
        bool isSocks = !_wcsicmp(protocol.c_str(), L"socks");
        if (address.empty()) continue;
        if (address.find(L"://") == address.npos)
            address = (isSocks ? L"socks5://" : L"http://") + address;
        if (!validProxy(address)) continue;
        if (split == field.npos) common = address;
        else if (!_wcsicmp(protocol.c_str(), L"http")) http = address;
        else if (!_wcsicmp(protocol.c_str(), L"https")) https = address;
        else if (isSocks) socks = address;
    }
    if (common.empty() && http.empty() && https.empty() && socks.empty()) return {};
    const auto &fallback = common.empty() ? socks : common;
    std::wstring exclusions;
    std::replace(bypass.begin(), bypass.end(), L';', L' ');
    std::replace(bypass.begin(), bypass.end(), L',', L' ');
    std::wistringstream names(bypass);
    for (std::wstring name; names >> name;) {
        if (name.starts_with(L"*.")) name.erase(0, 1);
        // Glob patterns and WinINet tokens such as <local> have no portable no_proxy equivalent.
        if (name.find_first_not_of(L"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-") != name.npos ||
            name.find_first_not_of(L'.') == name.npos)
            continue;
        if (!exclusions.empty()) exclusions += L',';
        exclusions += name;
    }
    return {{L"http_proxy", http.empty() ? fallback : http}, {L"https_proxy", https.empty() ? fallback : https},
            {L"all_proxy", fallback}, {L"no_proxy", exclusions}};
}

inline Changes systemProxy() {
    WINHTTP_CURRENT_USER_IE_PROXY_CONFIG config{};
    if (!WinHttpGetIEProxyConfigForCurrentUser(&config)) return {};
    // Only static settings are representable in a shell environment. Never execute PAC or WPAD.
    auto changes = proxyChanges(L"", config.lpszProxy ? config.lpszProxy : L"",
                               config.lpszProxyBypass ? config.lpszProxyBypass : L"");
    GlobalFree(config.lpszProxy);
    GlobalFree(config.lpszProxyBypass);
    GlobalFree(config.lpszAutoConfigUrl);
    return changes;
}

inline std::vector<wchar_t> block(const wchar_t *inherited, const Changes &changes) {
    auto less = [](std::wstring_view a, std::wstring_view b) {
        return CompareStringOrdinal(a.data(), int(a.size()), b.data(), int(b.size()), TRUE) == CSTR_LESS_THAN;
    };
    std::map<std::wstring_view, std::wstring_view, decltype(less)> vars;
    for (const wchar_t *p = inherited; *p; p += wcslen(p) + 1) {
        std::wstring_view entry(p);
        auto split = entry.find(L'=', 1); // Preserve hidden drive entries such as =C:=C:\work.
        if (split != entry.npos) vars.emplace(entry.substr(0, split), entry.substr(split + 1));
    }
    for (const auto &[key, value] : changes) {
        vars.erase(key);
        if (!value.empty()) vars.emplace(key, value);
    }
    std::vector<wchar_t> result;
    size_t length = 1;
    for (const auto &[key, value] : vars) length += key.size() + value.size() + 2;
    result.reserve(length);
    for (const auto &[key, value] : vars) {
        result.insert(result.end(), key.begin(), key.end());
        result.push_back(L'=');
        result.insert(result.end(), value.begin(), value.end());
        result.push_back(0);
    }
    if (result.empty()) result.push_back(0);
    result.push_back(0);
    return result;
}

inline std::wstring forPane(const std::optional<RemoteHost> &remote, const Values &settings, std::vector<wchar_t> &out) {
    Changes changes;
    if (remote) {
        if (remote->passwordRef.empty()) return {};
        wchar_t self[32768];
        DWORD length = GetModuleFileNameW(nullptr, self, DWORD(std::size(self)));
        if (!length || length >= std::size(self)) return L"无法读取 SSH 认证助手路径。";
        changes = {{L"SSH_ASKPASS", self}, {L"SSH_ASKPASS_REQUIRE", L"force"},
                   {L"XST_SFTP_ASKPASS_HOST", remote->user.empty() ? remote->host : remote->user + L"@" + remote->host},
                   {L"XST_SSH_PORT", std::to_wstring(remote->port)}, {L"XST_SSH_CREDENTIAL", remote->passwordRef}};
    } else {
        const auto &proxy = settings.at(L"terminal-proxy");
        const auto &user = settings.at(L"terminal-proxy-user");
        if (proxy.empty()) changes = systemProxy();
        else if (proxy == L"off" || (user.empty() && settings.at(L"terminal-proxy-ref").empty())) changes = proxyChanges(proxy);
        else {
            if (user.empty()) return L"终端代理账号缺失，请检查设置。";
            std::wstring password;
            auto error = terminalProxyPassword(settings, proxy, user, L"", password);
            if (!error.empty()) return error;
            const auto start = proxy.find(L"://") + 3;
            std::wstring address = proxy.substr(0, start);
            address.reserve(proxy.size() + (user.size() + password.size()) * 9 + 2);
            appendEncoded(address, user);
            address += L':';
            appendEncoded(address, password);
            wipe(password);
            address += L'@';
            address += proxy.substr(start);
            changes = proxyChanges(address);
            wipe(address);
        }
    }
    if (changes.empty()) return {};
    std::unique_ptr<wchar_t, decltype(&FreeEnvironmentStringsW)> inherited(GetEnvironmentStringsW(), FreeEnvironmentStringsW);
    if (inherited) out = block(inherited.get(), changes);
    for (auto &[_, value] : changes) wipe(value);
    return inherited ? L"" : L"无法读取子进程环境。";
}
} // namespace session_environment
