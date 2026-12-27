#pragma once
#include <windows.h>
#include <winrt/base.h>
#include <charconv>
#include <filesystem>
#include <optional>
#include <string_view>
#include <vector>

// Run the bundled protocol client without putting credentials in a command line.
// Only the two child pipe ends may cross the process boundary.
inline std::optional<unsigned> testProxyTunnel(std::string_view input) {
    if (input.size() > 4096) return {};
    wchar_t self[32768];
    DWORD n = GetModuleFileNameW(nullptr, self, DWORD(std::size(self)));
    if (!n || n >= std::size(self)) return {};
    auto helper = std::filesystem::path(self).replace_filename(L"xst-proxy.exe");
    winrt::handle readInput, writeInput, readResult, writeResult;
    if (!CreatePipe(readInput.put(), writeInput.put(), nullptr, 4096) ||
        !CreatePipe(readResult.put(), writeResult.put(), nullptr, 4096)) return {};
    HANDLE inherited[]{readInput.get(), writeResult.get()};
    for (auto h : inherited)
        if (!SetHandleInformation(h, HANDLE_FLAG_INHERIT, HANDLE_FLAG_INHERIT)) return {};
    STARTUPINFOEXW startup{};
    startup.StartupInfo.cb = sizeof startup;
    startup.StartupInfo.dwFlags = STARTF_USESTDHANDLES;
    startup.StartupInfo.hStdInput = readInput.get();
    startup.StartupInfo.hStdOutput = startup.StartupInfo.hStdError = writeResult.get();
    SIZE_T bytes = 0;
    InitializeProcThreadAttributeList(nullptr, 1, 0, &bytes);
    std::vector<BYTE> buffer(bytes);
    startup.lpAttributeList = reinterpret_cast<LPPROC_THREAD_ATTRIBUTE_LIST>(buffer.data());
    if (!InitializeProcThreadAttributeList(startup.lpAttributeList, 1, 0, &bytes)) return {};
    PROCESS_INFORMATION child{};
    wchar_t command[] = L"xst-proxy.exe --test";
    bool started = UpdateProcThreadAttribute(startup.lpAttributeList, 0, PROC_THREAD_ATTRIBUTE_HANDLE_LIST,
                                             inherited, sizeof inherited, nullptr, nullptr) &&
                   CreateProcessW(helper.c_str(), command, nullptr, nullptr, TRUE,
                                  CREATE_NO_WINDOW | EXTENDED_STARTUPINFO_PRESENT, nullptr, nullptr,
                                  &startup.StartupInfo, &child);
    DeleteProcThreadAttributeList(startup.lpAttributeList);
    if (!started) return {};
    winrt::handle process(child.hProcess), thread(child.hThread);
    readInput.close();
    writeResult.close();
    DWORD count = 0, code = 0;
    bool sent = WriteFile(writeInput.get(), input.data(), DWORD(input.size()), &count, nullptr) && count == input.size();
    writeInput.close();
    if (!sent || WaitForSingleObject(process.get(), 12000) != WAIT_OBJECT_0) {
        TerminateProcess(process.get(), 1);
        return {};
    }
    char result[32];
    if (!GetExitCodeProcess(process.get(), &code) || code ||
        !ReadFile(readResult.get(), result, sizeof result, &count, nullptr)) return {};
    unsigned elapsed = 0;
    if (std::from_chars(result, result + count, elapsed).ec != std::errc{}) return {};
    return elapsed;
}
