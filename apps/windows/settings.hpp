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
enum Action { Window, Tab, Horizontal, Vertical, Close, Next, Copy, Paste, Settings, Rename, FindOutput, SaveLayout, RestoreLayout, RemoteHosts, RemoteFiles, SplitLeft, SplitUp, PreviousTab, FirstTab, LastTab = FirstTab + 8, PreviousPane, NextPane, LargerFont, SmallerFont, CloseTab, NextMatch, PreviousMatch, MinimizeWindow, QuitApp, RenamePane, SelectAll, ResourceMonitor, OtpCodes, ActionCount };
struct Binding {
    const wchar_t *id, *label, *key;
    const wchar_t *legacy = nullptr;
};
static const Binding actions[] = {{L"window", L"新建窗口", L"Ctrl+N", L"Ctrl+Shift+N"},
                                  {L"tab", L"新建标签页", L"Ctrl+T", L"Ctrl+Shift+T"},
                                  {L"horizontal", L"左右分屏", L"Ctrl+D", L"Ctrl+Shift+D"},
                                  {L"vertical", L"上下分屏", L"Ctrl+Shift+D", L"Ctrl+Shift+E"},
                                  {L"close", L"关闭当前分屏", L"Ctrl+W", L"Ctrl+Shift+W"},
                                  {L"next", L"下一个标签", L"Ctrl+Alt+]", L"Ctrl+Tab"},
                                  {L"copy", L"复制", L"Ctrl+C", L"Ctrl+Shift+C"},
                                  {L"paste", L"粘贴", L"Ctrl+V", L"Ctrl+Shift+V"},
                                  {L"settings", L"设置", L"Ctrl+,"},
                                  {L"rename", L"标签改名", L"Ctrl+Shift+R", L"F2"},
                                  {L"find", L"搜索历史输出", L"Ctrl+F", L"Ctrl+Shift+F"},
                                  {L"save-layout", L"保存当前布局", L"Ctrl+Shift+S"},
                                  {L"restore-layout", L"恢复已存布局", L"Ctrl+Shift+O"},
                                  {L"remote-hosts", L"远程主机", L""},
                                  {L"remote-files", L"远程文件", L""},
                                  {L"split-left", L"向左分屏", L""},
                                  {L"split-up", L"向上分屏", L""},
                                  {L"previous", L"上一个标签", L"Ctrl+Alt+[", L"Ctrl+Shift+Tab"},
                                  {L"tab-1", L"第 1 个标签", L"Ctrl+1", L"Alt+1"},
                                  {L"tab-2", L"第 2 个标签", L"Ctrl+2", L"Alt+2"},
                                  {L"tab-3", L"第 3 个标签", L"Ctrl+3", L"Alt+3"},
                                  {L"tab-4", L"第 4 个标签", L"Ctrl+4", L"Alt+4"},
                                  {L"tab-5", L"第 5 个标签", L"Ctrl+5", L"Alt+5"},
                                  {L"tab-6", L"第 6 个标签", L"Ctrl+6", L"Alt+6"},
                                  {L"tab-7", L"第 7 个标签", L"Ctrl+7", L"Alt+7"},
                                  {L"tab-8", L"第 8 个标签", L"Ctrl+8", L"Alt+8"},
                                  {L"tab-9", L"最后一个标签", L"Ctrl+9", L"Alt+9"},
                                  {L"previous-pane", L"上一个分屏", L"Ctrl+[", L"Ctrl+Shift+["},
                                  {L"next-pane", L"下一个分屏", L"Ctrl+]", L"Ctrl+Shift+]"},
                                  {L"larger-font", L"放大字号", L"Ctrl++"},
                                  {L"smaller-font", L"缩小字号", L"Ctrl+-"},
                                  {L"close-tab", L"关闭当前标签页", L"Ctrl+Shift+W"},
                                  {L"find-next", L"下一个匹配项", L"Ctrl+G"},
                                  {L"find-previous", L"上一个匹配项", L"Ctrl+Shift+G"},
                                  {L"minimize", L"最小化", L"Ctrl+M"},
                                  {L"quit", L"退出 xst", L"Ctrl+Q"},
                                  {L"rename-pane", L"设置分屏标题", L""},
                                  {L"select-all", L"全选", L"Ctrl+A"},
                                  {L"resource-monitor", L"资源监控", L"Ctrl+Shift+M"},
                                  {L"otp", L"动态口令", L"Ctrl+Shift+K"}};
static_assert(sizeof(actions) / sizeof(actions[0]) == ActionCount);
enum class OptionGroup { Appearance, Palette, Terminal, Shortcuts };
struct Option {
    std::wstring key, label, value;
    OptionGroup group = OptionGroup::Appearance;
};
inline std::vector<Option> options() {
    std::vector<Option> items = {{L"appearance", L"外观（light / dark）", L"dark"},
                                 {L"appIcon", L"应用图标（classic / cursor-cat）", L"cursor-cat"},
                                 {L"font", L"等宽字体", L"Consolas"},
                                 {L"prompt-font-follow", L"提示符文字跟随字体", L"true"},
                                 {L"size", L"字号", L"14"},
                                 {L"shell", L"Shell 命令行", L"powershell.exe -NoLogo", OptionGroup::Terminal},
                                 {L"image-strength", L"图片强度", L"10"},
                                 {L"cursor-color", L"光标颜色", L"#CBA6F7"},
                                 {L"cursor-accent", L"跟随强调色", L"true"},
                                 {L"confirm-running", L"关闭时提醒正在运行的程序", L"true", OptionGroup::Terminal},
                                 {L"completion", L"命令完成提醒", L"silent", OptionGroup::Terminal},
                                 {L"cursor-blink", L"光标闪烁", L"true"},
                                 {L"cursor", L"光标（bar / underline / block）", L"bar"},
                                 {L"close-behavior", L"关闭终端窗口时", L"close"},
                                 {L"tray-icon", L"显示托盘图标", L"true"},
                                 {L"opacity", L"不透明度（20–100%）", L"50"},
                                 {L"image", L"背景图片路径", L""},
                                 {L"dark-background", L"背景", L"#1E1E2E", OptionGroup::Palette},
                                 {L"dark-foreground", L"正文", L"#CDD6F4", OptionGroup::Palette},
                                 {L"dark-accent", L"强调色", L"#CBA6F7", OptionGroup::Palette},
                                 {L"light-background", L"背景", L"#EFF1F5", OptionGroup::Palette},
                                 {L"light-foreground", L"正文", L"#4C4F69", OptionGroup::Palette},
                                 {L"light-accent", L"强调色", L"#8839EF", OptionGroup::Palette},
                                 {L"dark-ansi", L"深色 ANSI（16 个十六进制色值）",
                                  L"20252B F38BA8 A6E3A1 F9E2AF 89B4FA CBA6F7 83C8C0 D9DCE0 838C96 FFA2A2 "
                                  L"B2E8BA FFE0A4 AEC9FF E2BEF4 A4E4DD FFFFFF", OptionGroup::Palette},
                                 {L"light-ansi", L"浅色 ANSI（16 个十六进制色值）",
                                  L"262A31 D20F39 40A02B DF8E1D 1E66F5 8839EF 226A70 C4C8CA 616A74 B93F47 "
                                  L"39774B 906917 496CA4 9066A1 35797F E3E5E7", OptionGroup::Palette}};
    for (const auto &a : actions)
        items.push_back({std::wstring(L"key.") + a.id, std::wstring(L"快捷键 · ") + a.label, a.key, OptionGroup::Shortcuts});
    return items;
}
using Values = std::map<std::wstring, std::wstring>;
inline void normalizeTraySettings(Values &v) {
    if (v.at(L"close-behavior") != L"tray") v[L"close-behavior"] = L"close";
    if (v.at(L"close-behavior") == L"tray" || v.at(L"tray-icon") != L"false")
        v[L"tray-icon"] = L"true";
}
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
    bool aligned=false;
    std::set<std::wstring> configured;
    std::ifstream f(settingsPath(), std::ios::binary);
    for (std::string line; std::getline(f, line);) {
        if (!line.empty() && line.back() == '\r')
            line.pop_back();
        auto pos = line.find('=');
        if (pos == line.npos)
            continue;
        auto name = wide(line.data(), int(pos));
        if (name==L"shortcut-layout") aligned=line.substr(pos+1)=="2";
        if (v.count(name)) {
            v[name] = wide(line.data() + pos + 1, int(line.size() - pos - 1));
            if (name.rfind(L"key.", 0) == 0) configured.insert(name);
        }
    }
    normalizeTraySettings(v);
    if (v[L"appearance"] != L"light") v[L"appearance"] = L"dark";
    if (v[L"appIcon"] != L"classic")
        v[L"appIcon"] = L"cursor-cat";
    // Old files persisted the defaults too. Reserve explicit overrides first,
    // then assign free defaults in order (Ctrl+Shift+D changed direction).
    for (const auto &a : actions) {
        auto key = std::wstring(L"key.") + a.id;
        if (!aligned && a.legacy && !_wcsicmp(v[key].c_str(), a.legacy))
            configured.erase(key);
    }
    auto available = [&](const wchar_t *binding) {
        return binding && *binding && std::none_of(configured.begin(), configured.end(),
            [&](const auto &name) { return !_wcsicmp(v[name].c_str(), binding); });
    };
    for (const auto &a : actions) {
        auto key = std::wstring(L"key.") + a.id;
        if (configured.count(key)) continue;
        v[key] = available(a.key) ? a.key : available(a.legacy) ? a.legacy : L"";
        configured.insert(key);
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
    stream << "shortcut-layout=2\n";
    for (const auto &[name, value] : v)
        stream << utf8(name) << '=' << utf8(value) << '\n';
    return writeAtomic(settingsPath(), stream.str());
}
// Some IMEs return VK_PROCESSKEY again instead of the original punctuation.
// Use the active keyboard layout, not a hard-coded US physical key position.
inline bool imeComma(UINT original, LPARAM keyData) {
    if (original == VK_OEM_COMMA) return true;
    if (original && original != VK_PROCESSKEY) return false;
    UINT scan = (keyData >> 16) & 0xff;
    if (keyData & (1L << 24)) scan |= 0xe000;
    return scan && MapVirtualKeyExW(scan, MAPVK_VSC_TO_VK_EX, GetKeyboardLayout(0)) == VK_OEM_COMMA;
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
    if (vk == VK_OEM_PLUS) return name + L"=";
    if (vk == VK_ADD) return name + L"+";
    if (vk == VK_OEM_MINUS || vk == VK_SUBTRACT) return name + L"-";
    if (vk == VK_OEM_4) return name + L"[";
    if (vk == VK_OEM_6) return name + L"]";
    if (vk == VK_OEM_COMMA)
        return name + L",";
    if (vk >= VK_F1 && vk <= VK_F24)
        return name + L"F" + std::to_wstring(vk - VK_F1 + 1);
    if ((vk >= 'A' && vk <= 'Z') || (vk >= '0' && vk <= '9'))
        return name + wchar_t(vk);
    return {};
}

inline int shortcutAction(const Values &values, const std::wstring &name, bool hasSelection) {
    if (name.empty()) return -1;
    for (int i = 0; i < ActionCount; ++i) {
        if (_wcsicmp(name.c_str(),values.at(std::wstring(L"key.") + actions[i].id).c_str())) continue;
        // Preserve the shell's interrupt even when Ctrl+C is the copy shortcut.
        if (i==Copy && name==L"Ctrl+C" && !hasSelection) return -1;
        return i;
    }
    if ((name==L"Ctrl+=" || name==L"Ctrl+Shift+=") &&
        !_wcsicmp(values.at(L"key.larger-font").c_str(),actions[LargerFont].key)) return LargerFont;
    if (name==actions[Paste].legacy && !_wcsicmp(values.at(L"key.paste").c_str(),actions[Paste].key)) return Paste;
    return -1;
}

inline std::wstring settingProblem(const std::wstring &key, const std::wstring &value) {
    if (key == L"font" && value.empty()) return L"等宽字体不能为空。";
    if (key == L"shell" && value.find_first_not_of(L" \t") == value.npos) return L"启动命令不能为空。";
    if (key == L"size" || key == L"opacity" || key == L"image-strength") {
        wchar_t *end = nullptr;
        long number = wcstol(value.c_str(), &end, 10);
        int min = key == L"size" ? 6 : key == L"opacity" ? 20 : 0;
        int max = key == L"size" ? 72 : 100;
        if (end == value.c_str() || *end || number < min || number > max) {
            std::wstring label = key == L"size" ? L"字号" : key == L"opacity" ? L"窗口不透明度" : L"图片强度";
            return label + L"应为 " + std::to_wstring(min) + L" 到 " + std::to_wstring(max) + L" 的整数。";
        }
    }
    if (key == L"appearance" && value != L"light" && value != L"dark") return L"请选择浅色或深色主题。";
    if (key == L"appIcon" && value != L"classic" && value != L"cursor-cat") return L"请选择有效的应用图标。";
    if (key == L"cursor" && value != L"bar" && value != L"block" && value != L"underline") return L"请选择有效的光标形状。";
    if ((key == L"cursor-color" || key.ends_with(L"-background") || key.ends_with(L"-foreground") || key==L"dark-accent" || key==L"light-accent") && (value.size() != 7 || value[0] != L'#' ||
        value.find_first_not_of(L"0123456789abcdefABCDEF",1) != value.npos)) return L"颜色应为 # 加六位十六进制数。";
    if (key == L"dark-ansi" || key == L"light-ansi") {
        std::wistringstream stream(value);
        std::wstring word;
        int count = 0;
        while (stream >> word && word.size() == 6 && word.find_first_not_of(L"0123456789abcdefABCDEF") == word.npos) ++count;
        if (count != 16 || !stream.fail())
            return key == L"dark-ansi" ? L"深色调色板需要 16 个六位颜色值。" : L"浅色调色板需要 16 个六位颜色值。";
    }
    return {};
}

inline bool validShortcuts(const Values &values) {
    std::set<std::wstring> assigned;
    for (int i = 0; i < ActionCount; ++i) {
        auto value = values.at(std::wstring(L"key.") + actions[i].id);
        if (value.empty()) continue;
        std::transform(value.begin(), value.end(), value.begin(),
                       [](wchar_t c) { return wchar_t(towupper(c)); });
        if (!assigned.insert(value).second)
            return false;
        for (const auto prefix : {L"CTRL+", L"SHIFT+", L"ALT+"}) {
            if (value.rfind(prefix, 0) == 0)
                value.erase(0, wcslen(prefix));
        }
        if (value == L"+" || value == L"=" || value == L"-" || value == L"TAB" || value == L"," || value == L"[" || value == L"]" || (value.size() == 1 && iswalnum(value[0]) && value[0] < 128))
            continue;
        if (value.size() < 2 || value[0] != L'F')
            return false;
        int number = _wtoi(value.c_str() + 1);
        if (number < 1 || number > 24 || value != L"F" + std::to_wstring(number))
            return false;
    }
    return true;
}
