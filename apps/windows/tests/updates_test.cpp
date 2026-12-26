#define NOMINMAX
#include "../updates.hpp"
#include <winrt/base.h>
#include <fstream>
#include <iostream>
#include <stdexcept>

static void check(bool condition,const char *message) {
    if (!condition) throw std::runtime_error(message);
}

template<class F> static void rejected(F test,const char *message) {
    try { test(); } catch (const std::runtime_error &) { return; }
    throw std::runtime_error(message);
}

int wmain(int argc,wchar_t **argv) {
    if (argc!=2) return 2;
    winrt::init_apartment();
    try {
        const std::wstring page=L"https://github.com/xiongxianzhu/xst/releases/tag/v1.10.0";
        const std::wstring path=L"https://github.com/xiongxianzhu/xst/releases/download/v1.10.0/";
        const std::wstring name=L"xst-1.10.0-windows-amd64.exe";
        const std::wstring legacy=L"xst-1.10.0-windows-x64-setup.exe";
        const std::string hash="ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad";
        const std::string line=hash+"  xst-1.10.0-windows-amd64.exe\n";
        check(updates::releasePage()==L"https://github.com/xiongxianzhu/xst/releases/latest","public latest page");
        check(updates::releasePage(L"v1.10.0")==page,"public release notes");
        int requests=0;
        auto inspect=[&](const std::wstring &url) {
            ++requests;
            check(url==path+name,"only the version-pinned amd64 installer");
            return updates::InstallerInfo{3,line};
        };
        check(updates::resolveRelease(page,L"1.10.0",inspect).tag.empty(),"same version");
        check(updates::resolveRelease(page,L"2.0.0",inspect).tag.empty(),"no downgrade");
        for (auto invalid:{L"http://github.com/xiongxianzhu/xst/releases/tag/v1.10.0",
                           L"https://github.com.evil.invalid/xiongxianzhu/xst/releases/tag/v1.10.0",
                           L"https://github.com/other/xst/releases/tag/v1.10.0",
                           L"https://github.com/xiongxianzhu/xst/releases/latest",
                           L"https://github.com/xiongxianzhu/xst/releases/tag/1.10.0",
                           L"https://github.com/xiongxianzhu/xst/releases/tag/v1.010.0",
                           L"https://github.com/xiongxianzhu/xst/releases/tag/v1.10.0-beta",
                           L"https://github.com/xiongxianzhu/xst/releases/tag/v1.10.0/other"}) {
            rejected([&]{updates::resolveRelease(invalid,L"1.0.0",inspect);},"invalid release page");
        }
        check(!requests,"no asset requests before a newer stable version");
        auto release=updates::resolveRelease(page,L"1.9.9",inspect);
        check(requests==1 && release.tag==L"v1.10.0" && release.file==name && release.size==3 &&
              release.sha256==winrt::to_hstring(hash).c_str(),"prefer current installer and checksum");

        auto old=updates::resolveRelease(page,L"1.0.0",[&](const auto &url)->std::optional<updates::InstallerInfo> {
            if (url==path+name) return std::nullopt;
            check(url==path+legacy,"unexpected fallback");
            return updates::InstallerInfo{3,hash+"  xst-1.10.0-windows-x64-setup.exe\r\n"};
        });
        check(old.file==legacy && old.sha256==release.sha256,"legacy installer with CRLF");
        auto missing=updates::resolveRelease(page,L"1.0.0",[](const auto &){return std::nullopt;});
        check(!missing.tag.empty() && missing.file.empty() && !missing.size,"release without a Windows build");
        for (auto bytes:{0ULL,512ULL*1024*1024+1}) {
            rejected([&]{
                updates::resolveRelease(page,L"1.0.0",[&](const auto &){return updates::InstallerInfo{bytes,line};});
            },"invalid installer size");
        }
        for (auto bad:{std::string{},hash,hash+"  xst-1.10.0-windows-arm64.exe",
                       hash+"  xst-1.10.1-windows-amd64.exe",line+line,"x"+line.substr(1)}) {
            requests=0;
            auto invalid=updates::resolveRelease(page,L"1.0.0",[&](const auto &){
                ++requests;
                return updates::InstallerInfo{3,bad};
            });
            check(requests==1 && invalid.file==name && invalid.sha256.empty(),"reject bad or mismatched checksum");
            rejected([&]{updates::download(invalid,false,{});},"block unverified downloads");
        }
        auto wrong=release;
        wrong.file=L"xst-1.10.0-windows-arm64.exe";
        rejected([&]{updates::download(wrong,false,{});},"reject unexpected executable");
        rejected([&]{updates::check(L"1.0.0",true);},"cancelled check");
        updates::Package test;
        test.file=std::filesystem::path(argv[1])/L"checksum.fixture";
        std::ofstream(test.file,std::ios::binary)<<"abc";
        test.verified=CreateFileW(test.file.c_str(),GENERIC_READ,FILE_SHARE_READ,nullptr,OPEN_EXISTING,0,nullptr);
        check(updates::matchesInstaller(test.verified,release,false),"matching digest");
        check(!updates::matchesInstaller(test.verified,release,true),"cancelled");
        ++release.size;
        check(!updates::matchesInstaller(test.verified,release,false),"truncated payload");
        --release.size;
        release.sha256.front()=L'0';
        check(!updates::matchesInstaller(test.verified,release,false),"modified payload");
        std::cout<<"Update metadata and integrity checks passed\n";
    } catch (const std::exception &e) {
        std::cerr<<e.what()<<std::endl;
        return 1;
    } catch (...) {return 1;}
    return 0;
}
