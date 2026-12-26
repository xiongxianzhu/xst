#define NOMINMAX
#include "updates.hpp"
#include <shellapi.h>
#include <objbase.h>
#include <winhttp.h>
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Security.Cryptography.Core.h>
#include <winrt/Windows.Security.Cryptography.h>
#include <winrt/Windows.Storage.Streams.h>
#include <array>
#include <fstream>

#pragma comment(lib, "winhttp.lib")

namespace updates {
namespace fs = std::filesystem;
namespace crypto = winrt::Windows::Security::Cryptography;
using Uri = winrt::Windows::Foundation::Uri;
using Version = std::array<unsigned,3>;
static constexpr wchar_t releases[]=L"https://github.com/xiongxianzhu/xst/releases/";
static constexpr uint64_t maxInstallerSize=512ULL*1024*1024;

std::wstring releasePage(std::wstring_view tag) {
    return std::wstring(releases)+(tag.empty() ? L"latest" : L"tag/"+std::wstring(tag));
}

static std::wstring assetUrl(const std::wstring &tag,const std::wstring &file) {
    return std::wstring(releases)+L"download/"+tag+L"/"+file;
}

static Version version(std::wstring_view value) {
    Version result{};
    for (size_t i=0;i<result.size();++i) {
        size_t n=value.find_first_not_of(L"0123456789");
        if (n==value.npos) n=value.size();
        if (!n || n>9 || (n>1 && value.front()==L'0')) throw std::runtime_error("Invalid version");
        for (auto ch:value.substr(0,n)) result[i]=result[i]*10+unsigned(ch-L'0');
        value.remove_prefix(n);
        if (i+1<result.size()) {
            if (!value.starts_with(L".")) throw std::runtime_error("Invalid version");
            value.remove_prefix(1);
        }
    }
    if (!value.empty()) throw std::runtime_error("Invalid version");
    return result;
}

static std::array<std::wstring,2> installerNames(const std::wstring &number) {
    auto prefix=L"xst-"+number+L"-windows-";
    return {prefix+L"amd64.exe",prefix+L"x64-setup.exe"};
}

// The published .sha256 contains exactly one sha256sum record for this installer.
static std::wstring checksum(std::string_view line,const std::wstring &file) {
    if (line.ends_with('\n')) line.remove_suffix(1);
    if (line.ends_with('\r')) line.remove_suffix(1);
    if (line.size()!=66+file.size() || (line.substr(64,2)!="  " && line.substr(64,2)!=" *") ||
        line.substr(66)!=winrt::to_string(file)) return {};
    std::wstring hash;
    for (char c:line.substr(0,64)) {
        if (c>='A' && c<='F') c+=('a'-'A');
        if (!(c>='0' && c<='9') && !(c>='a' && c<='f')) return {};
        hash+=wchar_t(c);
    }
    return hash;
}

Release resolveRelease(std::wstring_view page,std::wstring_view current,const InspectInstaller &inspect) {
    // GitHub resolves /latest to the public stable release's canonical tag URL.
    const auto prefix=std::wstring(releases)+L"tag/";
    if (!page.starts_with(prefix+L"v")) throw std::runtime_error("Unexpected release page");
    auto tag=page.substr(prefix.size());
    auto number=tag.substr(1);
    if (version(number)<=version(current)) return {};
    Release release;
    release.tag=tag;
    for (const auto &file:installerNames(std::wstring(number))) {
        auto info=inspect(assetUrl(release.tag,file));
        if (!info) continue; // Only a missing installer permits trying the legacy name.
        if (!info->size || info->size>maxInstallerSize) throw std::runtime_error("Invalid installer size");
        release.file=file;
        release.size=info->size;
        release.sha256=checksum(info->checksum,file);
        break;
    }
    return release;
}

// Never use an executable URL supplied by release notes or other asset metadata.
// Only permit HTTPS redirects to GitHub's release storage.
using Internet = std::unique_ptr<void,decltype(&WinHttpCloseHandle)>;
struct Response {
    Uri uri;
    uint64_t length;
};
using Consumer = std::function<void(const char *,DWORD)>;

// Without a consumer, ask for headers only. A 404 is distinct from a failed request.
static std::optional<Response> fetch(Uri uri,const std::atomic_bool &cancel,uint64_t limit=0,
                                     const Consumer &consume={}) {
    Internet session(WinHttpOpen(L"xst-updater",WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY,
                                nullptr,nullptr,0),WinHttpCloseHandle);
    if (!session || !WinHttpSetTimeouts(session.get(),10000,15000,15000,30000))
        throw std::runtime_error("HTTP session failed");
    for (int redirects=0;redirects<=5 && !cancel;++redirects) {
        auto host=uri.Host();
        if (uri.SchemeName()!=L"https" || (uri.Port()!=443 && uri.Port()!=0) ||
            !uri.UserName().empty() || !uri.Password().empty() ||
            (!uri.AbsoluteUri().starts_with(releases) && host!=L"release-assets.githubusercontent.com" &&
             host!=L"objects.githubusercontent.com")) throw std::runtime_error("Unexpected redirect");
        Internet connection(WinHttpConnect(session.get(),host.c_str(),443,0),WinHttpCloseHandle);
        if (!connection) throw std::runtime_error("Connection failed");
        auto path=uri.Path()+uri.Query();
        Internet request(WinHttpOpenRequest(connection.get(),consume?L"GET":L"HEAD",path.c_str(),nullptr,nullptr,nullptr,
                                            WINHTTP_FLAG_SECURE|WINHTTP_FLAG_REFRESH),WinHttpCloseHandle);
        DWORD policy=WINHTTP_OPTION_REDIRECT_POLICY_NEVER;
        if (!request ||
            !WinHttpSetOption(request.get(),WINHTTP_OPTION_REDIRECT_POLICY,&policy,sizeof policy) ||
            !WinHttpSendRequest(request.get(),nullptr,0,nullptr,0,0,0) ||
            !WinHttpReceiveResponse(request.get(),nullptr)) throw std::runtime_error("Request failed");
        DWORD status=0, length=sizeof status;
        if (!WinHttpQueryHeaders(request.get(),WINHTTP_QUERY_STATUS_CODE|WINHTTP_QUERY_FLAG_NUMBER,
                                 nullptr,&status,&length,nullptr)) throw std::runtime_error("Missing HTTP status");
        if (status==301 || status==302 || status==303 || status==307 || status==308) {
            std::array<wchar_t,8192> location{};
            length=sizeof location;
            if (!WinHttpQueryHeaders(request.get(),WINHTTP_QUERY_LOCATION,nullptr,location.data(),&length,nullptr))
                throw std::runtime_error("Missing redirect");
            uri=uri.CombineUri(location.data());
            continue;
        }
        if (status==404) return std::nullopt;
        if (status!=200) throw std::runtime_error("HTTP "+std::to_string(status));
        if (!consume) {
            uint64_t bytes=0;
            length=sizeof bytes;
            if (!WinHttpQueryHeaders(request.get(),WINHTTP_QUERY_CONTENT_LENGTH|WINHTTP_QUERY_FLAG_NUMBER64,
                                     nullptr,&bytes,&length,nullptr)) bytes=0;
            return Response{uri,bytes};
        }
        std::array<char,65536> buffer;
        uint64_t total=0;
        while (!cancel) {
            DWORD count=0;
            if (!WinHttpReadData(request.get(),buffer.data(),DWORD(buffer.size()),&count))
                throw std::runtime_error("Interrupted download");
            if (!count) return Response{uri,total};
            total+=count;
            if (total>limit) throw std::runtime_error("Response too large");
            consume(buffer.data(),count);
        }
    }
    throw std::runtime_error("Cancelled or too many redirects");
}

Release check(std::wstring_view current,const std::atomic_bool &cancel) {
    auto latest=fetch(Uri(releasePage()),cancel);
    if (!latest) throw std::runtime_error("No public release");
    return resolveRelease(latest->uri.AbsoluteUri(),current,[&](const std::wstring &url)->std::optional<InstallerInfo> {
        auto installer=fetch(Uri(url),cancel);
        if (!installer) return std::nullopt;
        InstallerInfo info{installer->length,{}};
        fetch(Uri(url+L".sha256"),cancel,4096,[&](const char *bytes,DWORD n){info.checksum.append(bytes,n);});
        return info;
    });
}

Package::~Package() {
    if (verified!=INVALID_HANDLE_VALUE) CloseHandle(verified);
    if (!file.empty()) DeleteFileW(file.c_str());
    if (!directory.empty()) RemoveDirectoryW(directory.c_str());
}

bool matchesInstaller(HANDLE file,const Release &release,const std::atomic_bool &cancel) {
    LARGE_INTEGER length{};
    if (!GetFileSizeEx(file,&length) || uint64_t(length.QuadPart)!=release.size ||
        !SetFilePointerEx(file,{},nullptr,FILE_BEGIN)) return false;
    auto hash=crypto::Core::HashAlgorithmProvider::OpenAlgorithm(crypto::Core::HashAlgorithmNames::Sha256()).CreateHash();
    std::array<uint8_t,65536> buffer;
    uint64_t size=0;
    while (!cancel) {
        DWORD n=0;
        if (!ReadFile(file,buffer.data(),DWORD(buffer.size()),&n,nullptr)) return false;
        if (!n) break;
        hash.Append(crypto::CryptographicBuffer::CreateFromByteArray({buffer.data(),buffer.data()+n}));
        size+=n;
    }
    auto digest=crypto::CryptographicBuffer::EncodeToHexString(hash.GetValueAndReset());
    return !cancel && size==release.size && digest==release.sha256.c_str();
}

std::shared_ptr<Package> download(const Release &release,const std::atomic_bool &cancel,const Progress &progress) {
    if (cancel || release.sha256.size()!=64 || release.size==0 || release.size>maxInstallerSize ||
        !release.tag.starts_with(L"v"))
        throw std::runtime_error("Invalid installer metadata");
    const auto number=release.tag.substr(1);
    version(number);
    const auto [preferred,legacy]=installerNames(number);
    if (release.file!=preferred && release.file!=legacy) throw std::runtime_error("Invalid installer name");
    auto package=std::make_shared<Package>();
    GUID token{};
    winrt::check_hresult(CoCreateGuid(&token));
    auto dir=fs::temp_directory_path()/(L"xst-update-"+std::wstring(winrt::to_hstring(winrt::guid(token))));
    if (!fs::create_directory(dir)) throw std::runtime_error("Cannot create update directory");
    package->directory=dir;
    package->file=dir/L"download.part";
    std::ofstream output(package->file,std::ios::binary);
    output.exceptions(std::ios::failbit|std::ios::badbit);
    uint64_t total=0;
    int last=-1;
    auto url=assetUrl(release.tag,release.file);
    fetch(Uri(url),cancel,release.size,[&](const char *bytes,DWORD n){
        output.write(bytes,n);
        total+=n;
        int percent=int(total*100/release.size);
        if (last!=percent) progress(last=percent);
    });
    output.close();
    if (cancel || total!=release.size) throw std::runtime_error("Incomplete download");
    fs::rename(package->file,dir/release.file);
    package->file=dir/release.file;
    std::ofstream zone(package->file.wstring()+L":Zone.Identifier");
    zone<<"[ZoneTransfer]\nZoneId=3\n";
    zone.close();
    // Keep the verified file read-locked until the installer takes over.
    package->verified=CreateFileW(package->file.c_str(),GENERIC_READ,FILE_SHARE_READ,nullptr,OPEN_EXISTING,
                                   FILE_FLAG_SEQUENTIAL_SCAN,nullptr);
    if (!matchesInstaller(package->verified,release,cancel)) throw std::runtime_error("Integrity check failed");
    return package;
}

bool launch(const Package &package,HWND owner) {
    if (package.verified==INVALID_HANDLE_VALUE) return false;
    SHELLEXECUTEINFOW info{sizeof(info)};
    info.fMask=SEE_MASK_NOASYNC;
    info.hwnd=owner;
    info.lpFile=package.file.c_str();
    info.lpDirectory=package.directory.c_str();
    info.lpParameters=L"/NORESTART";
    info.nShow=SW_SHOWNORMAL;
    return ShellExecuteExW(&info)!=FALSE;
}
}
