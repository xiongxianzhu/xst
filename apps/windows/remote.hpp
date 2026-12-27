#pragma once
#include <windows.h>
#include <cstdint>
#include <functional>
#include <optional>
#include <memory>
#include <string>
#include <string_view>
#include <vector>

struct RemoteHost {
    std::wstring name, host, user, identity;
    uint16_t port = 0;
    std::wstring passwordRef; // Empty uses OpenSSH keys; "prompt" or a credential ID selects password auth.
    std::wstring group, proxy, proxyUser, proxyPasswordRef;
    std::wstring id; // UUID for saved hosts. Detached layout profiles may not have an ID.
    bool operator==(const RemoteHost &) const = default;
};
struct HostGroup {
    std::wstring name;
    std::vector<size_t> indices;
};
std::vector<HostGroup> groupedHosts(const std::vector<RemoteHost> &hosts);
std::vector<RemoteHost> remoteHosts(std::wstring &error);
std::wstring updateRemoteHost(const RemoteHost *before, const RemoteHost *after);
std::optional<std::wstring> choosePrivateKey(HWND owner);
std::wstring saveHostForm(const RemoteHost *original, RemoteHost updated, std::wstring_view password,
                          std::wstring_view proxyPassword = {});
std::wstring credentialTarget(std::wstring_view destination, unsigned port, std::wstring_view id);
std::wstring proxyEndpoint(const RemoteHost &host);
bool validProxy(const std::wstring &proxy);
bool validRemoteHost(const RemoteHost &host);
std::wstring sshProgram(bool sftp);
std::wstring sshCommand(const RemoteHost &host, bool sftp);
struct FileListEntry {
    std::string name;
    uint8_t kind;
    uint64_t size;
};
struct RemoteFileSurface {
    std::function<void(const std::wstring &, const std::vector<std::wstring> &)> uploadDrop;
    std::function<void(const std::string &, const std::string &)> moveDrop;
    virtual void setProgress(const std::wstring &path, bool uploading, uint64_t done, uint64_t total) = 0;
    using ExportReady = std::function<void(bool)>;
    std::function<void(const std::string &, const std::wstring &, ExportReady)> downloadDrop;
    virtual ~RemoteFileSurface() = default;
    virtual HWND handle() const = 0;
    virtual int selection() const = 0;
    virtual std::wstring typedPath() const = 0;
    using NameAccepted = std::function<void(std::wstring)>;
    virtual void promptName(std::wstring initial, NameAccepted accepted) = 0;
    virtual void confirmDelete(const std::wstring &question,std::function<void()> accepted) = 0;
    virtual void restorePath() = 0;
    virtual void applyTheme() = 0;
    virtual void setEntries(const std::vector<FileListEntry> &,const std::wstring &directory) = 0;
    virtual void setActions(bool busy,bool ready,bool atRoot,uint8_t kind) = 0;
    virtual void setStatus(const std::wstring &) = 0;
    virtual void show() = 0;
};
using RemoteFileFactory = std::unique_ptr<RemoteFileSurface>(*)(HWND,const RemoteHost &);
std::unique_ptr<RemoteFileSurface> makeRemoteFileSurface(HWND owner,const RemoteHost &host);
bool showRemoteFiles(HWND owner,const RemoteHost &host,std::function<void()> interactive,RemoteFileFactory factory);
std::optional<int> sftpAskpassMode();
