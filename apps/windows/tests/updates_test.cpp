#define NOMINMAX
#include "../updates.hpp"
#include <winrt/base.h>
#include <fstream>
#include <iostream>

static void check(bool condition,const char *message) {
    if (!condition) throw std::runtime_error(message);
}

int wmain(int argc,wchar_t **argv) {
    if (argc!=2) return 2;
    winrt::init_apartment();
    try {
        const std::wstring json=LR"({"tag_name":"v1.10.0","draft":false,"prerelease":false,"assets":[
            {"name":"xst-1.10.0-macos-arm64.dmg","size":1},
            {"name":"xst-1.10.0-windows-amd64.exe","size":3,
             "digest":"sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"}]})";
        auto release=updates::parseRelease(json,L"1.9.9");
        check(release.tag==L"v1.10.0" && release.size==3 && release.sha256.size()==64,"select amd64 installer");
        check(release.file==L"xst-1.10.0-windows-amd64.exe","current installer name");
        auto legacy=json;
        legacy.replace(legacy.find(L"amd64"),5,L"x64-setup");
        auto old=updates::parseRelease(legacy,L"1.9.9");
        check(old.file==L"xst-1.10.0-windows-x64-setup.exe" && old.sha256==release.sha256,"legacy installer");
        auto both=json;
        both.insert(both.find(L'[')+1,LR"({"name":"xst-1.10.0-windows-x64-setup.exe","size":2},)");
        auto chosen=updates::parseRelease(both,L"1.9.9");
        check(chosen.file==release.file && chosen.sha256==release.sha256,"prefer current installer");
        for (auto arch:{L"arm64",L"x64",L"amd64-setup"}) {
            auto wrong=json;
            wrong.replace(wrong.find(L"amd64"),5,arch);
            check(updates::parseRelease(wrong,L"1.9.9").sha256.empty(),"reject unexpected installer name");
        }
        check(updates::parseRelease(json,L"1.10.0").tag.empty(),"same version");
        check(updates::parseRelease(json,L"2.0.0").tag.empty(),"no downgrade");
        auto missing=json;
        missing.replace(missing.find(L"sha256:"),7,L"sha512:");
        check(updates::parseRelease(missing,L"1.0.0").sha256.empty(),"require SHA-256");
        auto invalid=json;
        invalid.replace(invalid.find(L"v1.10.0"),7,L"v1.10.0-beta");
        bool rejected=false;
        try { updates::parseRelease(invalid,L"1.0.0"); } catch (...) { rejected=true; }
        check(rejected,"reject non-stable tag");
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
