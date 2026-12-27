#pragma once
#include <windows.h>
#include <condition_variable>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

// The reader keeps draining ConPTY while ClosePseudoConsole is in progress.
class Session {
    HPCON console{};
    HANDLE input{}, output{}, process{}, job{};
    std::mutex mutex;
    std::condition_variable changed;
    std::string incoming, outgoing;
    bool closing = false, eof = false;
    std::thread reader, writer;

    void readLoop(HWND window) {
        char bytes[32768];
        DWORD n;
        while (ReadFile(output, bytes, sizeof bytes, &n, nullptr) && n) {
            std::unique_lock lock(mutex);
            changed.wait(lock, [&] { return closing || incoming.size() < 262144; });
            if (!closing) {
                const bool wake = incoming.empty();
                incoming.append(bytes, n);
                if (wake && window) PostMessageW(window, OutputReady, 0, 0);
            }
        }
        std::lock_guard lock(mutex);
        eof = true;
    }
    void writeLoop() {
        for (;;) {
            std::string batch;
            {
                std::unique_lock lock(mutex);
                changed.wait(lock, [&] { return closing || !outgoing.empty(); });
                if (closing)
                    return;
                outgoing.swap(batch);
            }
            for (size_t offset = 0; offset < batch.size();) {
                DWORD n;
                DWORD length = static_cast<DWORD>((std::min)(batch.size() - offset, size_t(32768)));
                if (!WriteFile(input, batch.data() + offset, length, &n, nullptr) || !n)
                    return;
                offset += n;
            }
        }
    }

  public:
    static constexpr UINT OutputReady = WM_APP + 2;
    Session() = default;
    Session(const Session &) = delete;
    HRESULT start(std::wstring command, COORD size, const wchar_t *directory = nullptr, const wchar_t *executable = nullptr,
                  wchar_t *environment = nullptr, HWND window = nullptr) {
        HANDLE readInput{}, writeOutput{};
        if (!CreatePipe(&readInput, &input, nullptr, 0))
            return HRESULT_FROM_WIN32(GetLastError());
        if (!CreatePipe(&output, &writeOutput, nullptr, 0)) {
            auto error = GetLastError();
            CloseHandle(readInput);
            return HRESULT_FROM_WIN32(error);
        }
        HRESULT hr = CreatePseudoConsole(size, readInput, writeOutput, 0, &console);
        CloseHandle(readInput);
        CloseHandle(writeOutput);
        if (FAILED(hr))
            return hr;
        reader = std::thread(&Session::readLoop, this, window);
        job = CreateJobObjectW(nullptr, nullptr);
        JOBOBJECT_EXTENDED_LIMIT_INFORMATION limits{};
        limits.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
        if (!job || !SetInformationJobObject(job, JobObjectExtendedLimitInformation, &limits, sizeof limits))
            return HRESULT_FROM_WIN32(GetLastError());
        hr = launch(command, directory, executable, environment, &process);
        if (SUCCEEDED(hr))
            writer = std::thread(&Session::writeLoop, this);
        return hr;
    }
    // Run the short-lived repair in the same pseudoconsole and job. Attaching
    // the GUI process would change control handlers for every terminal window.
    void repairPrompt(const wchar_t *executable, std::wstring command, wchar_t *environment) {
        if (FAILED(launch(command, nullptr, executable, environment, nullptr)))
            OutputDebugStringW(L"xst: could not launch SSH resize helper\n");
    }
  private:
    HRESULT launch(std::wstring &command, const wchar_t *directory, const wchar_t *executable,
                   wchar_t *environment, HANDLE *primary) {
        HRESULT hr = S_OK;
        SIZE_T length{};
        InitializeProcThreadAttributeList(nullptr, 1, 0, &length);
        std::vector<BYTE> storage(length);
        STARTUPINFOEXW startup{};
        startup.StartupInfo.cb = sizeof startup;
        startup.lpAttributeList = reinterpret_cast<LPPROC_THREAD_ATTRIBUTE_LIST>(storage.data());
        if (!InitializeProcThreadAttributeList(startup.lpAttributeList, 1, 0, &length))
            return HRESULT_FROM_WIN32(GetLastError());
        PROCESS_INFORMATION child{};
        if (!UpdateProcThreadAttribute(startup.lpAttributeList, 0, PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE,
                                       console, sizeof console, nullptr, nullptr) ||
            !CreateProcessW(executable, command.data(), nullptr, nullptr, FALSE,
                            EXTENDED_STARTUPINFO_PRESENT | CREATE_SUSPENDED | CREATE_UNICODE_ENVIRONMENT, environment, directory,
                            &startup.StartupInfo, &child))
            hr = HRESULT_FROM_WIN32(GetLastError());
        DeleteProcThreadAttributeList(startup.lpAttributeList);
        if (FAILED(hr))
            return hr;
        if (!AssignProcessToJobObject(job, child.hProcess) || ResumeThread(child.hThread) == DWORD(-1)) {
            hr = HRESULT_FROM_WIN32(GetLastError());
            TerminateProcess(child.hProcess, 1);
        }
        CloseHandle(child.hThread);
        if (primary && SUCCEEDED(hr)) *primary = child.hProcess;
        else CloseHandle(child.hProcess);
        return hr;
    }
  public:
    void send(const char *bytes, size_t length) {
        std::lock_guard lock(mutex);
        outgoing.append(bytes, length);
        changed.notify_all();
    }
    bool poll(std::string &bytes) {
        std::lock_guard lock(mutex);
        incoming.swap(bytes);
        changed.notify_all();
        return !eof && WaitForSingleObject(process, 0) == WAIT_TIMEOUT;
    }
    // Query only the job owned by this ConPTY, and only on an explicit close.
    std::wstring runningPrograms(const std::wstring &remote) const {
        if (!job || !process || WaitForSingleObject(process, 0) != WAIT_TIMEOUT) return {};
        if (!remote.empty()) return remote;
        std::vector<ULONG_PTR> storage(32);
        auto list = reinterpret_cast<JOBOBJECT_BASIC_PROCESS_ID_LIST *>(storage.data());
        while (!QueryInformationJobObject(job, JobObjectBasicProcessIdList, list,
                                           static_cast<DWORD>(storage.size() * sizeof(ULONG_PTR)), nullptr)) {
            if (GetLastError() != ERROR_MORE_DATA || storage.size() >= 65536) return L"终端任务";
            storage.resize(storage.size() * 2);
            list = reinterpret_cast<JOBOBJECT_BASIC_PROCESS_ID_LIST *>(storage.data());
        }
        std::wstring names;
        for (DWORD i = 0; i < list->NumberOfProcessIdsInList; ++i) {
            DWORD id = static_cast<DWORD>(list->ProcessIdList[i]);
            if (id == GetProcessId(process)) continue;
            HANDLE child = OpenProcess(PROCESS_QUERY_INFORMATION, FALSE, id);
            if (!child) continue;
            wchar_t path[1024];
            DWORD length = 1024;
            BOOL member = FALSE;
            bool ok = IsProcessInJob(child, job, &member) && member &&
                      QueryFullProcessImageNameW(child, 0, path, &length);
            CloseHandle(child);
            if (!ok && !member) continue;
            if (!names.empty()) names += L", ";
            if (!ok) {
                names += L"PID " + std::to_wstring(id);
                continue;
            }
            auto slash = wcsrchr(path, L'\\');
            names += slash ? slash + 1 : path;
        }
        return names;
    }
    void resize(COORD size) {
        if (console)
            ResizePseudoConsole(console, size);
    }
    ~Session() {
        {
            std::lock_guard lock(mutex);
            closing = true;
            changed.notify_all();
        }
        if (job)
            CloseHandle(job);
        if (console)
            ClosePseudoConsole(console);
        if (writer.joinable())
            writer.join();
        if (reader.joinable())
            reader.join();
        if (process)
            CloseHandle(process);
        if (input)
            CloseHandle(input);
        if (output)
            CloseHandle(output);
    }
};
