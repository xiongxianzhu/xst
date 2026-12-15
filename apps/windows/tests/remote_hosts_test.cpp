#include "../remote.hpp"
#include "../settings.hpp"
#include "../../common/pane_drop.h"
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
        auto defaults=loadSettings();
        check(defaults.at(L"tray-icon")==L"true" && defaults.at(L"close-behavior")==L"close",
              "tray visible by default, close still exits");
        check(writeAtomic(settingsPath(),"tray-icon=false\nclose-behavior=close\n"),"disable tray");
        check(loadSettings().at(L"tray-icon")==L"false","honor hidden icon on startup");
        check(writeAtomic(settingsPath(),"tray-icon=false\nclose-behavior=tray\n"),"conflicting tray configuration");
        check(loadSettings().at(L"tray-icon")==L"true","never hide the only restore path");
        check(shortcutAction(defaults,L"Ctrl+,",false)==Settings,"settings shortcut");
        const auto comma = MapVirtualKeyW(VK_OEM_COMMA, MAPVK_VK_TO_VSC);
        check(imeComma(VK_OEM_COMMA,0) && !imeComma(VK_PROCESSKEY,0), "IME virtual comma");
        if (comma) {
            const auto keyData=LPARAM(comma)<<16;
            check(imeComma(VK_PROCESSKEY,keyData) && imeComma(0,keyData) &&
                  !imeComma(VK_OEM_PERIOD,keyData), "IME comma scan code fallback");
        }
        check(validShortcuts(defaults), "default bindings conflict");
        for (auto [key,action] : std::vector<std::pair<const wchar_t *,Action>>{
                 {L"Ctrl+T",Tab},{L"Ctrl+N",Window},{L"Ctrl+D",Horizontal},{L"Ctrl+Shift+D",Vertical},
                 {L"Ctrl+W",Close},{L"Ctrl+Shift+W",CloseTab},{L"Ctrl+V",Paste},{L"Ctrl+C",Copy},
                 {L"Ctrl+F",FindOutput},{L"Ctrl+G",NextMatch},{L"Ctrl+Shift+G",PreviousMatch},
                 {L"Ctrl+Alt+[",PreviousTab},{L"Ctrl+Alt+]",Next},{L"Ctrl+[",PreviousPane},{L"Ctrl+]",NextPane},
                 {L"Ctrl+1",FirstTab},{L"Ctrl+9",LastTab},{L"Ctrl+Shift+R",Rename},
                 {L"Ctrl+Shift+M",ResourceMonitor},{L"Ctrl+Shift+K",OtpCodes},{L"Ctrl+M",MinimizeWindow},{L"Ctrl+Q",QuitApp},{L"Ctrl+=",LargerFont}})
            check(shortcutAction(defaults,key,true)==action, "Windows / macOS shortcut parity");
        check(shortcutAction(defaults,L"Ctrl+C",false)==-1,"preserve shell interrupt");
        check(writeAtomic(settingsPath(),"key.horizontal=Ctrl+Shift+D\nkey.vertical=Ctrl+Shift+E\n"
              "key.paste=Ctrl+Shift+V\nkey.close=Ctrl+Shift+W\nkey.tab=Ctrl+Shift+T\n"),"legacy bindings");
        check(loadSettings()==defaults,"migrate legacy shortcuts");
        check(writeAtomic(settingsPath(),"key.tab=Ctrl+D\nkey.rename=Ctrl+V\n"),"custom bindings");
        auto custom=loadSettings();
        check(validShortcuts(custom) && custom.at(L"key.tab")==L"Ctrl+D" && custom.at(L"key.rename")==L"Ctrl+V" &&
              custom.at(L"key.horizontal")==L"Ctrl+Shift+D" && custom.at(L"key.vertical")==L"Ctrl+Shift+E",
              "reserve existing custom choices");
        custom[L"key.tab"]=L"Ctrl+Shift+T";
        check(saveSettings(custom) && loadSettings()==custom, "preserve intentional legacy keys after save");
        check(!paneDragThresholdReached(3,2,1) && paneDragThresholdReached(-4,0,1) &&
              !paneDragThresholdReached(0,5,1.5) && paneDragThresholdReached(0,6,1.5) &&
              !paneDragThresholdReached(7,0,2) && paneDragThresholdReached(6,6,2),
              "pane drag starts at four logical units across display scales");
        check(toolDockZone(2274,2010,2566,2574,2)==ToolDockRight &&
              toolDockZone(315,63,480,1530,1.5)==ToolDockLeft &&
              toolDockZone(320,42,600,640,1)==ToolDockNone, "tool panel snapping with DPI scaling");
        check(paneDropZone(100,100,200,200)==PaneSwap && paneDropZone(1,100,200,200)==PaneLeft &&
              paneDropZone(199,100,200,200)==PaneRight && paneDropZone(100,4,200,200)==PaneTop &&
              paneDropZone(100,198,200,200)==PaneBottom && paneDropZone(1,1,60,60)==PaneSwap,
              "pane drop zones and compact fallback");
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
        alias.group=L"测试";
        alias.proxy=L"socks5://[::1]:1080";
        for (bool sftp : {false,true}) {
            auto argv=arguments(alias,sftp);
            check(argv[1].starts_with(L"-oProxyCommand=") && argv[1].ends_with(L" socks5://[::1]:1080 %h %p"),"proxy argv");
        }
        auto sections=groupedHosts({alias,host,alias});
        check(sections.size()==2 && sections[0].indices==std::vector<size_t>{0,2},"group order");
        check(updateRemoteHost(&host, &alias).empty(), "edit and rename");
        check(remoteHosts(error)==std::vector<RemoteHost>{alias},"proxy and group persisted");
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
        alias.proxyUser=L"proxy-user";
        check(!saveHostForm(nullptr,alias,L"").empty(),"require new proxy password");
        check(saveHostForm(nullptr,alias,L"",L"proxy-fixture-only").empty(),"store proxy credentials");
        auto proxyHost=remoteHosts(error).at(0);
        auto proxyKey=L"xst/proxy/"+proxyHost.proxy+L"#"+proxyHost.proxyPasswordRef;
        check(CredReadW(proxyKey.c_str(),CRED_TYPE_GENERIC,0,&record)!=FALSE,"read proxy credentials");
        SecureZeroMemory(record->CredentialBlob,record->CredentialBlobSize);
        CredFree(record);
        std::ifstream proxyFile(path);
        std::getline(proxyFile,profileLine);
        proxyFile.close();
        check(profileLine.find("proxy-fixture-only")==profileLine.npos,"proxy password in profile");
        for (bool sftp : {false,true}) {
            auto option=arguments(proxyHost,sftp)[1];
            check(option.ends_with(L"%p "+proxyHost.proxyPasswordRef) &&
                  option.find(L"proxy-fixture-only")==option.npos,"only pass proxy reference");
        }
        check(saveHostForm(&proxyHost,alias,L"").empty(),"keep proxy password");
        alias.proxy=L"http://localhost:8080";
        check(!saveHostForm(&proxyHost,alias,L"").empty(),"cannot reuse across endpoints");
        check(updateRemoteHost(&proxyHost,nullptr).empty(),"remove proxy profile");
        check(!CredReadW(proxyKey.c_str(),CRED_TYPE_GENERIC,0,&record) && GetLastError()==ERROR_NOT_FOUND,"remove proxy credentials");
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
