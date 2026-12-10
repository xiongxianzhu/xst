#pragma once
#include <windows.h>
#include <functional>
#include <memory>
#include <string>
#include <vector>
#include "remote.hpp"

void startWinUI();
void stopWinUI();
struct WindowBar {
    std::function<void(size_t)> closeTab;
    virtual ~WindowBar() = default;
    virtual void resize(int width, int height) = 0;
    virtual void update(const std::vector<std::wstring> &titles, size_t selected, bool dark,
                        bool compact, bool remoteFiles) = 0;
    virtual void focus() = 0;
};
std::unique_ptr<WindowBar> makeWindowBar(HWND window, std::function<void(size_t)> select,
                                         std::function<void(size_t, size_t)> reorder,
                                         std::function<void(int)> command);
#include <map>
struct SettingsView {
    virtual ~SettingsView() = default;
    virtual bool flush() = 0;
    virtual void setAppIcon(const std::wstring &value) = 0;
    virtual void resize(int width, int height) = 0;
};
std::unique_ptr<SettingsView> makeSettingsView(
    HWND window, bool dark, bool rename, bool remotePage, const std::wstring &name,
    std::map<std::wstring, std::wstring> values, std::function<bool(const RemoteHost &)> connect,
    std::function<std::wstring(const std::map<std::wstring, std::wstring> &, const std::wstring &)> save);
bool winuiMessage(MSG &message);
