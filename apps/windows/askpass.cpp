#define NOMINMAX
#include "remote.hpp"
#include "remote_ids.h"
#include "winui.hpp"
#include <wincred.h>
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
    DWORD grandOwner=parentOf(snapshot,owner);
    CloseHandle(snapshot);
    // The SFTP backend starts system ssh directly. That ssh spawns this copy of xst as askpass.
    wchar_t self[32768];
    DWORD length = GetModuleFileNameW(nullptr, self, static_cast<DWORD>(std::size(self)));
    FILETIME ownerStart{}, sshStart{}, childStart{}, ended{}, kernel{}, user{};
    constexpr DWORD access = PROCESS_QUERY_LIMITED_INFORMATION | SYNCHRONIZE;
    ProcessHandle parent(OpenProcess(access, FALSE, ssh)), application(OpenProcess(access, FALSE, owner));
    FILETIME sftpStart{};
    if (liveImage(application.get(),sshProgram(true),sftpStart)) {
        application.reset(OpenProcess(access,FALSE,grandOwner));
        if (!liveImage(application.get(),self,ownerStart) || CompareFileTime(&ownerStart,&sftpStart)>0)
            return {};
    }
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
bool loginPasswordPrompt(const wchar_t *destination,const wchar_t *text) {
    std::wstring prompt(text),host(destination);
    while (!prompt.empty() && prompt.back()==L' ') prompt.pop_back();
    if (prompt==host+L"'s password:") return true;
    auto at=prompt.find(L'@');
    return host.find(L'@')==host.npos && at!=prompt.npos && at>0 &&
        prompt.find_first_of(L" \t\r\n")>at && prompt.substr(at+1)==host+L"'s password:";
}
std::optional<int> answerSavedPassword(const AuthRequest &request) {
    auto ref=_wgetenv(L"XST_SSH_CREDENTIAL"),port=_wgetenv(L"XST_SSH_PORT");
    GUID guid{};
    if(request.confirm || !ref || wcslen(ref)!=38 || FAILED(CLSIDFromString(ref,&guid)) ||
       !port || !loginPasswordPrompt(request.host,request.prompt)) return std::nullopt;
    auto target=credentialTarget(request.host,_wtoi(port),ref);
    PCREDENTIALW record{};
    if (!CredReadW(target.c_str(),CRED_TYPE_GENERIC,0,&record)) return std::nullopt;
    char bytes[1024]{};
    int len=0;
    if(record->CredentialBlobSize && record->CredentialBlobSize<=2044 && !(record->CredentialBlobSize%2))
        len=WideCharToMultiByte(CP_UTF8,WC_ERR_INVALID_CHARS,reinterpret_cast<wchar_t*>(record->CredentialBlob),
            record->CredentialBlobSize/2,bytes,1022,nullptr,nullptr);
    if(record->CredentialBlobSize) SecureZeroMemory(record->CredentialBlob,record->CredentialBlobSize);
    CredFree(record);
    if(!len || memchr(bytes,'\n',len) || memchr(bytes,'\r',len) || memchr(bytes,0,len)) {
        SecureZeroMemory(bytes,sizeof bytes); return std::nullopt;
    }
    bytes[len++]='\n';
    bool sent=sendAnswer(request.output,bytes,len);
    SecureZeroMemory(bytes,sizeof bytes);
    return sent?0:1;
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
    if (auto result=answerSavedPassword(request)) return *result;
    const HRESULT com=CoInitializeEx(nullptr,COINIT_APARTMENTTHREADED);
    if (FAILED(com)) return 1;
    bool sent=false;
    try {
        startWinUI();
        try {
            sent=runSshPrompt(host,args[1],request.confirm,loginPasswordPrompt(host,args[1]),parent.get(),
                [&](std::wstring_view secret) {
                    if(WaitForSingleObject(parent.get(),0)!=WAIT_TIMEOUT) return false;
                    if(request.confirm) return sendAnswer(output,"yes\n",4);
                    char bytes[1024]{};
                    int len=secret.empty()?0:WideCharToMultiByte(CP_UTF8,WC_ERR_INVALID_CHARS,secret.data(),int(secret.size()),bytes,1022,nullptr,nullptr);
                    bool valid=(len || secret.empty()) && !memchr(bytes,'\n',len) && !memchr(bytes,'\r',len);
                    bytes[len++]='\n';
                    bool ok=valid && sendAnswer(output,bytes,len);
                    SecureZeroMemory(bytes,sizeof bytes);
                    return ok;
                });
        } catch (...) { sent=false; }
        stopWinUI();
    } catch (...) { sent=false; }
    CoUninitialize();
    return sent?0:1;
}
