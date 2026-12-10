#define NOMINMAX
#include "remote.hpp"
#include "remote_ids.h"
#include "settings.hpp"
#include <shobjidl.h>
#include <wrl/client.h>
#include <commctrl.h>
#include <condition_variable>
#include <iomanip>
#include <mutex>
#include <memory>
#include <utility>
#include <thread>
#include "xst_core.h"

using Microsoft::WRL::ComPtr;
namespace fs = std::filesystem;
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
std::wstring field(HWND w, int id) {
    auto edit = GetDlgItem(w, id);
    std::wstring s(GetWindowTextLengthW(edit) + 1, L'\0');
    s.resize(GetWindowTextW(edit, s.data(), static_cast<int>(s.size())));
    return s;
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
fs::path hostPath() { return settingsPath().parent_path() / L"ssh-hosts.txt"; }
} // namespace

std::wstring updateRemoteHost(const RemoteHost *before, const RemoteHost *after) {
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
    auto hosts = remoteHosts(error);
    if (!error.empty())
        return error;
    if (before) {
        auto old = std::find(hosts.begin(), hosts.end(), *before);
        if (old == hosts.end())
            return L"这条主机配置已更改，请重新打开列表。";
        hosts.erase(old);
    }
    if (after) {
        if (std::any_of(hosts.begin(), hosts.end(),
                        [&](const auto &h) { return !_wcsicmp(h.name.c_str(), after->name.c_str()); }))
            return L"名称已存在，请使用其他名称。";
        hosts.push_back(*after);
    }
    std::ostringstream out;
    for (const auto &h : hosts)
        out << std::quoted(utf8(h.name)) << ' ' << std::quoted(utf8(h.host)) << ' '
            << std::quoted(utf8(h.user)) << ' ' << h.port << ' ' << std::quoted(utf8(h.identity)) << '\n';
    return writeAtomic(path, out.str()) ? L"" : L"无法保存远程主机。";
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
INT_PTR CALLBACK hostProc(HWND w, UINT m, WPARAM wp, LPARAM lp) {
    auto old = reinterpret_cast<const RemoteHost *>(GetWindowLongPtrW(w, DWLP_USER));
    if (m == WM_INITDIALOG) {
        old = reinterpret_cast<const RemoteHost *>(lp);
        SetWindowLongPtrW(w, DWLP_USER, lp);
        if (old) {
            SetDlgItemTextW(w, IDC_HOST_NAME, old->name.c_str());
            SetDlgItemTextW(w, IDC_HOST_ADDRESS, old->host.c_str());
            SetDlgItemTextW(w, IDC_HOST_USER, old->user.c_str());
            if (old->port)
                SetDlgItemInt(w, IDC_HOST_PORT, old->port, FALSE);
            SetDlgItemTextW(w, IDC_HOST_IDENTITY, old->identity.c_str());
        }
        return TRUE;
    }
    if (m != WM_COMMAND)
        return FALSE;
    switch (LOWORD(wp)) {
    case IDC_HOST_BROWSE:
        if (auto key = choose(w, false, L"选择私钥文件"))
            SetDlgItemTextW(w, IDC_HOST_IDENTITY, key->c_str());
        return TRUE;
    case IDOK: {
        auto port = field(w, IDC_HOST_PORT);
        BOOL validPort = FALSE;
        UINT n = GetDlgItemInt(w, IDC_HOST_PORT, &validPort, FALSE);
        if (!port.empty() &&
            (!validPort || n == 0 || n > 65535 || port.find_first_not_of(L"0123456789") != port.npos)) {
            MessageBoxW(w, L"端口应留空或填写 1 到 65535 的整数。", L"远程主机", MB_ICONWARNING);
            return TRUE;
        }
        RemoteHost host{field(w, IDC_HOST_NAME), field(w, IDC_HOST_ADDRESS), field(w, IDC_HOST_USER),
                        field(w, IDC_HOST_IDENTITY), static_cast<uint16_t>(n)};
        if (host.host.size() > 2 && host.host.front() == L'[' && host.host.back() == L']')
            host.host = host.host.substr(1, host.host.size() - 2);
        auto error = validRemoteHost(host) ? updateRemoteHost(old, &host)
                                           : L"请填写名称、有效的主机名或 IP 地址，用户名单独填写。";
        if (!error.empty())
            MessageBoxW(w, error.c_str(), L"远程主机", MB_ICONWARNING);
        else
            EndDialog(w, IDOK);
        return TRUE;
    }
    case IDCANCEL:
        EndDialog(w, IDCANCEL);
        return TRUE;
    }
    return FALSE;
}
} // namespace

bool validRemoteHost(const RemoteHost &h) {
    return !h.name.empty() && h.name.size() <= 128 && singleLine(h.name) && !h.host.empty() &&
           h.host.size() <= 253 && h.host.front() != L'-' && token(h.host, L"-._:%") &&
           h.user.size() <= 128 && token(h.user, L"-._+") && (h.user.empty() || h.user.front() != L'-') &&
           singleLine(h.identity);
}
std::vector<RemoteHost> remoteHosts(std::wstring &error) {
    error.clear();
    std::vector<RemoteHost> result;
    auto path = hostPath();
    std::ifstream in(path, std::ios::binary);
    if (!in) {
        std::error_code ec;
        if (fs::exists(path, ec) || ec)
            error = L"无法读取已保存的远程主机。";
        return {};
    }
    for (std::string line; std::getline(in, line);) {
        std::istringstream row(line);
        std::string n, h, u, k;
        unsigned p;
        if (row >> std::quoted(n) >> std::quoted(h) >> std::quoted(u) >> p >> std::quoted(k) &&
            (row >> std::ws).eof() && p <= 65535) {
            RemoteHost item{wide(n.data(), int(n.size())), wide(h.data(), int(h.size())),
                            wide(u.data(), int(u.size())), wide(k.data(), int(k.size())),
                            static_cast<uint16_t>(p)};
            if (validRemoteHost(item)) {
                result.push_back(std::move(item));
                continue;
            }
        }
        error = L"远程主机配置格式错误，请检查 ssh-hosts.txt。";
        return {};
    }
    if (in.bad())
        error = L"读取远程主机时出现错误。";
    return result;
}
bool editRemoteHost(HWND w, const RemoteHost *old) {
    return DialogBoxParamW(GetModuleHandleW(nullptr), MAKEINTRESOURCEW(IDD_REMOTE_HOST), w, hostProc,
                           reinterpret_cast<LPARAM>(old)) == IDOK;
}
bool deleteRemoteHost(HWND w, const RemoteHost &h) {
    if (MessageBoxW(w, (L"从主机列表移除“" + h.name + L"”？").c_str(), L"删除主机配置",
                    MB_YESNO | MB_DEFBUTTON2 | MB_ICONQUESTION) != IDYES)
        return false;
    auto error = updateRemoteHost(&h, nullptr);
    if (!error.empty())
        MessageBoxW(w, error.c_str(), L"远程主机", MB_ICONERROR);
    return error.empty();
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
    if (h.port) {
        args.push_back(sftp ? L"-P" : L"-p");
        args.push_back(std::to_wstring(h.port));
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
constexpr UINT FileResultReady = WM_APP + 74;
constexpr wchar_t FileWindowProperty[] = L"xst.remote.files";
struct Entry {
    std::string name;
    uint8_t kind;
    uint64_t size;
};
enum class Operation { List, Upload, Download, Rename, Remove };
struct Request {
    Operation op = Operation::List;
    std::string directory = ".", source, destination;
};
struct Result {
    std::vector<Entry> entries;
    std::string directory;
    std::wstring status;
    bool refreshNeeded = false;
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
            client = xst_sftp_open_cancellable(dest.c_str(), host.port,
                                               identity.empty() ? nullptr : identity.c_str(), nullptr,
                                               cancel.get(), &error);
            auto details = takeString(error);
            if (!client) {
                result.status =
                    L"连接失败。请在 SSH 标签确认主机密钥和登录方式，或打开“交互式 SFTP”查看认证过程。\r\n" +
                    display(details);
                return result;
            }
        }
        char *error = nullptr;
        auto src = request.source.c_str(), dst = request.destination.c_str();
        switch (request.op) {
        case Operation::List:
            break;
        case Operation::Upload:
            error = xst_sftp_upload(client, src, dst);
            break;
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
            result.refreshNeeded = true;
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
            if (client && result.directory.empty()) {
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

INT_PTR CALLBACK renameProc(HWND w, UINT m, WPARAM wp, LPARAM lp) {
    if (m == WM_INITDIALOG) {
        SetWindowLongPtrW(w, DWLP_USER, lp);
        SetDlgItemTextW(w, IDC_NEW_NAME, reinterpret_cast<std::wstring *>(lp)->c_str());
        return TRUE;
    }
    if (m != WM_COMMAND)
        return FALSE;
    if (LOWORD(wp) == IDCANCEL) {
        EndDialog(w, IDCANCEL);
        return TRUE;
    }
    if (LOWORD(wp) != IDOK)
        return FALSE;
    auto name = field(w, IDC_NEW_NAME);
    if (name.empty() || name == L"." || name == L".." || name.find(L'/') != name.npos || !singleLine(name)) {
        MessageBoxW(w, L"请输入一个有效的远程文件名。", L"远程文件", MB_ICONWARNING);
        return TRUE;
    }
    *reinterpret_cast<std::wstring *>(GetWindowLongPtrW(w, DWLP_USER)) = std::move(name);
    EndDialog(w, IDOK);
    return TRUE;
}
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
    HWND window{}, list{};
    RemoteHost host;
    std::function<void()> interactive;
    std::shared_ptr<FileWorker> worker;
    std::vector<Entry> entries;
    std::string directory;
    bool busy = false;

    const Entry *selection() const {
        int i = ListView_GetNextItem(list, -1, LVNI_SELECTED);
        return i >= 0 && size_t(i) < entries.size() ? &entries[i] : nullptr;
    }
    void controls() {
        auto item = selection();
        bool ready = !busy && !directory.empty();
        EnableWindow(GetDlgItem(window, IDC_FILES_UP), ready && directory != "/");
        EnableWindow(GetDlgItem(window, IDC_FILES_REFRESH), !busy);
        EnableWindow(GetDlgItem(window, IDC_FILES_UPLOAD), ready);
        EnableWindow(GetDlgItem(window, IDC_FILES_FOLDER), ready);
        EnableWindow(GetDlgItem(window, IDC_FILES_DOWNLOAD),
                     ready && item && (item->kind == 1 || item->kind == 2));
        EnableWindow(GetDlgItem(window, IDC_FILES_RENAME), ready && item);
        EnableWindow(GetDlgItem(window, IDC_FILES_DELETE), ready && item);
    }
    void submit(Request request, const wchar_t *status) {
        if (busy)
            return;
        busy = true;
        controls();
        SetDlgItemTextW(window, IDC_FILES_STATUS, status);
        worker->submit(std::move(request));
    }
    void displayResult() {
        auto result = worker->result();
        if (!result)
            return;
        if (!result->directory.empty() || result->refreshNeeded) {
            entries = std::move(result->entries);
            ListView_DeleteAllItems(list);
            if (!result->directory.empty()) {
                directory = std::move(result->directory);
                SetDlgItemTextW(window, IDC_FILES_PATH, display(directory).c_str());
                for (size_t i = 0; i < entries.size(); ++i) {
                    auto &e = entries[i];
                    auto name = display(e.name);
                    LVITEMW row{};
                    row.mask = LVIF_TEXT;
                    row.iItem = static_cast<int>(i);
                    row.pszText = name.data();
                    int index = ListView_InsertItem(list, &row);
                    auto kind = e.kind == 2   ? L"目录"
                                : e.kind == 1 ? L"文件"
                                : e.kind == 3 ? L"符号链接"
                                              : L"其他";
                    ListView_SetItemText(list, index, 1, const_cast<wchar_t *>(kind));
                    if (e.kind == 1) {
                        auto size = std::to_wstring(e.size);
                        ListView_SetItemText(list, index, 2, size.data());
                    }
                }
            }
        }
        busy = false;
        controls();
        SetDlgItemTextW(window, IDC_FILES_STATUS, result->status.c_str());
    }
    void openSelection() {
        if (auto item = selection(); item && !busy && (item->kind == 2 || item->kind == 3))
            submit({Operation::List, join(directory, item->name), {}, {}}, L"正在读取目录…");
    }
    void command(int id) {
        if (id == IDCANCEL) {
            DestroyWindow(window);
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
        if (id == IDC_FILES_REFRESH || id == IDC_FILES_UP) {
            auto path = directory.empty() ? "." : directory;
            if (id == IDC_FILES_UP)
                path = join(path, "..");
            submit({Operation::List, path, {}, {}}, L"正在读取目录…");
            return;
        }
        if (directory.empty())
            return;
        if (id == IDC_FILES_UPLOAD || id == IDC_FILES_FOLDER) {
            bool folder = id == IDC_FILES_FOLDER;
            if (auto file = choose(window, folder, folder ? L"上传本机目录" : L"上传本机文件")) {
                auto name = utf8(file->filename().wstring());
                if (name.empty()) {
                    SetDlgItemTextW(window, IDC_FILES_STATUS, L"请选择具体的文件或子目录。");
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
                SetDlgItemTextW(window, IDC_FILES_STATUS, L"此名称不能用作 Windows 文件名，请先重命名。");
                return;
            }
            if (auto folder = choose(window, true, L"下载到本机目录"))
                submit({Operation::Download, directory, remote, utf8((*folder / name).wstring())},
                       L"正在下载…");
        } else if (id == IDC_FILES_RENAME) {
            auto changed = name;
            if (DialogBoxParamW(GetModuleHandleW(nullptr), MAKEINTRESOURCEW(IDD_REMOTE_RENAME), window,
                                renameProc, reinterpret_cast<LPARAM>(&changed)) == IDOK &&
                changed != name)
                submit({Operation::Rename, directory, remote, join(directory, utf8(changed))},
                       L"正在重命名…");
        } else if (id == IDC_FILES_DELETE) {
            auto question =
                L"删除远程项目“" + name + L"”？" + (item->kind == 2 ? L"目录中的全部内容也会删除。" : L"");
            if (MessageBoxW(window, question.c_str(), L"删除远程项目",
                            MB_YESNO | MB_DEFBUTTON2 | MB_ICONWARNING) == IDYES)
                submit({Operation::Remove, directory, remote, {}}, L"正在删除…");
        }
    }
    void resize() {
        RECT scale{0, 0, 4, 8}, client{};
        MapDialogRect(window, &scale);
        GetClientRect(window, &client);
        auto x = [&](int d) { return MulDiv(d, scale.right, 4); };
        auto y = [&](int d) { return MulDiv(d, scale.bottom, 8); };
        int bottom = client.bottom - y(78), width = client.right;
        auto move = [&](int id, int left, int top, int w, int h) {
            MoveWindow(GetDlgItem(window, id), left, top, w, h, TRUE);
        };
        move(IDC_FILES_PATH, x(95), y(10), width - x(103), y(14));
        move(IDC_FILES_LIST, x(8), y(29), width - x(16), bottom - y(35));
        const int ids[] = {IDC_FILES_UPLOAD, IDC_FILES_FOLDER, IDC_FILES_DOWNLOAD, IDC_FILES_RENAME,
                           IDC_FILES_DELETE};
        const int left[] = {8, 67, 126, 173, 222}, sizes[] = {55, 55, 43, 45, 40};
        for (int i = 0; i < 5; ++i)
            move(ids[i], x(left[i]), bottom, x(sizes[i]), y(17));
        move(IDC_FILES_TERMINAL, width - x(86), bottom, x(78), y(17));
        move(IDC_FILES_STATUS, x(8), bottom + y(24), width - x(16), y(46));
        ListView_SetColumnWidth(list, 0, std::max<int>(x(110), width - x(156)));
        ListView_SetColumnWidth(list, 1, x(62));
        ListView_SetColumnWidth(list, 2, x(62));
    }
};
INT_PTR CALLBACK filesProc(HWND w, UINT m, WPARAM wp, LPARAM lp) {
    auto view = reinterpret_cast<FilesView *>(GetWindowLongPtrW(w, DWLP_USER));
    if (m == WM_INITDIALOG) {
        auto &initial = *reinterpret_cast<std::unique_ptr<FilesView> *>(lp);
        view = initial.release();
        SetWindowLongPtrW(w, DWLP_USER, reinterpret_cast<LONG_PTR>(view));
        SetPropW(w, FileWindowProperty, reinterpret_cast<HANDLE>(1));
        view->window = w;
        view->list = GetDlgItem(w, IDC_FILES_LIST);
        SetWindowTextW(w, (L"远程文件 · " + view->host.name).c_str());
        ListView_SetExtendedListViewStyle(view->list, LVS_EX_FULLROWSELECT | LVS_EX_DOUBLEBUFFER);
        const wchar_t *cols[] = {L"名称", L"类型", L"字节"};
        for (int i = 0; i < 3; ++i) {
            LVCOLUMNW col{};
            col.mask = LVCF_TEXT;
            col.pszText = const_cast<wchar_t *>(cols[i]);
            ListView_InsertColumn(view->list, i, &col);
        }
        view->resize();
        view->worker = std::make_shared<FileWorker>(w, view->host);
        view->worker->start();
        view->submit({}, L"正在连接 SFTP…");
        return TRUE;
    }
    if (!view)
        return FALSE;
    switch (m) {
    case FileResultReady:
        view->displayResult();
        return TRUE;
    case WM_SIZE:
        if (wp != SIZE_MINIMIZED)
            view->resize();
        return TRUE;
    case WM_GETMINMAXINFO: {
        RECT minSize{0, 0, 370, 200}, outer{}, client{};
        MapDialogRect(w, &minSize);
        GetWindowRect(w, &outer);
        GetClientRect(w, &client);
        auto p = reinterpret_cast<MINMAXINFO *>(lp);
        p->ptMinTrackSize = {minSize.right + outer.right - outer.left - client.right,
                             minSize.bottom + outer.bottom - outer.top - client.bottom};
        return TRUE;
    }
    case WM_COMMAND:
        view->command(LOWORD(wp));
        return TRUE;
    case WM_NOTIFY: {
        auto note = reinterpret_cast<NMHDR *>(lp);
        if (note->idFrom != IDC_FILES_LIST)
            return FALSE;
        if (note->code == LVN_ITEMCHANGED)
            view->controls();
        else if (note->code == NM_DBLCLK)
            view->openSelection();
        else if (note->code == LVN_KEYDOWN) {
            auto key = reinterpret_cast<NMLVKEYDOWN *>(lp)->wVKey;
            if (key == VK_RETURN)
                view->openSelection();
            else if (key == VK_BACK && !view->directory.empty())
                view->command(IDC_FILES_UP);
            else if (key == VK_F2)
                view->command(IDC_FILES_RENAME);
            else if (key == VK_DELETE)
                view->command(IDC_FILES_DELETE);
        }
        return FALSE;
    }
    case WM_CLOSE:
        DestroyWindow(w);
        return TRUE;
    case WM_NCDESTROY:
        RemovePropW(w, FileWindowProperty);
        SetWindowLongPtrW(w, DWLP_USER, 0);
        view->worker->detach();
        delete view;
        return FALSE;
    }
    return FALSE;
}
} // namespace
void showRemoteFiles(HWND owner, const RemoteHost &host, std::function<void()> interactive) {
    auto view = std::make_unique<FilesView>();
    view->host = host;
    view->interactive = std::move(interactive);
    HWND dialog = CreateDialogParamW(GetModuleHandleW(nullptr), MAKEINTRESOURCEW(IDD_REMOTE_FILES), owner,
                                     filesProc, reinterpret_cast<LPARAM>(&view));
    if (dialog)
        ShowWindow(dialog, SW_SHOW);
    else
        MessageBoxW(owner, L"无法创建远程文件窗口。", L"远程文件", MB_ICONERROR);
}
bool remoteFileMessage(MSG &message) {
    auto root = GetAncestor(message.hwnd, GA_ROOT);
    return root && GetPropW(root, FileWindowProperty) && IsDialogMessageW(root, &message);
}
