#pragma once
#include <windows.h>
#include <cstdint>
#include <functional>
#include <optional>
#include <string>
#include <vector>

struct RemoteHost {
    std::wstring name, host, user, identity;
    uint16_t port = 0;
    bool operator==(const RemoteHost &) const = default;
};
std::vector<RemoteHost> remoteHosts(std::wstring &error);
std::wstring updateRemoteHost(const RemoteHost *before, const RemoteHost *after);
bool editRemoteHost(HWND owner, const RemoteHost *original);
bool deleteRemoteHost(HWND owner, const RemoteHost &host);
bool validRemoteHost(const RemoteHost &host);
std::wstring sshProgram(bool sftp);
std::wstring sshCommand(const RemoteHost &host, bool sftp);
void showRemoteFiles(HWND owner, const RemoteHost &host, std::function<void()> interactive);
bool remoteFileMessage(MSG &message);
std::optional<int> sftpAskpassMode();
