#define NOMINMAX
#include "remote.hpp"
#include "remote_ids.h"
#include "settings.hpp"
#include "remote_theme.hpp"
#include "host_json.hpp"
#include "json_file.hpp"
#include <winrt/Windows.Foundation.Collections.h>
#include <cmath>
#include <shobjidl.h>
#include <wincred.h>
#include <wrl/client.h>
#include <commctrl.h>
#include <condition_variable>
#include <iomanip>
#include <mutex>
#include <map>
#include <memory>
#include <utility>
#include <thread>
#include "xst_core.h"

using Microsoft::WRL::ComPtr;
namespace fs = std::filesystem;
namespace json = winrt::Windows::Data::Json;
namespace {
bool singleLine(const std::wstring &s) {
    return s.find_first_of(L"\r\n") == s.npos && s.find(L'\0') == s.npos;
}
bool token(const std::wstring &s, const wchar_t *punctuation) {
    return std::all_of(s.begin(), s.end(), [&](wchar_t c) {
        return (c >= L'A' && c <= L'Z') || (c >= L'a' && c <= L'z') || (c >= L'0' && c <= L'9') ||
               (c != 0 && wcschr(punctuation, c));
    });
}
std::optional<fs::path> choose(HWND owner, bool folder, const wchar_t *title) {
    ComPtr<IFileOpenDialog> dialog;
    if (FAILED(CoCreateInstance(CLSID_FileOpenDialog, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&dialog))))
        return {};
    FILEOPENDIALOGOPTIONS flags;
    if (FAILED(dialog->GetOptions(&flags)) ||
        FAILED(dialog->SetOptions(flags | FOS_FORCEFILESYSTEM | FOS_PATHMUSTEXIST |
                                  (folder ? FOS_PICKFOLDERS : FOS_FILEMUSTEXIST))))
        return {};
    dialog->SetTitle(title);
    ComPtr<IShellItem> item;
    if (FAILED(dialog->Show(owner)) || FAILED(dialog->GetResult(&item)))
        return {};
    PWSTR value{};
    if (FAILED(item->GetDisplayName(SIGDN_FILESYSPATH, &value)))
        return {};
    fs::path path(value);
    CoTaskMemFree(value);
    return path;
}
fs::path hostPath() { return settingsPath().parent_path() / L"ssh-hosts.json"; }
} // namespace

static bool credentialId(const std::wstring &id) {
    GUID guid{};
    return id.size() == 38 && id.front() == L'{' && id.back() == L'}' && id.find(L'\0') == id.npos &&
           SUCCEEDED(CLSIDFromString(id.c_str(),&guid));
}
static std::wstring newId() {
    GUID guid{};
    wchar_t id[40]{};
    if (FAILED(CoCreateGuid(&guid)) || !StringFromGUID2(guid,id,40)) return {};
    return std::wstring(id + 1, 36);
}

static void setHostFields(const json::JsonObject &object, const RemoteHost &host) {
    auto text = [&](const wchar_t *key, const std::wstring &value) {
        if (!value.empty()) object.SetNamedValue(key, json::JsonValue::CreateStringValue(value));
        else if (object.HasKey(key)) object.Remove(key);
    };
    text(L"id", host.id);
    text(L"name", host.name);
    text(L"host", host.host);
    object.SetNamedValue(L"port", json::JsonValue::CreateNumberValue(host.port));
    text(L"user", host.user);
    text(L"group", host.group);
    text(L"identityFile", host.identity);
    // The Windows credential target includes braces. The shared file stores bare UUIDs.
    text(L"passwordRef", credentialId(host.passwordRef) ? host.passwordRef.substr(1,36) : host.passwordRef);
    text(L"proxy", host.proxy);
    text(L"proxyUser", host.proxyUser);
    text(L"proxyPasswordRef", host.proxyPasswordRef);
}
json::JsonObject hostJson(const RemoteHost &host) {
    json::JsonObject object;
    setHostFields(object, host);
    return object;
}
std::optional<RemoteHost> hostFromJson(const json::JsonObject &object) try {
    if (!object || object.HasKey(L"password") || object.HasKey(L"proxyPassword")) return {};
    auto text = [&](const wchar_t *key) {
        return object.HasKey(key) ? std::wstring(object.GetNamedString(key)) : std::wstring{};
    };
    double port = object.HasKey(L"port") ? object.GetNamedNumber(L"port") : 0;
    if (!(port >= 0 && port <= 65535) || std::trunc(port) != port) return {};
    auto ref = text(L"passwordRef");
    if (object.HasKey(L"passwordRef") && ref != L"prompt") ref = L"{" + ref + L"}";
    RemoteHost host{text(L"name"), text(L"host"), text(L"user"), text(L"identityFile"), uint16_t(port),
                    ref, text(L"group"), text(L"proxy"), text(L"proxyUser"), text(L"proxyPasswordRef"), text(L"id")};
    if ((object.HasKey(L"id") && host.id.empty()) || (object.HasKey(L"proxy") && host.proxy.empty()) ||
        (object.HasKey(L"proxyUser") && host.proxyUser.empty()) ||
        (object.HasKey(L"proxyPasswordRef") && host.proxyPasswordRef.empty()) || !validRemoteHost(host))
        return {};
    return host;
} catch (const winrt::hresult_error &) {
    return {};
}

static std::vector<RemoteHost> readHosts(std::wstring &error, json::JsonObject &document);
std::wstring credentialTarget(std::wstring_view destination,unsigned port,std::wstring_view id) {
    return L"xst/ssh/" + std::wstring(id) + L"/" + std::to_wstring(port) + L"/" + std::wstring(destination);
}
static std::wstring hostCredential(const RemoteHost &host) {
    return credentialTarget(host.user.empty() ? host.host : host.user + L"@" + host.host,host.port,host.passwordRef);
}
std::wstring proxyEndpoint(const RemoteHost &host) {
    return host.proxyPasswordRef.empty() ? host.proxy : host.proxy + L"#" + host.proxyPasswordRef;
}
static std::wstring proxyCredential(const RemoteHost &host) {
    return L"xst/proxy/" + proxyEndpoint(host);
}
std::wstring updateRemoteHost(const RemoteHost *before, const RemoteHost *after) try {
    if ((!before && !after) || (after && !validRemoteHost(*after)))
        return L"远程主机配置无效。";
    auto path = hostPath();
    std::error_code ec;
    fs::create_directories(path.parent_path(), ec);
    if (ec)
        return L"无法创建配置目录。";
    auto lockFile = path;
    lockFile += L".lock";
    // Exclusive sharing prevents concurrent read-modify-write and is released on process exit.
    HANDLE handle =
        CreateFileW(lockFile.c_str(), GENERIC_WRITE, 0, nullptr, OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
    if (handle == INVALID_HANDLE_VALUE)
        return L"无法锁定主机列表，请稍后重试。";
    struct Unlock {
        HANDLE h;
        ~Unlock() { CloseHandle(h); }
    } lock{handle};
    std::wstring error;
    json::JsonObject document{nullptr};
    auto hosts = readHosts(error,document);
    if (!error.empty())
        return error;
    auto entries = document.GetNamedArray(L"hosts");
    uint32_t position = entries.Size();
    if (before) {
        auto old = std::find(hosts.begin(), hosts.end(), *before);
        if (old == hosts.end())
            return L"这条主机配置已更改，请重新打开列表。";
        position = uint32_t(old - hosts.begin());
    }
    if (after) {
        auto updated = *after;
        if (before) updated.id = before->id;
        else if (updated.id.empty()) updated.id = newId();
        if (updated.id.empty()) return L"无法创建主机标识。";
        for (size_t i=0; i<hosts.size(); ++i) {
            if (i == position) continue;
            if (!_wcsicmp(hosts[i].name.c_str(),updated.name.c_str())) return L"名称已存在，请使用其他名称。";
            if (!_wcsicmp(hosts[i].id.c_str(),updated.id.c_str())) return L"主机标识重复。";
        }
        if (before) setHostFields(entries.GetObjectAt(position), updated);
        else entries.Append(hostJson(updated));
    } else {
        entries.RemoveAt(position);
    }
    if (!json_file::write(path,document)) return L"无法保存远程主机。";
    if (before && credentialId(before->passwordRef) && (!after || hostCredential(*before) != hostCredential(*after)))
        CredDeleteW(hostCredential(*before).c_str(),CRED_TYPE_GENERIC,0);
    if (before && !before->proxyPasswordRef.empty() && (!after || proxyEndpoint(*before)!=proxyEndpoint(*after)))
        CredDeleteW(proxyCredential(*before).c_str(),CRED_TYPE_GENERIC,0);
    return {};
} catch (const winrt::hresult_error &) {
    return L"无法保存远程主机。";
}
static bool storeCredential(std::wstring &target, const void *data, size_t size) {
    CREDENTIALW record{};
    record.Type=CRED_TYPE_GENERIC;
    record.TargetName=target.data();
    record.CredentialBlobSize=DWORD(size);
    record.CredentialBlob=static_cast<LPBYTE>(const_cast<void *>(data));
    record.Persist=CRED_PERSIST_LOCAL_MACHINE;
    return CredWriteW(&record,0)!=FALSE;
}
std::wstring saveHostForm(const RemoteHost *original, RemoteHost updated, std::wstring_view password,
                          std::wstring_view proxyPassword) {
    std::wstring sshTarget, proxyTarget;
    if (!updated.passwordRef.empty() && !password.empty()) {
        if (password.size()>1022 || password.find_first_of(L"\r\n")!=password.npos ||
            WideCharToMultiByte(CP_UTF8,0,password.data(),int(password.size()),nullptr,0,nullptr,nullptr)>1022)
            return L"密码过长或含有换行符。";
        auto id=newId();
        if (id.empty()) return L"无法创建凭据。";
        updated.passwordRef=L"{"+id+L"}";
        sshTarget=hostCredential(updated);
    }
    if (!proxyPassword.empty()) {
        updated.proxyPasswordRef=newId();
        if (updated.proxyPasswordRef.empty()) return L"无法创建代理凭据。";
        proxyTarget=proxyCredential(updated);
    } else if (!updated.proxyUser.empty()) {
        if (!original || original->proxy!=updated.proxy || original->proxyUser!=updated.proxyUser ||
            original->proxyPasswordRef.empty()) return L"请同时填写代理账号和密码。";
        updated.proxyPasswordRef=original->proxyPasswordRef;
    } else {
        updated.proxyPasswordRef.clear();
    }
    if (!validRemoteHost(updated)) return L"请检查代理账号和密码，HTTP 账号不能包含冒号。";
    if (!proxyTarget.empty()) {
        auto secret=utf8(std::wstring(proxyPassword));
        if (secret.empty() || secret.find('\0')!=secret.npos || secret.size()>(updated.proxy.starts_with(L"socks5://")?255:1022))
            return L"代理密码无效。SOCKS5 最长 255 字节，HTTP 和 HTTPS 最长 1022 字节。";
        auto data=utf8(updated.proxyUser)+'\0'+secret;
        const bool saved=storeCredential(proxyTarget,data.data(),data.size());
        SecureZeroMemory(data.data(),data.size());
        SecureZeroMemory(secret.data(),secret.size());
        if (!saved) return L"无法将代理密码保存到 Windows 凭据管理器。";
    }
    if (!sshTarget.empty() && !storeCredential(sshTarget,password.data(),password.size()*sizeof(wchar_t))) {
        if (!proxyTarget.empty()) CredDeleteW(proxyTarget.c_str(),CRED_TYPE_GENERIC,0);
        return L"无法将密码保存到当前用户的 Windows 凭据管理器。";
    }
    auto problem=updateRemoteHost(original,&updated);
    if (!problem.empty()) {
        if (!sshTarget.empty()) CredDeleteW(sshTarget.c_str(),CRED_TYPE_GENERIC,0);
        if (!proxyTarget.empty()) CredDeleteW(proxyTarget.c_str(),CRED_TYPE_GENERIC,0);
    }
    return problem;
}
namespace {
std::wstring quotedArgument(const std::wstring &arg) {
    std::wstring result = L"\"";
    size_t slashes = 0;
    for (auto c : arg) {
        if (c == L'\\') {
            ++slashes;
            continue;
        }
        result.append(c == L'"' ? 2 * slashes + 1 : slashes, L'\\');
        result += c;
        slashes = 0;
    }
    result.append(2 * slashes, L'\\');
    return result + L'"';
}
} // namespace

bool validProxy(const std::wstring &proxy) {
    if (proxy.empty()) return true;
    if (!singleLine(proxy) || proxy.find(L'#')!=proxy.npos) return false;
    auto option = xst_ssh_proxy_option(utf8(proxy).c_str());
    if (!option) return false;
    xst_sftp_free_string(option);
    return true;
}
bool validRemoteHost(const RemoteHost &h) {
    if (!h.id.empty() && !credentialId(L"{"+h.id+L"}")) return false;
    if (!h.proxyUser.empty() || !h.proxyPasswordRef.empty()) {
        if (h.proxy.empty() || h.proxyUser.empty() || !singleLine(h.proxyUser) || utf8(h.proxyUser).size()>255 ||
            (!h.proxy.starts_with(L"socks5://") && h.proxyUser.find(L':')!=h.proxyUser.npos) ||
            !credentialId(L"{"+h.proxyPasswordRef+L"}")) return false;
    }
    return singleLine(h.group) && validProxy(h.proxy) &&
           !h.name.empty() && h.name.size() <= 128 && singleLine(h.name) && !h.host.empty() &&
           h.host.size() <= 253 && h.host.front() != L'-' && token(h.host, L"-._:%") &&
           h.user.size() <= 128 && token(h.user, L"-._+") && (h.user.empty() || h.user.front() != L'-') &&
           singleLine(h.identity) && (h.passwordRef.empty() ||
               (h.identity.empty() && (h.passwordRef == L"prompt" || credentialId(h.passwordRef))));
}
std::vector<HostGroup> groupedHosts(const std::vector<RemoteHost> &hosts) {
    std::map<std::wstring,size_t> positions;
    std::vector<HostGroup> groups;
    for (size_t i=0;i<hosts.size();++i) {
        const auto &name=hosts[i].group;
        auto [it,added]=positions.emplace(name,groups.size());
        if (added) groups.push_back({name,{}});
        groups[it->second].indices.push_back(i);
    }
    return groups;
}
static bool importLegacyHosts(const fs::path &path, const json::JsonArray &entries) {
    std::ifstream in(path, std::ios::binary);
    if (!in) return false;
    for (std::string line; std::getline(in, line);) {
        if (line.size() > INT_MAX || !MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, line.data(), int(line.size()), nullptr, 0))
            return false;
        std::istringstream row(line);
        std::string n, h, u, k, ref, group, proxy, proxyUser, proxyRef;
        unsigned p;
        bool valid = (row >> std::quoted(n) >> std::quoted(h) >> std::quoted(u) >> p >> std::quoted(k)) && p <= 65535;
        // Older records end after the key or credential reference.
        if (valid && !(row >> std::ws).eof()) valid = bool(row >> std::quoted(ref));
        if (valid && !(row >> std::ws).eof())
            valid = bool(row >> std::quoted(group) >> std::quoted(proxy));
        if (valid && !(row >> std::ws).eof())
            valid = (row >> std::quoted(proxyUser) >> std::quoted(proxyRef)) && (row >> std::ws).eof();
        if (valid) {
            RemoteHost item{wide(n.data(), int(n.size())), wide(h.data(), int(h.size())),
                            wide(u.data(), int(u.size())), wide(k.data(), int(k.size())),
                            static_cast<uint16_t>(p),wide(ref.data(),int(ref.size())),
                            wide(group.data(),int(group.size())),wide(proxy.data(),int(proxy.size())),
                            wide(proxyUser.data(),int(proxyUser.size())),wide(proxyRef.data(),int(proxyRef.size())),newId()};
            if (item.id.empty() || !validRemoteHost(item)) return false;
            entries.Append(hostJson(item));
        } else return false;
    }
    return in.eof() && !in.bad();
}

static std::vector<RemoteHost> readHosts(std::wstring &error, json::JsonObject &document) try {
    error.clear();
    const auto path = hostPath();
    bool missing;
    document = json_file::read(path,missing);
    if (missing) {
        document = json::JsonObject();
        document.SetNamedValue(L"version",json::JsonValue::CreateNumberValue(1));
        json::JsonArray entries;
        document.SetNamedValue(L"hosts",entries);
        const auto legacy = path.parent_path() / L"ssh-hosts.txt";
        std::error_code ec;
        if (!fs::exists(legacy,ec) && !ec) return {};
        if (ec || !importLegacyHosts(legacy,entries)) {
            error = L"无法导入远程主机，请检查 ssh-hosts.txt。";
            return {};
        }
        // A concurrent first launch may have won. Never replace its generated IDs.
        if (!json_file::write(path,document,false)) document = json_file::read(path,missing);
    }
    if (!document) {
        error = L"无法读取或创建 ssh-hosts.json，请检查文件格式和权限。";
        return {};
    }
    if (document.GetNamedNumber(L"version") != 1) {
        error = L"不支持此版本的 ssh-hosts.json。";
        return {};
    }
    std::vector<RemoteHost> result;
    auto less = [](const auto &a,const auto &b) { return _wcsicmp(a.c_str(),b.c_str()) < 0; };
    std::set<std::wstring,decltype(less)> ids;
    for (auto entry : document.GetNamedArray(L"hosts")) {
        auto host = hostFromJson(entry.GetObject());
        if (!host || host->id.empty() || !ids.insert(host->id).second) {
            error = L"主机配置无效或标识重复，请检查 ssh-hosts.json。";
            return {};
        }
        result.push_back(std::move(*host));
    }
    return result;
} catch (const winrt::hresult_error &) {
    error = L"远程主机配置格式错误，请检查 ssh-hosts.json。";
    return {};
}
std::vector<RemoteHost> remoteHosts(std::wstring &error) {
    json::JsonObject document{nullptr};
    return readHosts(error,document);
}
std::optional<std::wstring> choosePrivateKey(HWND owner) {
    if (auto file = choose(owner, false, L"选择私钥文件")) return file->wstring();
    return std::nullopt;
}
std::wstring sshProgram(bool sftp) {
    wchar_t dir[MAX_PATH];
    UINT size = GetSystemDirectoryW(dir, MAX_PATH);
    if (!size || size >= MAX_PATH)
        return {};
    return (fs::path(dir) / L"OpenSSH" / (sftp ? L"sftp.exe" : L"ssh.exe")).wstring();
}
std::wstring sshCommand(const RemoteHost &h, bool sftp) {
    std::vector<std::wstring> args{sshProgram(sftp)};
    if (!h.proxy.empty()) {
        auto option = xst_ssh_proxy_option(utf8(proxyEndpoint(h)).c_str());
        if (!option) return {};
        args.push_back(wide(option, int(strlen(option))));
        xst_sftp_free_string(option);
        args.push_back(L"-oControlPath=none");
    }
    if (h.port) {
        args.push_back(sftp ? L"-P" : L"-p");
        args.push_back(std::to_wstring(h.port));
    }
    if (!h.passwordRef.empty()) {
        args.push_back(L"-oPreferredAuthentications=password");
        if (h.passwordRef!=L"prompt") args.push_back(L"-oNumberOfPasswordPrompts=1");
    }
    if (!h.identity.empty()) {
        args.push_back(L"-i");
        args.push_back(h.identity);
    }
    args.push_back(L"--");
    auto host = sftp && h.host.find(L':') != h.host.npos ? L"[" + h.host + L"]" : h.host;
    args.push_back(h.user.empty() ? host : h.user + L"@" + host);
    std::wstring line;
    for (const auto &arg : args) {
        if (!line.empty())
            line += L' ';
        line += quotedArgument(arg);
    }
    return line;
}

namespace {
constexpr UINT FileProgressReady = WM_APP + 75;
struct TransferProgress {
    std::wstring path;
    uint64_t done, total;
};
constexpr UINT FileResultReady = WM_APP + 74;
constexpr wchar_t FileWindowProperty[] = L"xst.remote.files";
using Entry = FileListEntry;
enum class Operation { List, Upload, Download, Export, Rename, Remove, MakeDirectory };
struct Request {
    Operation op = Operation::List;
    std::string directory = ".", source, destination;
    std::vector<std::wstring> droppedPaths{};
};
struct Result {
    std::vector<Entry> entries;
    std::string directory;
    std::wstring status;
    bool refreshNeeded = false;
    bool transferred = false;
};
std::string takeString(char *value) {
    std::unique_ptr<char, decltype(&xst_sftp_free_string)> owned(value, xst_sftp_free_string);
    return value ? std::string(value) : std::string{};
}
void collect(void *ctx, const char *name, uint8_t kind, uint64_t size) {
    std::string path(name);
    if (!path.empty() && path != "." && path != ".." && path.find('/') == path.npos)
        static_cast<std::vector<Entry> *>(ctx)->push_back({std::move(path), kind, size});
}
std::wstring display(const std::string &s) { return wide(s.data(), static_cast<int>(s.size())); }
std::string join(const std::string &base, const std::string &name) {
    return base.ends_with('/') ? base + name : base + "/" + name;
}
// The worker owns the client. The UI can cancel even while the SSH handshake is pending.
class FileWorker : public std::enable_shared_from_this<FileWorker> {
    std::unique_ptr<XSftpCancel, decltype(&xst_sftp_cancel_free)> cancel{xst_sftp_cancel_new(),
                                                                         xst_sftp_cancel_free};
    std::mutex mutex;
    std::condition_variable changed;
    HWND window;
    RemoteHost host;
    std::optional<Request> pending;
    std::optional<Result> finished;
    std::optional<TransferProgress> latest;
    ULONGLONG lastReport = 0;

    static void report(void *ctx, const uint8_t *path, size_t length, uint64_t done, uint64_t total) {
        auto &self = *static_cast<FileWorker *>(ctx);
        auto now = GetTickCount64();
        if (done && now - self.lastReport < 64) return;
        self.lastReport = now;
        std::lock_guard lock(self.mutex);
        if (!self.window) return;
        bool notify = !self.latest;
        self.latest = TransferProgress{wide(reinterpret_cast<const char *>(path),static_cast<int>(length)),done,total};
        if (notify) PostMessageW(self.window,FileProgressReady,0,0);
    }

    Result execute(XSftp *&client, const Request &request) {
        Result result;
        if (!cancel) {
            result.status = L"无法创建 SFTP 会话。";
            return result;
        }
        if (!client) {
            auto dest = utf8(host.user.empty() ? host.host : host.user + L"@" + host.host);
            auto identity = utf8(host.identity);
            char *error = nullptr;
            client = xst_sftp_open_proxy(dest.c_str(), host.port,
                                               identity.empty() ? nullptr : identity.c_str(), nullptr,utf8(host.passwordRef).c_str(),
                                               utf8(proxyEndpoint(host)).c_str(), cancel.get(), &error);
            auto details = takeString(error);
            if (!client) {
                result.status =
                    L"连接失败。请在 SSH 标签确认主机密钥和登录方式，或打开“交互式 SFTP”查看认证过程。\r\n" +
                    display(details);
                return result;
            }
        }
        char *error = nullptr;
        lastReport = 0;
        xst_sftp_set_progress(client,report,this);
        auto src = request.source.c_str(), dst = request.destination.c_str();
        switch (request.op) {
        case Operation::List:
            break;
        case Operation::MakeDirectory:
            error=xst_sftp_mkdir(client,dst);
            break;
        case Operation::Upload:
            if (request.droppedPaths.empty()) error = xst_sftp_upload(client, src, dst);
            else for (const auto &local : request.droppedPaths) {
                auto name = utf8(fs::path(local).filename().wstring());
                error = xst_sftp_upload(client, utf8(local).c_str(), join(request.destination,name).c_str());
                if (error) break;
            }
            break;
        case Operation::Export:
        case Operation::Download:
            error = xst_sftp_download(client, src, dst);
            break;
        case Operation::Rename:
            error = xst_sftp_rename(client, src, dst);
            break;
        case Operation::Remove:
            error = xst_sftp_remove(client, src);
            break;
        }
        if (error) {
            result.status = L"操作失败：" + display(takeString(error));
            result.refreshNeeded = request.op!=Operation::Rename && request.op!=Operation::MakeDirectory && request.op!=Operation::Export;
            return result;
        }
        result.transferred = true;
        if (request.op == Operation::Export) {
            result.status = L"已准备好拖出项目。";
            return result;
        }
        char *resolved = nullptr;
        error = xst_sftp_realpath(client, request.directory.c_str(), &resolved);
        auto dir = takeString(resolved);
        if (!error)
            error = xst_sftp_list(client, dir.c_str(), &result.entries, collect);
        if (error) {
            result.status =
                (request.op == Operation::List ? L"无法读取目录：" : L"操作已完成，刷新目录失败：") +
                display(takeString(error));
            result.refreshNeeded = request.op != Operation::List;
            return result;
        }
        std::sort(result.entries.begin(), result.entries.end(), [](const Entry &a, const Entry &b) {
            if ((a.kind == 2) != (b.kind == 2))
                return a.kind == 2;
            return a.name < b.name;
        });
        result.directory = std::move(dir);
        result.status = (request.op == Operation::List ? L"" : L"操作已完成，") +
                        std::to_wstring(result.entries.size()) + L" 项";
        return result;
    }
    void run() {
        XSftp *client = nullptr;
        for (;;) {
            Request next;
            {
                std::unique_lock lock(mutex);
                changed.wait(lock, [&] { return !window || pending.has_value(); });
                if (!window)
                    break;
                next = std::move(*pending);
                pending.reset();
            }
            auto result = execute(client, next);
            if (client && result.directory.empty() && !result.transferred) {
                xst_sftp_close(client);
                client = nullptr;
            }
            std::lock_guard lock(mutex);
            if (!window)
                break;
            finished = std::move(result);
            PostMessageW(window, FileResultReady, 0, 0);
        }
        if (client)
            xst_sftp_close(client);
    }

  public:
    FileWorker(HWND w, const RemoteHost &h) : window(w), host(h) {}
    void start() {
        std::thread([self = shared_from_this()] { self->run(); }).detach();
    }
    void submit(Request r) {
        std::lock_guard lock(mutex);
        pending = std::move(r);
        changed.notify_one();
    }
    std::optional<TransferProgress> progress() {
        std::lock_guard lock(mutex);
        return std::exchange(latest,std::nullopt);
    }
    std::optional<Result> result() {
        std::lock_guard lock(mutex);
        return std::exchange(finished, std::nullopt);
    }
    void detach() {
        {
            std::lock_guard lock(mutex);
            window = nullptr;
            pending.reset();
            changed.notify_one();
        }
        if (cancel)
            xst_sftp_cancel(cancel.get());
    }
};

bool localName(const std::wstring &n) {
    if (n.empty() || n.back() == L'.' || n.back() == L' ' || n.find_first_of(L"<>:\"/\\|?*") != n.npos ||
        std::any_of(n.begin(), n.end(), [](wchar_t c) { return c < 32; }))
        return false;
    auto stem = n.substr(0, n.find(L'.'));
    while (!stem.empty() && stem.back() == L' ')
        stem.pop_back();
    std::transform(stem.begin(), stem.end(), stem.begin(), [](wchar_t c) { return wchar_t(towupper(c)); });
    if (stem == L"CON" || stem == L"PRN" || stem == L"AUX" || stem == L"NUL" || stem == L"CONIN$" ||
        stem == L"CONOUT$")
        return false;
    return !(stem.size() == 4 && (stem.starts_with(L"COM") || stem.starts_with(L"LPT")) &&
             wcschr(L"0123456789¹²³", stem.back()));
}
struct FilesView {
    HWND window{};
    std::unique_ptr<RemoteFileSurface> surface;
    RemoteHost host;
    std::function<void()> interactive;
    std::shared_ptr<FileWorker> worker;
    std::vector<Entry> entries;
    std::string directory;
    bool busy = false;

    bool uploading = false;
    RemoteFileSurface::ExportReady exportReady;
    const Entry *selection() const {
        int i = surface->selection();
        return i >= 0 && size_t(i) < entries.size() ? &entries[i] : nullptr;
    }
    void controls() {
        auto item = selection();
        bool ready = !busy && !directory.empty();
        surface->setActions(busy,ready,directory=="/",item?item->kind:0);
    }
    void submit(Request request, const wchar_t *status) {
        if (busy)
            return;
        busy = true;
        controls();
        uploading = request.op == Operation::Upload;
        if (uploading || request.op == Operation::Download || request.op == Operation::Export) {
            auto path = request.droppedPaths.empty() ? display(request.source) : request.droppedPaths.front();
            surface->setProgress(path,uploading,0,UINT64_MAX);
        } else surface->setStatus(status);
        worker->submit(std::move(request));
    }
    void displayResult() {
        auto result = worker->result();
        if (!result)
            return;
        if (!result->directory.empty() || result->refreshNeeded) {
            entries = std::move(result->entries);
            if (!result->directory.empty()) directory=std::move(result->directory);
            surface->setEntries(entries,display(directory));
        }
        if (result->directory.empty()) surface->restorePath();
        busy = false;
        controls();
        surface->setStatus(result->status.c_str());
        if (auto ready = std::exchange(exportReady, {})) ready(result->transferred);
    }
    void openSelection() {
        if (auto item = selection(); item && !busy && (item->kind == 2 || item->kind == 3))
            submit({Operation::List, join(directory, item->name), {}, {}}, L"正在读取目录…");
    }
    void command(int id) {
        if (id == IDCANCEL) {
            PostMessageW(window,WM_CLOSE,0,0);
            return;
        }
        if (id == IDC_FILES_TERMINAL) {
            interactive();
            return;
        }
        if (busy)
            return;
        if (id == IDOK) {
            openSelection();
            return;
        }
        if (id==IDC_FILES_PATH) {
            auto typed=surface->typedPath();
            if (typed.empty() || !singleLine(typed)) {surface->restorePath();return;}
            auto target=utf8(typed);
            if (target.front()!='/' && !directory.empty()) target=join(directory,target);
            submit({Operation::List,target,{},{}},L"正在读取目录…");
            return;
        }
        if (id == IDC_FILES_REFRESH || id == IDC_FILES_UP) {
            auto path = directory.empty() ? "." : directory;
            if (id == IDC_FILES_UP)
                path = join(path, "..");
            submit({Operation::List, path, {}, {}}, L"正在读取目录…");
            return;
        }
        if (directory.empty())
            return;
        if (id==IDC_FILES_MKDIR) {
            surface->promptName({}, [this, parent = directory](std::wstring name) {
                submit({Operation::MakeDirectory,parent,{},join(parent,utf8(name))},L"正在创建目录…");
            });
            return;
        }
        if (id == IDC_FILES_UPLOAD || id == IDC_FILES_FOLDER) {
            bool folder = id == IDC_FILES_FOLDER;
            if (auto file = choose(window, folder, folder ? L"上传本机目录" : L"上传本机文件")) {
                auto name = utf8(file->filename().wstring());
                if (name.empty()) {
                    surface->setStatus(L"请选择具体的文件或子目录。");
                    return;
                }
                submit({Operation::Upload, directory, utf8(file->wstring()), join(directory, name)},
                       L"正在上传…");
            }
            return;
        }
        auto item = selection();
        if (!item)
            return;
        auto remote = join(directory, item->name);
        auto name = display(item->name);
        if (id == IDC_FILES_DOWNLOAD) {
            if (item->kind != 1 && item->kind != 2)
                return;
            if (!localName(name)) {
                surface->setStatus(L"此名称不能用作 Windows 文件名，请先重命名。");
                return;
            }
            if (auto folder = choose(window, true, L"下载到本机目录"))
                submit({Operation::Download, directory, remote, utf8((*folder / name).wstring())},
                       L"正在下载…");
        } else if (id == IDC_FILES_RENAME) {
            surface->promptName(name, [this, parent = directory, remote, name](std::wstring changed) {
                if (changed != name)
                    submit({Operation::Rename,parent,remote,join(parent,utf8(changed))},L"正在重命名…");
            });
        } else if (id == IDC_FILES_DELETE) {
            auto question =
                L"删除远程项目“" + name + L"”？" + (item->kind == 2 ? L"目录中的全部内容也会删除。" : L"");
            surface->confirmDelete(question,[this,parent=directory,remote] {
                submit({Operation::Remove,parent,remote,{}},L"正在删除…");
            });
        }
    }
};
LRESULT CALLBACK filesProc(HWND w,UINT m,WPARAM wp,LPARAM lp,UINT_PTR,DWORD_PTR data) {
    auto view=reinterpret_cast<FilesView*>(data);
    switch(m) {
    case FileProgressReady:
        if (auto p = view->worker->progress(); p && view->busy)
            view->surface->setProgress(p->path,view->uploading,p->done,p->total);
        return 0;
    case FileResultReady: view->displayResult(); return 0;
    case RemoteThemeChanged: view->surface->applyTheme(); return 0;
    case WM_COMMAND:
        if (!lp) {
            if (LOWORD(wp)==IDC_FILES_LIST) view->controls();
            else view->command(LOWORD(wp));
            return 0;
        }
        break;
    case WM_NCDESTROY:
        RemoveWindowSubclass(w,filesProc,1);
        RemovePropW(w,FileWindowProperty);
        view->worker->detach();
        if (auto ready = std::exchange(view->exportReady, {})) ready(false);
        {
            auto result=DefSubclassProc(w,m,wp,lp);
            delete view;
            return result;
        }
    }
    return DefSubclassProc(w,m,wp,lp);
}
} // namespace
bool showRemoteFiles(HWND owner,const RemoteHost &host,std::function<void()> interactive,RemoteFileFactory factory) {
    try {
        auto view=std::make_unique<FilesView>();
        view->host=host;
        view->interactive=std::move(interactive);
        view->surface=factory(owner,host);
        auto w=view->window=view->surface->handle();
        view->worker=std::make_shared<FileWorker>(w,host);
        view->worker->start();
        if (!SetWindowSubclass(w,filesProc,1,reinterpret_cast<DWORD_PTR>(view.get()))) {
            view->worker->detach();
            throw std::runtime_error("SFTP window registration");
        }
        SetPropW(w,FileWindowProperty,reinterpret_cast<HANDLE>(1));
        auto live=view.release();
        live->surface->uploadDrop = [live](const std::wstring &directory, const std::vector<std::wstring> &paths) {
            if (live->busy || paths.empty() || directory.empty()) return;
            for (const auto &path : paths) {
                if (fs::path(path).filename().empty()) { live->surface->setStatus(L"请选择有名称的文件或目录。"); return; }
            }
            live->submit({Operation::Upload,live->directory,{},utf8(directory),paths},L"正在上传…");
        };
        live->surface->moveDrop = [live](const std::string &source,const std::string &target) {
            if (live->busy || target.empty() || target==live->directory || target==source ||
                target.starts_with(source+"/")) return;
            auto name=source.substr(source.find_last_of('/')+1);
            if (join(live->directory,name)!=source) return;
            live->submit({Operation::Rename,live->directory,source,join(target,name)},
                         (L"正在移动 · "+display(name)).c_str());
        };
        live->surface->downloadDrop = [live](const std::string &remote,const std::wstring &local,RemoteFileSurface::ExportReady ready) {
            auto name = remote.substr(remote.find_last_of('/') + 1);
            if (live->busy || !localName(display(name))) { ready(false); return; }
            live->exportReady = std::move(ready);
            live->submit({Operation::Export,live->directory,remote,utf8(local)},L"正在准备拖出的项目…");
        };
        live->submit({},L"正在连接 SFTP…");
        live->surface->show();
        return true;
    } catch (...) { return false; }
}
