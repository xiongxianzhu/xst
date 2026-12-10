#define NOMINMAX
#include "remote.hpp"
#include "remote_ids.h"
#include <shellapi.h>
#include <tlhelp32.h>
#include <memory>

namespace {
DWORD parentOf(HANDLE snapshot, DWORD pid) {
    PROCESSENTRY32W entry{};
    entry.dwSize = sizeof entry;
    for (BOOL more = Process32FirstW(snapshot, &entry); more; more = Process32NextW(snapshot, &entry)) {
        if (entry.th32ProcessID == pid)
            return entry.th32ParentProcessID;
    }
    return 0;
}
struct HandleCloser {
    void operator()(HANDLE handle) const { CloseHandle(handle); }
};
using ProcessHandle = std::unique_ptr<void, HandleCloser>;
bool liveImage(HANDLE process, const std::wstring &expected, FILETIME &start) {
    if (!process)
        return false;
    wchar_t binary[32768];
    DWORD length = static_cast<DWORD>(std::size(binary));
    FILETIME ended{}, kernel{}, user{};
    bool matches = WaitForSingleObject(process, 0) == WAIT_TIMEOUT &&
                   GetProcessTimes(process, &start, &ended, &kernel, &user) &&
                   QueryFullProcessImageNameW(process, 0, binary, &length) &&
                   !_wcsicmp(binary, expected.c_str());
    return matches;
}
ProcessHandle openSshParent() {
    HANDLE snapshot = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
    if (snapshot == INVALID_HANDLE_VALUE)
        return {};
    DWORD ssh = parentOf(snapshot, GetCurrentProcessId());
    DWORD owner = parentOf(snapshot, ssh);
    CloseHandle(snapshot);
    // The SFTP backend starts system ssh directly. That ssh spawns this copy of xst as askpass.
    wchar_t self[32768];
    DWORD length = GetModuleFileNameW(nullptr, self, static_cast<DWORD>(std::size(self)));
    FILETIME ownerStart{}, sshStart{}, childStart{}, ended{}, kernel{}, user{};
    constexpr DWORD access = PROCESS_QUERY_LIMITED_INFORMATION | SYNCHRONIZE;
    ProcessHandle parent(OpenProcess(access, FALSE, ssh)), application(OpenProcess(access, FALSE, owner));
    if (!length || length >= std::size(self) || !liveImage(parent.get(), sshProgram(false), sshStart) ||
        !liveImage(application.get(), self, ownerStart) ||
        !GetProcessTimes(GetCurrentProcess(), &childStart, &ended, &kernel, &user) ||
        CompareFileTime(&ownerStart, &sshStart) > 0 || CompareFileTime(&sshStart, &childStart) > 0)
        return {};
    return parent;
}
struct AuthRequest {
    const wchar_t *host, *prompt;
    HANDLE output, parent;
    bool confirm;
};
bool sendAnswer(HANDLE output, const char *data, DWORD size) {
    DWORD written{};
    return WriteFile(output, data, size, &written, nullptr) && written == size;
}
INT_PTR CALLBACK authProc(HWND window, UINT message, WPARAM wp, LPARAM lp) {
    if (message == WM_INITDIALOG) {
        auto request = reinterpret_cast<AuthRequest *>(lp);
        SetWindowLongPtrW(window, DWLP_USER, lp);
        SetDlgItemTextW(window, IDC_AUTH_HOST, request->host);
        SetDlgItemTextW(window, IDC_AUTH_PROMPT, request->prompt);
        SetTimer(window, 1, 250, nullptr);
        if (request->confirm) {
            SetWindowTextW(window, L"xst · SFTP 确认");
            ShowWindow(GetDlgItem(window, IDC_AUTH_LABEL), SW_HIDE);
            ShowWindow(GetDlgItem(window, IDC_AUTH_SECRET), SW_HIDE);
            SetDlgItemTextW(window, IDOK, L"同意");
            SendMessageW(window, DM_SETDEFID, IDCANCEL, 0);
            SetFocus(GetDlgItem(window, IDCANCEL));
        } else {
            SendDlgItemMessageW(window, IDC_AUTH_SECRET, EM_LIMITTEXT, 1022, 0);
            SetFocus(GetDlgItem(window, IDC_AUTH_SECRET));
        }
        return FALSE;
    }
    auto request = reinterpret_cast<AuthRequest *>(GetWindowLongPtrW(window, DWLP_USER));
    if (message == WM_TIMER && request && WaitForSingleObject(request->parent, 0) != WAIT_TIMEOUT)
        message = WM_CLOSE;
    if (message == WM_CLOSE || (message == WM_COMMAND && LOWORD(wp) == IDCANCEL)) {
        SetDlgItemTextW(window, IDC_AUTH_SECRET, L"");
        SendDlgItemMessageW(window, IDC_AUTH_SECRET, EM_EMPTYUNDOBUFFER, 0, 0);
        EndDialog(window, IDCANCEL);
        return TRUE;
    }
    if (message != WM_COMMAND || LOWORD(wp) != IDOK)
        return FALSE;
    if (request->confirm) {
        EndDialog(window, sendAnswer(request->output, "yes\n", 4) ? IDOK : IDCANCEL);
        return TRUE;
    }
    struct Answer {
        wchar_t utf16[1024]{};
        char utf8[1024]{};
        ~Answer() {
            SecureZeroMemory(utf16, sizeof utf16);
            SecureZeroMemory(utf8, sizeof utf8);
        }
    } answer;
    int length =
        GetDlgItemTextW(window, IDC_AUTH_SECRET, answer.utf16, static_cast<int>(std::size(answer.utf16)));
    int bytes = length ? WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, answer.utf16, length, answer.utf8,
                                             1022, nullptr, nullptr)
                       : 0;
    if (length && !bytes) {
        MessageBoxW(window, L"应答超出了 OpenSSH 可接受的 UTF-8 长度。", L"SFTP 身份验证", MB_ICONWARNING);
        return TRUE;
    }
    answer.utf8[bytes] = '\n';
    bool sent = sendAnswer(request->output, answer.utf8, static_cast<DWORD>(bytes + 1));
    SetDlgItemTextW(window, IDC_AUTH_SECRET, L"");
    SendDlgItemMessageW(window, IDC_AUTH_SECRET, EM_EMPTYUNDOBUFFER, 0, 0);
    EndDialog(window, sent ? IDOK : IDCANCEL);
    return TRUE;
}
} // namespace

std::optional<int> sftpAskpassMode() {
    auto host = _wgetenv(L"XST_SFTP_ASKPASS_HOST");
    if (!host)
        return std::nullopt;
    HANDLE output = GetStdHandle(STD_OUTPUT_HANDLE);
    int count{};
    wchar_t **args = CommandLineToArgvW(GetCommandLineW(), &count);
    if (!args)
        return 1;
    struct FreeArgs {
        wchar_t **p;
        ~FreeArgs() { LocalFree(p); }
    } freeArgs{args};
    if (count != 2 || !*args[1] || !*host || wcslen(host) > 512 || wcspbrk(host, L"\r\n\t") || !output ||
        output == INVALID_HANDLE_VALUE || GetFileType(output) != FILE_TYPE_PIPE)
        return 1;

    auto parent = openSshParent();
    if (!parent)
        return 1;
    SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    auto hint = _wgetenv(L"SSH_ASKPASS_PROMPT");
    if (hint && !wcscmp(hint, L"none"))
        return 0;
    AuthRequest request{host, args[1], output, parent.get(), hint && !wcscmp(hint, L"confirm")};
    return DialogBoxParamW(GetModuleHandleW(nullptr), MAKEINTRESOURCEW(IDD_SFTP_AUTH), nullptr, authProc,
                           reinterpret_cast<LPARAM>(&request)) == IDOK
               ? 0
               : 1;
}
