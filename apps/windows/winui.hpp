#pragma once
#include <windows.h>
#include <functional>
#include <map>
#include <memory>
#include <string>
#include <vector>
#include "remote.hpp"

#include <string_view>

void startWinUI();
bool glassEnabled();
bool clearWindowSurface(HWND window,bool enable);
namespace winrt::Microsoft::UI::Xaml::Controls { struct Control; }
void glassMenuItem(winrt::Microsoft::UI::Xaml::Controls::Control const &item);
void capsuleInput(winrt::Microsoft::UI::Xaml::Controls::Control const &control);
const wchar_t *interfaceFontFamily();
bool runSshPrompt(const wchar_t *host,const wchar_t *prompt,bool confirm,bool loginPassword,HANDLE parent,
                  std::function<bool(std::wstring_view)> answer);
void stopWinUI();
void closeTerminalWindows();
bool fadeDialogOnClose(HWND);
void prepareInitialFrame(HWND window);
void previewTerminalOpacity(int percent);
void previewImageStrength(int percent);
enum MenuCommand { MenuCloseWindow = 300, MenuCloseTab, MenuMinimize, MenuMaximize, MenuShortcuts, MenuAbout, MenuLargerFont, MenuSmallerFont, MenuCheckUpdate };
enum FindCommand { FindPrev=203, FindNext, FindCloseBar, FindReturn };
constexpr UINT FinishPaneTitle = WM_APP + 32;
struct PaneTitleEditor {
    virtual ~PaneTitleEditor() = default;
    virtual void place(RECT bounds)=0;
    virtual void focus()=0;
    virtual std::wstring value() const=0;
};
std::unique_ptr<PaneTitleEditor> makePaneTitleEditor(HWND host, UINT_PTR token, const std::wstring &title, bool dark);
constexpr UINT ToolLayoutChanged = WM_APP + 45;
struct ToolPanel {
    virtual ~ToolPanel() = default;
    bool left = false;
    virtual bool detached() const = 0;
    virtual bool resizingDock() const = 0;
    virtual void detach() = 0;
    virtual void reveal() = 0;
    virtual int place(int width, int top, int height, bool dark, bool visible, bool tabs, int maxWidth) = 0;
    virtual void track() = 0;
    virtual void sample(uint64_t active, const std::map<uint64_t,RemoteHost> &hosts) = 0;
};
std::unique_ptr<ToolPanel> makeToolPanel(HWND host,int action);
struct OutputSearchBar {
    static constexpr int barHeight = 36;
    virtual ~OutputSearchBar() = default;
    virtual void place(int x,int y,int width,int height)=0;
    virtual void setCount(const std::wstring &text,bool hasMatches)=0;
    virtual void focus()=0;
    virtual bool focused() const=0;
    virtual void theme(const std::map<std::wstring,std::wstring> &values)=0;
};
std::unique_ptr<OutputSearchBar> makeOutputSearchBar(HWND,const std::wstring &,std::function<void(std::wstring)>);
struct WindowBar {
    std::function<void(size_t)> closeTab;
    std::function<void(size_t, std::wstring)> renameTab;
    virtual ~WindowBar() = default;
    virtual void resize(int width, int height) = 0;
    virtual void update(const std::vector<std::wstring> &titles, size_t selected, bool dark,
                        bool compact, bool remoteFiles) = 0;
    virtual void setToolChecked(int id, bool checked) = 0;
    virtual void setBindings(const std::map<std::wstring, std::wstring> &values) = 0;
    virtual void showPaneMenu(POINT client,bool remoteFiles,const std::vector<RemoteHost> &hosts,
                              const std::wstring &error,std::function<void(int)> choose) = 0;
    virtual bool editingTitle() const = 0;
    virtual bool beginRename() = 0;
    virtual void focus() = 0;
};
std::unique_ptr<WindowBar> makeWindowBar(HWND window, std::function<void(size_t)> select,
                                         std::function<void(size_t, size_t)> reorder,
                                         std::function<void(int)> command);
#include <map>
struct SettingsView {
    virtual ~SettingsView() = default;
    virtual void syncPalette(const std::map<std::wstring,std::wstring> &values) = 0;
    virtual void setTheme(bool night) = 0;
    virtual void reveal() = 0;
    virtual bool captureShortcut(WPARAM key) = 0;
    virtual void confirm(const wchar_t *title,const std::wstring &question,const wchar_t *action,std::function<void()> accepted) = 0;
    virtual bool flush() = 0;
    virtual std::wstring saveError() const = 0;
    virtual void setAppIcon(const std::wstring &value) = 0;
    virtual void resize(int width, int height) = 0;
};
std::unique_ptr<SettingsView> makeSettingsView(
    HWND window, bool dark, bool rename, int initialSection, const std::wstring &name,
    std::map<std::wstring, std::wstring> values, std::function<bool(const RemoteHost &)> connect,
    std::function<std::wstring(const std::map<std::wstring, std::wstring> &, const std::wstring &)> save);
void closeAppPanel(HWND owner);
bool activateAppPanel(HWND owner);
bool helpPanelOpen(HWND owner);
void refreshAppPanel(HWND owner,const std::map<std::wstring,std::wstring> &config);
void showAppError(HWND owner,const wchar_t *title,const wchar_t *message);
void confirmAppAction(HWND owner,const wchar_t *title,const wchar_t *message,const wchar_t *action,
                      std::function<void(bool)> completion);
void showHelpWindow(HWND owner,bool updates,const std::map<std::wstring,std::wstring> &config);
bool winuiMessage(MSG &message);
