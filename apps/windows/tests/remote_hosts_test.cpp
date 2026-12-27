#define NOMINMAX
#include "../remote.hpp"
#include "../host_json.hpp"
#include "../settings.hpp"
#include "../session_environment.hpp"
#include "../ssh_resize.hpp"
#include "../../common/pane_drop.h"
#include <shellapi.h>
#include <wincred.h>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <iterator>
#include <memory>
#include <stdexcept>
#include <type_traits>
#include <winrt/base.h>
#include <winrt/Windows.Data.Json.h>
#include <winrt/Windows.Foundation.Collections.h>

static void check(bool ok, const char *message) {
    if (!ok)
        throw std::runtime_error(message);
}

static std::string readBytes(const std::filesystem::path &path) {
    std::ifstream stream(path, std::ios::binary);
    check(stream.good(), "read configuration file");
    return std::string(std::istreambuf_iterator<char>(stream), {});
}

static auto settingsJson() {
    return winrt::Windows::Data::Json::JsonObject::Parse(winrt::to_hstring(readBytes(settingsPath())));
}

static void testConfig() {
    check(writeAtomic(settingsPath(), R"({"windows":{"shortcuts":{"tab":"Ctrl+D","rename":"Ctrl+V"}}})"),
          "write custom shortcuts");
    auto custom = loadSettings();
    check(validShortcuts(custom) && custom.at(L"key.tab") == L"Ctrl+D" && custom.at(L"key.rename") == L"Ctrl+V" &&
          custom.at(L"key.horizontal") != L"Ctrl+D" && custom.at(L"key.paste") != L"Ctrl+V",
          "reserve existing custom choices");
    custom[L"key.tab"] = L"Ctrl+Shift+T";
    check(saveSettings(custom) && loadSettings() == custom, "preserve custom shortcuts after save");
    check(writeAtomic(settingsPath(), R"({"font":{"family":"更纱黑体","size":16,"custom":true},"opacity":0.65,)"
                                      R"("extra":{"keep":"原样"},"windows":{"trayIcon":false,"other":42}})"),
          "write shared JSON");
    auto shared = loadSettings();
    check(shared.at(L"font") == L"更纱黑体" && shared.at(L"size") == L"16" &&
          shared.at(L"opacity") == L"65" && shared.at(L"tray-icon") == L"false",
          "read typed JSON settings");
    shared[L"size"] = L"17";
    check(saveSettings(shared), "save shared JSON");
    auto json = settingsJson();
    check(json.GetNamedObject(L"font").GetNamedBoolean(L"custom") &&
          json.GetNamedObject(L"font").GetNamedNumber(L"size") == 17 &&
          json.GetNamedObject(L"extra").GetNamedString(L"keep") == L"原样" &&
          json.GetNamedObject(L"windows").GetNamedNumber(L"other") == 42, "preserve unknown JSON fields");
    const std::string broken = "{\"font\":";
    check(writeAtomic(settingsPath(), broken) && !saveSettings(loadSettings()) && readBytes(settingsPath()) == broken,
          "never overwrite malformed JSON with defaults");
    const std::string wrongType = R"({"font":{"size":"14"},"windows":{"shell":"cmd.exe"}})";
    check(writeAtomic(settingsPath(), wrongType) && !saveSettings(loadSettings()) && readBytes(settingsPath()) == wrongType,
          "never replace unrelated settings after a JSON type error");
}

static void testTerminalEnvironment(const Values &defaults) {
    using namespace session_environment;
    const std::wstring proxy = L"http://localhost:8080";
    check(defaults.at(L"terminal-proxy").empty(), "old settings use system proxy");
    for (std::string bad : {"http://user:secret@localhost:8080", "ftp://localhost:22", "http://localhost:0",
                            "http://localhost:65536", "http://localhost:80/path"}) {
        check(writeAtomic(settingsPath(), "{\"terminalProxy\":\"" + bad +
                          "\",\"terminalProxyUser\":\"user\",\"terminalProxyRef\":\"bad\"}"),
              "write invalid terminal proxy");
        auto loaded = loadSettings();
        check(loaded.at(L"terminal-proxy").empty() && loaded.at(L"terminal-proxy-user").empty() &&
              loaded.at(L"terminal-proxy-ref").empty(), "invalid proxy must not retain a credential binding");
    }
    check(!validTerminalProxy(proxy + L'\0' + L"junk"), "embedded NUL in proxy endpoint");
    check(proxyChanges(L"").empty() && proxyChanges(L"", L"ftp=proxy:21").empty(), "inherit without a static proxy");
    auto single = proxyChanges(L"", L"localhost:8080", L"localhost;127.0.0.1;*.example.org;<local>;10.*");
    check(single.at(L"http_proxy") == proxy && single.at(L"https_proxy") == proxy && single.at(L"all_proxy") == proxy &&
          single.at(L"no_proxy") == L"localhost,127.0.0.1,.example.org", "system proxy and bypass");
    auto split = proxyChanges(L"", L"HTTP=one:80;https=two:81;socks=[::1]:1080");
    check(split.at(L"http_proxy") == L"http://one:80" && split.at(L"https_proxy") == L"http://two:81" &&
          split.at(L"all_proxy") == L"socks5://[::1]:1080", "system proxy per destination");
    auto partial = proxyChanges(L"", L"https=https://two:443");
    check(partial.at(L"http_proxy").empty() && partial.at(L"https_proxy") == L"https://two:443" &&
          partial.at(L"all_proxy").empty(), "partial system proxy removes inherited fallback");
    auto fallback = proxyChanges(L"", L"socks=localhost:1080;http=one:80");
    check(fallback.at(L"https_proxy") == L"socks5://localhost:1080", "SOCKS fallback");

    constexpr wchar_t inherited[] = L"=C:=C:\\work\0HTTP_PROXY=old\0Http_Proxy=duplicate\0hTtPs_PrOxY=old\0ALL_PROXY=old\0"
                                    L"NO_PROXY=internal\0HTTP_PROXY_EXTRA=原样=保留\0EMPTY=\0";
    auto entries = [](const std::vector<wchar_t> &env) {
        check(env.size() >= 2 && !env.back() && !env[env.size() - 2], "double-NUL environment");
        std::vector<std::wstring> result;
        for (auto p = env.data(); *p; p += wcslen(p) + 1) result.emplace_back(p);
        return result;
    };
    check(entries(block(inherited, proxyChanges(L"off"))) ==
          std::vector<std::wstring>{L"=C:=C:\\work", L"EMPTY=", L"HTTP_PROXY_EXTRA=原样=保留"}, "direct environment");
    // CompareStringOrdinal folds to uppercase, so the S in HTTPS sorts before the underscore.
    check(entries(block(inherited, proxyChanges(proxy))) ==
          std::vector<std::wstring>{L"=C:=C:\\work", L"all_proxy=" + proxy, L"EMPTY=", L"https_proxy=" + proxy,
              L"http_proxy=" + proxy, L"HTTP_PROXY_EXTRA=原样=保留", L"NO_PROXY=internal"}, "custom environment");
    check(entries(block(inherited, partial)) ==
          std::vector<std::wstring>{L"=C:=C:\\work", L"EMPTY=", L"https_proxy=https://two:443", L"HTTP_PROXY_EXTRA=原样=保留"},
          "system proxy replaces inherited bypass and all old endpoints");
    check(entries(block(L"HTTP_PROXY=old\0", proxyChanges(L"off"))).empty(), "empty environment");

    const std::wstring socks = L"socks5://[::1]:1080", user = L"u@界", secret = L"p:/ %密";
    std::wstring password;
    check(terminalProxyPassword(defaults, socks, user, secret, password).empty() && password == secret,
          "unsaved proxy credentials");
    check(!terminalProxyPassword(defaults, proxy, L"a:b", secret, password).empty() &&
          !terminalProxyPassword(defaults, proxy, user, L"a\nb", password).empty() &&
          !terminalProxyPassword(defaults, proxy, std::wstring(86, L'界'), secret, password).empty() &&
          !terminalProxyPassword(defaults, socks, user, std::wstring(86, L'密'), password).empty() &&
          !terminalProxyPassword(defaults, proxy, user, std::wstring(1023, L'a'), password).empty() &&
          terminalProxyPassword(defaults, socks, L"a:b", std::wstring(85, L'密'), password).empty(), "credential byte limits");

    // Clean up only this test's generated IDs, even if an assertion fails mid-save.
    struct TestCredentials {
        std::vector<std::wstring> names;
        ~TestCredentials() {
            for (const auto &name : names)
                if (!name.empty()) CredDeleteW(name.c_str(), CRED_TYPE_GENERIC, 0);
        }
    } fixtures;
    auto previous = defaults;
    auto save = [&](const Values &delta) -> std::wstring {
        fixtures.names.push_back(credentialName(socks, delta.at(L"terminal-proxy-ref")));
        auto next = previous;
        for (const auto &[key, value] : delta) next[key] = value;
        if (!saveSettings(next)) return L"test save failed";
        previous = loadSettings();
        return {};
    };
    check(saveTerminalProxy(previous, socks, user, secret, save).empty(), "save terminal proxy");
    auto first = previous;
    check(first.at(L"terminal-proxy-ref").size() == 36 && first.at(L"terminal-proxy-user") == user &&
          first.at(L"terminal-proxy") == socks, "terminal proxy binding persisted");
    check(readBytes(settingsPath()).find(utf8(secret)) == std::string::npos, "terminal proxy password leaked to settings");
    auto json = settingsJson();
    check(json.GetNamedString(L"terminalProxyUser") == user && json.GetNamedString(L"terminalProxyRef") ==
          first.at(L"terminal-proxy-ref") && !json.HasKey(L"terminalProxyPassword"), "proxy JSON stores only a reference");
    std::vector<wchar_t> env;
    check(forPane(std::nullopt, first, env).empty(), "local proxy launch");
    auto lines = entries(env);
    check(std::count(lines.begin(), lines.end(), L"http_proxy=socks5://u%40%E7%95%8C:p%3A%2F%20%25%E5%AF%86@[::1]:1080") == 1,
          "UTF-8 percent-encoded proxy credentials");
    check(saveTerminalProxy(previous, socks, user, L"", save).empty() && previous == first, "retain unchanged binding");
    check(!terminalProxyPassword(previous, socks, L"another", L"", password).empty() &&
          !terminalProxyPassword(previous, proxy, user, L"", password).empty(), "do not reuse changed binding");
    Values abandoned;
    auto fail = [&](const Values &delta) -> std::wstring {
        fixtures.names.push_back(credentialName(socks, delta.at(L"terminal-proxy-ref")));
        abandoned = delta;
        return L"simulated save failure";
    };
    check(!saveTerminalProxy(previous, socks, user, L"replacement", fail).empty() &&
          !terminalProxyPassword(abandoned, socks, user, L"", password).empty() &&
          terminalProxyPassword(previous, socks, user, L"", password).empty() && password == secret, "credential rollback");
    check(saveTerminalProxy(previous, socks, user, L"replacement", save).empty() &&
          !terminalProxyPassword(first, socks, user, L"", password).empty(), "retire previous credential");
    auto second = previous;
    check(saveTerminalProxy(previous, L"off", L"", L"", save).empty() && previous.at(L"terminal-proxy") == L"off" &&
          previous.at(L"terminal-proxy-ref").empty() && !terminalProxyPassword(second, socks, user, L"", password).empty(),
          "direct mode removes saved credentials");
    env.clear();
    check(!forPane(std::nullopt, second, env).empty() && env.empty(), "missing credential must fail local launch");
    RemoteHost host{L"test", L"example.invalid", L"alice", L"", 22};
    check(forPane(host, second, env).empty() && env.empty(), "built-in SSH inherits its own environment");
    host.passwordRef = L"prompt";
    check(forPane(host, second, env).empty(), "built-in SSH password environment");
    lines = entries(env);
    check(std::count(lines.begin(), lines.end(), L"XST_SFTP_ASKPASS_HOST=alice@example.invalid") == 1 &&
          std::count(lines.begin(), lines.end(), L"SSH_ASKPASS_REQUIRE=force") == 1, "SSH askpass overrides");
    check(saveSettings(defaults), "restore test settings");
}
static std::vector<std::wstring> arguments(const RemoteHost &host, bool sftp) {
    int count;
    auto args = CommandLineToArgvW(sshCommand(host, sftp).c_str(), &count);
    check(args != nullptr, "CommandLineToArgvW");
    std::vector<std::wstring> result(args, args + count);
    LocalFree(args);
    return result;
}
static constexpr char prompt[] = "[qa@loopback-long-hostname ~]# ";

// Reproduce Readline's SIGWINCH response on a real ConPTY, without a server.
static int redrawFixture() {
    HANDLE out = CreateFileW(L"CONOUT$", GENERIC_READ | GENERIC_WRITE,
                             FILE_SHARE_READ | FILE_SHARE_WRITE, nullptr, OPEN_EXISTING, 0, nullptr);
    if (!SetConsoleMode(out, ENABLE_PROCESSED_OUTPUT | ENABLE_WRAP_AT_EOL_OUTPUT |
                             ENABLE_VIRTUAL_TERMINAL_PROCESSING | DISABLE_NEWLINE_AUTO_RETURN)) return 2;
    int previous = 0;
    CONSOLE_SCREEN_BUFFER_INFO info{};
    while (GetConsoleScreenBufferInfo(out, &info)) {
        if (previous != info.dwSize.X) {
            std::string line = previous ? "\r\x1b[K" : "repeat\r\nrepeat\r\n\x1b[?2004h";
            previous = info.dwSize.X;
            Sleep(60);
            line += prompt;
            DWORD written = 0;
            if (!WriteConsoleA(out, line.data(), DWORD(line.size()), &written, nullptr)) return 3;
        }
        Sleep(10);
    }
    return 0;
}

static void testSshResize(const wchar_t *exe) {
    std::unique_ptr<std::remove_pointer_t<HWND>, decltype(&DestroyWindow)> receiver(
        CreateWindowExW(0, L"STATIC", L"", 0, 0, 0, 0, 0, HWND_MESSAGE, nullptr, nullptr, nullptr), DestroyWindow);
    check(receiver != nullptr, "create ConPTY notification window");
    Session session;
    int cols = 80;
    check(SUCCEEDED(session.start(L"remote-tests.exe --redraw", {80, 16}, nullptr, exe, nullptr, receiver.get())),
          "start ConPTY redraw fixture");
    std::unique_ptr<Grid, decltype(&xst_free)> owner(xst_new(cols, 16), xst_free);
    auto grid = owner.get();
    SshResize guard;
    const int length = int(sizeof(prompt) - 1);
    for (int width : {80, 23, 17, 12, 67, length, 24, 80}) {
        if (width != cols) {
            guard.begin(grid, cols, width);
            cols = width;
            xst_resize(grid, cols, 16);
            session.resize({SHORT(cols), 16});
        }
        auto start = GetTickCount64();
        auto last = start;
        bool notified = false;
        do {
            MSG msg{};
            if (!PeekMessageW(&msg, receiver.get(), Session::OutputReady, Session::OutputReady, PM_REMOVE)) {
                Sleep(10);
                continue;
            }
            std::string data;
            check(session.poll(data), "redraw fixture exited");
            check(!data.empty(), "duplicate ConPTY notification for an empty queue");
            notified = true;
            xst_feed(grid, reinterpret_cast<const uint8_t *>(data.data()), data.size());
            guard.onOutput(grid, cols, session);
            last = GetTickCount64();
        } while (GetTickCount64() - start < 3000 && (!notified || GetTickCount64() - last < 200));
        check(notified, "ConPTY output did not wake the window");
        uint32_t x, y;
        xst_cursor(grid, &x, &y);
        check(x == (length % width ? length % width : width - 1) && y == 2 + (length - 1) / width,
              "SSH resize left an extra prompt row or moved the cursor");
        std::string screen;
        xst_selection(grid, 0, (y + 1) * (cols + 1) - 1, &screen,
                      [](void *p, const uint8_t *s, size_t n) {
                          static_cast<std::string *>(p)->assign(reinterpret_cast<const char *>(s), n);
                      });
        check(screen.starts_with("repeat") && screen.find("repeat", 6) != screen.npos &&
              screen.find(prompt, 0, length - 1) != screen.npos &&
              screen.find("[qa@") == screen.rfind("[qa@"), "SSH resize changed repeated output or the prompt");
    }
    std::cout << "ConPTY redraw, repeated output and cursor checks passed\n";
}

static void testHostJson(const std::filesystem::path &file) {
    using namespace winrt::Windows::Data::Json;
    std::wstring error;
    check(remoteHosts(error).empty() && error.empty() && !std::filesystem::exists(file), "no hosts on first launch");
    const auto legacy = file.parent_path() / L"ssh-hosts.txt";
    const std::string old = R"("主机" "localhost" "alice" 22 "" "{0DEEDDC0-7099-43A1-B3C9-834B3C73A954}" "团队" "http://localhost:8080")";
    check(writeAtomic(legacy,old+"\nbroken"), "write invalid historical host");
    check(remoteHosts(error).empty() && !error.empty() && !std::filesystem::exists(file),
          "bad legacy data never produces a partial JSON file");
    check(writeAtomic(legacy,old+"\n"), "write legacy list");
    auto hosts = remoteHosts(error);
    check(error.empty() && hosts.size()==1 && hosts[0].id.size()==36 && hosts[0].name==L"主机" &&
          hosts[0].passwordRef==L"{0DEEDDC0-7099-43A1-B3C9-834B3C73A954}" && hosts[0].group==L"团队" &&
          readBytes(legacy)==old+"\n", "migrate hosts, preserving the credential reference and original file");
    auto document = JsonObject::Parse(winrt::to_hstring(readBytes(file)));
    auto entry = document.GetNamedArray(L"hosts").GetObjectAt(0);
    check(document.GetNamedNumber(L"version")==1 && entry.GetNamedString(L"passwordRef")==L"0DEEDDC0-7099-43A1-B3C9-834B3C73A954",
          "store UUID without braces");
    check(writeAtomic(legacy,"broken") && remoteHosts(error)==hosts && error.empty(), "JSON has priority over text");
    check(writeAtomic(file,R"({"version":1,"hosts":[]})") && remoteHosts(error).empty() && error.empty(),
          "empty JSON list must not re-import old hosts");
    auto fixture = std::filesystem::path(__FILE__).parent_path().parent_path().parent_path().parent_path() /
                   "tests/fixtures/ssh-hosts.json";
    check(writeAtomic(file,readBytes(fixture)), "copy cross-platform host fixture");
    hosts = remoteHosts(error);
    check(error.empty() && hosts.size()==1 && hosts[0].id==L"4533C526-132B-4F29-ABCB-6431B91BA242" &&
          hosts[0].host==L"dev.example.test" && hosts[0].name==L"开发机" && hosts[0].group==L"团队A" &&
          hosts[0].port==2222 && hosts[0].proxy==L"socks5://127.0.0.1:1080", "shared JSON host schema");
    auto snapshot = hosts[0];
    snapshot.id.clear();
    check(hostFromJson(hostJson(snapshot))==snapshot,"detached layout profile");
    for (const std::string &bad : {
        R"({"version":2,"hosts":[]})",
        R"({"version":1,"hosts":[{"host":"localhost","name":"a"}]})",
        R"({"version":1,"hosts":[{"id":"4533C526-132B-4F29-ABCB-6431B91BA242","name":"test","host":"localhost","port":22.5}]})",
        R"({"version":1,"hosts":[{"id":"4533C526-132B-4F29-ABCB-6431B91BA242","name":"test","host":"localhost","password":"bad"}]})",
        R"({"version":1,"hosts":[{"id":"4533C526-132B-4F29-ABCB-6431B91BA242","name":"a","host":"a"},{"id":"4533c526-132b-4f29-abcb-6431b91ba242","name":"b","host":"b"}]})"}) {
        check(writeAtomic(file,bad) && remoteHosts(error).empty() && !error.empty() &&
              !updateRemoteHost(nullptr,&snapshot).empty() && readBytes(file)==bad, "reject invalid hosts without overwriting");
    }
    check(writeAtomic(file,R"({"version":1,"hosts":[],"extra":5})"), "reset host fixture");
}

int wmain(int argc, wchar_t **argv) {
    if (argc == 2 && !wcscmp(argv[1], L"--redraw")) return redrawFixture();
    if (argc != 2 || _wputenv_s(L"XST_CONFIG_DIR", argv[1]))
        return 2;
    try {
        winrt::init_apartment();
        testSshResize(argv[0]);
        auto defaults=loadSettings();
        check(settingsPath()==std::filesystem::path(argv[1])/L"config.json","use the active configuration directory");
        check(!std::filesystem::exists(settingsPath()),"viewing the default settings must not write a file");
        check(saveSettings(defaults,false) && loadSettings()==defaults,"create the initial configuration on request");
        testConfig();
        testTerminalEnvironment(defaults);
        check(defaults.at(L"tray-icon")==L"true" && defaults.at(L"close-behavior")==L"close",
              "tray visible by default, close still exits");
        check(writeAtomic(settingsPath(),R"({"windows":{"trayIcon":false,"closeBehavior":"close"}})"),"disable tray");
        check(!saveSettings(defaults,false),"opening settings must not overwrite a file created by another instance");
        check(loadSettings().at(L"tray-icon")==L"false","honor hidden icon on startup");
        check(writeAtomic(settingsPath(),R"({"windows":{"trayIcon":false,"closeBehavior":"tray"}})"),"conflicting tray configuration");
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
        auto path = std::filesystem::path(argv[1]) / L"ssh-hosts.json";
        testHostJson(path);
        check(remoteHosts(error).empty() && error.empty(), "empty saved list");
        check(updateRemoteHost(nullptr, &host).empty(), "save");
        check(!updateRemoteHost(nullptr, &host).empty(), "duplicate");
        host.id=remoteHosts(error).at(0).id;
        check(host.id.size()==36 && winrt::Windows::Data::Json::JsonObject::Parse(winrt::to_hstring(readBytes(path))).GetNamedNumber(L"extra")==5,
              "assign stable host ID and preserve unknown properties");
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
        alias.id=host.id;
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
        check(readBytes(path).find("synthetic-test-only")==std::string::npos,"plaintext in profile");
        check(updateRemoteHost(&saved[0],nullptr).empty(),"remove password profile");
        check(!CredReadW(key.c_str(),CRED_TYPE_GENERIC,0,&record) && GetLastError()==ERROR_NOT_FOUND,"credential removed");
        alias.proxyUser=L"proxy-user";
        check(!saveHostForm(nullptr,alias,L"").empty(),"require new proxy password");
        check(saveHostForm(nullptr,alias,L"",L"proxy-fixture-only").empty(),"store proxy credentials");
        auto proxyHost=remoteHosts(error).at(0);
        auto proxyKey=L"xst/proxy/"+proxyHost.proxy+L"#"+proxyHost.proxyPasswordRef;
        check(CredReadW(proxyKey.c_str(),CRED_TYPE_GENERIC,0,&record)!=FALSE,"read proxy credentials");
        SecureZeroMemory(record->CredentialBlob,record->CredentialBlobSize);
        CredFree(record);
        check(readBytes(path).find("proxy-fixture-only")==std::string::npos,"proxy password in profile");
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
