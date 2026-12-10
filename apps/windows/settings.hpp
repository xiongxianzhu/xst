#pragma once
#include <algorithm>
#include <filesystem>
#include <fstream>
#include <map>
#include <set>
#include <shlobj.h>
#include <sstream>
#include <string>
#include <vector>

inline std::wstring wide(const char *p, int n) {
    int size = MultiByteToWideChar(CP_UTF8, 0, p, n, nullptr, 0);
    std::wstring result(size, 0);
    if (size)
        MultiByteToWideChar(CP_UTF8, 0, p, n, result.data(), size);
    return result;
}
inline std::string utf8(const std::wstring &s) {
    int size = WideCharToMultiByte(CP_UTF8, 0, s.data(), int(s.size()), nullptr, 0, nullptr, nullptr);
    std::string result(size, 0);
    if (size)
        WideCharToMultiByte(CP_UTF8, 0, s.data(), int(s.size()), result.data(), size, nullptr, nullptr);
    return result;
}
enum Action { Window, Tab, Horizontal, Vertical, Close, Next, Copy, Paste, Settings, Rename, FindOutput, SaveLayout, RestoreLayout, RemoteHosts, RemoteFiles, SplitLeft, SplitUp, ActionCount };
struct Binding {
    const wchar_t *id, *label, *key;
};
static const Binding actions[] = {{L"window", L"新建窗口", L"Ctrl+Shift+N"},
                                  {L"tab", L"新建标签", L"Ctrl+Shift+T"},
                                  {L"horizontal", L"左右分屏", L"Ctrl+Shift+D"},
                                  {L"vertical", L"上下分屏", L"Ctrl+Shift+E"},
                                  {L"close", L"关闭面板", L"Ctrl+Shift+W"},
                                  {L"next", L"下一个标签", L"Ctrl+Tab"},
                                  {L"copy", L"复制", L"Ctrl+Shift+C"},
                                  {L"paste", L"粘贴", L"Ctrl+Shift+V"},
                                  {L"settings", L"设置", L"Ctrl+,"},
                                  {L"rename", L"标签改名", L"F2"},
                                  {L"find", L"搜索历史输出", L"Ctrl+Shift+F"},
                                  {L"save-layout", L"保存当前布局", L"Ctrl+Shift+S"},
                                  {L"restore-layout", L"恢复已存布局", L"Ctrl+Shift+O"},
                                  {L"remote-hosts", L"远程主机", L""},
                                  {L"remote-files", L"远程文件", L""},
                                  {L"split-left", L"向左分屏", L""},
                                  {L"split-up", L"向上分屏", L""}};
struct Option {
    std::wstring key, label, value;
};
inline std::vector<Option> options() {
    std::vector<Option> items = {{L"appearance", L"外观（system / light / dark）", L"system"},
                                 {L"appIcon", L"应用图标（classic / cursor-cat）", L"cursor-cat"},
                                 {L"font", L"等宽字体", L"Consolas"},
                                 {L"size", L"字号", L"14"},
                                 {L"shell", L"Shell 命令行", L"powershell.exe -NoLogo"},
                                 {L"image-strength", L"图片强度", L"22"},
                                 {L"cursor-color", L"光标颜色", L"#CBA6F7"},
                                 {L"cursor-accent", L"跟随强调色", L"true"},
                                 {L"cursor-blink", L"光标闪烁", L"true"},
                                 {L"cursor", L"光标（bar / underline / block）", L"bar"},
                                 {L"opacity", L"不透明度（20–100%）", L"100"},
                                 {L"image", L"背景图片路径", L""},
                                 {L"dark-ansi", L"深色 ANSI（16 个十六进制色值）",
                                  L"20252B F48686 95CCA0 E5C489 8DAFE8 C6A2D8 83C8C0 D9DCE0 838C96 FFA2A2 "
                                  L"B2E8BA FFE0A4 AEC9FF E2BEF4 A4E4DD FFFFFF"},
                                 {L"light-ansi", L"浅色 ANSI（16 个十六进制色值）",
                                  L"262A31 AA3239 286A40 835E12 315E99 815394 226A70 C4C8CA 616A74 B93F47 "
                                  L"39774B 906917 496CA4 9066A1 35797F E3E5E7"}};
    for (const auto &a : actions)
        items.push_back({std::wstring(L"key.") + a.id, std::wstring(L"快捷键 · ") + a.label, a.key});
    return items;
}
using Values = std::map<std::wstring, std::wstring>;
inline std::filesystem::path settingsPath() {
    if (auto dir = _wgetenv(L"XST_CONFIG_DIR"); dir && *dir)
        return std::filesystem::path(dir) / L"settings.ini";
    PWSTR path = nullptr;
    if (FAILED(SHGetKnownFolderPath(FOLDERID_RoamingAppData, 0, nullptr, &path)))
        return {};
    std::filesystem::path dir(path);
    CoTaskMemFree(path);
    return dir / L"xst" / L"settings.ini";
}
inline Values loadSettings() {
    Values v;
    for (const auto &o : options())
        v[o.key] = o.value;
    std::set<std::wstring> configured;
    std::ifstream f(settingsPath(), std::ios::binary);
    for (std::string line; std::getline(f, line);) {
        if (!line.empty() && line.back() == '\r')
            line.pop_back();
        auto pos = line.find('=');
        if (pos == line.npos)
            continue;
        auto name = wide(line.data(), int(pos));
        if (v.count(name)) {
            v[name] = wide(line.data() + pos + 1, int(line.size() - pos - 1));
            if (name.rfind(L"key.", 0) == 0) configured.insert(name);
        }
    }
    if (v[L"appIcon"] != L"classic")
        v[L"appIcon"] = L"cursor-cat";
    // Keep bindings chosen before these actions existed.
    for (int i = FindOutput; i < ActionCount; ++i) {
        auto key = std::wstring(L"key.") + actions[i].id;
        if (!configured.count(key) && std::any_of(configured.begin(), configured.end(),
            [&](const auto &old) { return !_wcsicmp(v[old].c_str(), v[key].c_str()); }))
            v[key].clear();
    }
    return v;
}
inline bool writeAtomic(const std::filesystem::path &path, const std::string &bytes) {
    std::error_code ec;
    std::filesystem::create_directories(path.parent_path(), ec);
    if (ec)
        return false;
    wchar_t tmp[MAX_PATH];
    if (!GetTempFileNameW(path.parent_path().c_str(), L"xst", 0, tmp))
        return false;
    std::ofstream f(tmp, std::ios::binary);
    f << bytes;
    f.close();
    if (f && MoveFileExW(tmp, path.c_str(), MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH))
        return true;
    DeleteFileW(tmp);
    return false;
}
inline bool saveSettings(const Values &v) {
    std::ostringstream stream;
    for (const auto &[name, value] : v)
        stream << utf8(name) << '=' << utf8(value) << '\n';
    return writeAtomic(settingsPath(), stream.str());
}
inline std::wstring keyName(WPARAM vk) {
    std::wstring name;
    if (GetKeyState(VK_CONTROL) < 0)
        name += L"Ctrl+";
    if (GetKeyState(VK_SHIFT) < 0)
        name += L"Shift+";
    if (GetKeyState(VK_MENU) < 0)
        name += L"Alt+";
    if (vk == VK_TAB)
        return name + L"Tab";
    if (vk == VK_OEM_COMMA)
        return name + L",";
    if (vk >= VK_F1 && vk <= VK_F24)
        return name + L"F" + std::to_wstring(vk - VK_F1 + 1);
    if ((vk >= 'A' && vk <= 'Z') || (vk >= '0' && vk <= '9'))
        return name + wchar_t(vk);
    return {};
}

inline bool validShortcuts(const Values &values) {
    std::set<std::wstring> assigned;
    for (int i = 0; i < ActionCount; ++i) {
        auto value = values.at(std::wstring(L"key.") + actions[i].id);
        if (value.empty() && i >= FindOutput) continue;
        std::transform(value.begin(), value.end(), value.begin(),
                       [](wchar_t c) { return wchar_t(towupper(c)); });
        if (!assigned.insert(value).second)
            return false;
        for (const auto prefix : {L"CTRL+", L"SHIFT+", L"ALT+"}) {
            if (value.rfind(prefix, 0) == 0)
                value.erase(0, wcslen(prefix));
        }
        if (value == L"TAB" || value == L"," || (value.size() == 1 && iswalnum(value[0]) && value[0] < 128))
            continue;
        if (value.size() < 2 || value[0] != L'F')
            return false;
        int number = _wtoi(value.c_str() + 1);
        if (number < 1 || number > 24 || value != L"F" + std::to_wstring(number))
            return false;
    }
    return true;
}
