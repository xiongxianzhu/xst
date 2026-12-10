#include "../remote.hpp"
#include <shellapi.h>
#include <wincred.h>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <stdexcept>

static void check(bool ok, const char *message) {
    if (!ok)
        throw std::runtime_error(message);
}
static std::vector<std::wstring> arguments(const RemoteHost &host, bool sftp) {
    int count;
    auto args = CommandLineToArgvW(sshCommand(host, sftp).c_str(), &count);
    check(args != nullptr, "CommandLineToArgvW");
    std::vector<std::wstring> result(args, args + count);
    LocalFree(args);
    return result;
}
int wmain(int argc, wchar_t **argv) {
    if (argc != 2 || _wputenv_s(L"XST_CONFIG_DIR", argv[1]))
        return 2;
    try {
        RemoteHost host{L"测试主机", L"2001:db8::1", L"alice", LR"(C:\private key\钥匙)", 2222};
        check(validRemoteHost(host), "valid IPv6 host");
        auto args = arguments(host, false);
        check(args == std::vector<std::wstring>{sshProgram(false), L"-p", L"2222", L"-i", host.identity,
                                                L"--", L"alice@2001:db8::1"},
              "SSH argv");
        args = arguments(host, true);
        check(args == std::vector<std::wstring>{sshProgram(true), L"-P", L"2222", L"-i", host.identity, L"--",
                                                L"alice@[2001:db8::1]"},
              "SFTP IPv6 argv");
        auto invalid = host;
        for (auto name : {L"-oProxyCommand=bad", L"server -oOption", L"a@b", L"a\nb", L"a/b"}) {
            invalid.host = name;
            check(!validRemoteHost(invalid), "unsafe endpoint accepted");
        }
        invalid = host;
        invalid.user = L"-F";
        check(!validRemoteHost(invalid), "unsafe user accepted");
        RemoteHost alias{L"Jump", L"work-alias", L"", L"", 0};
        check(arguments(alias, false) == std::vector<std::wstring>{sshProgram(false), L"--", L"work-alias"},
              "SSH config alias");
        std::wstring error;
        check(remoteHosts(error).empty() && error.empty(), "empty saved list");
        check(updateRemoteHost(nullptr, &host).empty(), "save");
        check(!updateRemoteHost(nullptr, &host).empty(), "duplicate");
        check(remoteHosts(error) == std::vector<RemoteHost>{host} && error.empty(), "saved list round trip");
        check(updateRemoteHost(&host, &alias).empty(), "edit and rename");
        check(!updateRemoteHost(&host, nullptr).empty(), "stale delete");
        check(updateRemoteHost(&alias, nullptr).empty(), "delete");
        check(remoteHosts(error).empty() && error.empty(), "delete persisted");
        RemoteHost protectedHost{L"credential-fixture",L"127.0.0.1",L"xst-fixture",L"",22222,L"prompt"};
        check(saveHostForm(nullptr,protectedHost,L"synthetic-test-only").empty(),"store password");
        auto saved = remoteHosts(error);
        check(saved.size()==1 && saved[0].passwordRef.size()==38,"password profile round trip");
        auto protectedArgs=arguments(saved[0],false);
        check(std::find(protectedArgs.begin(),protectedArgs.end(),L"-oPreferredAuthentications=password")!=protectedArgs.end(),"password authentication selection");
        auto key=credentialTarget(L"xst-fixture@127.0.0.1",22222,saved[0].passwordRef);
        PCREDENTIALW record{};
        check(CredReadW(key.c_str(),CRED_TYPE_GENERIC,0,&record)!=FALSE,"credential available");
        SecureZeroMemory(record->CredentialBlob,record->CredentialBlobSize);
        CredFree(record);
        std::ifstream profileFile(std::filesystem::path(argv[1]) / L"ssh-hosts.txt");
        std::string profileLine;
        std::getline(profileFile,profileLine);
        profileFile.close();
        check(profileLine.find("synthetic-test-only")==profileLine.npos,"plaintext in profile");
        check(updateRemoteHost(&saved[0],nullptr).empty(),"remove password profile");
        check(!CredReadW(key.c_str(),CRED_TYPE_GENERIC,0,&record) && GetLastError()==ERROR_NOT_FOUND,"credential removed");
        auto path = std::filesystem::path(argv[1]) / L"ssh-hosts.txt";
        {
            std::ofstream corrupt(path);
            corrupt << "broken line\n";
        }
        check(!updateRemoteHost(nullptr, &alias).empty(), "corrupt list must be preserved");
        return 0;
    } catch (const std::exception &e) {
        std::cerr << e.what() << '\n';
        return 1;
    }
}
