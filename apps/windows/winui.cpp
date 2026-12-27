#define NOMINMAX
#include "winui.hpp"
#include "chrome.hpp"
#include <MddBootstrap.h>
#include "../common/colors.h"
#include <dwrite_1.h>
#include <dwmapi.h>
#include "xst_version.h"
#include "updates.hpp"
#include <array>
#include <thread>
#include <cmath>
#include <commdlg.h>
#include <commctrl.h>
#include <shlwapi.h>
#include <shcore.h>
#include <winrt/Windows.Storage.Streams.h>
#include <winrt/Windows.Storage.h>
#include <winrt/Windows.ApplicationModel.DataTransfer.h>
#include <winrt/Windows.System.h>
#include <winrt/Windows.UI.Composition.h>
#include "glass.hpp"
#undef GetCurrentTime
#include <winrt/Windows.Foundation.Collections.h>
#include <winrt/Windows.Graphics.h>
#include "glass_mask.hpp"
#include <windows.graphics.interop.h>
#include <winrt/Windows.UI.h>
#include <winrt/Microsoft.UI.Dispatching.h>
#include <winrt/Microsoft.UI.Input.h>
#include <winrt/Microsoft.UI.Content.h>
#include <winrt/Microsoft.UI.Composition.h>
#include <winrt/Windows.UI.ViewManagement.h>
#include <winrt/Microsoft.UI.Windowing.h>
#include <winrt/Microsoft.UI.Xaml.Hosting.h>
#include <winrt/Microsoft.UI.Xaml.XamlTypeInfo.h>
#include <winrt/Microsoft.UI.Xaml.Markup.h>
#include <winrt/Windows.UI.Xaml.Interop.h>
#include <winrt/Microsoft.UI.Xaml.Controls.h>
#include <winrt/Microsoft.UI.Xaml.Controls.Primitives.h>
#include <winrt/Microsoft.UI.Xaml.Input.h>
#include <winrt/Microsoft.UI.Xaml.Media.h>
#include <winrt/Microsoft.UI.Xaml.Media.Imaging.h>
#include <winrt/Microsoft.UI.Xaml.Automation.h>
#include <winrt/Microsoft.UI.Xaml.Automation.Peers.h>
#include <winrt/Microsoft.UI.Xaml.Automation.Provider.h>
#include <winrt/Microsoft.UI.Interop.h>
#include "settings.hpp"
#include "session_environment.hpp"
#include "proxy_test.hpp"
#include "error_dialog.hpp"
#include "icon_resources.h"
#include "remote_ids.h"
using namespace winrt;
namespace X = Microsoft::UI::Xaml;
namespace C = X::Controls;
namespace M = X::Media;
using Microsoft::UI::Dispatching::DispatcherQueueController;

const wchar_t *interfaceFontFamily() {
    static const wchar_t *family=[] {
        com_ptr<IDWriteFactory> factory;
        com_ptr<IDWriteFontCollection> fonts;
        if (SUCCEEDED(DWriteCreateFactory(DWRITE_FACTORY_TYPE_SHARED,__uuidof(IDWriteFactory),
                                         reinterpret_cast<IUnknown **>(factory.put()))) &&
            SUCCEEDED(factory->GetSystemFontCollection(fonts.put()))) {
            for (auto name : {L"PingFang SC",L"苹方-简",L"Microsoft YaHei UI"}) {
                UINT32 index=0;
                BOOL found=FALSE;
                if (SUCCEEDED(fonts->FindFamilyName(name,&index,&found)) && found) return name;
            }
        }
        return L"Segoe UI";
    }();
    return family;
}

// WinUI's clear/reveal buttons have a wide hit area. Keep it, but centre the
// visible background in a square instead of stretching the capsule radius.
static void arrangeInput(C::Control const &field, const wchar_t *part) {
    field.ApplyTemplate();
    if (!M::VisualTreeHelper::GetChildrenCount(field)) return;
    auto root=M::VisualTreeHelper::GetChild(field,0).try_as<X::FrameworkElement>();
    if (!root) return;
    // Collapsed fields may load before WinUI creates their template. At the
    // first nonzero layout both the text host and placeholder are available.
    for (auto name : {L"ContentElement",L"PlaceholderTextContentPresenter"})
        if (auto child=root.FindName(name).try_as<X::FrameworkElement>())
            child.VerticalAlignment(X::VerticalAlignment::Center);
    auto button=root.FindName(part).try_as<C::Control>();
    if (!button) return;
    button.ApplyTemplate();
    if (!M::VisualTreeHelper::GetChildrenCount(button)) return;
    auto grid=M::VisualTreeHelper::GetChild(button,0).try_as<C::Grid>();
    if (!grid) return;
    double side=std::clamp(field.ActualHeight()-8.,20.,28.);
    grid.Margin({0,0,0,0});
    grid.Width(side);
    grid.Height(side);
    grid.HorizontalAlignment(X::HorizontalAlignment::Center);
    grid.VerticalAlignment(X::VerticalAlignment::Center);
    grid.CornerRadius({side/2,side/2,side/2,side/2});
}

static constexpr X::CornerRadius menuCorners{6,6,6,6};

// Use the arranged height, including text scaling, rather than a fixed radius.
void capsuleInput(C::Control const &control) {
    control.BorderThickness({0,0,0,0});
    auto padding=control.Padding();
    padding.Left=std::max(padding.Left,12.);
    padding.Right=std::max(padding.Right,12.);
    if (control.try_as<C::TextBox>() || control.try_as<C::PasswordBox>()) {
        control.VerticalContentAlignment(X::VerticalAlignment::Center);
        padding.Top = padding.Bottom = 0;
    }
    if (auto box=control.try_as<C::ComboBox>()) {
        // Keep the closed field pill-shaped. Only the popup and its rows share menu corners.
        box.Resources().Insert(box_value(L"OverlayCornerRadius"),box_value(menuCorners));
        if (!Windows::UI::ViewManagement::AccessibilitySettings().HighContrast())
            box.Resources().Insert(box_value(L"ComboBoxDropdownBorderThickness"),box_value(X::Thickness{}));
        auto resources=X::Application::Current().Resources();
        auto key=box_value(L"DefaultComboBoxItemStyle");
        if (resources.HasKey(key)) {
            X::Style rows(xaml_typename<C::ComboBoxItem>());
            rows.BasedOn(resources.Lookup(key).as<X::Style>());
            rows.Setters().Append(X::Setter(C::Control::CornerRadiusProperty(),box_value(menuCorners)));
            box.ItemContainerStyle(rows);
        }
    }
    control.Padding(padding);
    control.SizeChanged([](auto const &sender,auto const &args) {
        auto size=args.NewSize();
        double radius=std::min(size.Width,size.Height)*.5;
        auto input=sender.template as<C::Control>();
        input.CornerRadius({radius,radius,radius,radius});
        if (input.template try_as<C::TextBox>()) arrangeInput(input,L"DeleteButton");
        if (input.template try_as<C::PasswordBox>()) arrangeInput(input,L"RevealButton");
    });
}

bool glassEnabled() {
    return !Windows::UI::ViewManagement::AccessibilitySettings().HighContrast() &&
        Windows::UI::ViewManagement::UISettings().AdvancedEffectsEnabled();
}

// Empty region: enable per-pixel alpha without applying blur to any pixels.
bool clearWindowSurface(HWND window,bool enable) {
    MARGINS margins=enable ? MARGINS{-1,-1,-1,-1} : MARGINS{};
    if (FAILED(DwmExtendFrameIntoClientArea(window,&margins))) return false;
    DWM_BLURBEHIND surface{};
    surface.dwFlags=DWM_BB_ENABLE | DWM_BB_BLURREGION;
    surface.fEnable=enable;
    surface.hRgnBlur=CreateRectRgn(0,0,0,0);
    if (!surface.hRgnBlur) return false;
    HRESULT result=DwmEnableBlurBehindWindow(window,&surface);
    DeleteObject(surface.hRgnBlur);
    return SUCCEEDED(result);
}

static bool motionEnabled() {
    return Windows::UI::ViewManagement::UISettings().AnimationsEnabled() &&
           !Windows::UI::ViewManagement::AccessibilitySettings().HighContrast();
}

// Animate only the compositor surface. Layout, focus and hit testing are final
// before the first frame, and a new transition replaces the previous one.
void revealContent(X::UIElement const &element, std::chrono::milliseconds duration) {
    auto visual=X::Hosting::ElementCompositionPreview::GetElementVisual(element);
    if (!motionEnabled()) {
        visual.StopAnimation(L"Opacity");
        visual.Opacity(1.f);
        return;
    }
    auto comp=visual.Compositor();
    auto fade=comp.CreateScalarKeyFrameAnimation();
    fade.Duration(duration);
    fade.InsertKeyFrame(0.f,.74f);
    fade.InsertKeyFrame(1.f,1.f,comp.CreateCubicBezierEasingFunction({.2f,0.f},{.2f,1.f}));
    visual.StartAnimation(L"Opacity",fade);
}

static void confirmIcon(C::Image const &mark) {
    if (!motionEnabled()) return;
    auto visual=X::Hosting::ElementCompositionPreview::GetElementVisual(mark);
    if (!visual) return;
    visual.CenterPoint({float(mark.Width()/2),float(mark.Height()/2),0.f});
    auto comp=visual.Compositor();
    auto pulse=comp.CreateVector3KeyFrameAnimation();
    pulse.Duration(std::chrono::milliseconds(180));
    auto ease=comp.CreateCubicBezierEasingFunction({.2f,0.f},{.3f,1.f});
    pulse.InsertKeyFrame(0.f,{.94f,.94f,1.f});
    pulse.InsertKeyFrame(.65f,{1.025f,1.025f,1.f},ease);
    pulse.InsertKeyFrame(1.f,{1.f,1.f,1.f},ease);
    visual.StartAnimation(L"Scale",pulse);
}

struct HostApplication : X::ApplicationT<HostApplication, X::Markup::IXamlMetadataProvider> {
    X::XamlTypeInfo::XamlControlsXamlMetaDataProvider provider;
    auto GetXamlType(const Windows::UI::Xaml::Interop::TypeName &t) { return provider.GetXamlType(t); }
    auto GetXamlType(const hstring &t) { return provider.GetXamlType(t); }
    void OnLaunched(X::LaunchActivatedEventArgs const &) {
        Resources().MergedDictionaries().Append(C::XamlControlsResources{});
    }
    auto GetXmlnsDefinitions() { return provider.GetXmlnsDefinitions(); }
};
static com_ptr<HostApplication> application;
static DispatcherQueueController dispatcher{nullptr};
static X::Hosting::WindowsXamlManager manager{nullptr};
void startWinUI() try {
    check_hresult(MddBootstrapInitialize(0x00020007, nullptr, PACKAGE_VERSION{}));
    dispatcher = DispatcherQueueController::CreateOnCurrentThread();
    application = make_self<HostApplication>();

    manager = X::Hosting::WindowsXamlManager::InitializeForCurrentThread();
        auto uiFont=M::FontFamily(interfaceFontFamily());
        for (auto role : {L"ContentControlThemeFontFamily",L"TextControlThemeFontFamily"})
            application->Resources().Insert(box_value(hstring(role)),uiFont);
} catch (const hresult_error &e) {
    fwprintf(stderr, L"WinUI startup: %08x %ls\n", int(e.code()), e.message().c_str());
    throw;
}
namespace { void stopUpdates(); }
void stopWinUI() {
    stopUpdates();
    stopGlass();
    application = nullptr;
    if (manager) {
        manager.Close();
        manager = nullptr;
    }
    if (dispatcher) {
        dispatcher.ShutdownQueue();
        dispatcher = nullptr;
    }
    MddBootstrapShutdown();
}

// Both entry points share an operation. Closing a view only removes its UI;
// the installer is never launched by a network completion callback.
namespace {
enum class UpdateStep { Idle, Checking, CheckFailed, Available, Downloading, Cancelling, Ready, Launching };
struct UpdateView {
    weak_ref<C::Button> action;
    weak_ref<C::TextBlock> status;
    weak_ref<C::HyperlinkButton> notes;
    weak_ref<C::ProgressBar> progress;
};
struct UpdateState {
    UpdateStep step=UpdateStep::Idle;
    updates::Release release;
    std::shared_ptr<updates::Package> package;
    std::shared_ptr<std::atomic_bool> cancel;
    std::wstring message;
    int percent=0;
    std::vector<UpdateView> views;
    std::vector<weak_ref<C::Button>> indicators;
};
static UpdateState update;

static void paintUpdates() {
    const auto step=update.step;
    bool transferring=step==UpdateStep::Downloading || step==UpdateStep::Cancelling;
    const wchar_t *action=L"检查更新";
    if (step==UpdateStep::Available) action=L"后台下载";
    if (transferring) action=L"取消下载";
    if (step==UpdateStep::Ready) action=L"退出并安装";
    if (step==UpdateStep::Launching) action=L"正在启动…";
    std::erase_if(update.indicators,[&](auto const &ref) {
        auto indicator=ref.get();
        if (!indicator) return true;
        bool ready=step==UpdateStep::Ready || step==UpdateStep::Launching;
        bool show=transferring || ready;
        auto ring=indicator.Content().template as<C::ProgressRing>();
        ring.IsActive(show);
        ring.Value(ready?100:update.percent);
        indicator.Visibility(show?X::Visibility::Visible:X::Visibility::Collapsed);
        if (show) {
            X::Automation::AutomationProperties::SetName(indicator,update.message);
            C::ToolTipService::SetToolTip(indicator,box_value(hstring(update.message)));
        }
        return false;
    });
    std::erase_if(update.views,[&](auto const &view) {
        auto button=view.action.get();
        auto status=view.status.get();
        auto link=view.notes.get();
        auto bar=view.progress.get();
        if (!button || !status || !link || !bar) return true;
        button.Content(box_value(hstring(action)));
        button.IsEnabled(step!=UpdateStep::Checking && step!=UpdateStep::Cancelling && step!=UpdateStep::Launching);
        status.Text(update.message);
        status.Visibility(update.message.empty()?X::Visibility::Collapsed:X::Visibility::Visible);
        bar.IsIndeterminate(step==UpdateStep::Checking);
        bar.Value(update.percent);
        bar.Visibility((transferring || step==UpdateStep::Checking) ? X::Visibility::Visible : X::Visibility::Collapsed);
        bool showLink=step==UpdateStep::CheckFailed || (!update.release.tag.empty() && !transferring);
        if (showLink) {
            link.Content(box_value(hstring(update.release.tag.empty()?L"打开发布页":L"发布说明")));
            link.NavigateUri(Windows::Foundation::Uri(updates::releasePage(update.release.tag)));
        }
        link.Visibility(showLink ? X::Visibility::Visible : X::Visibility::Collapsed);
        return false;
    });
}

static fire_and_forget runUpdate(bool download) {
    auto ui=Microsoft::UI::Dispatching::DispatcherQueue::GetForCurrentThread();
    auto cancel=std::make_shared<std::atomic_bool>(false);
    update.cancel=cancel;
    update.percent=0;
    update.step=download ? UpdateStep::Downloading : UpdateStep::Checking;
    if (!download) update.release={};
    update.message=download ? L"正在准备下载…" : L"正在检查…";
    auto release=update.release;
    paintUpdates();
    co_await resume_background();
    std::shared_ptr<updates::Package> package;
    bool failed=false;
    try {
        if (!download) release=updates::check(XST_VERSION,*cancel);
        else package=updates::download(release,*cancel,[&](int percent) {
            ui.TryEnqueue([percent,cancel] {
                if (update.cancel!=cancel || *cancel || update.step!=UpdateStep::Downloading) return;
                update.percent=percent;
                update.message=percent==100 ? L"正在校验 SHA-256…" :
                    L"正在下载 "+update.release.tag+L" · "+std::to_wstring(percent)+L"%";
                paintUpdates();
            });
        });
    } catch (...) {failed=true;}
    try {
        ui.TryEnqueue([release,package,cancel,failed,download] {
            if (update.cancel!=cancel) return;
            update.cancel.reset();
            update.step=UpdateStep::Idle;
            if (download) {
                update.step=UpdateStep::Available;
                if (*cancel) update.message=L"已取消下载";
                else if (failed) update.message=L"下载或校验失败，请重试或前往发布页。";
                else {
                    update.package=package;
                    update.step=UpdateStep::Ready;
                    update.message=release.tag+L" 已通过校验，可稍后安装";
                }
            } else if (failed) {
                update.step=UpdateStep::CheckFailed;
                update.message=L"无法确认最新版本，请重试或打开发布页。";
            } else {
                update.release=release;
                if (release.tag.empty()) update.message=L"当前已是最新版本";
                else if (!release.size) update.message=L"新版尚未提供 Windows 安装包";
                else if (release.sha256.empty()) update.message=L"安装包校验信息缺失或无效，请查看发布页。";
                else {
                    update.step=UpdateStep::Available;
                    update.message=L"发现 "+release.tag+L" · "+std::to_wstring((release.size+1048575)/1048576)+L" MiB";
                }
            }
            paintUpdates();
        });
    } catch (const hresult_error &) { /* The UI dispatcher is shutting down. */ }
}

static void updateAction(HWND owner) {
    switch (update.step) {
    case UpdateStep::Idle:
    case UpdateStep::CheckFailed: runUpdate(false); break;
    case UpdateStep::Available: runUpdate(true); break;
    case UpdateStep::Downloading:
        *update.cancel=true;
        update.step=UpdateStep::Cancelling;
        update.message=L"正在取消…";
        paintUpdates();
        break;
    case UpdateStep::Ready:
        update.step=UpdateStep::Launching;
        paintUpdates();
        confirmAppAction(owner,L"退出并安装更新？",L"安装前将关闭所有窗口和终端会话。请先保存工作。",
            L"退出并安装",[owner](bool accepted) {
                if (update.step!=UpdateStep::Launching || !update.package) return;
                if (accepted) {
                    if (updates::launch(*update.package,owner)) {
                        closeTerminalWindows();
                        return;
                    }
                    update.message=L"安装程序未启动，请重试或前往发布页。";
                }
                update.step=UpdateStep::Ready;
                paintUpdates();
            });
        break;
    default: break;
    }
}
static void bindUpdates(HWND owner,C::Button button,C::TextBlock status,C::HyperlinkButton link,C::ProgressBar bar) {
    bar.Minimum(0); bar.Maximum(100); bar.Height(4);
    X::Automation::AutomationProperties::SetName(bar,L"下载进度");
    // Keep the XAML peers alive with their button. WinUI can release a
    // TextBlock's weak COM wrapper even while its visual remains on screen.
    button.Click([owner,status,link,bar](auto&&,auto&&){
        bool start=update.step==UpdateStep::Available;
        updateAction(owner);
        if (start && update.step==UpdateStep::Downloading)
            PostMessageW(owner,WM_CLOSE,0,0);
    });
    update.views.push_back({make_weak(button),make_weak(status),make_weak(link),make_weak(bar)});
    paintUpdates();
}
static void stopUpdates() {
    if (update.cancel) *update.cancel=true;
    update={};
}
} // namespace


// Keep vector detail in the small glyphs without a low-resolution bitmap pass.
static void loadMark(C::Image const &mark, bool classic) {
    auto module=GetModuleHandleW(nullptr);
    auto id=classic ? XST_MARK_CLASSIC : XST_MARK_CURSOR_CAT;
    auto resource=FindResourceW(module,MAKEINTRESOURCEW(id),RT_RCDATA);
    check_bool(resource!=nullptr);
    auto bytes=static_cast<const char*>(LockResource(LoadResource(module,resource)));
    std::string svg(bytes,SizeofResource(module,resource));
    if (classic && mark.ActualTheme()==X::ElementTheme::Dark) {
        auto stroke=svg.find("#25282D");
        if (stroke!=std::string::npos) svg.replace(stroke,7,"#EAECF1");
    }
    com_ptr<IStream> stream;
    stream.attach(SHCreateMemStream(reinterpret_cast<const BYTE*>(svg.data()),static_cast<UINT>(svg.size())));
    check_bool(bool(stream));
    Windows::Storage::Streams::IRandomAccessStream random{nullptr};
    check_hresult(CreateRandomAccessStreamOverStream(stream.get(),BSOS_DEFAULT,guid_of<Windows::Storage::Streams::IRandomAccessStream>(),put_abi(random)));
    M::Imaging::SvgImageSource image;
    image.RasterizePixelWidth(mark.Width()*3);
    image.RasterizePixelHeight(mark.Height()*3);
    mark.Source(image);
    image.SetSourceAsync(random);
}
static C::Image brandMark(const std::wstring &style, double side) {
    C::Image mark;
    mark.Width(side);
    mark.Height(side);
    mark.IsHitTestVisible(false);
    bool classic=style==L"classic";
    loadMark(mark,classic);
    if (classic) mark.ActualThemeChanged([](auto const &sender,auto &&) {
        loadMark(sender.template as<C::Image>(),true);
    });
    return mark;
}
// Keep the dense PTY grid on Direct2D; the island owns only interactive chrome.
using UiColor = Windows::UI::Color;
static UiColor schemeColor(const Values &values,bool dark,const wchar_t *role) {
    const auto &hex=values.at(std::wstring(dark?L"dark-":L"light-")+role);
    auto rgb=wcstoul(hex.c_str()+(hex.starts_with(L"#")?1:0),nullptr,16);
    return {255,uint8_t(rgb>>16),uint8_t(rgb>>8),uint8_t(rgb)};
}
static UiColor mix(UiColor a,UiColor b,double fraction) {
    auto channel=[fraction](uint8_t x,uint8_t y){return uint8_t(std::round(x+(y-x)*fraction));};
    return {255,channel(a.R,b.R),channel(a.G,b.G),channel(a.B,b.B)};
}
void glassMenuItem(C::Control const &item) {
    item.CornerRadius(menuCorners);
    // The presenter is created in a separate popup tree when the menu opens.
    item.Loaded([](auto const &sender,auto &&) {
        auto node=M::VisualTreeHelper::GetParent(sender.template as<C::Control>());
        while (node) {
            if (auto menu=node.try_as<C::MenuFlyoutPresenter>()) {
                if (menu.ReadLocalValue(C::Control::BackgroundProperty())!=X::DependencyProperty::UnsetValue()) return;
                menu.CornerRadius(menuCorners);
                if (Windows::UI::ViewManagement::AccessibilitySettings().HighContrast()) return;
                bool dark=menu.ActualTheme()==X::ElementTheme::Dark;
                // Keep WinUI's popup backdrop behind the translucent presenter.
                menu.BorderThickness({0,0,0,0});
                auto tint=dark?UiColor{177,38,39,56}:UiColor{188,242,244,251};
                if (!glassEnabled()) tint.A=255;
                menu.Background(M::SolidColorBrush(tint));
                return;
            }
            node=M::VisualTreeHelper::GetParent(node);
        }
    });
    if (Windows::UI::ViewManagement::AccessibilitySettings().HighContrast()) return;
    item.UseSystemFocusVisuals(false);
    item.GotFocus([](auto const &sender,auto &&) {
        auto entry=sender.template as<C::Control>();
        if (entry.FocusState()!=X::FocusState::Keyboard) return;
        bool dark=entry.ActualTheme()==X::ElementTheme::Dark;
        entry.Background(M::SolidColorBrush(dark?UiColor{36,255,255,255}:UiColor{30,0,0,0}));
    });
    item.LostFocus([](auto const &sender,auto &&) {
        sender.template as<C::Control>().ClearValue(C::Control::BackgroundProperty());
    });
}
static void captionColors(Microsoft::UI::Windowing::AppWindowTitleBar bar,bool dark) {
    using Windows::UI::Color;
    bar.PreferredTheme(dark?Microsoft::UI::Windowing::TitleBarTheme::Dark:Microsoft::UI::Windowing::TitleBarTheme::Light);
    Color clear{0,0,0,0};
    Color ink=dark?Color{255,236,236,236}:Color{255,40,40,40};
    bar.BackgroundColor(clear);
    bar.InactiveBackgroundColor(clear);
    bar.ButtonForegroundColor(ink);
    bar.ButtonInactiveForegroundColor(dark?Color{255,145,145,145}:Color{255,118,118,118});
    bar.ButtonHoverForegroundColor(ink);
    bar.ButtonPressedForegroundColor(ink);
    bar.ButtonBackgroundColor(clear);
    bar.ButtonInactiveBackgroundColor(clear);
    bar.ButtonHoverBackgroundColor(dark?Color{255,63,63,63}:Color{255,225,225,225});
    bar.ButtonPressedBackgroundColor(dark?Color{255,76,76,76}:Color{255,210,210,210});
}
static void material(C::Grid root, bool dark);
// Windows 10 has no DWM corner preference. The restored client now fills
// the window, so the fallback mask needs no frame or shadow offsets.
static void roundLegacyFrame(HWND w) {
    if (IsZoomed(w)) {
        SetWindowRgn(w,nullptr,TRUE);
        return;
    }
    RECT r{};
    if (!GetClientRect(w,&r) || !r.right || !r.bottom) return;
    int diameter=MulDiv(16,GetDpiForWindow(w),96);
    auto region=CreateRoundRectRgn(0,0,r.right+1,r.bottom+1,diameter,diameter);
    if (region && !SetWindowRgn(w,region,TRUE)) DeleteObject(region);
}
// WinUI reserves a resize margin inside the caption, even when the client
// fills the frame (microsoft-ui-xaml#9934). Anchor the native visual and
// its separate input regions to the same edge using the SDK's button sizes.
using CaptionInput=Microsoft::UI::Input::InputNonClientPointerSource;
static void alignCaption(HWND host,CaptionInput const &input) {
    using namespace Microsoft::UI::Input;
    using Kind=NonClientRegionKind;
    if (IsZoomed(host) || IsIconic(host)) return;
    auto buttons=FindWindowExW(host,nullptr,L"ReunionWindowingCaptionControls",nullptr);
    RECT client{},bounds{};
    if (!buttons || !GetClientRect(host,&client) || !GetWindowRect(buttons,&bounds)) return;
    MapWindowPoints(nullptr,host,reinterpret_cast<POINT*>(&bounds),2);
    int left=client.right;
    for (auto kind:{Kind::RightBorder,Kind::Close,Kind::Maximize,Kind::Minimize}) {
        auto rects=input.GetRegionRects(kind);
        if (rects.size()!=1) continue;
        auto &rect=rects[0];
        int x=left-rect.Width;
        if (kind!=Kind::RightBorder) left=x;
        if (rect.X!=x) {
            rect.X=x;
            input.SetRegionRects(kind,rects);
        }
    }
    if (left<client.right && bounds.left!=left)
        SetWindowPos(buttons,nullptr,left,bounds.top,0,0,SWP_NOSIZE|SWP_NOZORDER|SWP_NOACTIVATE);
}
static void settingsBorders(HWND window,CaptionInput const &input) {
    if (IsZoomed(window) || IsIconic(window)) return;
    RECT r{};
    if (!GetClientRect(window,&r)) return;
    using Kind=Microsoft::UI::Input::NonClientRegionKind;
    const auto dpi=GetDpiForWindow(window);
    const int edge=MulDiv(4,dpi,96), corner=MulDiv(12,dpi,96);
    input.SetRegionRects(Kind::LeftBorder,{{0,0,edge,r.bottom}});
    input.SetRegionRects(Kind::RightBorder,{{r.right-edge,0,edge,r.bottom}});
    input.SetRegionRects(Kind::BottomBorder,{{0,r.bottom-edge,r.right,edge},
        {0,r.bottom-corner,corner,corner-edge},{r.right-corner,r.bottom-corner,corner,corner-edge}});
}
enum FrameOptions : DWORD_PTR { LegacyCorners=1, SettingsFrame=2 };
static LRESULT CALLBACK frameProc(HWND w,UINT msg,WPARAM wp,LPARAM lp,UINT_PTR id,DWORD_PTR options) {
    const bool legacyCorners=options&LegacyCorners, settings=options&SettingsFrame;
    auto host=reinterpret_cast<HWND>(id);
    if (msg==WM_NCDESTROY) RemoveWindowSubclass(w,frameProc,id);
    if (w==host) {
        // Only a maximized window needs the system insets outside the work area.
        if (msg==WM_NCCALCSIZE && !IsZoomed(w)) return 0;
        // WinUI owns the caption even when a modal dialog disables its owner.
        if (msg==WM_NCPAINT) return 0;
        if (msg==WM_NCACTIVATE) return TRUE;
        if (legacyCorners && msg==WM_SIZE && wp!=SIZE_MINIMIZED) roundLegacyFrame(w);
        if ((legacyCorners || settings) && msg==WM_EXITSIZEMOVE) {
            auto result=DefSubclassProc(w,msg,wp,lp);
            if (legacyCorners) roundLegacyFrame(w);
            if (settings) {
                // The system clears custom non-client side regions when the sizing loop ends.
                auto queue=Microsoft::UI::Dispatching::DispatcherQueue::GetForCurrentThread();
                queue.TryEnqueue([host] {
                    if (GetWindowThreadProcessId(host,nullptr)!=GetCurrentThreadId() ||
                        IsZoomed(host) || IsIconic(host)) return;
                    auto input=CaptionInput::GetForWindowId(Microsoft::UI::GetWindowIdFromWindow(host));
                    using Kind=Microsoft::UI::Input::NonClientRegionKind;
                    input.ClearRegionRects(Kind::LeftBorder);
                    input.ClearRegionRects(Kind::RightBorder);
                    settingsBorders(host,input);
                });
            }
            return result;
        }
        // DefWindowProc can paint a classic caption synchronously, without
        // WM_NCPAINT. Preserve the title and icon updates, including their result.
        if ((msg==WM_SETICON || msg==WM_SETTEXT) && IsWindowVisible(w)) {
            DefWindowProcW(w,WM_SETREDRAW,FALSE,0);
            auto result=DefSubclassProc(w,msg,wp,lp);
            DefWindowProcW(w,WM_SETREDRAW,TRUE,0);
            return result;
        }
    }
    if (msg==WM_NCHITTEST && !IsZoomed(host)) {
        POINT pt{short(LOWORD(lp)),short(HIWORD(lp))};
        ScreenToClient(host,&pt);
        RECT r{};
        GetClientRect(host,&r);
        const auto dpi=GetDpiForWindow(host);
        const int edge=MulDiv(4,dpi,96), corner=MulDiv(12,dpi,96);
        // The rounded cutout consumes most of the intersection of the two edge strips.
        bool nearSide=pt.x<corner || pt.x>=r.right-corner;
        bool nearEnd=pt.y<corner || pt.y>=r.bottom-corner;
        int margin=nearSide && nearEnd ? corner : edge;
        bool top=pt.y<margin,bottom=pt.y>=r.bottom-margin;
        bool left=pt.x<margin,right=pt.x>=r.right-margin;
        if (top || bottom || left || right) {
            if (w!=host) return HTTRANSPARENT;
            if (top) return left?HTTOPLEFT:right?HTTOPRIGHT:HTTOP;
            if (bottom) return left?HTBOTTOMLEFT:right?HTBOTTOMRIGHT:HTBOTTOM;
            return left?HTLEFT:HTRIGHT;
        }
    }
    return DefSubclassProc(w,msg,wp,lp);
}
// InputNonClientPointerSource does not implement IWeakReferenceSource.
// Keep its subscription only for the lifetime of this window.
struct CaptionRegions {
    CaptionInput input{nullptr};
    event_token token{};
    ~CaptionRegions() { if (input) input.RegionsChanged(token); }
};
static void borderlessFrame(HWND host,X::Hosting::DesktopWindowXamlSource const &island,CaptionRegions &regions,bool settings=false) {
    auto child=Microsoft::UI::GetWindowFromWindowId(island.SiteBridge().WindowId());
    DWM_WINDOW_CORNER_PREFERENCE preference=DWMWCP_ROUND;
    bool legacyCorners=FAILED(DwmSetWindowAttribute(host,DWMWA_WINDOW_CORNER_PREFERENCE,&preference,sizeof preference));
    const DWORD_PTR options=(legacyCorners?LegacyCorners:0) | (settings?SettingsFrame:0);
    for (auto w:{host,child}) SetWindowSubclass(w,frameProc,reinterpret_cast<UINT_PTR>(host),options);
    SetWindowPos(host,nullptr,0,0,0,0,SWP_FRAMECHANGED|SWP_NOMOVE|SWP_NOSIZE|SWP_NOZORDER|SWP_NOACTIVATE);
    // The SDK also rebuilds regions after tab layout and window fade transitions.
    regions.input=CaptionInput::GetForWindowId(Microsoft::UI::GetWindowIdFromWindow(host));
    alignCaption(host,regions.input);
    regions.token=regions.input.RegionsChanged([host](auto const &source,auto const &) {
        alignCaption(host,source);
    });
}

// WinUI already switches headings on hover once a menu is open. Only
// initiate the first expansion, after a short pause over the title.
static void openOnHover(C::MenuBarItem const &item,HWND host) {
    auto hover=item.DispatcherQueue().CreateTimer();
    hover.IsRepeating(false);
    hover.Interval(std::chrono::milliseconds(120));
    hover.Tick([host,weak=make_weak(item)](auto &&,auto &&) {
        auto entry=weak.get();
        if (!entry || !entry.IsLoaded() || !entry.IsEnabled() ||
            GetForegroundWindow()!=host || !IsWindowEnabled(host) || GetCapture()) return;
        if (M::VisualTreeHelper::GetOpenPopupsForXamlRoot(entry.XamlRoot()).Size()) return;
        X::Automation::Peers::MenuBarItemAutomationPeer(entry).Expand();
    });
    item.PointerEntered([hover](auto const &sender,X::Input::PointerRoutedEventArgs const &args) {
        auto pointer=args.Pointer();
        if (pointer.PointerDeviceType()!=Microsoft::UI::Input::PointerDeviceType::Mouse || pointer.IsInContact()) return;
        // During a native switch, Esc must not leave a pending reopen.
        auto entry=sender.template as<C::MenuBarItem>();
        if (!M::VisualTreeHelper::GetOpenPopupsForXamlRoot(entry.XamlRoot()).Size()) hover.Start();
    });
    item.PointerExited([hover](auto &&,auto &&){hover.Stop();});
    item.PointerPressed([hover](auto &&,auto &&){hover.Stop();});
}

class GlassBar final : public WindowBar {
    X::Hosting::DesktopWindowXamlSource island;
    C::Grid root;
    static void roundTabButton(X::FrameworkElement tree, const wchar_t *part, double size) {
        if (auto button=tree.FindName(part).try_as<C::Button>()) {
            button.MinWidth(size); button.MinHeight(size);
            button.Width(size); button.Height(size);
            button.Padding({0,0,0,0});
            button.CornerRadius({size/2,size/2,size/2,size/2});
            button.BorderThickness({0,0,0,0});
            button.VerticalAlignment(X::VerticalAlignment::Center);
        }
    }
    C::TabView tabs;
    C::Grid tabStrip;
    M::SolidColorBrush tabInk{nullptr};
    M::SolidColorBrush selectedGlass;
    C::TabViewItem editingTab{nullptr};
    C::TextBox titleEditor{nullptr};
    hstring previousTitle;
    void finishTitle(bool save, bool returnFocus) {
        if (!editingTab) return;
        auto item = editingTab;
        auto title = save ? titleEditor.Text() : previousTitle;
        auto field=titleEditor;
        editingTab = nullptr;
        titleEditor = nullptr;
        field.Text(title);
        field.IsReadOnly(true);
        field.Background(M::SolidColorBrush(UiColor{0,0,0,0}));
        field.IsHitTestVisible(false);
        field.IsTabStop(false);
        field.Select(0,0);
        tabs.CanDragTabs(true);
        tabs.CanReorderTabs(true);
        uint32_t index;
        if (save && renameTab && tabs.TabItems().IndexOf(item,index))
            renameTab(index,std::wstring(title));
        if (returnFocus) SetFocus(host);
    }
    void editTitle(C::TabViewItem item) {
        if (editingTab == item) return;
        finishTitle(true,false);
        auto field=item.Header().as<C::TextBox>();
        previousTitle=field.Text();
        editingTab=item;
        titleEditor=field;
        tabs.CanDragTabs(false);
        tabs.CanReorderTabs(false);
        field.IsReadOnly(false);
        field.Background(M::SolidColorBrush(item.ActualTheme()==X::ElementTheme::Dark ?
            UiColor{36,255,255,255} : UiColor{170,255,255,255}));
        field.IsHitTestVisible(true);
        field.IsTabStop(true);
        field.Focus(X::FocusState::Programmatic);
        field.SelectAll();
    }
    C::TextBox makeTitle() {
        C::TextBox editor;
        capsuleInput(editor);
        editor.Background(M::SolidColorBrush(UiColor{0,0,0,0}));
        editor.IsReadOnly(true);
        editor.IsHitTestVisible(false);
        editor.IsTabStop(false);
        editor.MinWidth(0);
        editor.MinHeight(0);
        editor.TextAlignment(X::TextAlignment::Center);
        editor.FontSize(13);
        editor.Template(X::Markup::XamlReader::Load(LR"(
            <ControlTemplate xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                             xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" TargetType="TextBox">
                <Grid Background="{TemplateBinding Background}" CornerRadius="{TemplateBinding CornerRadius}">
                    <ScrollViewer x:Name="ContentElement" Margin="6,2" Padding="0" VerticalAlignment="Center"
                                  HorizontalScrollBarVisibility="Hidden" VerticalScrollBarVisibility="Disabled"
                                  IsTabStop="False"/>
                </Grid>
            </ControlTemplate>)").as<C::ControlTemplate>());
        X::Automation::AutomationProperties::SetName(editor,L"标签名称");
        editor.KeyDown([this](auto &&, auto const &args) {
            auto key = args.Key();
            if (key == Windows::System::VirtualKey::Enter || key == Windows::System::VirtualKey::Escape) {
                args.Handled(true);
                finishTitle(key == Windows::System::VirtualKey::Enter,true);
            }
        });
        editor.LostFocus([this](auto const &sender, auto &&) {
            if (titleEditor && sender == titleEditor) finishTitle(true,false);
        });
        return editor;
    }

    C::MenuBar menus;
    C::StackPanel titleItems;
    C::Border iconSlot;
    C::Button updateIndicator;
    std::wstring displayedIcon;
    HWND host;
    Microsoft::UI::Windowing::AppWindowTitleBar titleBar{nullptr};
    CaptionRegions captionRegions;
    std::map<int,C::MenuFlyoutItem> actionsInMenu;

    bool syncing = false;
    C::Button files;
    int lastTheme = -1;
    std::function<void(size_t)> select;
    std::function<void(size_t, size_t)> reorder;
    std::function<void(int)> command;

  public:
    GlassBar(HWND parent, std::function<void(size_t)> pick, std::function<void(size_t, size_t)> move,
             std::function<void(int)> act)
        : host(parent), select(std::move(pick)), reorder(std::move(move)), command(std::move(act)) {
        auto id = Microsoft::UI::GetWindowIdFromWindow(parent);
        island.Initialize(id);
        if (Microsoft::UI::Windowing::AppWindowTitleBar::IsCustomizationSupported()) {
            titleBar = Microsoft::UI::Windowing::AppWindow::GetFromWindowId(id).TitleBar();
            titleBar.ExtendsContentIntoTitleBar(true);
        }
        menus.HorizontalAlignment(X::HorizontalAlignment::Left);
        menus.Margin({4,0,0,0});
        C::RowDefinition menuRow, tabRow;
        menuRow.Height({36, X::GridUnitType::Pixel});
        root.RowDefinitions().Append(menuRow);
        root.RowDefinitions().Append(tabRow);
        auto group = [this](const wchar_t *title, const wchar_t *accessKey) {
            C::MenuBarItem item;
            item.CornerRadius(menuCorners);
            item.FontFamily(M::FontFamily(interfaceFontFamily()));
            item.Title(title);
            X::Automation::AutomationProperties::SetName(item,title);
            item.AccessKey(accessKey);
            openOnHover(item,host);
            menus.Items().Append(item);
            return item;
        };
        auto add = [this](auto parent, int id, const wchar_t *title = nullptr) {
            C::MenuFlyoutItem item = (id==ResourceMonitor || id==OtpCodes)
                ? C::ToggleMenuFlyoutItem().as<C::MenuFlyoutItem>() : C::MenuFlyoutItem();
            item.FontFamily(M::FontFamily(interfaceFontFamily()));
            item.Text(title ? title : actions[id].label);
            item.Click([this,id](auto &&, auto &&) { command(id); });
            if (id < ActionCount) actionsInMenu.emplace(id,item);
            glassMenuItem(item);
            parent.Items().Append(item);
        };
        auto file = group(L"文件", L"F");
        for (int id : {Window, Tab, Settings, RemoteHosts, RemoteFiles}) add(file,id);
        file.Items().Append(C::MenuFlyoutSeparator());
        for (int id : {SaveLayout, RestoreLayout, Close}) add(file,id);
        add(file,CloseTab);
        add(file,MenuCloseWindow-100,L"关闭窗口");
        add(file,QuitApp);
        auto edit = group(L"编辑", L"E");
        for (int id : {Copy, Paste, SelectAll, FindOutput, NextMatch, PreviousMatch, Rename}) add(edit,id);
        auto view = group(L"视图", L"V");
        add(view,ResourceMonitor); add(view,OtpCodes);
        add(view,LargerFont);
        add(view,SmallerFont);
        view.Items().Append(C::MenuFlyoutSeparator());
        add(view,SplitLeft); add(view,Horizontal,L"向右分屏");
        add(view,SplitUp); add(view,Vertical,L"向下分屏");
        add(view,PreviousPane); add(view,NextPane);
        add(view,RenamePane);
        auto windows = group(L"窗口", L"W");
        add(windows,PreviousTab); add(windows,Next);
        C::MenuFlyoutSubItem jump;
        jump.Text(L"跳转到标签页");
        glassMenuItem(jump);
        for (int id = FirstTab; id <= LastTab; ++id) add(jump,id);
        windows.Items().Append(jump);
        add(windows,MinimizeWindow);
        add(windows,MenuMaximize-100,L"最大化 / 还原");
        auto help = group(L"帮助", L"H");
        add(help,MenuShortcuts-100,L"快捷键说明");
        add(help,MenuCheckUpdate-100,L"检查更新");
        add(help,MenuAbout-100,L"关于 xst");
        titleItems.HorizontalAlignment(X::HorizontalAlignment::Left);
        titleItems.Orientation(C::Orientation::Horizontal);
        titleItems.Margin({10,0,0,0});
        iconSlot.VerticalAlignment(X::VerticalAlignment::Center);
        // Centre the mark on the menu glyphs, which sit below the row midpoint.
        iconSlot.Margin({0,6,0,0});
        iconSlot.Width(20);
        iconSlot.Height(20);
        iconSlot.IsHitTestVisible(false);
        // Share the logo slot so download progress never moves the menus or drag region.
        C::Grid mark;
        mark.Width(24);
        mark.Children().Append(iconSlot);
        C::ProgressRing ring;
        ring.Width(18);ring.Height(18);
        ring.IsIndeterminate(false);
        updateIndicator.Content(ring);
        updateIndicator.MinWidth(0);updateIndicator.MinHeight(0);
        updateIndicator.Padding({0,0,0,0});
        updateIndicator.BorderThickness({0,0,0,0});
        updateIndicator.CornerRadius({12,12,12,12});
        updateIndicator.Height(26);
        updateIndicator.Background(M::SolidColorBrush(UiColor{}));
        updateIndicator.Click([parent](auto &&,auto &&) { PostMessageW(parent,WM_COMMAND,MenuCheckUpdate,0); });
        updateIndicator.RegisterPropertyChangedCallback(X::UIElement::VisibilityProperty(),
            [logo=iconSlot](auto const &sender,auto &&) {
                logo.Opacity(sender.template as<C::Button>().Visibility()==X::Visibility::Visible?0.:1.);
            });
        ::update.indicators.push_back(make_weak(updateIndicator));
        paintUpdates();
        mark.Children().Append(updateIndicator);
        titleItems.Children().Append(mark);
        titleItems.Children().Append(menus);

        root.Children().Append(titleItems);
        C::Grid::SetRow(tabStrip,1);
        C::Grid::SetColumnSpan(tabStrip,2);
        // The system caption buttons keep their native hit targets.
        C::ColumnDefinition tabColumn, settingsColumn;
        settingsColumn.Width({1,X::GridUnitType::Auto});
        root.ColumnDefinitions().Append(tabColumn);
        root.ColumnDefinitions().Append(settingsColumn);
        C::FontIcon folder;
        folder.Glyph(L"\uE8B7");
        folder.FontSize(16);
        files.Content(folder);
        files.Background(M::SolidColorBrush(UiColor{0,0,0,0}));
        files.Width(32);
        files.Height(32);
        files.Padding({0,0,0,0});
        files.CornerRadius({16,16,16,16});
        files.BorderThickness({0,0,0,0});
        files.Margin({4,0,6,0});
        files.VerticalAlignment(X::VerticalAlignment::Center);
        X::Automation::AutomationProperties::SetName(files,L"远程文件");
        C::ToolTipService::SetToolTip(files,box_value(L"远程文件"));
        files.Visibility(X::Visibility::Collapsed);
        files.Click([this](auto &&, auto &&) { command(RemoteFiles); });
        C::Grid::SetColumn(files,1);
        root.Children().Append(files);
        application->Resources().Insert(box_value(L"TabViewItemMaxWidth"),box_value(10000.));
        C::ColumnDefinition titlesColumn,addColumn;
        addColumn.Width({48,X::GridUnitType::Pixel});
        tabStrip.ColumnDefinitions().Append(titlesColumn);
        tabStrip.ColumnDefinitions().Append(addColumn);
        tabs.IsAddTabButtonVisible(false);
        C::Button addTab;
        C::FontIcon plus;
        plus.Glyph(L"\uE710"); plus.FontSize(14);
        addTab.Content(plus);
        addTab.Width(28); addTab.Height(28); addTab.MinWidth(0); addTab.MinHeight(0);
        addTab.HorizontalAlignment(X::HorizontalAlignment::Center);
        addTab.VerticalAlignment(X::VerticalAlignment::Center);
        // Match the top inset of the WinUI tab items inside this 42-DIP row.
        addTab.Margin({0,8,0,0});
        addTab.Padding({0,0,0,0}); addTab.CornerRadius({14,14,14,14});
        addTab.BorderThickness({0,0,0,0});
        addTab.Background(M::SolidColorBrush(UiColor{0,0,0,0}));
        X::Automation::AutomationProperties::SetName(addTab,L"新建标签页");
        X::Automation::AutomationProperties::SetAutomationId(addTab,L"AddButton");
        addTab.Click([this](auto &&,auto &&){command(Tab);});
        C::Grid::SetColumn(addTab,1);
        tabStrip.Children().Append(tabs);
        tabStrip.Children().Append(addTab);
        if (!Windows::UI::ViewManagement::AccessibilitySettings().HighContrast()) {
            auto clear=M::SolidColorBrush(UiColor{0,0,0,0});
            for (auto key:{L"TabViewItemHeaderBackgroundSelected",L"TabViewItemHeaderBackgroundPointerOver",
                           L"TabViewItemHeaderBackgroundPressed",L"TabViewBorderBrush",L"TabViewItemBorderBrush",
                           L"TabViewSelectedItemBorderBrush",L"TabViewItemSeparator"})
                tabs.Resources().Insert(box_value(hstring(key)),clear);
        }
        tabs.TabWidthMode(C::TabViewWidthMode::Equal);
        tabs.CanReorderTabs(true);
        tabs.CanDragTabs(true);
        tabs.AllowDrop(true);
        tabs.CloseButtonOverlayMode(C::TabViewCloseButtonOverlayMode::OnPointerOver);
        tabs.TabCloseRequested([this](auto &&, auto const &args) {
            uint32_t index;
            if (closeTab && tabs.TabItems().IndexOf(args.Tab(), index))
                closeTab(index);
        });
        tabs.SelectionChanged([this](auto &&, auto &&) {
            if (!syncing && tabs.SelectedIndex() >= 0)
                select(tabs.SelectedIndex());
        });
        tabs.TabDragStarting([this](auto &&, auto &&) { syncing = true; });
        tabs.TabDragCompleted([this](auto &&, auto &&args) {
            auto item = args.Tab();
            auto original = unbox_value<int>(item.Tag());
            uint32_t to;
            if (tabs.TabItems().IndexOf(item, to) && int(to) != original)
                reorder(original, to);
            syncing = false;
            if (tabs.SelectedIndex() >= 0)
                select(tabs.SelectedIndex());
        });
        root.Children().Append(tabStrip);
        island.Content(root);
        island.SiteBridge().Show();
        if (titleBar) borderlessFrame(host,island,captionRegions);
    }
    ~GlassBar() {
        syncing = true;
        island.Close();
    }
    void resize(int w, int h) override {
        island.SiteBridge().MoveAndResize({0,0,std::max(1,w),std::max(1,h)});
        if (titleBar && w > 0) {
            double scale = GetDpiForWindow(host) / 96.;
            int right = titleBar.RightInset();
            files.Margin({4,0,right / scale + 6,0});
            // Measure all five menu headings even before the first XAML arrange.
            titleItems.Measure({1000,36});
            int left = int(std::ceil((titleItems.DesiredSize().Width + 6) * scale));
            int end = w - right - (files.Visibility() == X::Visibility::Visible ? int(44 * scale) : 0);
            Windows::Graphics::RectInt32 drag{left,0,std::max(0,end-left),int(36*scale)};
            if (drag.Width) titleBar.SetDragRectangles({drag});
            else titleBar.SetDragRectangles({});
        }
    }
    C::MenuFlyout paneMenu{nullptr};
    void showPaneMenu(POINT point,bool remoteFiles,const std::vector<RemoteHost> &hosts,
                      const std::wstring &error,std::function<void(int)> choose) override {
        if(paneMenu) paneMenu.Hide();
        paneMenu=C::MenuFlyout();
        paneMenu.ShouldConstrainToRootBounds(false);
        auto add=[&](auto parent,int id,const wchar_t *label=nullptr) {
            C::MenuFlyoutItem item = (id==ResourceMonitor || id==OtpCodes)
                ? C::ToggleMenuFlyoutItem().as<C::MenuFlyoutItem>() : C::MenuFlyoutItem();
            item.FontFamily(M::FontFamily(interfaceFontFamily()));
            item.Text(label?label:actions[id].label);
            if(auto cmd=actionsInMenu.find(id);cmd!=actionsInMenu.end())
                item.KeyboardAcceleratorTextOverride(cmd->second.KeyboardAcceleratorTextOverride());
            if (id==ResourceMonitor || id==OtpCodes)
                item.as<C::ToggleMenuFlyoutItem>().IsChecked(actionsInMenu.at(id).as<C::ToggleMenuFlyoutItem>().IsChecked());
            item.Click([choose,id](auto &&,auto &&){choose(id);});
            glassMenuItem(item);
            parent.Items().Append(item);
        };
        add(paneMenu,SplitLeft);add(paneMenu,Horizontal,L"向右分屏");
        add(paneMenu,SplitUp);add(paneMenu,Vertical,L"向下分屏");
        add(paneMenu,RenamePane);
        C::MenuFlyoutSubItem connect;connect.Text(L"连接远程主机");
        glassMenuItem(connect);
        if(!error.empty()) {
            C::MenuFlyoutItem problem;
            problem.Text(error);
            problem.IsEnabled(false);
            glassMenuItem(problem);
            connect.Items().Append(problem);
        }
        for (const auto &[name,indices] : groupedHosts(hosts)) {
            C::MenuFlyoutSubItem menu = name.empty() ? connect : C::MenuFlyoutSubItem();
            if (!name.empty()) {
                menu.Text(name);
                glassMenuItem(menu);
                connect.Items().Append(menu);
            }
            for (auto i : indices) add(menu,ActionCount+int(i),hosts[i].name.c_str());
        }
        if(!hosts.empty()) connect.Items().Append(C::MenuFlyoutSeparator());
        add(connect,RemoteHosts,L"管理远程主机");
        paneMenu.Items().Append(connect);
        if(remoteFiles) add(paneMenu,RemoteFiles);
        add(paneMenu,ResourceMonitor);add(paneMenu,OtpCodes);
        add(paneMenu,Close,L"关闭当前终端");
        paneMenu.Items().Append(C::MenuFlyoutSeparator());
        for(int id:{Copy,Paste,SelectAll,FindOutput,Tab,Window,Rename,Next,SaveLayout,RestoreLayout,Settings}) add(paneMenu,id);
        C::Primitives::FlyoutShowOptions placement;
        float scale=96.f/GetDpiForWindow(host);
        placement.Position(Windows::Foundation::Point{point.x*scale,point.y*scale});
        paneMenu.ShowAt(root,placement);
    }
    bool editingTitle() const override { return bool(titleEditor); }
    bool beginRename() override {
        if (tabStrip.Visibility() != X::Visibility::Visible || tabs.SelectedIndex() < 0) return false;
        editTitle(tabs.TabItems().GetAt(tabs.SelectedIndex()).as<C::TabViewItem>());
        return true;
    }
    void setToolChecked(int id, bool checked) override {
        actionsInMenu.at(id).as<C::ToggleMenuFlyoutItem>().IsChecked(checked);
    }
    void setBindings(const Values &values) override {
        if (displayedIcon != values.at(L"appIcon")) {
            displayedIcon = values.at(L"appIcon");
            iconSlot.Child(brandMark(displayedIcon, 20));
        }
        bool night=values.at(L"appearance")==L"dark";
        if(!Windows::UI::ViewManagement::AccessibilitySettings().HighContrast()) {
            auto fg=schemeColor(values,night,L"foreground");
            auto accent=schemeColor(values,night,L"accent");
            auto selected=mix(fg,accent,.10);
            selected.A=night?51:36;
            selectedGlass.Color(selected);
            auto ink=M::SolidColorBrush(fg);
            root.Resources().Insert(box_value(L"MenuFlyoutItemForeground"),ink);
            M::SolidColorBrush barFill(UiColor{0,0,0,0});
            root.Background(barFill);
            menus.Background(barFill);tabs.Background(barFill);
            tabs.Resources().Insert(box_value(L"TabViewBackground"),barFill);
            for(auto menu:menus.Items()) menu.Foreground(ink);
            files.Foreground(ink);
            updateIndicator.Content().as<C::ProgressRing>().Foreground(M::SolidColorBrush(accent));
            for(auto item:tabs.TabItems()) item.as<C::TabViewItem>().Foreground(ink);
            tabInk=ink;
        }
        for (auto &[id,item] : actionsInMenu)
            item.KeyboardAcceleratorTextOverride(values.at(std::wstring(L"key.") + actions[id].id));
    }
    void focus() override { menus.Items().GetAt(0).Focus(X::FocusState::Keyboard); }
    void update(const std::vector<std::wstring> &titles, size_t selected, bool dark, bool compact, bool remoteFiles) override {
        actionsInMenu.at(RemoteFiles).IsEnabled(remoteFiles);
        for (int id = FirstTab; id < LastTab; ++id)
            actionsInMenu.at(id).IsEnabled(size_t(id-FirstTab) < titles.size());
        files.Visibility(remoteFiles ? X::Visibility::Visible : X::Visibility::Collapsed);
        if (syncing)
            return;
        syncing = true;
        if (lastTheme != int(dark)) {
            lastTheme = dark;
            if (titleBar) {
                captionColors(titleBar,dark);
                // Suppress the OS accent strip over the extended client area.
                COLORREF none = 0xfffffffe;
                DwmSetWindowAttribute(host,DWMWA_CAPTION_COLOR,&none,sizeof none);
            }
            root.RequestedTheme(dark ? X::ElementTheme::Dark : X::ElementTheme::Light);
            if(Windows::UI::ViewManagement::AccessibilitySettings().HighContrast()) material(root,dark);
        }
        tabStrip.Visibility(compact ? X::Visibility::Collapsed : X::Visibility::Visible);
        auto items = tabs.TabItems();
        if (editingTab && items.Size() != titles.size()) finishTitle(false,false);
        while (items.Size() > titles.size())
            items.RemoveAtEnd();
        for (size_t i = 0; i < titles.size(); i++) {
            C::TabViewItem item{nullptr};
            if (i >= items.Size()) {
                item = C::TabViewItem();
                item.IsClosable(true);
                if(tabInk) item.Foreground(tabInk);
                item.HorizontalContentAlignment(X::HorizontalAlignment::Stretch);
                item.VerticalContentAlignment(X::VerticalAlignment::Stretch);
                item.Header(makeTitle());
                C::Border pill;
                pill.Margin({2,2,2,2});
                pill.IsHitTestVisible(false);
                pill.Background(selectedGlass);
                pill.SizeChanged([](auto const &sender,auto const &args) {
                    double radius=std::min(args.NewSize().Width,args.NewSize().Height)*.5;
                    auto layer=sender.template as<C::Border>();
                    layer.CornerRadius({radius,radius,radius,radius});
                });
                pill.Opacity(0);
                auto paint=[pill](C::TabViewItem tab,bool hover) {
                    if (!motionEnabled()) {
                        pill.OpacityTransition(nullptr);
                    } else if (!pill.OpacityTransition()) {
                        X::ScalarTransition fade;
                        fade.Duration(std::chrono::milliseconds(120));
                        pill.OpacityTransition(fade);
                    }
                    pill.Opacity(tab.IsSelected() ? (hover ? 1. : .90) : (hover ? .44 : 0.));
                    tab.Header().as<C::TextBox>().FontWeight(Windows::UI::Text::FontWeight{
                        static_cast<uint16_t>(tab.IsSelected()?600:400)});
                };
                item.PointerEntered([paint](auto const &sender,auto &&){paint(sender.template as<C::TabViewItem>(),true);});
                item.PointerExited([paint](auto const &sender,auto &&){paint(sender.template as<C::TabViewItem>(),false);});
                item.RegisterPropertyChangedCallback(C::Primitives::SelectorItem::IsSelectedProperty(),[paint](auto const &sender,auto &&){
                    paint(sender.template as<C::TabViewItem>(),false);
                });
                item.Loaded([pill,paint](auto const &sender,auto &&) {
                    auto tab=sender.template as<C::TabViewItem>();
                    auto tree=M::VisualTreeHelper::GetChild(tab,0).template as<X::FrameworkElement>();
                    roundTabButton(tree,L"CloseButton",26);
                    if (!Windows::UI::ViewManagement::AccessibilitySettings().HighContrast()) {
                        auto outer=tree.template try_as<C::Grid>();
                        if (outer && !M::VisualTreeHelper::GetParent(pill)) {
                            tab.Padding({0,0,0,0});
                            outer.Padding({0,0,0,0});
                            C::Grid::SetColumnSpan(pill,std::max(1u,outer.ColumnDefinitions().Size()));
                            C::Grid::SetRowSpan(pill,std::max(1u,outer.RowDefinitions().Size()));
                            outer.Children().InsertAt(0,pill);
                            paint(tab,false);
                        }
                    }
                    auto header=tree.FindName(L"ContentPresenter").template try_as<C::ContentPresenter>();
                    if (header) {
                        C::Grid::SetColumn(header,0);
                        C::Grid::SetColumnSpan(header,3);
                        header.Margin({26,0,26,0});
                        header.HorizontalContentAlignment(X::HorizontalAlignment::Stretch);
                        header.VerticalContentAlignment(X::VerticalAlignment::Center);
                    }
                });
                items.Append(item);
                item.DoubleTapped([this](auto const &sender, auto const &args) {
                    args.Handled(true);
                    editTitle(sender.template as<C::TabViewItem>());
                });
            } else
                item = items.GetAt(i).as<C::TabViewItem>();
            item.Tag(box_value(int(i)));
            auto header=item.Header().as<C::TextBox>();
            if (item != editingTab && header.Text()!=titles[i].c_str()) header.Text(titles[i]);
            X::Automation::AutomationProperties::SetName(item,hstring(titles[i]));
            C::ToolTipService::SetToolTip(item, box_value(hstring(titles[i])));
        }
        tabs.SelectedIndex(int(selected));
        syncing = false;
    }
};
std::unique_ptr<WindowBar> makeWindowBar(HWND window, std::function<void(size_t)> pick,
                                         std::function<void(size_t, size_t)> reorder,
                                         std::function<void(int)> command) {
    try {
        return std::make_unique<GlassBar>(window, std::move(pick), std::move(reorder), std::move(command));
    } catch (const hresult_error &e) {
        fwprintf(stderr, L"WinUI island: %08x %ls\n", int(e.code()), e.message().c_str());
        throw;
    }
}
#include <winrt/Windows.UI.ViewManagement.h>
#include <winrt/Microsoft.UI.Xaml.Media.Animation.h>
#include <winrt/Microsoft.UI.Xaml.Shapes.h>

static void material(C::Grid root, bool dark) {
    using Windows::UI::Color;
    if (Windows::UI::ViewManagement::AccessibilitySettings().HighContrast()) {
        root.ClearValue(C::Panel::BackgroundProperty());
        return;
    }
    root.Background(M::SolidColorBrush(dark ? Color{255, 30, 30, 32} : Color{255, 245, 245, 247}));
}
// Cards share the window surface.
static C::Border contentCard(M::SolidColorBrush fill) {
    C::Border card;
    card.CornerRadius({12,12,12,12});
    card.Padding({16,16,16,16});
    if (!Windows::UI::ViewManagement::AccessibilitySettings().HighContrast())
        card.Background(fill);
    return card;
}
// Let XAML render while DWM keeps the surface off-screen. Cold windows otherwise
// expose the framework background before their first themed composition commit.
static constexpr wchar_t InitialFrame[] = L"xst.initial.frame";
// These top-level dialogs normally use an unlayered HWND. Use whole-window
// alpha only during the transition, including the native caption controls.
static constexpr wchar_t FadeState[] = L"xst.dialog.fade";
struct DialogFade {
    ULONGLONG start;
    BYTE from;
    bool closing;
};
static bool animateDialog(HWND w,bool closing) {
    BOOL enabled=TRUE;
    if (!SystemParametersInfoW(SPI_GETCLIENTAREAANIMATION,0,&enabled,0) || !enabled) return false;
    auto f=reinterpret_cast<DialogFade*>(GetPropW(w,FadeState));
    if (f && f->closing) return true;
    BYTE from=closing?255:0;
    if (f) GetLayeredWindowAttributes(w,nullptr,&from,nullptr);
    else {
        f=new DialogFade{};
        if (!SetPropW(w,FadeState,f)) {delete f;return false;}
    }
    *f={GetTickCount64(),from,closing};
    auto flags=GetWindowLongPtrW(w,GWL_EXSTYLE);
    SetWindowLongPtrW(w,GWL_EXSTYLE,flags|WS_EX_LAYERED);
    if (SetLayeredWindowAttributes(w,0,from,LWA_ALPHA) &&
        SetTimer(w,reinterpret_cast<UINT_PTR>(f),15,[](HWND dialog,UINT,UINT_PTR id,DWORD) {
            auto state=reinterpret_cast<DialogFade*>(GetPropW(dialog,FadeState));
            if (reinterpret_cast<UINT_PTR>(state)!=id || !state) return;
            double t=std::min(1.,double(GetTickCount64()-state->start)/(state->closing?110.:150.));
            double progress=t*t*(3.-2.*t);
            BYTE alpha=BYTE(std::lround(state->from+((state->closing?0:255)-state->from)*progress));
            SetLayeredWindowAttributes(dialog,0,alpha,LWA_ALPHA);
            if (t<1.) return;
            KillTimer(dialog,id);
            if (state->closing) {
                SetPropW(dialog,L"xst.dialog.faded",reinterpret_cast<HANDLE>(1));
                PostMessageW(dialog,WM_CLOSE,0,0);
            } else SetWindowLongPtrW(dialog,GWL_EXSTYLE,GetWindowLongPtrW(dialog,GWL_EXSTYLE)&~WS_EX_LAYERED);
            delete reinterpret_cast<DialogFade*>(RemovePropW(dialog,FadeState));
        })) return true;
    SetWindowLongPtrW(w,GWL_EXSTYLE,flags&~WS_EX_LAYERED);
    delete reinterpret_cast<DialogFade*>(RemovePropW(w,FadeState));
    return false;
}
bool fadeDialogOnClose(HWND w) {
    return !GetPropW(w,L"xst.dialog.faded") && !GetPropW(w,InitialFrame) && animateDialog(w,true);
}
static LRESULT CALLBACK fadeCleanup(HWND w,UINT m,WPARAM wp,LPARAM lp,UINT_PTR,DWORD_PTR) {
    if (m==WM_NCDESTROY) {
        if (auto state=reinterpret_cast<DialogFade*>(RemovePropW(w,FadeState))) {
            KillTimer(w,reinterpret_cast<UINT_PTR>(state));delete state;
        }
        RemoveWindowSubclass(w,fadeCleanup,1);
    }
    return DefSubclassProc(w,m,wp,lp);
}
static void CALLBACK revealFrame(HWND w,UINT,UINT_PTR token,DWORD) {
    if (GetPropW(w,InitialFrame)!=reinterpret_cast<HANDLE>(token)) return;
    KillTimer(w,token);
    RemovePropW(w,InitialFrame);
    animateDialog(w,false);
    BOOL cloak=FALSE;
    DwmSetWindowAttribute(w,DWMWA_CLOAK,&cloak,sizeof cloak);
}
void prepareInitialFrame(HWND w) {
    SetWindowSubclass(w,fadeCleanup,1,0);
    static UINT_PTR next=1000;
    auto token=++next;
    BOOL cloak=TRUE;
    if (!SetPropW(w,InitialFrame,reinterpret_cast<HANDLE>(token))) return;
    if (FAILED(DwmSetWindowAttribute(w,DWMWA_CLOAK,&cloak,sizeof cloak)) ||
        !SetTimer(w,token,1000,revealFrame)) revealFrame(w,0,token,0);
}
static fire_and_forget commitInitialFrame(HWND w,C::Grid root,UINT_PTR token) {
    try {
        if(GetPropW(w,InitialFrame)!=reinterpret_cast<HANDLE>(token)) co_return;
        root.UpdateLayout();
        co_await X::Hosting::ElementCompositionPreview::GetElementVisual(root).Compositor().RequestCommitAsync();
    } catch(const hresult_error &) {}
    revealFrame(w,0,token,0);
}
static void revealAfterLayout(HWND w,C::Grid root) {
    auto token=reinterpret_cast<UINT_PTR>(GetPropW(w,InitialFrame));
    if (token) root.DispatcherQueue().TryEnqueue(Microsoft::UI::Dispatching::DispatcherQueuePriority::Low,
        [w,root,token]{commitInitialFrame(w,root,token);});
}
struct GlassBackdrop : M::SystemBackdropT<GlassBackdrop> {
    using Target=Microsoft::UI::Composition::ICompositionSupportsSystemBackdrop;
    Windows::UI::Composition::CompositionBrush brush{nullptr};
    explicit GlassBackdrop(HWND window) {
        auto c=glassCompositor();
        if (window && enableHostBackdrop(window)) brush=c.CreateHostBackdropBrush();
        else brush=c.CreateColorBrush(UiColor{});
    }
    void OnTargetConnected(Target const &target,X::XamlRoot const &) {
        target.SystemBackdrop(brush);
    }
    void OnTargetDisconnected(Target const &target) { target.SystemBackdrop(nullptr); }
};
static constexpr X::CornerRadius dialogCorners{16,16,16,16};
static void dialogMaterial(X::Window dialog,C::Grid root,UiColor background,bool dark,bool contrast,
                           C::SystemBackdropElement rounded,WindowGlass *surface=nullptr) {
    root.RequestedTheme(dark?X::ElementTheme::Dark:X::ElementTheme::Light);
    auto handle=Microsoft::UI::GetWindowFromWindowId(dialog.AppWindow().Id());
    COLORREF none=DWMWA_COLOR_NONE;
    DwmSetWindowAttribute(handle,DWMWA_BORDER_COLOR,&none,sizeof none);
    auto bar=dialog.AppWindow().TitleBar();
    captionColors(bar,dark);
    try {
        // Keep the HWND transparent outside rounded panels and behind resizable XAML content.
        if ((rounded || surface) && !dialog.SystemBackdrop())
            dialog.SystemBackdrop(make<GlassBackdrop>(nullptr).as<M::SystemBackdrop>());
        if (!contrast && glassEnabled() && clearWindowSurface(handle,true)) {
            background.A=dark?194:209;
            if (surface) {
                // The compositor covers newly exposed pixels before the XAML tree is arranged.
                if (surface->setTint(handle,background)) background.A=0;
                else background.A=255;
            } else if (!rounded.SystemBackdrop()) {
                rounded.SystemBackdrop(make<GlassBackdrop>(handle).as<M::SystemBackdrop>());
            }
            root.Background(M::SolidColorBrush(background));
            return;
        }
    } catch (hresult_error const &) { /* Use the opaque window fill below. */ }
    if (surface) surface->reset();
    if (rounded) rounded.SystemBackdrop(nullptr);
    else dialog.SystemBackdrop(nullptr);
    if (contrast) material(root,dark);
    else root.Background(M::SolidColorBrush(background));
}

enum class DialogKind { About, Updates, Confirmation, Error };
struct AppPanel {
    X::Window window;
    std::function<void(const Values &)> theme;
    bool dimOwner;
};
static std::map<HWND,AppPanel> panels;
bool activateAppPanel(HWND owner) {
    auto it=panels.find(owner);
    if (it==panels.end()) return false;
    it->second.window.Activate();
    return true;
}
bool helpPanelOpen(HWND owner) {
    auto it=panels.find(owner);
    return it!=panels.end() && it->second.dimOwner;
}
void refreshAppPanel(HWND owner,const Values &config) {
    auto it=panels.find(owner);
    if (it==panels.end()) return;
    it->second.theme(config);
    refreshAppPanel(Microsoft::UI::GetWindowFromWindowId(it->second.window.AppWindow().Id()),config);
}
void closeAppPanel(HWND owner) {
    auto it=panels.find(owner);
    if(it==panels.end()) return;
    auto dialog=it->second.window;
    panels.erase(it);
    closeAppPanel(Microsoft::UI::GetWindowFromWindowId(dialog.AppWindow().Id()));
    dialog.AppWindow().Hide();
    dialog.Close();
}

static UiColor dialogButtonInk(UiColor fill) {
    double luminance=relativeLuminance(RGB(fill.R,fill.G,fill.B));
    return luminance>.179?UiColor{255,0,0,0}:UiColor{255,255,255,255};
}

static void panelButton(C::Control button,M::SolidColorBrush ink,M::SolidColorBrush idle,
                        M::SolidColorBrush hover,M::SolidColorBrush pressed,M::SolidColorBrush focus) {
    button.FontFamily(M::FontFamily(interfaceFontFamily()));
    button.FontSize(14);
    button.MinWidth(84);
    button.MinHeight(34);
    button.CornerRadius({17,17,17,17});
    button.BorderThickness({0,0,0,0});
    button.UseSystemFocusVisuals(false);
    button.Foreground(ink);
    button.Background(idle);
    for(auto key:{L"ButtonForegroundPointerOver",L"ButtonForegroundPressed",L"HyperlinkButtonForegroundPointerOver",
                  L"HyperlinkButtonForegroundPressed"})
        button.Resources().Insert(box_value(hstring(key)),ink);
    button.Resources().Insert(box_value(L"ButtonBackgroundPointerOver"),hover);
    button.Resources().Insert(box_value(L"ButtonBackgroundPressed"),pressed);
    button.GotFocus([focus](auto const &sender,auto &&) {
        auto control=sender.template as<C::Control>();
        if(control.FocusState()==X::FocusState::Keyboard) control.Background(focus);
    });
    button.LostFocus([idle](auto const &sender,auto &&){sender.template as<C::Control>().Background(idle);});
}

// WinUI draws both the glass and the tint. Leave no GDI frame or opaque
// background behind the antialiased pixels at the edge of the XAML grid.
static constexpr int panelShadowSpace=32;
static LRESULT CALLBACK panelProc(HWND w,UINT msg,WPARAM wp,LPARAM lp,UINT_PTR id,DWORD_PTR padding) {
    if (msg==WM_NCDESTROY) RemoveWindowSubclass(w,panelProc,id);
    if (msg==WM_NCCALCSIZE || msg==WM_NCPAINT) return 0;
    if (msg==WM_NCACTIVATE) return TRUE;
    if (msg==WM_NCHITTEST && padding) {
        POINT pt{short(LOWORD(lp)),short(HIWORD(lp))};
        ScreenToClient(w,&pt);
        RECT content{};
        GetClientRect(w,&content);
        int inset=dip(w,int(padding));
        InflateRect(&content,-inset,-inset);
        if (!PtInRect(&content,pt)) return HTTRANSPARENT;
    }
    if (msg==WM_ERASEBKGND) {
        RECT r{};
        GetClientRect(w,&r);
        PatBlt(reinterpret_cast<HDC>(wp),0,0,r.right,r.bottom,BLACKNESS);
        return 1;
    }
    return DefSubclassProc(w,msg,wp,lp);
}
struct PanelWindow {
    X::Window dialog;
    HWND hwnd=Microsoft::UI::GetWindowFromWindowId(dialog.AppWindow().Id());
    C::Grid frame,root;
    C::SystemBackdropElement glass;
    int padding;

    PanelWindow(HWND owner,const wchar_t *title,bool shadow) : padding(shadow ? panelShadowSpace : 0) {
        auto native=dialog.AppWindow();
        prepareInitialFrame(hwnd);
        SetWindowLongPtrW(hwnd,GWLP_HWNDPARENT,reinterpret_cast<LONG_PTR>(owner));
        dialog.Title(title);
        auto presenter=native.Presenter().try_as<Microsoft::UI::Windowing::OverlappedPresenter>();
        if (presenter) {
            presenter.IsMaximizable(false); presenter.IsMinimizable(false); presenter.IsResizable(false);
            presenter.SetBorderAndTitleBar(false,false);
        }
        SetWindowSubclass(hwnd,panelProc,1,padding);
        auto z=(GetWindowLongPtrW(owner,GWL_EXSTYLE)&WS_EX_TOPMOST) ? HWND_TOPMOST : HWND_TOP;
        SetWindowPos(hwnd,z,0,0,0,0,SWP_FRAMECHANGED|SWP_NOMOVE|SWP_NOSIZE|SWP_NOACTIVATE);

        C::Grid surface;
        if (padding) {
            C::Grid receiver;
            receiver.IsHitTestVisible(false);
            frame.Children().Append(receiver);
            M::ThemeShadow shadow;
            shadow.Receivers().Append(receiver);
            surface.Shadow(shadow);
            surface.Translation({0,0,24});
            surface.CornerRadius(dialogCorners);
            surface.Margin({panelShadowSpace,panelShadowSpace,panelShadowSpace,panelShadowSpace});
        }
        frame.Children().Append(surface);
        glass.CornerRadius(dialogCorners);
        glass.IsHitTestVisible(false);
        root.CornerRadius(dialogCorners);
        surface.Children().Append(glass);
        surface.Children().Append(root);
    }
    C::Button closeButton(M::SolidColorBrush ink,M::SolidColorBrush hover,M::SolidColorBrush pressed,M::SolidColorBrush focus) {
        C::Button close;
        C::FontIcon cross;
        cross.Glyph(L"\uE711");cross.FontSize(13);
        close.Content(cross);
        close.HorizontalAlignment(X::HorizontalAlignment::Right);
        close.VerticalAlignment(X::VerticalAlignment::Top);
        close.Margin({0,3,6,0});close.Padding({});
        M::SolidColorBrush clear(UiColor{});
        panelButton(close,ink,clear,hover,pressed,focus);
        close.MinWidth(0);close.MinHeight(0);
        close.Width(28);close.Height(28);
        close.CornerRadius({14,14,14,14});
        X::Automation::AutomationProperties::SetName(close,L"关闭窗口");
        root.Children().Append(close);
        return close;
    }
    void place(HWND owner,int width,int height,int dragHeight) {
        dialog.Content(frame);
        auto native=dialog.AppWindow();
        auto dpi=GetDpiForWindow(owner);
        int requestedWidth=MulDiv(width+2*padding,dpi,96);
        int requestedHeight=MulDiv(height+2*padding,dpi,96);
        MONITORINFO monitor{sizeof(monitor)};
        bool haveMonitor=GetMonitorInfoW(MonitorFromWindow(owner,MONITOR_DEFAULTTONEAREST),&monitor);
        if (haveMonitor) {
            auto work=monitor.rcWork;
            requestedWidth=std::min<int>(requestedWidth,work.right-work.left);
            requestedHeight=std::min<int>(requestedHeight,work.bottom-work.top);
        }
        native.Resize({requestedWidth,requestedHeight});
        RECT parent{},bounds{};
        GetWindowRect(owner,&parent);
        GetWindowRect(hwnd,&bounds);
        int w=bounds.right-bounds.left,h=bounds.bottom-bounds.top;
        int x=(parent.left+parent.right-w)/2,y=(parent.top+parent.bottom-h)/2;
        if (haveMonitor) {
            auto work=monitor.rcWork;
            x=std::max<LONG>(work.left,std::min<LONG>(x,work.right-w));
            y=std::max<LONG>(work.top,std::min<LONG>(y,work.bottom-h));
        }
        native.Move({x,y});
        // Let the OS take capture directly on press. The close button occupies
        // the last 40 DIP and must never initiate a move.
        auto layout=[hwnd=hwnd,padding=padding,dragHeight] {
            RECT client{};
            GetClientRect(hwnd,&client);
            auto dpi=GetDpiForWindow(hwnd);
            auto input=CaptionInput::GetForWindowId(Microsoft::UI::GetWindowIdFromWindow(hwnd));
            int inset=MulDiv(padding,dpi,96);
            Windows::Graphics::RectInt32 drag{inset,inset,int(client.right)-2*inset-MulDiv(40,dpi,96),MulDiv(dragHeight,dpi,96)};
            if (drag.Width>0) input.SetRegionRects(Microsoft::UI::Input::NonClientRegionKind::Caption,{drag});
        };
        root.SizeChanged([layout](auto &&,auto &&){layout();});
        layout();
        BOOL disableTransitions=TRUE;
        DwmSetWindowAttribute(hwnd,DWMWA_TRANSITIONS_FORCEDISABLED,&disableTransitions,sizeof disableTransitions);
        native.Closing([owner,hwnd=hwnd](auto &&,auto const &args){
            if (panels.contains(owner) && fadeDialogOnClose(hwnd)) args.Cancel(true);
        });
    }
};

static bool showAppPanel(HWND owner,const Values &config,DialogKind kind,const wchar_t *title,
                         const wchar_t *message=nullptr,const wchar_t *action=nullptr,
                         std::function<void(bool)> completion=nullptr) {
    if (activateAppPanel(owner)) return false;
    const bool checking=kind==DialogKind::Updates;
    const bool confirm=kind==DialogKind::Confirmation;
    const bool branded=kind==DialogKind::About || checking;
    PanelWindow panel(owner,title,branded);
    auto dialog=panel.dialog;
    auto hwnd=panel.hwnd;
    auto frame=panel.frame,root=panel.root;
    auto glass=panel.glass;
    C::StackPanel body,buttons;
    C::Border icon;
    C::TextBlock heading,detail,status;
    M::SolidColorBrush ink,secondary,accent,neutral,primary,hover,pressed,focus;
    M::SolidColorBrush primaryInk,primaryHover,primaryPressed,primaryFocus;
    body.VerticalAlignment(X::VerticalAlignment::Center);
    body.Margin({22,32,22,18});
    body.Spacing(10);
    if(branded) body.Children().Append(icon);
    heading.FontSize(18);
    heading.FontWeight(Windows::UI::Text::FontWeight{600});
    heading.Text(title);
    heading.Foreground(ink);
    detail.Text(branded?L"版本 " XST_VERSION:message);
    detail.Foreground(secondary);
    detail.IsTextSelectionEnabled(!branded);
    status.Foreground(ink);
    status.IsTextSelectionEnabled(true);
    for(auto text:{heading,detail,status}) {
        text.FontFamily(M::FontFamily(interfaceFontFamily()));
        text.TextAlignment(X::TextAlignment::Center);
        text.TextWrapping(X::TextWrapping::Wrap);
        body.Children().Append(text);
    }
    status.Visibility(X::Visibility::Collapsed);
    buttons.Orientation(C::Orientation::Horizontal);
    buttons.HorizontalAlignment(X::HorizontalAlignment::Center);
    buttons.Spacing(8);
    buttons.Margin({0,8,0,0});
    auto button=[&](const wchar_t *label,bool main) {
        C::Button b;
        b.Content(box_value(hstring(label)));
        if(main) panelButton(b,primaryInk,primary,primaryHover,primaryPressed,primaryFocus);
        else panelButton(b,ink,neutral,hover,pressed,focus);
        return b;
    };
    auto dismiss=button(confirm?L"取消":checking?L"关闭":L"好",!checking);
    X::Automation::AutomationProperties::SetAutomationId(dismiss,L"XstDialogDismiss");
    auto accepted=std::make_shared<bool>(false);
    dismiss.Click([hwnd](auto &&,auto &&){PostMessageW(hwnd,WM_CLOSE,0,0);});
    if (checking) {
        auto retry=button(L"检查更新",true);
        C::HyperlinkButton link;
        panelButton(link,ink,neutral,hover,pressed,focus);
        C::ProgressBar progress;
        progress.Width(252);
        progress.Foreground(accent);
        body.Children().Append(progress);
        bindUpdates(hwnd,retry,status,link,progress);
        buttons.Children().Append(link);
        buttons.Children().Append(retry);
    } else if (confirm) {
        auto yes=button(action,false);
        yes.Click([hwnd,accepted](auto &&,auto &&) {
            if(*accepted) return;
            *accepted=true;
            PostMessageW(hwnd,WM_CLOSE,0,0);
        });
        buttons.Children().Append(yes);
    } else if (kind==DialogKind::About) {
        auto repository=button(L"GitHub",false);
        repository.Click([](auto &&,auto &&){
            Windows::System::Launcher::LaunchUriAsync(Windows::Foundation::Uri(L"https://github.com/xiongxianzhu/xst"));
        });
        buttons.Children().Append(repository);
    }
    buttons.Children().Append(dismiss);
    body.Children().Append(buttons);
    root.Children().Append(body);
    frame.PreviewKeyDown([hwnd,confirm](auto &&,X::Input::KeyRoutedEventArgs const &args) {
        using Key=Windows::System::VirtualKey;
        if(args.Key()==Key::Escape || (confirm && args.Key()==Key::Enter)) {
            args.Handled(true);
            PostMessageW(hwnd,WM_CLOSE,0,0);
        }
    });
    panel.closeButton(ink,hover,pressed,focus).Click([hwnd](auto &&,auto &&){PostMessageW(hwnd,WM_CLOSE,0,0);});
    auto apply=[dialog,root,glass,icon,branded,ink,secondary,accent,neutral,primary,hover,pressed,focus,
                primaryInk,primaryHover,primaryPressed,primaryFocus](const Values &values) {
        bool dark=values.at(L"appearance")==L"dark";
        Windows::UI::ViewManagement::UISettings system;
        bool contrast=Windows::UI::ViewManagement::AccessibilitySettings().HighContrast();
        using Role=Windows::UI::ViewManagement::UIColorType;
        auto bg=contrast?system.GetColorValue(Role::Background):schemeColor(values,dark,L"background");
        auto fg=contrast?system.GetColorValue(Role::Foreground):schemeColor(values,dark,L"foreground");
        auto highlight=contrast?system.GetColorValue(Role::Accent):schemeColor(values,dark,L"accent");
        if (branded && !contrast)
            bg=dark ? mix(bg,fg,.10) : mix(bg,UiColor{255,255,255,255},.70);
        dialogMaterial(dialog,root,bg,dark,contrast,glass);
        if (branded) icon.Child(brandMark(values.at(L"appIcon"),64));
        ink.Color(fg);
        secondary.Color(contrast?fg:mix(fg,bg,.21));
        accent.Color(contrast?fg:highlight);
        auto buttonFill=contrast?bg:mix(bg,fg,dark?.20:.12);
        if (glass.SystemBackdrop()) buttonFill.A=148;
        neutral.Color(buttonFill);
        auto fill=contrast?bg:mix(highlight,fg,dark?.08:.32);
        auto label=contrast?fg:dialogButtonInk(fill);
        auto shade=label.R>127?UiColor{255,0,0,0}:UiColor{255,255,255,255};
        primary.Color(fill);
        primaryInk.Color(label);
        primaryHover.Color(mix(fill,shade,.10));
        primaryPressed.Color(mix(fill,shade,.26));
        primaryFocus.Color(mix(fill,shade,.18));
        hover.Color(mix(bg,fg,.16));
        pressed.Color(mix(bg,highlight,.42));
        focus.Color(mix(bg,highlight,.34));
    };
    apply(config);
    const int width=checking?420:380;
    body.Measure({float(width),10000.f});
    int height=std::max(checking?300:branded?248:178,int(std::ceil(body.DesiredSize().Height)));
    panel.place(owner,width,height,30);
    dialog.Closed([owner,hwnd,branded,accepted,completion=std::move(completion)](auto &&,auto &&) {
        closeAppPanel(hwnd);
        const bool live=panels.erase(owner) && IsWindow(owner);
        if(live) {
            if (branded) InvalidateRect(owner,nullptr,FALSE);
            EnableWindow(owner,TRUE);
            SetActiveWindow(owner);
        }
        if(completion) completion(live && *accepted);
    });
    dialog.Activate();
    panels.emplace(owner,AppPanel{dialog,std::move(apply),branded && !Windows::UI::ViewManagement::AccessibilitySettings().HighContrast()});
    EnableWindow(owner,FALSE);
    if (branded) InvalidateRect(owner,nullptr,FALSE);
    if (dialog.SystemBackdrop()) clearWindowSurface(hwnd,true);
    dismiss.Focus(X::FocusState::Programmatic);
    revealAfterLayout(hwnd,frame);
    if(checking && (update.step==UpdateStep::Idle || update.step==UpdateStep::CheckFailed)) runUpdate(false);
    return true;
}

void showHelpWindow(HWND owner,bool updates,const Values &config) {
    try { showAppPanel(owner,config,updates?DialogKind::Updates:DialogKind::About,updates?L"检查更新":L"关于 xst"); }
    catch(const hresult_error &error) { showErrorDialog(owner,L"无法打开窗口",error.message().c_str()); }
}
void showAppError(HWND owner,const wchar_t *title,const wchar_t *message) {
    try { showAppPanel(owner,loadSettings(),DialogKind::Error,title,message); }
    catch(const hresult_error &) { showErrorDialog(owner,title,message); }
}
void confirmAppAction(HWND owner,const wchar_t *title,const wchar_t *message,const wchar_t *action,
                      std::function<void(bool)> completion) {
    try {
        if(showAppPanel(owner,loadSettings(),DialogKind::Confirmation,title,message,action,completion)) return;
    } catch(const hresult_error &error) { showErrorDialog(owner,L"无法打开确认窗口",error.message().c_str()); }
    completion(false);
}

class InlinePaneTitle final : public PaneTitleEditor {
    X::Hosting::DesktopWindowXamlSource island;
    C::TextBox field;
    std::shared_ptr<bool> composing=std::make_shared<bool>(false);
public:
    InlinePaneTitle(HWND host, UINT_PTR token, const std::wstring &title, bool dark) {
        island.Initialize(Microsoft::UI::GetWindowIdFromWindow(host));
        field.RequestedTheme(dark ? X::ElementTheme::Dark : X::ElementTheme::Light);
        field.MinWidth(0);field.MinHeight(0);field.FontSize(13);
        field.TextAlignment(X::TextAlignment::Center);
        field.MaxLength(128);
        field.Text(title);
        field.PlaceholderText(L"分屏标题");
        X::Automation::AutomationProperties::SetName(field,L"分屏标题");
        capsuleInput(field);
        if (!Windows::UI::ViewManagement::AccessibilitySettings().HighContrast()) {
            auto clear=M::SolidColorBrush(UiColor{0,0,0,0});
            auto fill=M::SolidColorBrush(dark ? UiColor{255,62,66,80} : UiColor{255,230,235,245});
            for (auto key:{L"TextControlBorderBrush",L"TextControlBorderBrushFocused",L"TextControlBorderBrushPointerOver"})
                field.Resources().Insert(box_value(hstring(key)),clear);
            for (auto key:{L"TextControlBackground",L"TextControlBackgroundFocused",L"TextControlBackgroundPointerOver"})
                field.Resources().Insert(box_value(hstring(key)),fill);
        }
        field.TextCompositionStarted([state=composing](auto&&,auto&&){*state=true;});
        field.TextCompositionEnded([state=composing](auto&&,auto&&){*state=false;});
        field.PreviewKeyDown([host,token,state=composing](auto&&,auto const &args) {
            using Key=Windows::System::VirtualKey;
            if (*state || (args.Key()!=Key::Enter && args.Key()!=Key::Escape)) return;
            args.Handled(true);
            PostMessageW(host,FinishPaneTitle,token,args.Key()==Key::Enter ? IDOK : IDCANCEL);
        });
        field.LostFocus([host,token](auto&&,auto&&){PostMessageW(host,FinishPaneTitle,token,0);});
        island.Content(field);
    }
    ~InlinePaneTitle() { island.Close(); }
    void place(RECT r) override {
        auto bridge=island.SiteBridge();
        int width=r.right-r.left, height=r.bottom-r.top;
        bridge.MoveAndResize({r.left,r.top,width,height});
        auto w=Microsoft::UI::GetWindowFromWindowId(bridge.WindowId());
        if(auto region=CreateRoundRectRgn(0,0,width+1,height+1,height,height))
            if (!SetWindowRgn(w,region,TRUE)) DeleteObject(region);
        bridge.Show();
    }
    void focus() override {field.Focus(X::FocusState::Programmatic);field.SelectAll();}
    std::wstring value() const override {return std::wstring(field.Text());}
};
std::unique_ptr<PaneTitleEditor> makePaneTitleEditor(HWND host, UINT_PTR token, const std::wstring &title, bool dark) {
    return std::make_unique<InlinePaneTitle>(host,token,title,dark);
}

class TerminalFindBar final : public OutputSearchBar {
    static constexpr int cornerRadius = OutputSearchBar::barHeight / 2;
    static constexpr double inset = 4;
    static constexpr double innerRadius = cornerRadius - inset;
    X::Hosting::DesktopWindowXamlSource island;
    C::Grid layout;
    C::Border panel, inputFill;
    M::SolidColorBrush idleFill, focusFill;
    C::TextBox field;
    C::TextBlock counter;
    C::FontIcon magnifier;
    C::Button previous,next,close;
    bool composing=false;
    std::shared_ptr<int> lifetime=std::make_shared<int>(0);
public:
    TerminalFindBar(HWND host,const std::wstring &initial,std::function<void(std::wstring)> changed) {
        island.Initialize(Microsoft::UI::GetWindowIdFromWindow(host));
        layout.ColumnSpacing(4);
        for(int i=0;i<5;++i) {
            C::ColumnDefinition col;
            if(i!=0) col.Width({1,X::GridUnitType::Auto});
            layout.ColumnDefinitions().Append(col);
        }
        X::CornerRadius inner{innerRadius,innerRadius,innerRadius,innerRadius};
        inputFill.CornerRadius(inner);
        inputFill.IsHitTestVisible(false);
        layout.Children().Append(inputFill);
        field.Text(initial);field.PlaceholderText(L"搜索输出");field.MinWidth(0);field.MinHeight(0);
        capsuleInput(field);
        field.FontSize(13);field.Padding({28,0,4,0});
        auto clear=M::SolidColorBrush(UiColor{0,0,0,0});
        if(!Windows::UI::ViewManagement::AccessibilitySettings().HighContrast())
            for(auto key:{L"TextControlBackground",L"TextControlBackgroundPointerOver",L"TextControlBackgroundFocused",
                          L"TextControlBorderBrush",L"TextControlBorderBrushFocused",L"TextControlBorderBrushPointerOver"})
                field.Resources().Insert(box_value(hstring(key)),clear);
        X::Automation::AutomationProperties::SetName(field,L"搜索输出");
        layout.Children().Append(field);
        magnifier.Glyph(L"\uE721");magnifier.FontSize(14);magnifier.Margin({8,0,0,0});
        magnifier.HorizontalAlignment(X::HorizontalAlignment::Left);
        magnifier.IsHitTestVisible(false);layout.Children().Append(magnifier);
        auto alive=std::weak_ptr<int>(lifetime);
        field.GotFocus([alive,this](auto &&,auto &&){if(!alive.expired())inputFill.Background(focusFill);});
        field.LostFocus([alive,this](auto &&,auto &&){if(!alive.expired())inputFill.Background(idleFill);});
        field.TextChanging([alive,changed](auto const &sender,auto &&){
            if(!alive.expired()) changed(std::wstring(sender.template as<C::TextBox>().Text()));
        });
        field.TextCompositionStarted([alive,this](auto &&,auto &&){if(!alive.expired())composing=true;});
        field.TextCompositionEnded([alive,this](auto &&,auto &&){if(!alive.expired())composing=false;});
        layout.PreviewKeyDown([alive,this,host](auto &&,auto const &args){
            if(alive.expired() || composing) return;
            using Key=Windows::System::VirtualKey;
            auto key=args.Key();int cmd=0;
            if(key==Key::Escape) cmd=FindCloseBar;
            else if(field.FocusState()!=X::FocusState::Unfocused)
                cmd=key==Key::Up?FindPrev:key==Key::Down?FindNext:key==Key::Enter||key==Key::Tab?FindReturn:0;
            if(cmd){args.Handled(true);PostMessageW(host,WM_COMMAND,cmd,0);}
        });
        counter.FontSize(12);counter.VerticalAlignment(X::VerticalAlignment::Center);
        counter.Margin({4,0,4,0});counter.Text(L"0/0");
        X::Automation::AutomationProperties::SetAutomationId(counter,L"TerminalMatchCount");
        C::Grid::SetColumn(counter,1);layout.Children().Append(counter);
        auto button=[&](C::Button b,int col,int cmd,const wchar_t *name,const wchar_t *glyph){
            b.Width(28);b.Height(28);b.MinWidth(0);b.MinHeight(0);b.Padding({0,0,0,0});
            b.VerticalAlignment(X::VerticalAlignment::Center);b.CornerRadius(inner);
            b.Background(clear);b.BorderThickness({0,0,0,0});
            C::FontIcon icon;icon.Glyph(glyph);icon.FontSize(12);b.Content(icon);
            X::Automation::AutomationProperties::SetName(b,name);C::ToolTipService::SetToolTip(b,box_value(hstring(name)));
            b.Click([host,cmd,alive](auto &&,auto &&){if(!alive.expired())PostMessageW(host,WM_COMMAND,cmd,0);});
            C::Grid::SetColumn(b,col);layout.Children().Append(b);
        };
        button(previous,2,FindPrev,L"上一项",L"\uE70E");
        button(next,3,FindNext,L"下一项",L"\uE70D");
        button(close,4,FindCloseBar,L"关闭搜索",L"\uE711");
        panel.Padding({inset,inset,inset,inset});panel.Child(layout);
        panel.Loaded([](auto const &sender,auto &&) {
            revealContent(sender.template as<X::UIElement>(),std::chrono::milliseconds(120));
        });
        island.Content(panel);
    }
    ~TerminalFindBar(){lifetime.reset();island.Close();}
    void place(int x,int y,int width,int height) override {
        auto bridge=island.SiteBridge();
        bridge.MoveAndResize({x,y,width,height});
        auto window=Microsoft::UI::GetWindowFromWindowId(bridge.WindowId());
        int diameter=std::min(width,height);
        magnifier.Visibility(width<MulDiv(224,GetDpiForWindow(window),96) ?
                             X::Visibility::Collapsed : X::Visibility::Visible);
        field.Padding({magnifier.Visibility()==X::Visibility::Visible?28.:12.,0,4,0});
        // Clip the island HWND itself so the terminal remains visible outside the curve.
        if (auto region=CreateRoundRectRgn(0,0,width+1,height+1,diameter,diameter))
            if (!SetWindowRgn(window,region,TRUE)) DeleteObject(region);
        bridge.Show();
    }
    void focus() override {field.Focus(X::FocusState::Programmatic);field.SelectAll();}
    bool focused() const override {return island.HasFocus();}
    void setCount(const std::wstring &value,bool any) override {counter.Text(value);previous.IsEnabled(any);next.IsEnabled(any);}
    void theme(const Values &values) override {
        bool dark=values.at(L"appearance")==L"dark";
        panel.RequestedTheme(dark?X::ElementTheme::Dark:X::ElementTheme::Light);
        if(Windows::UI::ViewManagement::AccessibilitySettings().HighContrast()) return;
        auto fg=schemeColor(values,dark,L"foreground"),bg=schemeColor(values,dark,L"background");
        auto tint=mix(bg,fg,dark?.075:.085);
        const bool effects=glassEnabled();
        auto idle=mix(bg,fg,dark?.09:.06);
        auto focus=mix(bg,fg,dark?.21:.14);
        if (effects) {
            idle.A=94;focus.A=142;
            tint.A=dark?155:177;
        }
        panel.Background(M::SolidColorBrush(tint));
        idleFill.Color(idle);
        focusFill.Color(focus);
        inputFill.Background(field.FocusState()==X::FocusState::Unfocused ? idleFill : focusFill);
        auto ink=M::SolidColorBrush(fg);
        field.Foreground(ink);
        auto secondary=M::SolidColorBrush(mix(fg,bg,.19));
        counter.Foreground(secondary);magnifier.Foreground(secondary);
        for(auto b:{previous,next,close}) b.Foreground(ink);
    }
};
std::unique_ptr<OutputSearchBar> makeOutputSearchBar(HWND host,const std::wstring &initial,std::function<void(std::wstring)> changed) {
    return std::make_unique<TerminalFindBar>(host,initial,std::move(changed));
}
namespace Transfer = Windows::ApplicationModel::DataTransfer;
namespace Storage = Windows::Storage;

// Keep the exported tree alive while the shell owns the drag data.
struct DragStaging {
    std::filesystem::path folder;
    std::vector<RemoteFileSurface::ExportReady> readers;
    std::optional<bool> result;
    void finish(bool ok) {
        result=ok;
        auto waiting=std::move(readers);
        for (auto &ready : waiting) ready(ok);
    }
    ~DragStaging() {
        if (!folder.empty()) {
            std::thread([path=std::move(folder)] { std::error_code ec; std::filesystem::remove_all(path,ec); }).detach();
        }
    }
};
// Only consumers asking for StorageItems need a local copy. A remote move
// uses the private drag token and never requests a download.
static fire_and_forget finishFileDrag(Transfer::DataProviderRequest request, Transfer::DataProviderDeferral deferral,
                                      std::wstring path, bool directory, bool ok) {
    try {
        if (ok) {
            Storage::IStorageItem item{nullptr};
            if (directory) item = co_await Storage::StorageFolder::GetFolderFromPathAsync(path);
            else item = co_await Storage::StorageFile::GetFileFromPathAsync(path);
            request.SetData(single_threaded_vector<Storage::IStorageItem>({item}).GetView());
        }
    } catch (...) {}
    deferral.Complete();
}
static fire_and_forget acceptFileDrop(X::DragEventArgs args, std::shared_ptr<bool> alive,
    std::wstring directory, decltype(RemoteFileSurface::uploadDrop) upload, C::TextBlock status) {
    auto deferral = args.GetDeferral();
    try {
        auto items = co_await args.DataView().GetStorageItemsAsync();
        std::vector<std::wstring> paths;
        for (const auto &item : items) {
            if (item.Path().empty()) throw hresult_invalid_argument();
            paths.emplace_back(item.Path());
        }
        if (*alive && upload) upload(directory, paths);
    } catch (...) { if (*alive) status.Text(L"无法读取拖入的本地路径。"); }
    deferral.Complete();
}
// Keep WinUI's focus and layout tree intact. Only cut the host visual while
// the sheet is open, so its live glass cannot reveal text from the page below.
struct SheetMask : implements<SheetMask,Windows::Graphics::IGeometrySource2D,
                                    ABI::Windows::Graphics::IGeometrySource2DInterop> {
    D2D1_RECT_F bounds;
    D2D1_ROUNDED_RECT hole;
    SheetMask(float width,float height,float w,float h) {
        bounds=D2D1::RectF(0,0,width,height);
        // Leave the antialiased perimeter over the host, not an uncovered seam.
        auto rect=D2D1::RectF((width-w)/2+.5f,(height-h)/2+.5f,(width+w)/2-.5f,(height+h)/2-.5f);
        hole=D2D1::RoundedRect(rect,float(dialogCorners.TopLeft)-.5f,float(dialogCorners.TopLeft)-.5f);
    }
    HRESULT __stdcall TryGetGeometryUsingFactory(ID2D1Factory *factory,ID2D1Geometry **out) noexcept override {
        ID2D1GeometryGroup *group=nullptr;
        auto hr=glassCutout(factory,bounds,hole,&group);
        *out=group;
        return hr;
    }
    HRESULT __stdcall GetGeometry(ID2D1Geometry **out) noexcept override {
        *out=nullptr;
        com_ptr<ID2D1Factory> factory;
        HRESULT hr=D2D1CreateFactory(D2D1_FACTORY_TYPE_MULTI_THREADED,factory.put());
        return FAILED(hr)?hr:TryGetGeometryUsingFactory(factory.get(),out);
    }
};

static X::FrameworkElement sheetSurface(C::ContentDialog const &dialog) {
    auto node=dialog.Content().try_as<X::FrameworkElement>();
    while (node && node.Name()!=L"BackgroundElement")
        node=M::VisualTreeHelper::GetParent(node).try_as<X::FrameworkElement>();
    if (!node && M::VisualTreeHelper::GetChildrenCount(dialog)) {
        auto tree=M::VisualTreeHelper::GetChild(dialog,0).try_as<X::FrameworkElement>();
        if (tree) node=tree.FindName(L"BackgroundElement").try_as<X::FrameworkElement>();
    }
    return node;
}

static void revealSheetGlass(C::ContentDialog const &prompt,C::Grid const &root,M::SolidColorBrush const &glass) {
    prompt.Opened([root,glass](C::ContentDialog const &dialog,auto &&) {
        auto visual=X::Hosting::ElementCompositionPreview::GetElementVisual(root);
        // The popup can open before its template has been measured. XAML may
        // also replace the host clip when focus changes or content reflows.
        auto fit=[visual,host=make_weak(root),owner=make_weak(dialog),glass,
                  previous=std::array<float,4>{}](auto &&,auto &&) mutable {
            auto root=host.get();
            auto dialog=owner.get();
            if (!root || !dialog) return;
            auto node=sheetSurface(dialog);
            if (!node) return;
            std::array<float,4> size{float(root.ActualWidth()),float(root.ActualHeight()),
                                     float(node.ActualWidth()),float(node.ActualHeight())};
            if (size[2]<=0 || size[3]<=0 || (size==previous && visual.Clip())) return;
            previous=size;
            if (auto border=node.try_as<C::Border>()) border.BorderThickness({});
            if (auto grid=node.try_as<C::Grid>()) grid.BorderThickness({});
            try {
                auto c=visual.Compositor();
                Microsoft::UI::Composition::CompositionPath path(make<SheetMask>(size[0],size[1],size[2],size[3]));
                auto clip=c.CreateGeometricClip(c.CreatePathGeometry(path));
                visual.Clip(clip);
                glass.Opacity(.68);
            } catch (hresult_error const &) {
                visual.Clip(nullptr);
                glass.Opacity(.82);
            }
        };
        fit(nullptr,nullptr);
        auto token=dialog.LayoutUpdated(fit);
        dialog.Closed([visual,token](C::ContentDialog const &sender,auto &&) {
            sender.LayoutUpdated(token);
            visual.Clip(nullptr);
        });
    });
}
template<class Apply>
static void controlSurfaces(UiColor bg,UiColor fg,UiColor accent,bool dark,Apply apply) {
    const bool clear=glassEnabled();
    auto tint=[&](UiColor color,double strength) {
        auto fill=mix(bg,color,strength);
        if (clear) fill.A=dark?148:173;
        return fill;
    };
    for (auto key:{L"TextControlBackground",L"ButtonBackground",L"ComboBoxBackground"})
        apply(key,tint(fg,.13));
    for (auto key:{L"TextControlBackgroundPointerOver",L"ButtonBackgroundPointerOver",L"ComboBoxBackgroundPointerOver"})
        apply(key,tint(fg,.19));
    for (auto key:{L"TextControlBackgroundFocused",L"ButtonBackgroundPressed",L"ComboBoxBackgroundPressed"})
        apply(key,tint(accent,.33));
    auto popup=bg;
    if (clear) popup.A=dark?210:220;
    apply(L"ComboBoxDropDownBackground",popup);
    apply(L"FlyoutPresenterBackground",popup);
}

static C::ContentDialog appPrompt(C::Grid root,UiColor bg,UiColor fg,UiColor accent,const wchar_t *title,const wchar_t *action,C::ContentDialogButton defaultButton) {
    C::ContentDialog prompt;
    prompt.XamlRoot(root.XamlRoot());
    prompt.RequestedTheme(root.ActualTheme());
    prompt.Title(box_value(hstring(title)));
    prompt.PrimaryButtonText(action);
    prompt.CloseButtonText(L"取消");
    prompt.DefaultButton(defaultButton);
    prompt.CornerRadius(dialogCorners);
    prompt.FontFamily(M::FontFamily(interfaceFontFamily()));
    prompt.BorderThickness({0,0,0,0});
    auto resources=prompt.Resources();
    auto set=[&](const wchar_t *key,auto value) { resources.Insert(box_value(hstring(key)),box_value(value)); };
    set(L"ContentDialogMinWidth",304.);
    set(L"ContentDialogMaxWidth",360.);
    set(L"ContentDialogMinHeight",0.);
    set(L"ContentDialogPadding",X::Thickness{20,12,20,12});
    set(L"ContentDialogTitleMargin",X::Thickness{0,2,0,10});
    set(L"ContentDialogSeparatorThickness",X::Thickness{});
    set(L"ContentDialogBorderThickness",X::Thickness{});
    for (auto key:{L"ContentDialogBorderBrush",L"ContentDialogTopOverlay",L"ContentDialogSeparatorBrush",L"ContentDialogCommandSpaceBackground"})
        resources.Insert(box_value(hstring(key)),M::SolidColorBrush(UiColor{}));
    set(L"ButtonBorderThemeThickness",X::Thickness{});
    set(L"ControlCornerRadius",X::CornerRadius{17,17,17,17});
    if (!Windows::UI::ViewManagement::AccessibilitySettings().HighContrast()) {
        const bool dark=root.ActualTheme()==X::ElementTheme::Dark;
        auto surface=bg;
        surface.A=255;
        auto color=[&](const wchar_t *key,UiColor value) {
            resources.Insert(box_value(hstring(key)),M::SolidColorBrush(value));
        };
        if (Windows::UI::ViewManagement::UISettings().AdvancedEffectsEnabled()) {
            M::SolidColorBrush fill(surface);
            fill.Opacity(.68);
            revealSheetGlass(prompt,root,fill);
            prompt.Background(fill);
            color(L"SmokeFillColorDefaultBrush",UiColor{modalShadeAlpha,GetRValue(modalShade),GetGValue(modalShade),GetBValue(modalShade)});
        } else prompt.Background(M::SolidColorBrush(surface));
        resources.Insert(box_value(L"ContentDialogBackground"),prompt.Background());
        prompt.Foreground(M::SolidColorBrush(fg));

        color(L"ContentDialogForeground",fg);
        controlSurfaces(surface,fg,accent,dark,color);
        auto label=dialogButtonInk(accent);
        for (auto key : {L"AccentButtonForeground",L"AccentButtonForegroundPointerOver",L"AccentButtonForegroundPressed"})
            color(key,label);
        color(L"AccentButtonBackground",accent);
        color(L"AccentButtonBackgroundPointerOver",mix(accent,fg,.12));
        color(L"AccentButtonBackgroundPressed",mix(accent,surface,.18));
        for (auto key : {L"TextControlBorderBrush",L"TextControlBorderBrushFocused",L"TextControlBorderBrushPointerOver",
                         L"ButtonBorderBrush",L"ButtonBorderBrushPointerOver",L"ButtonBorderBrushPressed",
                         L"AccentButtonBorderBrush",L"AccentButtonBorderBrushPointerOver",L"AccentButtonBorderBrushPressed"})
            color(key,UiColor{0,0,0,0});
    }
    if (!Windows::UI::ViewManagement::AccessibilitySettings().HighContrast()) {
        auto background=bg;
        auto primaryFocus=M::SolidColorBrush(mix(accent,fg,.32));
        auto secondaryFocus=M::SolidColorBrush(mix(background,accent,.38));
        prompt.GotFocus([primaryFocus,secondaryFocus](auto &&,X::RoutedEventArgs const &args) {
            if (auto button=args.OriginalSource().try_as<C::Button>()) {
                button.UseSystemFocusVisuals(false);
                button.Background(button.Name()==L"PrimaryButton" ? primaryFocus : secondaryFocus);
            }
        });
        prompt.LostFocus([](auto &&,X::RoutedEventArgs const &args) {
            if (auto button=args.OriginalSource().try_as<C::Button>())
                button.ClearValue(C::Control::BackgroundProperty());
        });
    }
    return prompt;
}
class FileBrowserSurface final : public RemoteFileSurface {
    X::Window dialog;
    WindowGlass glass;
    HWND hwnd;
    C::Grid root,caption,header;
    UiColor fileBackground{};
    C::Border sheet;
    C::ListView list;
    C::TextBlock status;
    C::TextBox path;
    C::Button up,refresh;
    C::ProgressBar progress;
    std::wstring currentPath, dragToken;
    std::string draggedPath;

    void moveTarget(C::Control target, std::string folder) {
        target.AllowDrop(true);
        auto destination = [this,folder]() {
            if (!folder.empty()) return folder;
            auto path = utf8(currentPath);
            auto slash = path.find_last_of('/');
            return slash == 0 ? std::string("/") : path.substr(0,slash);
        };
        auto accepts = [this,destination,live=alive](X::DragEventArgs const &args) {
            return *live && transferReady && !dragToken.empty() && args.DataView().Contains(dragToken) &&
                   destination()!=draggedPath && destination()!=utf8(currentPath);
        };
        auto rest=target.Background();
        target.DragOver([this,accepts](Windows::Foundation::IInspectable const &sender,X::DragEventArgs const &args) {
            if (!accepts(args)) return;
            sender.as<C::Control>().Background(pathFocus);
            args.AcceptedOperation(Transfer::DataPackageOperation::Move);
            args.Handled(true);
        });
        target.DragLeave([rest](Windows::Foundation::IInspectable const &sender,auto &&) {sender.as<C::Control>().Background(rest);});
        target.Drop([this,rest,accepts,destination](Windows::Foundation::IInspectable const &sender,X::DragEventArgs const &args) {
            sender.as<C::Control>().Background(rest);
            if (!accepts(args) || !moveDrop) return;
            args.Handled(true);
            args.AcceptedOperation(Transfer::DataPackageOperation::Move);
            moveDrop(draggedPath,destination());
        });
    }

    M::SolidColorBrush pathRest,pathHover,pathFocus;
    bool transferReady = false;
    C::ContentDialog activePrompt{nullptr};
    std::shared_ptr<bool> alive = std::make_shared<bool>(true);
    C::CommandBar toolbar;
    std::map<int,C::AppBarButton> commands;
    M::SolidColorBrush ink,secondary,accent;

    static C::TextBlock label(hstring const &value,double size) {
        C::TextBlock t;t.Text(value);t.FontSize(size);t.FontFamily(M::FontFamily(interfaceFontFamily()));
        t.VerticalAlignment(X::VerticalAlignment::Center);
        t.TextTrimming(X::TextTrimming::CharacterEllipsis);
        return t;
    }
    static C::Grid columns() {
        C::Grid grid;
        grid.ColumnSpacing(12);
        for(int width:{0,80,72}) {
            C::ColumnDefinition col;
            if(width) col.Width({double(width),X::GridUnitType::Pixel});
            grid.ColumnDefinitions().Append(col);
        }
        return grid;
    }
    void action(int id,const wchar_t *name,const wchar_t *glyph,bool secondaryCommand=false) {
        C::AppBarButton b;C::FontIcon icon;icon.Glyph(glyph);icon.FontSize(16);
        b.Label(name);b.Icon(icon);b.IsCompact(true);
        b.CornerRadius(menuCorners);
        b.BorderThickness({0,0,0,0});
        b.Click([w=hwnd,id](auto &&,auto &&){PostMessageW(w,WM_COMMAND,id,0);});
        (secondaryCommand?toolbar.SecondaryCommands():toolbar.PrimaryCommands()).Append(b);
        commands.emplace(id,b);
    }
public:
    FileBrowserSurface(HWND owner,const RemoteHost &host) {
        auto app=dialog.AppWindow();hwnd=Microsoft::UI::GetWindowFromWindowId(app.Id());
        prepareInitialFrame(hwnd);
        app.Closing([w=hwnd](auto &&,auto const &args){if (fadeDialogOnClose(w)) args.Cancel(true);});
        SetWindowLongPtrW(hwnd,GWLP_HWNDPARENT,reinterpret_cast<LONG_PTR>(owner));
        dialog.Title(L"远程文件 · "+host.name);
        dialog.ExtendsContentIntoTitleBar(true);
        for(int h:{40,48,0,-1,-1,-1}) {
            C::RowDefinition row;
            if(h>0) row.Height({double(h),X::GridUnitType::Pixel});
            if(h<0) row.Height({1,X::GridUnitType::Auto});
            root.RowDefinitions().Append(row);
        }
        C::StackPanel title;title.Orientation(C::Orientation::Horizontal);title.Spacing(8);title.Margin({16,0,0,0});
        title.VerticalAlignment(X::VerticalAlignment::Center);
        auto cfg=loadSettings();title.Children().Append(brandMark(cfg.at(L"appIcon"), 20));
        auto heading=label(hstring(L"远程文件 · "+host.name),14);heading.Foreground(ink);title.Children().Append(heading);
        caption.Children().Append(title); root.Children().Append(caption);
        C::Grid bar;bar.Margin({16,0,16,4});bar.ColumnSpacing(8);
        for(int i=0;i<2;++i){C::ColumnDefinition col;if(!i) col.Width({1,X::GridUnitType::Auto});bar.ColumnDefinitions().Append(col);}
        C::StackPanel nav;nav.Orientation(C::Orientation::Horizontal);nav.Spacing(4);
        auto navButton=[&](C::Button b,int id,const wchar_t *name,const wchar_t *glyph) {
            C::FontIcon icon;icon.Glyph(glyph);icon.FontSize(16);b.Content(icon);
            b.Width(32);b.Height(32);b.MinWidth(0);b.MinHeight(0);
            b.Padding({0,0,0,0});b.BorderThickness({0,0,0,0});b.CornerRadius({16,16,16,16});
            b.HorizontalContentAlignment(X::HorizontalAlignment::Center);
            b.VerticalContentAlignment(X::VerticalAlignment::Center);
            b.Background(M::SolidColorBrush(UiColor{0,0,0,0}));b.Foreground(ink);
            C::ToolTipService::SetToolTip(b,box_value(hstring(name)));
            X::Automation::AutomationProperties::SetName(b,name);
            b.Click([w=hwnd,id](auto &&,auto &&){PostMessageW(w,WM_COMMAND,id,0);});
            nav.Children().Append(b);
        };
        navButton(up,IDC_FILES_UP,L"上层",L"\uE74A");
        moveTarget(up,{});
        navButton(refresh,IDC_FILES_REFRESH,L"刷新",L"\uE72C");
        nav.VerticalAlignment(X::VerticalAlignment::Center);bar.Children().Append(nav);
        path.Height(32);path.MinHeight(0);path.FontSize(14);
        path.VerticalAlignment(X::VerticalAlignment::Center);
        capsuleInput(path);
        path.PlaceholderText(L"远程目录");path.Foreground(ink);
        X::Automation::AutomationProperties::SetName(path,L"远程目录路径");
        auto composing=std::make_shared<bool>(false);
        path.TextCompositionStarted([composing](auto &&,auto &&){*composing=true;});
        path.TextCompositionEnded([composing](auto &&,auto &&){*composing=false;});
        path.PreviewKeyDown([this,composing](auto &&,auto const &args) {
            if (*composing) return;
            if (args.Key()==Windows::System::VirtualKey::Enter) {
                args.Handled(true);PostMessageW(hwnd,WM_COMMAND,IDC_FILES_PATH,0);
            } else if(args.Key()==Windows::System::VirtualKey::Escape) {
                args.Handled(true);path.Text(currentPath);list.Focus(X::FocusState::Programmatic);
            }
        });
        C::Grid::SetColumn(path,1);bar.Children().Append(path);
        C::Grid::SetRow(bar,1);root.Children().Append(bar);
        sheet.Margin({16,0,16,0});sheet.CornerRadius({12,12,12,12});sheet.Padding({4,4,4,4});
        C::Grid table;
        C::RowDefinition headings,files;headings.Height({32,X::GridUnitType::Pixel});
        table.RowDefinitions().Append(headings);table.RowDefinitions().Append(files);
        header=columns();header.Margin({12,0,16,0});
        int column=0;
        for(auto text:{L"名称",L"类型",L"字节"}) {
            auto t=label(text,12);t.Foreground(secondary);C::Grid::SetColumn(t,column++);
            if(column==3)t.HorizontalAlignment(X::HorizontalAlignment::Right);
            header.Children().Append(t);
        }
        table.Children().Append(header);C::Grid::SetRow(list,1);table.Children().Append(list);
        list.AllowDrop(true);
        list.DragOver([this](auto &&, X::DragEventArgs const &args) {
            auto data=args.DataView();
            bool accepts=transferReady && data.Contains(Transfer::StandardDataFormats::StorageItems()) && !data.Contains(L"xst.sftp.source");
            args.AcceptedOperation(accepts ? Transfer::DataPackageOperation::Copy : Transfer::DataPackageOperation::None);
            args.Handled(true);
        });
        list.Drop([this](auto &&, X::DragEventArgs const &args) {
            if (!transferReady || args.DataView().Contains(L"xst.sftp.source") ||
                !args.DataView().Contains(Transfer::StandardDataFormats::StorageItems())) return;
            args.Handled(true);
            acceptFileDrop(args, alive, currentPath, uploadDrop, status);
        });
        list.SelectionMode(C::ListViewSelectionMode::Single);
        X::Automation::AutomationProperties::SetName(list,L"远程文件列表");
        list.SelectionChanged([w=hwnd](auto &&,auto &&){PostMessageW(w,WM_COMMAND,IDC_FILES_LIST,0);});
        list.DoubleTapped([w=hwnd](auto &&,auto &&){PostMessageW(w,WM_COMMAND,IDOK,0);});
        list.KeyDown([w=hwnd](auto &&,auto const &args){
            using Key=Windows::System::VirtualKey;
            int id=args.Key()==Key::Enter?IDOK:args.Key()==Key::Back?IDC_FILES_UP:args.Key()==Key::F2?IDC_FILES_RENAME:args.Key()==Key::Delete?IDC_FILES_DELETE:0;
            if(id){args.Handled(true);PostMessageW(w,WM_COMMAND,id,0);}
        });
        sheet.Child(table);C::Grid::SetRow(sheet,2);root.Children().Append(sheet);
        toolbar.Margin({12,3,12,0});toolbar.DefaultLabelPosition(C::CommandBarDefaultLabelPosition::Right);
        toolbar.Resources().Insert(box_value(L"OverlayCornerRadius"),box_value(menuCorners));
        if (!Windows::UI::ViewManagement::AccessibilitySettings().HighContrast()) {
            for (auto key:{L"CommandBarOverflowPresenterBorderThickness",L"CommandBarOverflowPresenterBorderUpThickness",
                           L"CommandBarOverflowPresenterBorderDownThickness"})
                toolbar.Resources().Insert(box_value(hstring(key)),box_value(X::Thickness{}));
        }
        toolbar.IsDynamicOverflowEnabled(true);
        action(IDC_FILES_MKDIR,L"新建目录",L"\uE8F4");
        action(IDC_FILES_UPLOAD,L"上传文件",L"\uE898");
        action(IDC_FILES_FOLDER,L"上传目录",L"\uE8B7");
        action(IDC_FILES_DOWNLOAD,L"下载",L"\uE896");
        action(IDC_FILES_RENAME,L"重命名",L"\uE8AC");
        action(IDC_FILES_DELETE,L"删除",L"\uE74D");
        action(IDC_FILES_TERMINAL,L"交互式 SFTP",L"\uE756",true);
        C::Grid::SetRow(toolbar,3);root.Children().Append(toolbar);
        status=label(L"",12);status.TextWrapping(X::TextWrapping::Wrap);status.Foreground(secondary);
        status.IsTextSelectionEnabled(true);status.Margin({18,0,18,10});C::Grid::SetRow(status,4);root.Children().Append(status);
        progress.Visibility(X::Visibility::Collapsed);
        progress.Margin({18,0,18,12});progress.Foreground(accent);
        C::Grid::SetRow(progress,5);root.Children().Append(progress);
        dialog.Content(root);dialog.SetTitleBar(caption);applyTheme();
        UINT dpi=GetDpiForWindow(owner);app.ResizeClient({MulDiv(720,dpi,96),MulDiv(494,dpi,96)});
    }
    ~FileBrowserSurface() {
        *alive=false;
        if (activePrompt) activePrompt.Hide();
    }
    void showPrompt(C::ContentDialog prompt,std::function<void()> accepted) {
        prompt.Closed([this,live=alive,accepted=std::move(accepted)](auto &&, auto const &args) {
            if (!*live) return;
            activePrompt=nullptr;
            if (args.Result()==C::ContentDialogResult::Primary) accepted();
        });
        activePrompt=prompt;
        try { prompt.ShowAsync(); }
        catch (hresult_error const &e) { activePrompt=nullptr; setStatus(e.message().c_str()); }
    }
    void promptName(std::wstring initial, NameAccepted accepted) override {
        if (activePrompt) return;
        bool create = initial.empty();
        auto prompt=appPrompt(root,fileBackground,ink.Color(),accent.Color(),create ? L"新建目录" : L"重命名",create ? L"创建" : L"保存",C::ContentDialogButton::Primary);
        C::TextBox input;
        input.PlaceholderText(create ? L"目录名称" : L"新名称");
        X::Automation::AutomationProperties::SetName(input, input.PlaceholderText());
        input.FontSize(14);
        input.MinHeight(36);
        input.VerticalAlignment(X::VerticalAlignment::Center);
        capsuleInput(input);
        input.Text(initial);
        prompt.IsPrimaryButtonEnabled(!initial.empty());
        auto weak=make_weak(prompt);
        input.TextChanged([weak](Windows::Foundation::IInspectable const &sender,auto &&) {
            auto value=sender.as<C::TextBox>().Text();
            if (auto owner=weak.get()) owner.IsPrimaryButtonEnabled(!value.empty() && value!=L"." && value!=L".." &&
                std::wstring_view(value).find_first_of(L"/\r\n") == std::wstring_view::npos);
        });
        prompt.Content(input);
        prompt.Opened([input](auto &&,auto &&){input.Focus(X::FocusState::Programmatic);input.SelectAll();});
        showPrompt(prompt,[input,accepted=std::move(accepted)] {accepted(std::wstring(input.Text()));});
    }
    void confirmDelete(const std::wstring &question,std::function<void()> accepted) override {
        if (activePrompt) return;
        auto prompt=appPrompt(root,fileBackground,ink.Color(),accent.Color(),L"删除远程项目",L"删除",C::ContentDialogButton::Close);
        C::TextBlock message;
        message.Text(question);
        message.TextWrapping(X::TextWrapping::Wrap);
        prompt.Content(message);
        showPrompt(prompt,std::move(accepted));
    }
    HWND handle() const override {return hwnd;}
    int selection() const override {return list.SelectedIndex();}
    std::wstring typedPath() const override {return std::wstring(path.Text());}
    void restorePath() override {path.Text(currentPath);}
    void show() override {
        dialog.Activate();
        path.Focus(X::FocusState::Programmatic);
        path.Select(path.Text().size(),0);
        revealAfterLayout(hwnd,root);
    }
    void setStatus(const std::wstring &text) override {
        progress.IsIndeterminate(false);
        progress.Visibility(X::Visibility::Collapsed);
        status.TextWrapping(X::TextWrapping::Wrap);
        status.Text(text);
        C::ToolTipService::SetToolTip(status,nullptr);
    }
    void setProgress(const std::wstring &source,bool uploading,uint64_t done,uint64_t total) override {
        bool known=total!=UINT64_MAX;
        double percent=known && total ? 100.0*done/total : 0;
        auto slash=source.find_last_of(uploading?L"/\\":L"/");
        auto name=source.substr(slash+1);
        std::wstring text=uploading?L"正在上传":L"正在下载";
        if(known && total) text+=L" "+std::to_wstring(static_cast<int>(percent))+L"%";
        status.TextWrapping(X::TextWrapping::NoWrap);
        status.Text(text+L" · "+name);
        C::ToolTipService::SetToolTip(status,box_value(hstring(source)));
        progress.IsIndeterminate(!known || !total);
        progress.Value(percent);
        progress.Visibility(X::Visibility::Visible);
    }
    void setActions(bool busy,bool ready,bool atRoot,uint8_t kind) override {
        transferReady = ready;
        up.IsEnabled(ready&&!atRoot);refresh.IsEnabled(!busy);path.IsReadOnly(busy);
        commands.at(IDC_FILES_MKDIR).IsEnabled(ready);
        commands.at(IDC_FILES_UPLOAD).IsEnabled(ready);commands.at(IDC_FILES_FOLDER).IsEnabled(ready);
        commands.at(IDC_FILES_DOWNLOAD).IsEnabled(ready&&(kind==1||kind==2));
        commands.at(IDC_FILES_RENAME).IsEnabled(ready&&kind);commands.at(IDC_FILES_DELETE).IsEnabled(ready&&kind);
    }
    void setEntries(const std::vector<FileListEntry> &entries,const std::wstring &directory) override {
        list.Items().Clear();
        if (currentPath!=directory || path.Text()!=directory) {
            currentPath=directory;
            path.Text(directory);
            path.Select(path.Text().size(),0);
        }
        for(const auto &entry:entries) {
            auto name=to_hstring(entry.name);auto row=columns();
            C::Grid file;file.ColumnSpacing(8);
            C::ColumnDefinition a,b;a.Width({20,X::GridUnitType::Pixel});file.ColumnDefinitions().Append(a);file.ColumnDefinitions().Append(b);
            C::FontIcon glyph;glyph.Glyph(entry.kind==2?L"\uE8B7":L"\uE8A5");glyph.FontSize(16);glyph.Foreground(accent);
            file.Children().Append(glyph);
            auto title=label(name,14);title.Foreground(ink);C::Grid::SetColumn(title,1);file.Children().Append(title);
            row.Children().Append(file);
            auto kind=label(entry.kind==2?L"目录":entry.kind==1?L"文件":entry.kind==3?L"符号链接":L"其他",13);
            kind.Foreground(secondary);C::Grid::SetColumn(kind,1);row.Children().Append(kind);
            auto bytes=label(entry.kind==1?to_hstring(entry.size):hstring{},13);
            bytes.Foreground(secondary);bytes.HorizontalAlignment(X::HorizontalAlignment::Right);
            C::Grid::SetColumn(bytes,2);row.Children().Append(bytes);
            C::ListViewItem item;item.Content(row);item.HorizontalContentAlignment(X::HorizontalAlignment::Stretch);
            item.Padding({12,0,12,0});X::Automation::AutomationProperties::SetName(item,name);
            if (entry.kind==1 || entry.kind==2) {
                item.CanDrag(true);
                auto remote = utf8(directory) + (directory.ends_with(L'/') ? "" : "/") + entry.name;
                if (entry.kind==2) moveTarget(item,remote);
                item.DropCompleted([this,live=alive](auto &&,auto &&) {
                    if (*live) {dragToken.clear();draggedPath.clear();}
                });
                item.DragStarting([this,remote,name,folder=entry.kind==2](auto &&, X::DragStartingEventArgs const &args) {
                    if (!transferReady || !downloadDrop) { args.Cancel(true); return; }
                    try {
                        GUID guid{};
                        check_hresult(CoCreateGuid(&guid));
                        wchar_t id[40]{};
                        StringFromGUID2(guid,id,40);
                        dragToken=std::wstring(L"xst.sftp.")+id;
                        draggedPath=remote;
                        auto data=args.Data();
                        data.SetData(L"xst.sftp.source",box_value(true));
                        data.SetData(dragToken,box_value(true));
                        args.AllowedOperations(Transfer::DataPackageOperation::Copy|Transfer::DataPackageOperation::Move);
                        auto staging=std::make_shared<DragStaging>();
                        data.Destroyed([staging](auto &&,auto &&) {});
                        data.SetDataProvider(Transfer::StandardDataFormats::StorageItems(),
                            [ui=root.DispatcherQueue(),alive=alive,download=downloadDrop,remote,name,folder,staging,token=dragToken]
                            (Transfer::DataProviderRequest const &request) {
                                auto deferral=request.GetDeferral();
                                if (!ui.TryEnqueue([=] {
                                    try {
                                        if (!*alive) {deferral.Complete();return;}
                                        auto temp=std::filesystem::temp_directory_path()/token;
                                        auto dest=(temp/name.c_str()).wstring();
                                        auto ready=[request,deferral,dest,folder](bool ok) {
                                            finishFileDrag(request,deferral,dest,folder,ok);
                                        };
                                        if (staging->result) {ready(*staging->result);return;}
                                        // Multiple shell readers share one export.
                                        staging->readers.push_back(ready);
                                        if (staging->readers.size()>1) return;
                                        if (std::filesystem::create_directory(temp)) {
                                            staging->folder=temp;
                                            download(remote,dest,[staging](bool ok) {staging->finish(ok);});
                                            return;
                                        }
                                    } catch (...) {}
                                    if (staging->readers.empty()) deferral.Complete();
                                    else staging->finish(false);
                                })) deferral.Complete();
                            });
                    } catch (...) { args.Cancel(true); status.Text(L"无法准备拖出项目。"); }
                });
            }
            list.Items().Append(item);
        }
    }
    void applyTheme() override {
        auto cfg=loadSettings();bool dark=cfg.at(L"appearance")==L"dark";
        auto bg=schemeColor(cfg,dark,L"background"),fg=schemeColor(cfg,dark,L"foreground");
        bool contrast=Windows::UI::ViewManagement::AccessibilitySettings().HighContrast();
        if(contrast){
            Windows::UI::ViewManagement::UISettings sys;
            bg=sys.GetColorValue(Windows::UI::ViewManagement::UIColorType::Background);
            fg=sys.GetColorValue(Windows::UI::ViewManagement::UIColorType::Foreground);
        }
        ink.Color(fg);secondary.Color(contrast?fg:mix(fg,bg,.25));accent.Color(contrast?fg:schemeColor(cfg,dark,L"accent"));
        fileBackground=bg;
        auto panel=mix(bg,fg,dark?.065:.04);
        dialogMaterial(dialog,root,bg,dark,contrast,nullptr,&glass);
        if (dialog.SystemBackdrop()) panel.A=dark?88:110;
        sheet.Background(M::SolidColorBrush(panel));
        auto resources=path.Resources();
        if (!contrast) {
            auto pathTint=[&](UiColor color,double amount) {
                auto value=mix(panel,color,amount);
                if (dialog.SystemBackdrop()) value.A=166;
                return value;
            };
            pathRest.Color(pathTint(fg,.09));
            pathHover.Color(pathTint(fg,.16));
            pathFocus.Color(pathTint(accent.Color(),.25));
            resources.Insert(box_value(L"TextControlBackground"),pathRest);
            resources.Insert(box_value(L"TextControlBackgroundPointerOver"),pathHover);
            resources.Insert(box_value(L"TextControlBackgroundFocused"),pathFocus);
            resources.Insert(box_value(L"TextControlForegroundFocused"),ink);
            auto transparent=M::SolidColorBrush(UiColor{0,0,0,0});
            for(auto key:{L"TextControlBorderBrush",L"TextControlBorderBrushFocused",L"TextControlBorderBrushPointerOver"})
                resources.Insert(box_value(hstring(key)),transparent);
        } else resources.Clear();
        auto clear=M::SolidColorBrush(UiColor{0,0,0,0});list.Background(clear);toolbar.Background(clear);
        for(auto &[id,b]:commands){b.Foreground(ink);b.BorderThickness({0,0,0,0});}
        auto create=commands.at(IDC_FILES_MKDIR);
        create.CornerRadius({7,7,7,7});
        if (!contrast) create.Background(M::SolidColorBrush(mix(panel,fg,.07)));
    }
};
std::unique_ptr<RemoteFileSurface> makeRemoteFileSurface(HWND owner,const RemoteHost &host) {
    return std::make_unique<FileBrowserSurface>(owner,host);
}
bool runSshPrompt(const wchar_t *host,const wchar_t *prompt,bool confirm,bool loginPassword,HANDLE parent,
                  std::function<bool(std::wstring_view)> answer) {
    X::Window dialog;
    WindowGlass glass;
    auto native=dialog.AppWindow();
    HWND hwnd=Microsoft::UI::GetWindowFromWindowId(native.Id());
    dialog.Title(confirm?L"xst · 主机认证确认":L"xst · SSH 身份验证");
    auto presenter=native.Presenter().try_as<Microsoft::UI::Windowing::OverlappedPresenter>();
    if(presenter) { presenter.IsMaximizable(false); presenter.IsMinimizable(false); }
    X::GridLength automatic{1,X::GridUnitType::Auto};
    C::Grid root,caption;
    if (!Windows::UI::ViewManagement::AccessibilitySettings().HighContrast()) {
        auto clear=M::SolidColorBrush(Windows::UI::Color{0,0,0,0});
        for(auto key:{L"TextControlBorderBrush",L"TextControlBorderBrushPointerOver",L"TextControlBorderBrushFocused",
                      L"ButtonBorderBrush",L"ButtonBorderBrushPointerOver"})
            root.Resources().Insert(box_value(hstring(key)),clear);
    }
    C::RowDefinition header,body,footer;
    header.Height(automatic); footer.Height(automatic);
    root.RowDefinitions().Append(header); root.RowDefinitions().Append(body); root.RowDefinitions().Append(footer);
    caption.Height(42);
    C::StackPanel heading;
    heading.Orientation(C::Orientation::Horizontal); heading.Spacing(9); heading.Margin({16,0,0,0});
    heading.VerticalAlignment(X::VerticalAlignment::Center);
    auto values=loadSettings();
    heading.Children().Append(brandMark(values.at(L"appIcon"), 20));
    C::TextBlock title; title.Text(confirm?L"主机认证确认":L"SSH 身份验证"); title.FontSize(14);
    title.VerticalAlignment(X::VerticalAlignment::Center);
    heading.Children().Append(title);caption.Children().Append(heading);root.Children().Append(caption);
    M::SolidColorBrush panel,ink;
    auto theme=[&](const Values &current) {
        bool night=current.at(L"appearance")==L"dark";
        bool contrast=Windows::UI::ViewManagement::AccessibilitySettings().HighContrast();
        auto bg=schemeColor(current,night,L"background"),fg=schemeColor(current,night,L"foreground");
        dialogMaterial(dialog,root,bg,night,contrast,nullptr,&glass);
        auto fill=mix(bg,fg,night?.065:.04);
        if(dialog.SystemBackdrop()) fill.A=night?105:135;
        panel.Color(fill);
        ink.Color(contrast?Windows::UI::ViewManagement::UISettings().UIElementColor(
            Windows::UI::ViewManagement::UIElementType::WindowText):fg);
    };
    theme(values);
    title.Foreground(ink);
    C::ScrollViewer scroll;
    scroll.Margin({16,2,16,0});
    C::Grid::SetRow(scroll,1);root.Children().Append(scroll);
    auto card=contentCard(panel);
    C::StackPanel form;form.Spacing(8);
    C::TextBlock label;label.Text(L"远程主机");label.FontSize(12);label.Opacity(.76);
    C::TextBlock target;target.Text(host);target.FontSize(19);target.TextWrapping(X::TextWrapping::Wrap);
    target.IsTextSelectionEnabled(true);
    form.Children().Append(label);form.Children().Append(target);
    C::PasswordBox password{nullptr};
    C::TextBlock challenge;
    if(!loginPassword || confirm) {
        challenge.Text(prompt);challenge.TextWrapping(X::TextWrapping::Wrap);
        challenge.IsTextSelectionEnabled(true); form.Children().Append(challenge);
    }
    if(!confirm) {
        password=C::PasswordBox();password.Header(box_value(loginPassword?L"登录密码":L"认证应答"));
        password.PasswordRevealMode(C::PasswordRevealMode::Hidden);password.MaxLength(1022);
        capsuleInput(password);
        password.Margin({0,4,0,0});form.Children().Append(password);
    }
    C::TextBlock error;
    error.Visibility(X::Visibility::Collapsed);error.TextWrapping(X::TextWrapping::Wrap);
    for(auto text:{label,target,challenge,error}) text.Foreground(ink);
    form.Children().Append(error);card.Child(form);scroll.Content(card);
    C::StackPanel buttons;buttons.Spacing(8);buttons.Margin({16,12,16,14});
    buttons.Orientation(C::Orientation::Horizontal);buttons.HorizontalAlignment(X::HorizontalAlignment::Right);
    C::Button cancel,accept;
    cancel.Content(box_value(L"取消")); accept.Content(box_value(confirm?L"信任并继续":L"连接"));
    for(auto button:{cancel,accept}) {
        button.MinWidth(76);button.BorderThickness({0,0,0,0});button.CornerRadius({8,8,8,8});
        buttons.Children().Append(button);
    }
    C::Grid::SetRow(buttons,2);root.Children().Append(buttons);
    bool done=false,sent=false,closed=false;
    auto submit=[&] {
        if(done || WaitForSingleObject(parent,0)!=WAIT_TIMEOUT) {done=true;return;}
        hstring secret=password?password.Password():hstring{};
        if(answer(std::wstring_view(secret))) {sent=true;done=true;}
        else {error.Text(L"无法提交应答，请检查输入长度或取消连接。");error.Visibility(X::Visibility::Visible);}
    };
    auto ok=accept.Click([&](auto &&,auto &&){submit();});
    auto no=cancel.Click([&](auto &&,auto &&){done=true;});
    auto keys=root.KeyDown([&](auto &&,auto const &args){
        if(args.Key()==Windows::System::VirtualKey::Escape){args.Handled(true);done=true;}
        else if(!confirm && args.Key()==Windows::System::VirtualKey::Enter){args.Handled(true);submit();}
    });
    auto closing=dialog.Closed([&](auto &&,auto &&){closed=true;done=true;});
    dialog.Content(root);dialog.SetTitleBar(caption);
    const auto dpi=GetDpiForWindow(hwnd);
    native.ResizeClient({MulDiv(440,dpi,96),MulDiv(confirm||!loginPassword?330:232,dpi,96)});
    RECT work{},bounds{};
    if(SystemParametersInfoW(SPI_GETWORKAREA,0,&work,0) && GetWindowRect(hwnd,&bounds))
        native.Move({work.left+(work.right-work.left-bounds.right+bounds.left)/2,
                     work.top+(work.bottom-work.top-bounds.bottom+bounds.top)/2});
    dialog.Activate();
    if(password) password.Focus(X::FocusState::Programmatic); else cancel.Focus(X::FocusState::Keyboard);
    std::error_code ec;auto last=std::filesystem::last_write_time(settingsPath(),ec);
    X::DispatcherTimer watcher;
    watcher.Interval(std::chrono::milliseconds(250));
    auto watch=watcher.Tick([&](auto &&,auto &&) {
        if (WaitForSingleObject(parent,0)!=WAIT_TIMEOUT) { dialog.Close(); return; }
        auto now=std::filesystem::last_write_time(settingsPath(),ec);
        if (!ec && now!=last) {
            last=now;
            theme(loadSettings());
        }
    });
    watcher.Start();
    MSG msg{};
    while(!done && GetMessageW(&msg,nullptr,0,0)>0) {
        if(!winuiMessage(msg)){TranslateMessage(&msg);DispatchMessageW(&msg);}
    }
    watcher.Stop();
    watcher.Tick(watch);
    accept.Click(ok);cancel.Click(no);root.KeyDown(keys);dialog.Closed(closing);
    if(password) password.Password(L"");
    if(!closed) dialog.Close();
    return sent;
}

static fire_and_forget probeTerminalProxy(std::string payload, weak_ref<C::Button> button,
                                        weak_ref<C::TextBlock> status, std::shared_ptr<unsigned> revision) {
    auto ui=Microsoft::UI::Dispatching::DispatcherQueue::GetForCurrentThread();
    auto request=*revision;
    co_await resume_background();
    auto elapsed=testProxyTunnel(payload);
    SecureZeroMemory(payload.data(),payload.size());
    try {
        ui.TryEnqueue([button,status,revision,request,elapsed] {
            auto test=button.get();
            auto result=status.get();
            if (!test || !result) return;
            test.IsEnabled(true);
            if (*revision!=request) return;
            result.Text(elapsed ? L"连接成功，"+std::to_wstring(*elapsed)+L" ms" :
                std::wstring(L"连接失败，请检查代理地址、认证信息及目标可达性。"));
        });
    } catch (const hresult_error &) { /* The owning UI thread has exited. */ }
}

class GlassSettings final : public SettingsView {
    // XAML and UI Automation can retain controls after their host HWND closes.
    std::shared_ptr<int> lifetime = std::make_shared<int>(0);
    template<class F> auto whileOpen(F handler) {
        return [alive=std::weak_ptr<int>(lifetime),handler=std::move(handler)](auto &&... args) {
            if (!alive.expired()) handler(args...);
        };
    }
    HWND window;
    C::ContentDialog confirmation{nullptr};
    HWND hostDialog{};
    HWND gripWindow{};
    C::ColumnDefinition navColumn{nullptr};
    C::Grid layout;
    C::Border sidebarSurface{nullptr};
    C::ListView navigation{nullptr};
    C::ComboBox compactSections{nullptr};
    C::ScrollViewer viewport{nullptr};
    bool compact=false;
    double preferredSidebar=164., dragStartWidth=0.;
    LONG dragStartX=0;
    void positionGrip() {
        if (!navColumn) return;
        if (compact) {
            navColumn.Width({0,X::GridUnitType::Pixel});
            if (gripWindow) {
                if (GetCapture()==gripWindow) ReleaseCapture();
                ShowWindow(gripWindow,SW_HIDE);
            }
            return;
        }
        RECT client{};GetClientRect(window,&client);
        int dpi=GetDpiForWindow(window);
        double maxWidth=std::clamp(client.right*96./dpi-310.,144.,300.);
        double width=std::clamp(preferredSidebar,144.,maxWidth);
        navColumn.Width({width,X::GridUnitType::Pixel});
        if (!gripWindow) return;
        int x=int(std::lround(width*dpi/96.));
        int half=MulDiv(8,dpi,96),top=MulDiv(34,dpi,96);
        POINT origin{x-half,top};
        ClientToScreen(window,&origin);
        int bottom=IsZoomed(window)?0:MulDiv(4,dpi,96);
        SetWindowPos(gripWindow,HWND_TOP,origin.x,origin.y,half*2,std::max<LONG>(0,client.bottom-top-bottom),SWP_NOACTIVATE|SWP_SHOWWINDOW);
    }
    static LRESULT CALLBACK gripProc(HWND grip,UINT msg,WPARAM wp,LPARAM lp) {
        auto self=reinterpret_cast<GlassSettings*>(GetWindowLongPtrW(grip,GWLP_USERDATA));
        if(msg==WM_NCCREATE) {
            self=static_cast<GlassSettings*>(reinterpret_cast<CREATESTRUCTW*>(lp)->lpCreateParams);
            SetWindowLongPtrW(grip,GWLP_USERDATA,reinterpret_cast<LONG_PTR>(self));
        }
        if(self) switch(msg) {
        case WM_NCHITTEST: return self->confirmation || self->hostDialog ? HTTRANSPARENT : HTCLIENT;
        case WM_PAINT: ValidateRect(grip,nullptr);return 0;
        case WM_ERASEBKGND: return TRUE;
        case WM_SETCURSOR: SetCursor(LoadCursorW(nullptr,IDC_SIZEWE));return TRUE;
        case WM_NCLBUTTONDOWN:
        case WM_LBUTTONDOWN: {
            POINT p{};GetCursorPos(&p);self->dragStartX=p.x;
            self->dragStartWidth=self->navColumn.ActualWidth();SetFocus(self->window);SetCapture(grip);return 0;
        }
        case WM_NCMOUSEMOVE:
        case WM_MOUSEMOVE:
            if(GetCapture()==grip) {
                POINT p{};GetCursorPos(&p);
                RECT r{};GetClientRect(self->window,&r);
                double scale=96./GetDpiForWindow(self->window);
                self->preferredSidebar=std::clamp(self->dragStartWidth+(p.x-self->dragStartX)*scale,144.,std::clamp(r.right*scale-310.,144.,300.));
                self->positionGrip();
            }
            SetCursor(LoadCursorW(nullptr,IDC_SIZEWE));return 0;
        case WM_NCLBUTTONUP:
        case WM_LBUTTONUP: if(GetCapture()==grip) ReleaseCapture();return 0;
        case WM_NCDESTROY: SetWindowLongPtrW(grip,GWLP_USERDATA,0);self->gripWindow=nullptr;break;
        }
        return DefWindowProcW(grip,msg,wp,lp);
    }
    void createGrip() {
        WNDCLASSW wc{};wc.hInstance=GetModuleHandleW(nullptr);wc.lpfnWndProc=gripProc;
        wc.lpszClassName=L"xst-sidebar-grip";wc.hCursor=LoadCursorW(nullptr,IDC_SIZEWE);
        wc.hbrBackground=static_cast<HBRUSH>(GetStockObject(BLACK_BRUSH));
        RegisterClassW(&wc);
        gripWindow=CreateWindowExW(WS_EX_LAYERED | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE,wc.lpszClassName,L"调整侧栏宽度",WS_POPUP,
            0,0,0,0,window,nullptr,wc.hInstance,this);
        if(gripWindow) {
            SetLayeredWindowAttributes(gripWindow,0,1,LWA_ALPHA);
            positionGrip();
        }
    }

    bool dark, rename;
    Values draft;
    std::function<std::wstring(const Values &, const std::wstring &)> save;
    X::Hosting::DesktopWindowXamlSource island;
    C::Grid root;
    C::StackPanel fields, groups;
    C::Border aboutIcon{nullptr};
    Microsoft::UI::Windowing::AppWindowTitleBar settingsTitleBar{nullptr};
    CaptionRegions captionRegions;
    WindowGlass glass;
    std::function<bool(const RemoteHost &)> connect;
    C::StackPanel brand{nullptr};
    C::RadioButton catChoice{nullptr}, classicChoice{nullptr};
    C::ToggleSwitch traySwitch{nullptr};
    C::TextBlock error, heading;
    C::TextBlock fontSample{nullptr};
    static constexpr const wchar_t *sections[] = {L"外观", L"配色", L"终端", L"快捷键", L"远程主机", L"网络代理", L"关于"};
    static constexpr int aboutSection=int(std::size(sections))-1;
    struct SettingLocation {
        int section;
        std::wstring title, location, terms, target;
    };
    C::TextBox settingsQuery;
    C::ScrollViewer settingsScroll;
    C::Grid resultsArea;
    C::ListView resultsList;
    std::vector<SettingLocation> matches;
    bool composingQuery=false;
    std::map<std::wstring, X::UIElement> visibleSettings;
    C::TextBox name{nullptr};
    Values persisted;
    M::SolidColorBrush sectionFill;
    std::map<std::wstring,M::SolidColorBrush> schemeBrushes;
    void brushRole(const wchar_t *key,UiColor color) {
        auto it=schemeBrushes.find(key);
        if(it!=schemeBrushes.end()){it->second.Color(color);return;}
        M::SolidColorBrush brush(color);
        root.Resources().Insert(box_value(hstring(key)),brush);
        schemeBrushes.emplace(key,brush);
    }
    void settingsMaterial() {
        if (settingsTitleBar) {
            captionColors(settingsTitleBar,dark);
        }
        auto highContrast = Windows::UI::ViewManagement::AccessibilitySettings().HighContrast();
        auto bg=schemeColor(persisted,dark,L"background"),fg=schemeColor(persisted,dark,L"foreground"),
             accent=schemeColor(persisted,dark,L"accent");
        auto panel=mix(bg,fg,dark?.055:.045);
        if(!highContrast) {
            panel.A=glassEnabled() ? (dark?116:144) : 255;
            sectionFill.Color(panel);
            controlSurfaces(bg,fg,accent,dark,[this](auto key,auto color) { brushRole(key,color); });
            brushRole(L"TextFillColorPrimaryBrush",fg);
            brushRole(L"TextFillColorSecondaryBrush",mix(fg,bg,.24));
            brushRole(L"AccentTextFillColorPrimaryBrush",accent);
            brushRole(L"AccentFillColorDefaultBrush",accent);
            for(auto suffix:{L"",L"PointerOver",L"Pressed"}) {
                bool idle=!*suffix;
                for(auto prefix:{L"SliderThumbBackground",L"SliderTrackValueFill"})
                    brushRole((std::wstring(prefix)+suffix).c_str(),idle?accent:mix(accent,fg,.12));
                auto on=mix(bg,accent,idle?.48:.58),off=mix(bg,fg,idle?.24:.38);
                for(auto prefix:{L"ToggleSwitchFillOn",L"ToggleSwitchStrokeOn"})
                    if(idle) brushRole(prefix,on); else root.Resources().Insert(box_value(hstring(std::wstring(prefix)+suffix)),box_value(on));
                for(auto prefix:{L"ToggleSwitchFillOff",L"ToggleSwitchStrokeOff"})
                    if(idle) brushRole(prefix,off); else root.Resources().Insert(box_value(hstring(std::wstring(prefix)+suffix)),box_value(off));
                brushRole((L"ToggleSwitchKnobFillOn"+std::wstring(suffix)).c_str(),dark?UiColor{255,251,251,251}:UiColor{255,24,24,24});
                brushRole((L"ToggleSwitchKnobFillOff"+std::wstring(suffix)).c_str(),mix(fg,bg,.15));
            }
        }
        bool clear=glassEnabled();
        bool composed=false;
        // The rename dialog has a native caption. Extending the client glass over
        // that caption would leave its white icons directly over the desktop.
        if ((rename || clearWindowSurface(window,clear)) && clear) {
            auto tint=bg;
            tint.A=dark?184:200;
            composed=glass.setTint(window,tint);
        }
        if (!composed) glass.reset();
        if (highContrast) material(root,dark);
        else root.Background(M::SolidColorBrush(composed ? UiColor{} : bg));
    }
    void commit() {
        if (rename) return;
        Values changed;
        std::wstring problem;
        bool shortcutsChanged = false;
        for (const auto &[key,value] : draft) {
            if (persisted.at(key) == value) continue;
            auto issue = settingProblem(key,value);
            if (!issue.empty()) {
                if (problem.empty()) problem = std::move(issue);
                continue;
            }
            shortcutsChanged |= key.starts_with(L"key.");
            changed.emplace(key,value);
        }
        if (shortcutsChanged && !validShortcuts(draft)) {
            std::erase_if(changed,[](const auto &entry) { return entry.first.starts_with(L"key."); });
            if (problem.empty()) problem = L"快捷键无效或与其他操作重复。";
        }
        if (!changed.empty()) {
            auto failure = save(changed,L"");
            if (!failure.empty()) problem = std::move(failure);
            else {
                for (const auto &[key,value] : changed) persisted[key] = value;
                if (fontSample && changed.contains(L"font")) fontSample.FontFamily(M::FontFamily(persisted.at(L"font")));
                if (changed.contains(L"appearance")) setTheme(persisted.at(L"appearance") == L"dark");
            }
        }
        error.Text(problem);
    }
    static C::TextBlock text(const wchar_t *value, double size) {
        C::TextBlock t;
        t.FontFamily(M::FontFamily(interfaceFontFamily()));
        t.Text(value);
        t.FontSize(size);
        return t;
    }
    void group(const wchar_t *label) {
        auto title=text(label,16);
        title.FontWeight(Windows::UI::Text::FontWeight{600});
        title.Margin({0,groups.Children().Size()?12.:0.,0,0});
        groups.Children().Append(title);
        fields = C::StackPanel();
        fields.Spacing(12);
        auto card = contentCard(sectionFill);
        card.Child(fields);
        groups.Children().Append(card);
    }
    C::Grid row(const wchar_t *label) { return formRow(fields,label); }
    C::Grid formRow(C::StackPanel const &container,const wchar_t *label) {
        C::Grid r;
        r.ColumnSpacing(12);
        C::ColumnDefinition left, right;
        left.Width({148, X::GridUnitType::Pixel});
        r.ColumnDefinitions().Append(left);
        r.ColumnDefinitions().Append(right);
        auto l = text(label, 14);
        l.TextWrapping(X::TextWrapping::Wrap);
        l.VerticalAlignment(X::VerticalAlignment::Center);
        r.Children().Append(l);
        container.Children().Append(r);
        return r;
    }
    void put(C::Grid r, X::FrameworkElement control, X::FrameworkElement detail=nullptr) {
        C::Grid::SetColumn(control, 1);
        r.Children().Append(control);
        if (detail) {
            C::Grid::SetColumn(detail, 1);
            C::Grid::SetRow(detail, 1);
            r.Children().Append(detail);
        }
        for (int i = 0; i < (detail ? 3 : 2); ++i) {
            C::RowDefinition line;
            line.Height({1, X::GridUnitType::Auto});
            r.RowDefinitions().Append(line);
        }
        r.SizeChanged([](auto const &sender, auto const &args) {
            auto grid = sender.template as<C::Grid>();
            bool narrow = args.NewSize().Width < 420;
            C::Grid::SetColumnSpan(grid.Children().GetAt(0).template as<X::FrameworkElement>(),narrow?2:1);
            for (int i=1; i<int(grid.Children().Size()); ++i) {
                auto input = grid.Children().GetAt(i).template as<X::FrameworkElement>();
                C::Grid::SetRow(input, narrow ? i : i-1);
                C::Grid::SetColumn(input, narrow ? 0 : 1);
                C::Grid::SetColumnSpan(input, narrow ? 2 : 1);
            }
            grid.RowSpacing(narrow ? 4 : 0);
        });
    }
    void iconPicker() {
        C::Grid cards;
        cards.ColumnSpacing(4);
        catChoice = C::RadioButton();
        classicChoice = C::RadioButton();
        auto card = [&](C::RadioButton button, const wchar_t *label, std::wstring value, int column) {
            cards.ColumnDefinitions().Append(C::ColumnDefinition());
            button.HorizontalAlignment(X::HorizontalAlignment::Stretch);
            button.MinWidth(0);
            button.UseSystemFocusVisuals(false);
            button.Template(X::Markup::XamlReader::Load(LR"(
                <ControlTemplate xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                                 xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" TargetType="RadioButton">
                  <Grid Background="Transparent">
                    <Border x:Name="SelectedFill" CornerRadius="10" Opacity="0" Background="{TemplateBinding Background}"/>
                    <Border x:Name="Feedback" CornerRadius="10" Opacity="0" Background="{ThemeResource TextFillColorPrimaryBrush}"/>
                    <ContentPresenter Content="{TemplateBinding Content}" HorizontalAlignment="Center"
                                      VerticalAlignment="Center" Margin="8,9"/>
                    <VisualStateManager.VisualStateGroups>
                      <VisualStateGroup x:Name="CheckStates">
                        <VisualState x:Name="Unchecked"/>
                        <VisualState x:Name="Checked"><VisualState.Setters>
                          <Setter Target="SelectedFill.Opacity" Value="1"/>
                        </VisualState.Setters></VisualState>
                      </VisualStateGroup>
                      <VisualStateGroup x:Name="CommonStates">
                        <VisualState x:Name="Normal"/>
                        <VisualState x:Name="PointerOver"><VisualState.Setters><Setter Target="Feedback.Opacity" Value=".055"/></VisualState.Setters></VisualState>
                        <VisualState x:Name="Pressed"><VisualState.Setters><Setter Target="Feedback.Opacity" Value=".11"/></VisualState.Setters></VisualState>
                      </VisualStateGroup>
                      <VisualStateGroup x:Name="FocusStates">
                        <VisualState x:Name="Unfocused"/>
                        <VisualState x:Name="PointerFocused"/>
                        <VisualState x:Name="Focused"><VisualState.Setters><Setter Target="Feedback.Opacity" Value=".16"/></VisualState.Setters></VisualState>
                      </VisualStateGroup>
                    </VisualStateManager.VisualStateGroups>
                  </Grid>
                </ControlTemplate>)").as<C::ControlTemplate>());
            auto fill = [](C::RadioButton const &item) {
                if (Windows::UI::ViewManagement::AccessibilitySettings().HighContrast()) {
                    item.Background(M::SolidColorBrush(Windows::UI::ViewManagement::UISettings().GetColorValue(
                        Windows::UI::ViewManagement::UIColorType::Background)));
                    return;
                }
                const bool night = item.ActualTheme() == X::ElementTheme::Dark;
                item.Background(M::SolidColorBrush(night ? Windows::UI::Color{255,65,70,78}
                                                         : Windows::UI::Color{255,255,255,255}));
            };
            fill(button);
            button.ActualThemeChanged([fill](auto const &sender,auto &&) { fill(sender.template as<C::RadioButton>()); });
            C::StackPanel artwork;
            artwork.Spacing(4);
            auto mark=brandMark(value, 40);
            artwork.Children().Append(mark);
            auto caption = text(label, 13);
            caption.HorizontalAlignment(X::HorizontalAlignment::Center);
            auto weight = [caption](bool selected) {
                caption.FontWeight(Windows::UI::Text::FontWeight{static_cast<uint16_t>(selected ? 650 : 400)});
            };
            weight(draft.at(L"appIcon") == value);
            button.Checked([weight](auto &&,auto &&) { weight(true); });
            button.Unchecked([weight](auto &&,auto &&) { weight(false); });
            artwork.Children().Append(caption);
            button.Content(artwork);
            X::Automation::AutomationProperties::SetName(button, label);
            button.IsChecked(draft.at(L"appIcon") == value);
            button.Checked(whileOpen([this, value, mark](auto &&, auto &&) {
                if (draft.at(L"appIcon") != value) {
                    draft[L"appIcon"] = value;
                    commit();
                    if (persisted.at(L"appIcon")==value) confirmIcon(mark);
                }
            }));
            C::Grid::SetColumn(button, column);
            cards.Children().Append(button);
        };
        card(catChoice, L"幻彩光标猫", L"cursor-cat", 0);
        card(classicChoice, L"经典", L"classic", 1);
        C::Border track;
        track.CornerRadius({13,13,13,13});
        track.Padding({4,4,4,4});
        track.Background(M::SolidColorBrush(Windows::UI::Color{20,90,99,110}));
        track.Child(cards);
        fields.Children().Append(track);
    }
    void slider(const wchar_t *label, std::wstring key) {
        auto r = row(label);
        C::Slider s;
        s.Minimum(0);
        s.Maximum(100);
        s.StepFrequency(1);
        s.SmallChange(1);
        s.IsThumbToolTipEnabled(false);
        s.Value(_wtoi(draft[key].c_str()));
        X::Automation::AutomationProperties::SetName(s, label);
        C::Grid g;
        C::ColumnDefinition track,num,unit;
        num.Width({42,X::GridUnitType::Pixel});
        unit.Width({1,X::GridUnitType::Auto});
        g.ColumnDefinitions().Append(track);
        g.ColumnDefinitions().Append(num);
        g.ColumnDefinitions().Append(unit);
        g.Children().Append(s);

        // A single stationary capture surface handles both track clicks and
        // thumb drags. Never accumulate deltas relative to the moving thumb.
        C::Border surface;
        surface.Background(M::SolidColorBrush(UiColor{}));
        struct Drag { uint32_t id=0; double start=0,travel=0; };
        auto drag=std::make_shared<Drag>();
        auto move=[s,drag](auto const &sender,X::Input::PointerRoutedEventArgs const &args) {
            if (!drag->id || args.Pointer().PointerId()!=drag->id) return;
            double x=args.GetCurrentPoint(sender.template as<X::UIElement>()).Position().X;
            s.Value(std::round(std::clamp((x-drag->start)/drag->travel,0.,1.)*100));
            args.Handled(true);
        };
        surface.PointerPressed([s,drag,move](auto const &sender,X::Input::PointerRoutedEventArgs const &args) {
            auto track=sender.template as<C::Border>();
            auto point=args.GetCurrentPoint(track);
            if (drag->id || !point.Properties().IsLeftButtonPressed()) return;
            auto tree=M::VisualTreeHelper::GetChild(s,0).as<X::FrameworkElement>();
            auto thumb=tree.FindName(L"HorizontalThumb").try_as<X::FrameworkElement>();
            double radius=thumb ? thumb.ActualWidth()/2 : 0;
            if (!track.CapturePointer(args.Pointer())) return;
            s.Focus(X::FocusState::Pointer);
            drag->id=args.Pointer().PointerId();
            drag->travel=std::max(1.,track.ActualWidth()-2*radius);
            double offset=point.Position().X-(radius+drag->travel*s.Value()/100);
            drag->start=radius+(std::abs(offset)<=radius ? offset : 0);
            move(sender,args);
        });
        surface.PointerMoved(move);
        surface.PointerReleased([drag,move](auto const &sender,X::Input::PointerRoutedEventArgs const &args) {
            if (args.Pointer().PointerId()!=drag->id) return;
            move(sender,args);
            sender.template as<X::UIElement>().ReleasePointerCapture(args.Pointer());
        });
        surface.PointerCaptureLost(whileOpen([this,drag](auto &&,auto const &args) {
            if (args.Pointer().PointerId()!=drag->id) return;
            drag->id=0;
            commit();
        }));
        g.Children().Append(surface);

        C::TextBox value;
        value.Text(draft[key]);
        value.FontSize(13);
        value.MinWidth(0);
        value.MinHeight(28);
        value.Margin({4,0,0,0});
        value.Padding({2,0,2,0});
        value.TextAlignment(X::TextAlignment::Right);
        value.VerticalContentAlignment(X::VerticalAlignment::Center);
        value.VerticalAlignment(X::VerticalAlignment::Center);
        value.BorderThickness({});
        value.CornerRadius({6,6,6,6});
        value.IsSpellCheckEnabled(false);
        if (!Windows::UI::ViewManagement::AccessibilitySettings().HighContrast())
            value.Background(M::SolidColorBrush(UiColor{}));
        value.SizeChanged([](auto const &sender,auto &&) {
            arrangeInput(sender.template as<C::TextBox>(),L"DeleteButton");
        });
        X::Automation::AutomationProperties::SetName(value,std::wstring(label)+L"百分比");
        value.GotFocus([](auto const &sender,auto &&){sender.template as<C::TextBox>().SelectAll();});
        value.BeforeTextChanging([](auto &&,auto const &args) {
            auto v=args.NewText();
            args.Cancel(v.size()>3 || !std::all_of(v.begin(),v.end(),[](wchar_t c){return c>=L'0' && c<=L'9';}));
        });
        value.KeyDown([slider=make_weak(s)](auto const &sender,auto const &args) {
            using Key=Windows::System::VirtualKey;
            if (args.Key()!=Key::Enter && args.Key()!=Key::Escape) return;
            if (auto s=slider.get()) {
                args.Handled(true);
                if (args.Key()==Key::Escape) sender.template as<C::TextBox>().Text(std::to_wstring(int(s.Value())));
                s.Focus(X::FocusState::Keyboard);
            }
        });
        value.LostFocus(whileOpen([this,slider=make_weak(s)](auto const &sender,auto &&) {
            auto field=sender.template as<C::TextBox>();
            if (auto s=slider.get()) {
                if (!field.Text().empty()) s.Value(std::clamp(_wtoi(field.Text().c_str()),0,100));
                field.Text(std::to_wstring(int(s.Value())));
                commit();
            }
        }));
        if (!Windows::UI::ViewManagement::AccessibilitySettings().HighContrast()) {
            s.UseSystemFocusVisuals(false);
            s.GotFocus([value](auto const &sender,auto &&) {
                if (sender.template as<C::Slider>().FocusState()==X::FocusState::Keyboard)
                    value.Background(M::SolidColorBrush(value.ActualTheme()==X::ElementTheme::Dark ?
                        UiColor{52,255,255,255}:UiColor{42,0,0,0}));
            });
            s.LostFocus([value](auto &&,auto &&){value.Background(M::SolidColorBrush(UiColor{}));});
        }
        s.LostFocus(whileOpen([this](auto &&, auto &&) { commit(); }));
        s.ValueChanged(whileOpen([this, key, value](auto &&, auto const &args) {
            int percent=int(std::lround(args.NewValue()));
            draft[key]=std::to_wstring(percent);
            value.Text(draft[key]);
            if (key==L"opacity") previewTerminalOpacity(percent);
            else previewImageStrength(percent);
        }));
        C::Grid::SetColumn(value, 1);
        g.Children().Append(value);
        auto suffix=text(L"%",13);
        suffix.VerticalAlignment(X::VerticalAlignment::Center);
        C::Grid::SetColumn(suffix,2);
        g.Children().Append(suffix);
        put(r, g);
    }
    void syncTraySwitch() {
        normalizeTraySettings(draft);
        if (!traySwitch) return;
        bool required=draft.at(L"close-behavior")==L"tray";
        traySwitch.IsOn(draft.at(L"tray-icon")==L"true");
        traySwitch.IsEnabled(!required);
        traySwitch.OnContent(box_value(required ? L"随关闭方式开启" : L""));
        X::Automation::AutomationProperties::SetHelpText(traySwitch,
            required ? L"选择直接关闭后可关闭托盘图标" : L"");
    }
    void toggle(const wchar_t *label, std::wstring key) {
        auto r = row(label);
        C::ToggleSwitch sw;
        sw.Loaded([](auto const &sender,auto &&){
            auto control=sender.template as<C::ToggleSwitch>();
            control.ApplyTemplate();
            auto tree=M::VisualTreeHelper::GetChild(control,0).template as<X::FrameworkElement>();
            for(auto name:{L"SwitchKnobOff",L"SwitchKnobOn"}) {
                if(auto knob=tree.FindName(name).template try_as<X::FrameworkElement>()){
                    knob.MinWidth(14);knob.MaxWidth(14);knob.MinHeight(14);knob.MaxHeight(14);
                }
            }
        });
        if(!Windows::UI::ViewManagement::AccessibilitySettings().HighContrast()) {
            sw.UseSystemFocusVisuals(false);
            auto caption=r.Children().GetAt(0).as<C::TextBlock>();
            sw.GotFocus([caption](auto const &sender,auto &&) {
                if(sender.template as<C::ToggleSwitch>().FocusState()==X::FocusState::Keyboard)
                    caption.FontWeight(Windows::UI::Text::FontWeight{650});
            });
            sw.LostFocus([caption](auto &&,auto &&){caption.FontWeight(Windows::UI::Text::FontWeight{400});});
        }
        sw.OnContent(box_value(L""));
        sw.OffContent(box_value(L""));
        sw.IsOn(draft[key] == L"true");
        if (key==L"tray-icon") {
            X::Automation::AutomationProperties::SetAutomationId(sw, L"SettingsTrayIcon");
            traySwitch=sw;
            syncTraySwitch();
        }
        X::Automation::AutomationProperties::SetName(sw, label);
        sw.Toggled(whileOpen([this, key](auto const &box, auto &&) {
            auto value = box.template as<C::ToggleSwitch>().IsOn() ? L"true" : L"false";
            if (draft[key]==value) return;
            draft[key] = value;
            commit();
        }));
        put(r, sw);
    }
    void imagePicker(const wchar_t *label) {
        auto r = row(label);
        C::StackPanel buttons;
        buttons.Orientation(C::Orientation::Horizontal);
        C::Button choose, clear;
        choose.Content(box_value(L"选择图片…"));
        clear.Content(box_value(L"移除"));
        settingsButton(choose);
        settingsButton(clear);
        auto file = text(L"", 12);
        file.Margin({0,4,0,0});
        file.TextTrimming(X::TextTrimming::CharacterEllipsis);
        auto updateFile=[this,file] {
            auto &path=draft.at(L"image");
            file.Text(std::filesystem::path(path).filename().wstring());
            file.Visibility(path.empty()?X::Visibility::Collapsed:X::Visibility::Visible);
        };
        updateFile();
        choose.Click(whileOpen([this, updateFile](auto &&, auto &&) {
            wchar_t path[32768]{};
            OPENFILENAMEW f{sizeof f};
            f.hwndOwner = window;
            f.lpstrFile = path;
            f.nMaxFile = 32768;
            f.lpstrFilter = L"图片\0*.png;*.jpg;*.jpeg;*.bmp;*.tif;*.tiff\0\0";
            f.Flags = OFN_FILEMUSTEXIST | OFN_NOCHANGEDIR;
            if (GetOpenFileNameW(&f)) {
                draft[L"image"] = path;
                updateFile();
                commit();
            }
        }));
        clear.Click(whileOpen([this, updateFile](auto &&, auto &&) {
            draft[L"image"].clear();
            updateFile();
            commit();
        }));
        buttons.Spacing(6);
        buttons.Children().Append(choose);
        buttons.Children().Append(clear);
        put(r, buttons, file);
    }
    void input(const wchar_t *label, std::wstring key) {
        auto r = row(label);
        C::TextBox box;
        capsuleInput(box);
        box.Text(draft[key]);
        box.MinWidth(100);
        X::Automation::AutomationProperties::SetName(box, label);
        box.TextChanging(whileOpen([this, key](auto const &sender, auto &&) {
            draft[key] = sender.template as<C::TextBox>().Text();
        }));
        box.LostFocus(whileOpen([this](auto &&, auto &&) { commit(); }));
        put(r, box);
    }
    void fontPicker(const wchar_t *label) {
        std::set<std::wstring> names;
        com_ptr<IDWriteFactory> factory;
        com_ptr<IDWriteFontCollection> fonts;
        if (SUCCEEDED(DWriteCreateFactory(DWRITE_FACTORY_TYPE_SHARED,__uuidof(IDWriteFactory),reinterpret_cast<IUnknown **>(factory.put()))) &&
            SUCCEEDED(factory->GetSystemFontCollection(fonts.put(),TRUE))) {
            wchar_t locale[LOCALE_NAME_MAX_LENGTH]{};
            GetUserDefaultLocaleName(locale,LOCALE_NAME_MAX_LENGTH);
            for (UINT32 i=0;i<fonts->GetFontFamilyCount();++i) {
                com_ptr<IDWriteFontFamily> family;
                com_ptr<IDWriteFont> regular;
                com_ptr<IDWriteLocalizedStrings> labels;
                if (FAILED(fonts->GetFontFamily(i,family.put())) ||
                    FAILED(family->GetFirstMatchingFont(DWRITE_FONT_WEIGHT_NORMAL,DWRITE_FONT_STRETCH_NORMAL,
                                                        DWRITE_FONT_STYLE_NORMAL,regular.put()))) continue;
                auto face=regular.try_as<IDWriteFont1>();
                if (!face || !face->IsMonospacedFont() || FAILED(family->GetFamilyNames(labels.put()))) continue;
                UINT32 idx=0,n=0; BOOL found=FALSE;
                labels->FindLocaleName(locale,&idx,&found);
                if (!found) labels->FindLocaleName(L"en-us",&idx,&found);
                if (!found) idx=0;
                if (FAILED(labels->GetStringLength(idx,&n))) continue;
                std::wstring name(n+1,0);
                if (SUCCEEDED(labels->GetString(idx,name.data(),n+1))) { name.resize(n); names.insert(std::move(name)); }
            }
        }
        names.insert(draft.at(L"font"));
        std::vector<std::wstring> families(names.begin(),names.end());
        auto recommended=std::find(families.begin(),families.end(),L"MesloLGM Nerd Font Mono");
        if(recommended!=families.end()) std::rotate(families.begin(),recommended,recommended+1);
        auto labels=families;
        if(!labels.empty() && labels.front()==L"MesloLGM Nerd Font Mono") labels.front()+=L"（推荐）";
        choices(label,L"font",labels,families);
    }
    C::Button recording{nullptr};
    std::wstring recordingKey;
    void stopRecording() {
        if (!recording) return;
        auto &binding=draft.at(recordingKey);
        recording.Content(box_value(hstring(binding.empty()?L"未设置":binding)));
        recording=nullptr;
        recordingKey.clear();
    }
    bool captureShortcut(WPARAM key) override {
        if (!recording) return false;
        if (key==VK_ESCAPE) { stopRecording(); error.Text(L""); return true; }
        if (key==VK_CONTROL || key==VK_SHIFT || key==VK_MENU ||
            (key>=VK_LSHIFT && key<=VK_RMENU)) return true;
        auto binding=keyName(key);
        if (key==VK_DELETE) binding.clear();
        else if (binding.empty() || (binding.find(L'+')==binding.npos && !(key>=VK_F1 && key<=VK_F24))) {
            error.Text(L"请按组合键或功能键，Esc 取消。");
            return true;
        }
        for (const auto &[other,value]:draft) {
            if (!binding.empty() && other.starts_with(L"key.") && other!=recordingKey && !_wcsicmp(value.c_str(),binding.c_str())) {
                error.Text(L"该组合键已被使用，请重新输入或按 Esc 取消。");
                return true;
            }
        }
        auto previous=draft.at(recordingKey);
        draft[recordingKey]=binding;
        commit();
        if (persisted.at(recordingKey)==binding) stopRecording();
        else draft[recordingKey]=std::move(previous);
        return true;
    }
    void shortcutRow(const wchar_t *label,std::wstring key) {
        C::Button button;
        auto &binding=draft.at(key);
        button.Content(box_value(hstring(binding.empty()?L"未设置":binding)));
        button.HorizontalAlignment(X::HorizontalAlignment::Stretch);
        X::Automation::AutomationProperties::SetName(button,label);
        button.Click(whileOpen([this,key](auto const &sender,auto &&) {
            stopRecording();
            recording=sender.template as<C::Button>();
            recordingKey=key;
            error.Text(L"");
            recording.Content(box_value(L"请按组合键"));
            recording.Focus(X::FocusState::Programmatic);
        }));
        button.PreviewKeyDown(whileOpen([this](auto &&,auto const &args) {
            if (captureShortcut(static_cast<WPARAM>(args.Key()))) args.Handled(true);
        }));
        button.LostFocus(whileOpen([this](auto const &sender,auto &&) {
            if (recording && recording==sender.template as<C::Button>()) stopRecording();
        }));
        C::ToolTipService::SetToolTip(button,box_value(L"录入时按 Esc 取消，按 Delete 清除"));
        put(row(label),button);
    }
    void settingsButton(C::Button const &button,bool primary=false) {
        if (Windows::UI::ViewManagement::AccessibilitySettings().HighContrast()) return;
        auto bg=schemeColor(persisted,dark,L"background"),fg=schemeColor(persisted,dark,L"foreground"),
             accent=schemeColor(persisted,dark,L"accent");
        auto brush=[](UiColor color) { return M::SolidColorBrush(color); };
        if (primary)
            panelButton(button,brush(dialogButtonInk(accent)),brush(accent),brush(mix(accent,fg,.12)),
                        brush(mix(accent,bg,.18)),brush(mix(accent,fg,.32)));
        else
            panelButton(button,brush(fg),brush(mix(bg,fg,.14)),brush(mix(bg,fg,.20)),
                        brush(mix(bg,accent,.42)),brush(mix(bg,accent,.34)));
    }
    void configurationFile() {
        namespace fs=std::filesystem;
        auto file=settingsPath();
        std::error_code ec;
        if (!file.empty() && file.is_relative()) file=fs::absolute(file,ec);
        if (file.empty() || ec) {
            fields.Children().Append(text(L"无法获取配置文件路径。",14));
            return;
        }
        auto path=text(file.c_str(),13);
        path.FontFamily(M::FontFamily(L"Consolas"));
        path.TextWrapping(X::TextWrapping::Wrap);
        path.IsTextSelectionEnabled(true);
        C::ToolTipService::SetToolTip(path,box_value(hstring(file.c_str())));
        X::Automation::AutomationProperties::SetAutomationId(path,L"SettingsFilePath");
        fields.Children().Append(path);

        C::StackPanel buttons;
        buttons.Spacing(8);
        buttons.Orientation(C::Orientation::Horizontal);
        buttons.SizeChanged([](auto const &sender,auto const &args) {
            sender.template as<C::StackPanel>().Orientation(args.NewSize().Width<280 ?
                C::Orientation::Vertical : C::Orientation::Horizontal);
        });
        auto action=[&](const wchar_t *label,const wchar_t *glyph) {
            C::Button button;
            C::StackPanel line;
            line.Orientation(C::Orientation::Horizontal);
            line.Spacing(8);
            C::FontIcon icon;
            icon.Glyph(glyph);
            icon.FontSize(16);
            line.Children().Append(icon);
            line.Children().Append(text(label,14));
            button.Content(line);
            X::Automation::AutomationProperties::SetName(button,label);
            settingsButton(button);
            buttons.Children().Append(button);
            visibleSettings.emplace(label,button);
            return button;
        };
        auto open=action(L"打开配置文件",L"\uE8A5");
        auto folder=action(L"打开所在目录",L"\uE8B7");
        fields.Children().Append(buttons);
        open.Click(whileOpen([this,file](auto &&,auto &&) {
            std::error_code ec;
            // Never replace a file written by another instance between the check and creation.
            if (!fs::exists(file,ec) && !ec) saveSettings(persisted,false);
            if (!fs::is_regular_file(file,ec) ||
                INT_PTR(ShellExecuteW(window,L"open",file.c_str(),nullptr,nullptr,SW_SHOWNORMAL))<=32)
                showAppError(window,L"配置文件",L"无法打开配置文件，请检查目录权限和 .json 文件的默认应用。");
        }));
        folder.Click(whileOpen([this,file](auto &&,auto &&) {
            if (auto item=ILCreateFromPathW(file.c_str())) {
                auto result=SHOpenFolderAndSelectItems(item,0,nullptr,0);
                CoTaskMemFree(item);
                if (SUCCEEDED(result)) return;
            }
            auto directory=file.parent_path();
            std::error_code ec;
            fs::create_directories(directory,ec);
            if (ec || INT_PTR(ShellExecuteW(window,L"open",directory.c_str(),nullptr,nullptr,SW_SHOWNORMAL))<=32)
                showAppError(window,L"配置文件",L"无法打开配置文件所在目录，请检查目录权限。");
        }));
    }
    void shellPicker(const wchar_t *label) {
        using Preset = std::pair<std::wstring,std::wstring>;
        std::vector<Preset> presets{{L"Windows PowerShell", L"powershell.exe -NoLogo"}, {L"CMD", L"cmd.exe"}};
        auto locate = [](const wchar_t *file) -> std::filesystem::path {
            wchar_t path[32768];
            const wchar_t *dirs = _wgetenv(L"PATH");
            DWORD n = dirs ? SearchPathW(dirs,file,nullptr,DWORD(std::size(path)),path,nullptr) : 0;
            return n && n < std::size(path) ? std::filesystem::path(path) : std::filesystem::path{};
        };
        auto addInstalled = [&](const wchar_t *title, const std::filesystem::path &path, const wchar_t *args) {
            std::error_code ec;
            if (std::filesystem::is_regular_file(path,ec))
                presets.emplace_back(title,L"\"" + path.wstring() + L"\"" + args);
        };
        addInstalled(L"PowerShell 7",locate(L"pwsh.exe"),L" -NoLogo");
        auto git = locate(L"git.exe");
        if (!git.empty()) addInstalled(L"Git Bash",git.parent_path().parent_path() / L"bin/bash.exe",L" --login -i");
        wchar_t distro[128];
        DWORD size = sizeof(distro);
        if (RegGetValueW(HKEY_CURRENT_USER,L"Software\\Microsoft\\Windows\\CurrentVersion\\Lxss",
                         L"DefaultDistribution",RRF_RT_REG_SZ,nullptr,distro,&size) == ERROR_SUCCESS)
            addInstalled(L"WSL",locate(L"wsl.exe"),L"");

        C::StackPanel panel;
        panel.Spacing(6);
        C::ComboBox box;
        C::TextBox custom;
        capsuleInput(box);
        capsuleInput(custom);
        box.HorizontalAlignment(X::HorizontalAlignment::Stretch);
        X::Automation::AutomationProperties::SetName(box,label);
        X::Automation::AutomationProperties::SetName(custom,L"自定义启动命令");
        int selected = int(presets.size());
        for (const auto &[title,cmd] : presets) {
            box.Items().Append(box_value(hstring(title)));
            if (cmd == draft[L"shell"]) selected = int(box.Items().Size())-1;
        }
        box.Items().Append(box_value(L"自定义…"));
        box.SelectedIndex(selected);
        custom.Text(draft[L"shell"]);
        custom.Visibility(selected == int(presets.size()) ? X::Visibility::Visible : X::Visibility::Collapsed);
        custom.TextChanging(whileOpen([this](auto const &sender, auto &&) {
            auto edit = sender.template as<C::TextBox>();
            if (edit.Visibility() == X::Visibility::Visible) draft[L"shell"] = edit.Text();
        }));
        custom.LostFocus(whileOpen([this](auto &&, auto &&) { commit(); }));
        box.SelectionChanged(whileOpen([this,presets,custom](auto const &sender, auto &&) {
            int i = sender.template as<C::ComboBox>().SelectedIndex();
            if (i < 0) return;
            bool editing = i == int(presets.size());
            custom.Visibility(editing ? X::Visibility::Visible : X::Visibility::Collapsed);
            draft[L"shell"] = editing ? std::wstring(custom.Text()) : presets.at(i).second;
            commit();
            if (editing) custom.Focus(X::FocusState::Programmatic);
        }));
        panel.Children().Append(box);
        panel.Children().Append(custom);
        put(row(label),panel);
    }
    void choices(const wchar_t *label, std::wstring key, std::vector<std::wstring> labels,
                 std::vector<std::wstring> values) {
        auto r = row(label);
        C::ComboBox box;
        capsuleInput(box);
        box.HorizontalAlignment(X::HorizontalAlignment::Stretch);
        X::Automation::AutomationProperties::SetName(box, label);
        for (auto &s : labels)
            box.Items().Append(box_value(hstring(s)));
        auto it = std::find(values.begin(), values.end(), draft[key]);
        box.SelectedIndex(it == values.end() ? 0 : int(it - values.begin()));
        box.SelectionChanged(whileOpen([this, key, values](auto const &sender, auto &&) {
            int i = sender.template as<C::ComboBox>().SelectedIndex();
            if (i >= 0) {
                draft[key] = values[i];
                if (key==L"close-behavior") syncTraySwitch();
                commit();
            }
        }));
        put(r, box);
    }
    void sizePicker(const wchar_t *label) {
        constexpr int first = 9, last = 36;
        C::ComboBox box;
        capsuleInput(box);
        box.IsEditable(false);
        box.IsTextSearchEnabled(false);
        box.MinHeight(36);
        box.HorizontalAlignment(X::HorizontalAlignment::Stretch);
        X::Automation::AutomationProperties::SetName(box, label);
        for (int size = first; size <= last; ++size)
            box.Items().Append(box_value(hstring(std::to_wstring(size))));
        int current = std::clamp(_wtoi(draft.at(L"size").c_str()), 6, 72);
        if (current >= first && current <= last)
            box.SelectedIndex(current - first);
        else
            // Shortcuts and older settings can specify a size outside the picker.
            box.PlaceholderText(hstring(std::to_wstring(current)));
        box.SelectionChanged(whileOpen([this](auto const &sender, auto &&) {
            int index = sender.template as<C::ComboBox>().SelectedIndex();
            if (index < 0) return;
            int size = first + index;
            draft[L"size"] = std::to_wstring(size);
            commit();
            if (fontSample) fontSample.FontSize(size * 96. / 72.);
        }));
        put(row(label), box);
    }
    void presetPicker(const wchar_t *label) {
        struct Preset { const wchar_t *name,*mode,*roles[8]; };
        static constexpr Preset presets[]{
#include "xst_presets.inc"
        };
        std::wstring mode=dark?L"dark":L"light",prefix=mode+L"-";
        std::wstring base;
        for (int i=0;i<16;++i) {
            wchar_t hex[7]; swprintf_s(hex,L"%06X",dark?xst_dark_ansi[i]:xst_light_ansi[i]);
            if(i) base+=L' ';
            base+=hex;
        }
        auto paletteFor=[base](const Preset &p) {
            std::wistringstream in(base); std::wstring result,word;
            for(int i=0;in>>word;++i) {
                if(i>=1 && i<=5 && *p.roles[i+2]) word=p.roles[i+2]+1;
                if(i) result+=L' ';
                result+=word;
            }
            return result;
        };
        C::ComboBox box;
        capsuleInput(box);
        box.HorizontalAlignment(X::HorizontalAlignment::Stretch);
        X::Automation::AutomationProperties::SetName(box,label);
        box.Items().Append(box_value(L"自定义"));
        std::vector<const Preset*> choices{nullptr};
        int selected=0;
        for(auto &p:presets) if(p.mode==mode) {
            choices.push_back(&p); box.Items().Append(box_value(hstring(p.name)));
            if(draft[prefix+L"background"]==p.roles[0] && draft[prefix+L"foreground"]==p.roles[1] &&
               draft[prefix+L"accent"]==p.roles[2] && draft[prefix+L"ansi"]==paletteFor(p)) selected=int(choices.size()-1);
        }
        box.SelectedIndex(selected);
        box.SelectionChanged(whileOpen([this,prefix,choices,paletteFor](auto const &sender,auto &&) {
            int index=sender.template as<C::ComboBox>().SelectedIndex();
            if(index<=0) return;
            const auto &p=*choices.at(index);
            draft[prefix+L"background"]=p.roles[0];draft[prefix+L"foreground"]=p.roles[1];
            draft[prefix+L"accent"]=p.roles[2];draft[prefix+L"ansi"]=paletteFor(p);
            commit(); if(draft==persisted) page(1);
        }));
        put(row(label),box);
    }
    void colorRow(const wchar_t *label, std::wstring key) {
        auto r = row(label);
        C::StackPanel line;
        line.Spacing(8);
        line.Orientation(C::Orientation::Horizontal);
        C::Button chip;
        chip.Width(38);
        chip.Height(24);
        chip.Padding({0, 0, 0, 0});
        X::Automation::AutomationProperties::SetName(chip, L"选择"+std::wstring(label));
        C::TextBox hex;
        capsuleInput(hex);
        hex.Width(112);
        hex.Text(draft[key]);
        X::Automation::AutomationProperties::SetName(hex, label);
        auto tint = [](std::wstring const &s) {
            auto n = wcstoul(s.c_str() + (s.starts_with(L"#") ? 1 : 0), nullptr, 16);
            return Windows::UI::Color{255, uint8_t(n >> 16), uint8_t(n >> 8), uint8_t(n)};
        };
        chip.Background(M::SolidColorBrush(tint(draft[key])));
        auto weakChip = make_weak(chip);
        auto weakHex = make_weak(hex);
        hex.TextChanging(whileOpen([this, key, weakChip, tint](auto const &sender, auto &&) {
            auto value = std::wstring(sender.template as<C::TextBox>().Text());
            draft[key] = value;
            if (auto b = weakChip.get(); b && value.size() == 7)
                b.Background(M::SolidColorBrush(tint(value)));
        }));
        hex.LostFocus(whileOpen([this](auto &&, auto &&) { commit(); }));
        chip.Click(whileOpen([this, key, weakHex, tint](auto const &sender, auto &&) {
            C::ColorPicker picker;
            picker.IsAlphaEnabled(false);
            picker.Color(tint(draft[key]));
            picker.ColorChanged([weakHex](auto &&, auto const &args) {
                auto c = args.NewColor();
                wchar_t s[8];
                swprintf_s(s, L"#%02X%02X%02X", c.R, c.G, c.B);
                if (auto box = weakHex.get())
                    box.Text(s);
            });
            C::Flyout fly;
            fly.Content(picker);
            fly.Closed(whileOpen([this](auto &&, auto &&) { commit(); }));
            fly.ShowAt(sender.template as<C::Button>());
        }));
        line.Children().Append(chip);
        line.Children().Append(hex);
        put(r, line);
    }
    void palette(std::wstring key) {
        std::wistringstream in(draft[key]);
        for (int line = 0; line < 2; line++) {
            auto r = row(line ? L"高亮" : L"标准");
            C::StackPanel strip;
            strip.Orientation(C::Orientation::Horizontal);
            strip.Spacing(3);
            for (int j = 0; j < 8; j++) {
                std::wstring value;
                in >> value;
                auto rgb = wcstoul(value.c_str(), nullptr, 16);
                Windows::UI::Color color{255, uint8_t(rgb >> 16), uint8_t(rgb >> 8), uint8_t(rgb)};
                C::Button chip;
                chip.MinWidth(22);
                chip.Width(22);
                chip.Height(22);
                chip.Padding({0, 0, 0, 0});
                chip.Background(M::SolidColorBrush(color));
                int index = line * 8 + j;
                X::Automation::AutomationProperties::SetName(chip, L"ANSI " + std::to_wstring(index));
                chip.Click(whileOpen([this, key, index](auto const &sender, auto &&) {
                    auto button = sender.template as<C::Button>();
                    auto weak = make_weak(button);
                    C::Flyout fly;
                    C::ColorPicker picker;
                    picker.IsAlphaEnabled(false);
                    picker.Color(button.Background().template as<M::SolidColorBrush>().Color());
                    picker.ColorChanged(whileOpen([this, key, index, weak](auto &&, auto const &args) {
                        auto c = args.NewColor();
                        wchar_t hex[8];
                        swprintf_s(hex, L"%02X%02X%02X", c.R, c.G, c.B);
                        std::wistringstream values(draft[key]);
                        std::wstring word, result;
                        for (int n = 0; values >> word; n++) {
                            if (n)
                                result += L' ';
                            result += n == index ? hex : word;
                        }
                        draft[key] = result;
                        if (auto b = weak.get())
                            b.Background(M::SolidColorBrush(c));
                    }));
                    fly.Content(picker);
                    fly.Closed(whileOpen([this](auto &&, auto &&) { commit(); }));
                    fly.ShowAt(button);
                }));
                strip.Children().Append(chip);
            }
            put(r, strip);
        }
    }
    void hostForm(std::optional<RemoteHost> original,C::Button invokingButton) try {
        if (confirmation || activateAppPanel(window)) return;
        const auto title=original ? L"编辑远程主机" : L"添加远程主机";
        PanelWindow panel(window,title,true);
        auto hwnd=panel.hwnd;
        auto dialog=panel.dialog;
        auto surface=panel.root;
        C::Grid content;
        C::RowDefinition header,body,footer;
        header.Height({48,X::GridUnitType::Pixel});
        footer.Height({1,X::GridUnitType::Auto});
        content.RowDefinitions().Append(header);
        content.RowDefinitions().Append(body);
        content.RowDefinitions().Append(footer);
        auto caption=text(title,20);
        caption.Margin({20,0,44,0});
        caption.VerticalAlignment(X::VerticalAlignment::Center);
        caption.IsHitTestVisible(false);
        content.Children().Append(caption);
        surface.Children().Append(content);
        C::StackPanel form;
        form.Spacing(6);
        auto row=[&](const wchar_t *label) {
            auto line=formRow(form,label);
            line.ColumnDefinitions().GetAt(0).Width({116,X::GridUnitType::Pixel});
            return line;
        };
        auto host = original.value_or(RemoteHost{});
        auto input = [&](const wchar_t *label, const std::wstring &value) {
            C::TextBox box;
            capsuleInput(box);
            box.Text(value);
            X::Automation::AutomationProperties::SetName(box,label);
            put(row(label),box);
            return box;
        };
        auto nameBox = input(L"名称",host.name);
        auto groupBox = input(L"分组",host.group);
        groupBox.PlaceholderText(L"未分组");
        auto address = input(L"主机 / SSH 别名",host.host);
        auto user = input(L"用户名（可选）",host.user);
        auto port = input(L"端口（可选）",host.port ? std::to_wstring(host.port) : L"");
        port.PlaceholderText(L"SSH 默认端口");
        C::ComboBox protocol;
        capsuleInput(protocol);
        for (auto label : {L"默认",L"HTTP",L"HTTPS",L"SOCKS5"}) protocol.Items().Append(box_value(hstring(label)));
        protocol.SelectedIndex(host.proxy.empty()?0:host.proxy.starts_with(L"http://")?1:host.proxy.starts_with(L"https://")?2:3);
        X::Automation::AutomationProperties::SetName(protocol,L"代理协议");
        C::TextBox endpoint;
        capsuleInput(endpoint);
        endpoint.PlaceholderText(L"127.0.0.1:1080");
        if (!host.proxy.empty()) endpoint.Text(host.proxy.substr(host.proxy.find(L"://")+3));
        X::Automation::AutomationProperties::SetName(endpoint,L"代理地址和端口");
        endpoint.Visibility(host.proxy.empty()?X::Visibility::Collapsed:X::Visibility::Visible);
        C::Grid proxyRow;
        proxyRow.ColumnSpacing(8);
        C::ColumnDefinition typeColumn, endpointColumn;
        typeColumn.Width({112,X::GridUnitType::Pixel});
        proxyRow.ColumnDefinitions().Append(typeColumn);
        proxyRow.ColumnDefinitions().Append(endpointColumn);
        protocol.HorizontalAlignment(X::HorizontalAlignment::Stretch);
        proxyRow.Children().Append(protocol);
        C::Grid::SetColumn(endpoint,1);
        proxyRow.Children().Append(endpoint);
        put(row(L"代理"),proxyRow);
        C::Grid login;
        login.ColumnSpacing(8);
        login.ColumnDefinitions().Append(C::ColumnDefinition());
        login.ColumnDefinitions().Append(C::ColumnDefinition());
        C::TextBox proxyUser;
        capsuleInput(proxyUser);
        proxyUser.PlaceholderText(L"账号（可选）");
        proxyUser.Text(host.proxyUser);
        X::Automation::AutomationProperties::SetName(proxyUser,L"代理账号");
        C::PasswordBox proxyPassword;
        capsuleInput(proxyPassword);
        proxyPassword.PlaceholderText(host.proxyPasswordRef.empty()?L"密码":L"留空保留密码");
        X::Automation::AutomationProperties::SetName(proxyPassword,L"代理密码");
        login.Children().Append(proxyUser);
        C::Grid::SetColumn(proxyPassword,1);
        login.Children().Append(proxyPassword);
        proxyUser.IsEnabled(!host.proxy.empty());
        proxyPassword.IsEnabled(!host.proxy.empty());
        put(row(L"代理认证"),login);
        C::ComboBox method;
        capsuleInput(method);
        method.Items().Append(box_value(L"私钥 / SSH 配置"));
        method.Items().Append(box_value(L"密码"));
        method.SelectedIndex(host.passwordRef.empty()?0:1);
        method.HorizontalAlignment(X::HorizontalAlignment::Stretch);
        X::Automation::AutomationProperties::SetName(method,L"认证方式");
        put(row(L"认证方式"),method);
        auto passwordRow=row(L"密码");
        C::PasswordBox password;
        capsuleInput(password);
        password.MaxLength(1022);
        password.PlaceholderText(host.passwordRef.size()>6 ? L"留空保留此主机已保存的密码" : L"留空则在连接时输入");
        X::Automation::AutomationProperties::SetName(password,L"主机密码");
        C::StackPanel secretFields;
        secretFields.Spacing(4);
        secretFields.Children().Append(password);
        auto storageNote=text(L"密码保存在此用户的 Windows 凭据管理器中。",12);
        storageNote.Opacity(.74); storageNote.TextWrapping(X::TextWrapping::Wrap);
        secretFields.Children().Append(storageNote);
        put(passwordRow,secretFields);
        auto identity = row(L"私钥（可选）");
        C::Grid picker;
        picker.ColumnSpacing(8);
        C::ColumnDefinition keyColumn, browseColumn;
        browseColumn.Width({1,X::GridUnitType::Auto});
        picker.ColumnDefinitions().Append(keyColumn);
        picker.ColumnDefinitions().Append(browseColumn);
        C::TextBox key;
        capsuleInput(key);
        key.Text(host.identity);
        X::Automation::AutomationProperties::SetName(key,L"私钥路径");
        C::Button browse;
        browse.Content(box_value(L"选择文件"));
        browse.Click([hwnd,key](auto &&,auto &&) { if (auto file = choosePrivateKey(hwnd)) key.Text(*file); });
        picker.Children().Append(key);
        C::Grid::SetColumn(browse,1);
        picker.Children().Append(browse);
        put(identity,picker);
        auto showMethod=[passwordRow,identity](int i) {
            passwordRow.Visibility(i==1?X::Visibility::Visible:X::Visibility::Collapsed);
            identity.Visibility(i==0?X::Visibility::Visible:X::Visibility::Collapsed);
        };
        showMethod(method.SelectedIndex());
        method.SelectionChanged([showMethod](auto const &sender,auto &&) {
            showMethod(sender.template as<C::ComboBox>().SelectedIndex());
        });
        C::TextBlock message;
        message.TextWrapping(X::TextWrapping::Wrap);
        message.Visibility(X::Visibility::Collapsed);
        protocol.SelectionChanged([endpoint,message,proxyUser,proxyPassword](auto const &sender,auto &&) {
            bool enabled=sender.template as<C::ComboBox>().SelectedIndex()>0;
            endpoint.Visibility(enabled?X::Visibility::Visible:X::Visibility::Collapsed);
            message.Visibility(X::Visibility::Collapsed);
            proxyUser.IsEnabled(enabled);
            proxyPassword.IsEnabled(enabled);
            if (enabled) endpoint.Focus(X::FocusState::Programmatic);
            else {
                proxyUser.Text(L"");
                proxyPassword.Password(L"");
                proxyPassword.PlaceholderText(L"密码");
            }
        });
        proxyPassword.PasswordChanged([message](auto &&,auto &&) { message.Visibility(X::Visibility::Collapsed); });
        for (auto field : {nameBox,groupBox,address,user,port,key,endpoint,proxyUser})
            field.TextChanging([message](auto &&,auto &&) { message.Visibility(X::Visibility::Collapsed); });
        form.Children().Append(message);
        C::ScrollViewer scroll;
        scroll.Margin({20,0,6,0});
        form.Margin({0,0,14,0});
        scroll.Content(form);
        C::Grid::SetRow(scroll,1);
        content.Children().Append(scroll);
        C::Grid buttons;
        buttons.Margin({20,12,20,16});
        buttons.ColumnSpacing(8);
        buttons.ColumnDefinitions().Append(C::ColumnDefinition());
        buttons.ColumnDefinitions().Append(C::ColumnDefinition());
        C::Button submit,cancel;
        submit.Content(box_value(L"保存主机"));
        cancel.Content(box_value(L"取消"));
        M::SolidColorBrush ink,primaryInk,neutral,hover,pressed,focus,primary,primaryHover,primaryPressed,primaryFocus;
        panelButton(submit,primaryInk,primary,primaryHover,primaryPressed,primaryFocus);
        panelButton(cancel,ink,neutral,hover,pressed,focus);
        for (auto button:{submit,cancel}) {
            button.HorizontalAlignment(X::HorizontalAlignment::Stretch);
            buttons.Children().Append(button);
        }
        C::Grid::SetColumn(cancel,1);
        C::Grid::SetRow(buttons,2);
        content.Children().Append(buttons);
        auto close=panel.closeButton(ink,hover,pressed,focus);
        close.Margin({0,10,10,0});
        auto apply=[dialog,surface,glass=panel.glass,ink,primaryInk,neutral,hover,pressed,focus,
                    primary,primaryHover,primaryPressed,primaryFocus](const Values &values) {
            bool night=values.at(L"appearance")==L"dark";
            bool contrast=Windows::UI::ViewManagement::AccessibilitySettings().HighContrast();
            using Role=Windows::UI::ViewManagement::UIColorType;
            Windows::UI::ViewManagement::UISettings sys;
            auto bg=contrast?sys.GetColorValue(Role::Background):schemeColor(values,night,L"background");
            auto fg=contrast?sys.GetColorValue(Role::Foreground):schemeColor(values,night,L"foreground");
            auto accent=contrast?sys.GetColorValue(Role::Accent):schemeColor(values,night,L"accent");
            dialogMaterial(dialog,surface,bg,night,contrast,glass);
            ink.Color(fg);
            primaryInk.Color(contrast?fg:dialogButtonInk(accent));
            primary.Color(accent);
            primaryHover.Color(mix(accent,fg,.12));
            primaryPressed.Color(mix(accent,bg,.18));
            primaryFocus.Color(mix(accent,fg,.32));
            neutral.Color(mix(bg,fg,.14));
            hover.Color(mix(bg,fg,.20));
            pressed.Color(mix(bg,accent,.42));
            focus.Color(mix(bg,accent,.34));
            if (!contrast) {
                auto color=[surface](const wchar_t *key,UiColor value) {
                    surface.Resources().Insert(box_value(hstring(key)),M::SolidColorBrush(value));
                };
                controlSurfaces(bg,fg,accent,night,color);
                color(L"TextFillColorPrimaryBrush",fg);
                color(L"TextFillColorSecondaryBrush",mix(fg,bg,.24));
                for (auto key:{L"TextControlBorderBrush",L"TextControlBorderBrushFocused",L"TextControlBorderBrushPointerOver",
                               L"ComboBoxBorderBrush",L"ComboBoxBorderBrushPointerOver",L"ComboBoxBorderBrushFocused",
                               L"ComboBoxBorderBrushPressed",L"ButtonBorderBrush",L"ButtonBorderBrushPointerOver",L"ButtonBorderBrushPressed"})
                    color(key,UiColor{});
            }
        };
        apply(persisted);
        panel.place(window,492,476,48);

        struct EditState {
            bool composing=false,closing=false;
            std::wstring saved;
        };
        auto state=std::make_shared<EditState>();
        auto dismiss=[hwnd,state] {
            if (!std::exchange(state->closing,true)) PostMessageW(hwnd,WM_CLOSE,0,0);
        };
        dialog.AppWindow().Closing([state](auto &&,auto &&){state->closing=true;});
        auto accept=whileOpen([this,hwnd,state,dismiss,original,nameBox,groupBox,address,user,port,key,method,password,message,protocol,endpoint,proxyUser,proxyPassword] {
            if (hostDialog!=hwnd || state->closing) return;
            std::wstring number(port.Text());
            unsigned long n = wcstoul(number.c_str(),nullptr,10);
            std::wstring problem;
            if (!number.empty() && (number.find_first_not_of(L"0123456789") != number.npos || n == 0 || n > 65535)) {
                problem = L"端口应留空或填写 1 到 65535 的整数。";
                port.Focus(X::FocusState::Programmatic);
            } else {
                RemoteHost updated{std::wstring(nameBox.Text()),std::wstring(address.Text()),std::wstring(user.Text()),
                                   std::wstring(key.Text()),static_cast<uint16_t>(n)};
                auto trim=[](std::wstring value) {
                    value.erase(0,value.find_first_not_of(L" \t"));
                    value.erase(value.find_last_not_of(L" \t")+1);
                    return value;
                };
                updated.group=trim(std::wstring(groupBox.Text()));
                if (int i=protocol.SelectedIndex(); i>0) {
                    const wchar_t *schemes[]={L"",L"http://",L"https://",L"socks5://"};
                    updated.proxy=schemes[i]+trim(std::wstring(endpoint.Text()));
                }
                if (updated.host.size() > 2 && updated.host.front() == L'[' && updated.host.back() == L']')
                    updated.host = updated.host.substr(1,updated.host.size()-2);
                if (updated.name.empty()) {
                    problem = L"请填写主机名称。";
                    nameBox.Focus(X::FocusState::Programmatic);
                } else if (!validProxy(updated.proxy)) {
                    problem=L"代理地址请填写主机和端口，例如 127.0.0.1:1080。";
                    endpoint.Focus(X::FocusState::Programmatic);
                } else if (!validRemoteHost(updated)) {
                    problem = L"请检查主机地址、用户名或私钥路径。";
                } else {
                    hstring secret;
                    if (method.SelectedIndex()==1) {
                        updated.identity.clear();
                        updated.passwordRef=L"prompt";
                        if (original && original->host==updated.host && original->user==updated.user &&
                            original->port==updated.port && !original->passwordRef.empty())
                            updated.passwordRef=original->passwordRef;
                        secret=password.Password();
                    }
                    updated.proxyUser=trim(std::wstring(proxyUser.Text()));
                    auto proxySecret=proxyPassword.Password();
                    problem = saveHostForm(original ? &*original : nullptr,updated,std::wstring_view(secret),std::wstring_view(proxySecret));
                    if (problem.empty()) {
                        password.Password(L"");
                        proxyPassword.Password(L"");
                    }
                }
            }
            if (problem.empty()) {
                state->saved=nameBox.Text();
                dismiss();
                return;
            }
            message.Text(problem);
            message.Visibility(X::Visibility::Visible);
            message.StartBringIntoView();
        });
        submit.Click([accept](auto &&,auto &&) { accept(); });
        for (auto button:{cancel,close}) button.Click([dismiss](auto &&,auto &&) { dismiss(); });
        for (auto field:{nameBox,groupBox,address,user,port,key,endpoint,proxyUser}) {
            field.TextCompositionStarted([state](auto &&,auto &&){state->composing=true;});
            field.TextCompositionEnded([state](auto &&,auto &&){state->composing=false;});
        }
        surface.KeyDown([state,dismiss,accept,method,protocol](auto &&,X::Input::KeyRoutedEventArgs const &args) {
            using Key=Windows::System::VirtualKey;
            if (args.Handled() || state->composing || method.IsDropDownOpen() || protocol.IsDropDownOpen()) return;
            if (args.Key()==Key::Escape) dismiss();
            else if (args.Key()==Key::Enter) {
                auto source=args.OriginalSource();
                if (!source.try_as<C::TextBox>() && !source.try_as<C::PasswordBox>()) return;
                accept();
            } else return;
            args.Handled(true);
        });

        // Block only the settings content. Keep the frame live for moving and resizing.
        C::Border shade;
        shade.Background(M::SolidColorBrush(UiColor{modalShadeAlpha,GetRValue(modalShade),GetGValue(modalShade),GetBValue(modalShade)}));
        auto child=Microsoft::UI::GetWindowFromWindowId(island.SiteBridge().WindowId());
        dialog.Closed(whileOpen([this,child,state,invokingButton,password,proxyPassword](auto &&,auto &&) {
            if (!panels.erase(window)) return;
            state->closing=true;
            hostDialog=nullptr;
            password.Password(L"");
            proxyPassword.Password(L"");
            root.Children().RemoveAtEnd();
            EnableWindow(child,TRUE);
            SetActiveWindow(window);
            if (state->saved.empty()) invokingButton.Focus(X::FocusState::Programmatic);
            else {
                page(4);
                if (auto it=visibleSettings.find(L"host:"+state->saved); it!=visibleSettings.end()) {
                    it->second.as<C::Control>().Focus(X::FocusState::Programmatic);
                    it->second.StartBringIntoView();
                }
            }
        }));
        dialog.Activate();
        if (dialog.SystemBackdrop()) clearWindowSurface(hwnd,true);
        nameBox.DispatcherQueue().TryEnqueue(Microsoft::UI::Dispatching::DispatcherQueuePriority::Low,
            [nameBox,hwnd] { if (IsWindow(hwnd)) nameBox.Focus(X::FocusState::Keyboard); });
        revealAfterLayout(hwnd,panel.frame);
        panels.emplace(window,AppPanel{dialog,std::move(apply),false});
        root.Children().Append(shade);
        hostDialog=hwnd;
        EnableWindow(child,FALSE);
    } catch (const hresult_error &failure) {
        closeAppPanel(window);
        error.Text(failure.message());
    }
    void hostList() {
        C::StackPanel list;
        list.Spacing(8);
        C::Button add;
        add.Content(box_value(L"添加主机"));
        add.Click(whileOpen([this](auto const &sender, auto &&) { hostForm(std::nullopt,sender.template as<C::Button>()); }));
        list.Children().Append(add);
        std::wstring problem;
        auto hosts=remoteHosts(problem);
        auto sections=groupedHosts(hosts);
        for (const auto &[name,indices] : sections) {
            if (!name.empty() || sections.size()>1) {
                auto heading=text(name.empty()?L"未分组":name.c_str(),12);
                heading.TextTrimming(X::TextTrimming::CharacterEllipsis);
                heading.Opacity(.74);
                if (!name.empty()) C::ToolTipService::SetToolTip(heading,box_value(hstring(name)));
                list.Children().Append(heading);
            }
            for (auto index : indices) {
                const auto &host=hosts[index];
                C::Grid row;
                row.ColumnSpacing(8);
                C::ColumnDefinition mainColumn, actionColumn;
                actionColumn.Width({1,X::GridUnitType::Auto});
                row.ColumnDefinitions().Append(mainColumn);
                row.ColumnDefinitions().Append(actionColumn);
                C::Button open, more;
                auto clear=M::SolidColorBrush(Windows::UI::Color{0,0,0,0});
                open.Background(clear);
                more.Background(clear);
                open.BorderThickness({0,0,0,0});
                more.BorderThickness({0,0,0,0});
                open.Padding({6,8,6,8});
                open.HorizontalAlignment(X::HorizontalAlignment::Stretch);
                open.HorizontalContentAlignment(X::HorizontalAlignment::Stretch);
                C::Grid summary;
                C::ColumnDefinition glyphColumn,nameColumn;
                glyphColumn.Width({24,X::GridUnitType::Pixel});
                summary.ColumnDefinitions().Append(glyphColumn);
                summary.ColumnDefinitions().Append(nameColumn);
                summary.ColumnSpacing(10);
                C::FontIcon server;
                server.Glyph(L"\uE968"); server.FontSize(18);
                summary.Children().Append(server);
                C::StackPanel details;
                details.Spacing(2);
                auto title=text(host.name.c_str(),14);
                title.FontWeight(Windows::UI::Text::FontWeight{600});
                title.TextTrimming(X::TextTrimming::CharacterEllipsis);
                details.Children().Append(title);
                auto endpoint=host.user.empty()?host.host:host.user+L"@"+host.host;
                if (host.port) endpoint+=L" · "+std::to_wstring(host.port);
                if (endpoint!=host.name) {
                    auto address=text(endpoint.c_str(),12);
                    address.Opacity(.76);
                    address.TextTrimming(X::TextTrimming::CharacterEllipsis);
                    details.Children().Append(address);
                }
                C::Grid::SetColumn(details,1);
                summary.Children().Append(details);
                open.Content(summary);
                X::Automation::AutomationProperties::SetName(open,L"连接 "+host.name);
                C::ToolTipService::SetToolTip(open,box_value(hstring(endpoint)));
                open.Click(whileOpen([this,host](auto &&,auto &&) {
                    if (flush() && connect(host)) PostMessageW(window,WM_CLOSE,0,0);
                }));
                C::FontIcon dots; dots.Glyph(L"\uE712"); dots.FontSize(16);
                more.Content(dots); more.Width(36); more.Height(36); more.Padding({0,0,0,0});
                more.VerticalAlignment(X::VerticalAlignment::Center);
                X::Automation::AutomationProperties::SetName(more,L"更多操作 "+host.name);
                C::ToolTipService::SetToolTip(more,box_value(L"更多操作"));
                C::MenuFlyout flyout;
                C::MenuFlyoutItem edit,remove;
                edit.Text(L"编辑"); remove.Text(L"删除");
                edit.Click(whileOpen([this,host,button=make_weak(more)](auto &&,auto &&) { if (auto b=button.get()) hostForm(host,b); }));
                remove.Click(whileOpen([this,host](auto &&,auto &&) { confirm(L"删除主机配置",L"从主机列表移除“"+host.name+L"”？",L"移除",[this,host] {
                        auto problem=updateRemoteHost(&host,nullptr);
                        if (problem.empty()) page(4); else error.Text(problem);
                    }); }));
                for (auto const &entry:{edit,remove}) {
                    glassMenuItem(entry);
                    flyout.Items().Append(entry);
                }
                more.Flyout(flyout);
                C::Grid::SetColumn(more,1);
                row.Children().Append(open); row.Children().Append(more);
                visibleSettings.emplace(L"host:"+host.name,open);
                list.Children().Append(row);
            }
        }
        if (!problem.empty()) list.Children().Append(text(problem.c_str(), 13));
        fields.Children().Append(list);
    }
    void proxySettings() {
        const auto &current=persisted.at(L"terminal-proxy");
        auto separator=current.find(L"://");
        auto selector=[&](const wchar_t *label,std::initializer_list<const wchar_t *> choices,int selected) {
            C::ComboBox box;
            capsuleInput(box);
            box.HorizontalAlignment(X::HorizontalAlignment::Stretch);
            X::Automation::AutomationProperties::SetName(box,label);
            for (auto choice:choices) box.Items().Append(box_value(hstring(choice)));
            box.SelectedIndex(selected);
            auto line=row(label);
            put(line,box);
            return std::pair{box,line};
        };
        auto mode=selector(L"代理模式",{L"系统代理",L"直连",L"自定义"},current.empty()?0:current==L"off"?1:2).first;
        auto [protocol,protocolRow]=selector(L"代理协议",{L"HTTP",L"HTTPS",L"SOCKS5"},
            current.starts_with(L"https://")?1:current.starts_with(L"socks5://")?2:0);
        C::TextBox address,user;
        C::PasswordBox password;
        capsuleInput(address);
        capsuleInput(user);
        capsuleInput(password);
        X::Automation::AutomationProperties::SetName(address,L"代理地址和端口");
        X::Automation::AutomationProperties::SetName(user,L"代理账号");
        X::Automation::AutomationProperties::SetName(password,L"代理密码");
        address.PlaceholderText(L"127.0.0.1:7890");
        if (separator!=current.npos) address.Text(current.substr(separator+3));
        user.Text(persisted.at(L"terminal-proxy-user"));
        user.PlaceholderText(L"可选");
        password.PlaceholderText(user.Text().empty()?L"可选":L"留空保留已存密码");
        auto addressRow=row(L"地址和端口"),userRow=row(L"账号"),passwordRow=row(L"密码");
        put(addressRow,address);
        put(userRow,user);
        put(passwordRow,password);
        auto hint=text(L"",13);
        hint.TextWrapping(X::TextWrapping::Wrap);
        hint.Opacity(.78);
        fields.Children().Append(hint);
        C::StackPanel actionsRow;
        actionsRow.Orientation(C::Orientation::Horizontal);
        actionsRow.HorizontalAlignment(X::HorizontalAlignment::Right);
        actionsRow.Spacing(8);
        C::Button test,apply;
        test.Content(box_value(L"测试连接"));
        apply.Content(box_value(L"保存代理"));
        settingsButton(test);
        settingsButton(apply,true);
        actionsRow.Children().Append(test);
        actionsRow.Children().Append(apply);
        fields.Children().Append(actionsRow);
        auto result=text(L"",13);
        result.TextWrapping(X::TextWrapping::Wrap);
        X::Automation::AutomationProperties::SetLiveSetting(result,X::Automation::Peers::AutomationLiveSetting::Polite);
        fields.Children().Append(result);
        auto revision=std::make_shared<unsigned>(0);
        auto reset=[revision,result](auto &&,auto &&) { ++*revision;result.Text(L""); };
        auto show=[protocolRow,addressRow,userRow,passwordRow,hint,button=make_weak(test)](int index) {
            auto visibility=index==2?X::Visibility::Visible:X::Visibility::Collapsed;
            for (auto r:{protocolRow,addressRow,userRow,passwordRow}) r.Visibility(visibility);
            if (auto test=button.get()) test.Visibility(visibility);
            hint.Text(index==0 ? L"新终端优先使用系统静态代理，未配置时沿用启动环境。不解析 PAC 脚本。" :
                      index==1 ? L"新终端会清除代理环境变量。命令自身的代理设置仍然有效。" :
                      L"仅对新终端中支持代理环境变量的命令生效。测试目标为 github.com:443。"
                      L"\n密码存入 Windows 凭据管理器，子进程可通过环境变量读取。");
        };
        show(mode.SelectedIndex());
        mode.SelectionChanged([show,reset](auto const &sender,auto &&args) {
            show(sender.template as<C::ComboBox>().SelectedIndex());
            reset(sender,args);
        });
        auto edited=[password,reset](auto const &sender,auto &&args) {
            password.Password(L"");
            password.PlaceholderText(L"可选");
            reset(sender,args);
        };
        protocol.SelectionChanged(edited);
        address.TextChanging(edited);
        user.TextChanging(edited);
        password.PasswordChanged(reset);
        auto perform=whileOpen([this,mode,protocol,address,user,password,result,revision](C::Button probe) {
            ++*revision;
            bool manual=mode.SelectedIndex()==2;
            std::wstring endpoint=mode.SelectedIndex()==1?L"off":L"";
            if (manual) {
                const wchar_t *schemes[]={L"http://",L"https://",L"socks5://"};
                std::wstring value(address.Text());
                value.erase(0,value.find_first_not_of(L" \t"));
                value.erase(value.find_last_not_of(L" \t")+1);
                int i=protocol.SelectedIndex();
                if (i>=0 && i<int(std::size(schemes))) endpoint=schemes[i]+value;
                if (endpoint.empty() || !validTerminalProxy(endpoint)) {
                    result.Text(L"请输入有效的地址和端口，例如 127.0.0.1:7890 或 [::1]:7890。");
                    address.Focus(X::FocusState::Programmatic);
                    result.StartBringIntoView();
                    return;
                }
            }
            std::wstring account=manual?std::wstring(user.Text()):L"";
            std::wstring secret=manual?std::wstring(password.Password()):L"";
            std::wstring problem;
            if (probe) {
                std::wstring resolved;
                problem=terminalProxyPassword(persisted,endpoint,account,secret,resolved);
                if (problem.empty()) {
                    auto payload=utf8(endpoint)+'\0'+utf8(account)+'\0'+utf8(resolved);
                    probe.IsEnabled(false);
                    result.Text(L"正在测试连接…");
                    probeTerminalProxy(std::move(payload),make_weak(probe),make_weak(result),revision);
                }
                session_environment::wipe(resolved);
            } else {
                problem=saveTerminalProxy(persisted,endpoint,account,secret,[this](const Values &changes) {
                    auto failure=save(changes,L"");
                    if (failure.empty())
                        for (const auto &item:changes) draft[item.first]=persisted[item.first]=item.second;
                    return failure;
                });
                if (problem.empty()) {
                    if (!manual) {user.Text(L"");address.Text(L"");}
                    password.Password(L"");
                    password.PlaceholderText(account.empty()?L"可选":L"留空保留已存密码");
                    result.Text(L"已保存，对新开的本地终端生效。");
                }
            }
            session_environment::wipe(secret);
            if (!problem.empty()) result.Text(problem);
            result.StartBringIntoView();
        });
        test.Click([perform](auto const &sender,auto &&){perform(sender.template as<C::Button>());});
        apply.Click([perform](auto &&,auto &&){perform(C::Button{nullptr});});
    }
    template<class F> void eachSetting(int section, F add) {
        if (section == 0) {
            add(L"应用图标", L"应用图标", [&](auto) { iconPicker(); });
            add(L"文字", L"等宽字体", [&](auto label) { fontPicker(label); });
            add(L"文字", L"提示符文字跟随字体", [&](auto label) { toggle(label,L"prompt-font-follow"); });
            add(L"文字", L"字号（pt）", [&](auto label) { sizePicker(label); });
            add(L"窗口", L"关闭终端窗口时", [&](auto label) {
                choices(label, L"close-behavior", {L"直接关闭", L"最小化到托盘"}, {L"close", L"tray"});
            });
            add(L"窗口", L"显示托盘图标", [&](auto label) { toggle(label,L"tray-icon"); });
            add(L"窗口", L"背景不透明度", [&](auto label) { slider(label, L"opacity"); });
            add(L"窗口", L"主题", [&](auto label) {
                choices(label, L"appearance", {L"浅色", L"深色"}, {L"light", L"dark"});
            });
            add(L"窗口", L"背景图片", [&](auto label) { imagePicker(label); });
            add(L"窗口", L"图片强度", [&](auto label) { slider(label, L"image-strength"); });
            add(L"输入光标", L"光标", [&](auto label) {
                choices(label, L"cursor", {L"竖线", L"下划线", L"方块"}, {L"bar", L"underline", L"block"});
            });
            add(L"输入光标", L"光标颜色", [&](auto label) { colorRow(label,L"cursor-color"); });
            add(L"输入光标", L"跟随强调色", [&](auto label) { toggle(label, L"cursor-accent"); });
            add(L"输入光标", L"光标闪烁", [&](auto label) { toggle(label, L"cursor-blink"); });
        } else if (section == 1) {
            add(L"主题预设",L"配色方案",[&](auto label){presetPicker(label);});
            add(L"界面颜色",L"背景",[&](auto label){colorRow(label,dark?L"dark-background":L"light-background");});
            add(L"界面颜色",L"正文",[&](auto label){colorRow(label,dark?L"dark-foreground":L"light-foreground");});
            add(L"界面颜色",L"强调色",[&](auto label){colorRow(label,dark?L"dark-accent":L"light-accent");});
            add(L"深色 ANSI 调色板", L"深色 ANSI 调色板", [&](auto) { palette(L"dark-ansi"); });
            add(L"浅色 ANSI 调色板", L"浅色 ANSI 调色板", [&](auto) { palette(L"light-ansi"); });
        } else if (section == 2) {
            add(L"会话", L"关闭时提醒正在运行的程序", [&](auto label) { toggle(label, L"confirm-running"); });
            add(L"会话", L"命令完成提醒", [&](auto label) {
                choices(label, L"completion", {L"静音提醒", L"提醒并播放声音", L"关闭"}, {L"silent", L"sound", L"off"});
            });
            add(L"会话", L"启动命令", [&](auto label) { shellPicker(label); });
            add(L"配置文件", L"打开所在目录", [&](auto) { configurationFile(); });
        } else if (section == 3) {
            auto shortcuts = [&](const wchar_t *group, std::initializer_list<Action> ids) {
                for (auto id : ids)
                    add(group, actions[id].label, [&,id](auto label) {
                        shortcutRow(label, std::wstring(L"key.") + actions[id].id);
                    });
            };
            shortcuts(L"标签页", {Tab, CloseTab, Rename, PreviousTab, Next});
            shortcuts(L"分屏", {Horizontal, Vertical, SplitLeft, SplitUp, PreviousPane, NextPane, RenamePane, Close});
            shortcuts(L"编辑与搜索", {Copy, Paste, SelectAll, FindOutput, NextMatch, PreviousMatch});
            shortcuts(L"视图与布局", {ResourceMonitor, OtpCodes, LargerFont, SmallerFont, SaveLayout, RestoreLayout});
            shortcuts(L"远程连接", {RemoteHosts, RemoteFiles});
            shortcuts(L"窗口与应用", {Window, MinimizeWindow, Settings, QuitApp});
            for (int id=FirstTab; id<=LastTab; ++id)
                shortcuts(L"跳转到标签页", {static_cast<Action>(id)});
        } else if (section == 4) {
            add(L"远程主机", L"SSH 主机连接", [&](auto) { hostList(); });
        } else if (section == 5) {
            add(L"网络代理", L"代理模式", [&](auto) { proxySettings(); });
        }
    }
    void page(int i) {
        stopRecording();
        fontSample = nullptr;
        aboutIcon = nullptr;
        visibleSettings.clear();
        groups.Children().Clear();
        catChoice = nullptr;
        classicChoice = nullptr;
        traySwitch = nullptr;
        error.Text(L"");
        heading.Text(sections[i]);
        if (i >= 0 && i <= 3) {
            static constexpr OptionGroup resetGroups[]{OptionGroup::Appearance, OptionGroup::Palette,
                                                        OptionGroup::Terminal, OptionGroup::Shortcuts};
            static constexpr const wchar_t *labels[]{L"恢复默认外观", L"恢复默认配色", L"恢复默认终端设置", L"恢复默认快捷键"};
            C::Button reset;
            reset.Content(box_value(hstring(labels[i])));
            reset.HorizontalAlignment(X::HorizontalAlignment::Right);
            reset.Click(whileOpen([this,i](auto &&, auto &&) {
                auto before = draft;
                for (const auto &option : options())
                    if (option.group == resetGroups[i]) draft[option.key] = option.value;
                commit();
                if (draft == persisted) page(i);
                else draft = std::move(before);
            }));
            visibleSettings.emplace(L"reset",reset);
            groups.Children().Append(reset);
        }
        if (i == 0) {
            auto preview = contentCard(sectionFill);
            auto sample = text(L"❯ xst  Aa 0123  中文", 18);
            sample.TextWrapping(X::TextWrapping::Wrap);
            fontSample = sample;
            sample.FontFamily(M::FontFamily(draft[L"font"]));
            sample.FontSize(std::clamp(_wtof(draft[L"size"].c_str()), 6., 72.) * 96. / 72.);
            preview.Child(sample);
            groups.Children().Append(preview);
        }
        std::wstring lastGroup;
        eachSetting(i, [&](const wchar_t *groupName, const wchar_t *label, auto build) {
            if (lastGroup != groupName) {
                group(groupName);
                lastGroup = groupName;
            }
            auto first = fields.Children().Size();
            build(label);
            visibleSettings.emplace(label, fields.Children().GetAt(first));
        });
        if (i == aboutSection) {
            group(L"xst");
            C::Grid summary;
            C::ColumnDefinition logoColumn, detailsColumn;
            logoColumn.Width({1,X::GridUnitType::Auto});
            summary.ColumnDefinitions().Append(logoColumn);
            summary.ColumnDefinitions().Append(detailsColumn);
            summary.ColumnSpacing(16);
            aboutIcon = C::Border();
            aboutIcon.VerticalAlignment(X::VerticalAlignment::Center);
            aboutIcon.Child(brandMark(draft.at(L"appIcon"), 72));
            X::Automation::AutomationProperties::SetName(aboutIcon,L"xst 应用图标");
            summary.Children().Append(aboutIcon);

            C::StackPanel details;
            details.Spacing(8);
            C::Grid::SetColumn(details,1);
            summary.Children().Append(details);
            fields.Children().Append(summary);
            C::Button check;
            check.Content(box_value(L"检查更新"));
            C::Button repository;
            repository.Content(box_value(L"GitHub"));
            repository.HorizontalAlignment(X::HorizontalAlignment::Left);
            auto neutral=[](C::Button const &b) {
                if (Windows::UI::ViewManagement::AccessibilitySettings().HighContrast()) return;
                auto ink=M::SolidColorBrush(b.ActualTheme()==X::ElementTheme::Dark ?
                    UiColor{255,242,242,242} : UiColor{255,32,32,32});
                b.Foreground(ink);
                for(auto k:{L"ButtonForegroundPointerOver",L"ButtonForegroundPressed"})
                    b.Resources().Insert(box_value(hstring(k)),ink);
            };
            repository.Loaded([neutral](auto const &s,auto &&){neutral(s.template as<C::Button>());});
            repository.ActualThemeChanged([neutral](auto const &s,auto &&){neutral(s.template as<C::Button>());});
            repository.Click([](auto &&,auto &&){
                Windows::System::Launcher::LaunchUriAsync(Windows::Foundation::Uri(L"https://github.com/xiongxianzhu/xst"));
            });
            X::Automation::AutomationProperties::SetName(repository,L"在 GitHub 上打开 xst 仓库");
            auto detail = [&](const wchar_t *label, X::UIElement value) {
                C::Grid line;
                C::ColumnDefinition key, content;
                key.Width({64,X::GridUnitType::Pixel});
                line.ColumnDefinitions().Append(key);
                line.ColumnDefinitions().Append(content);
                auto caption = text(label,14);
                caption.VerticalAlignment(X::VerticalAlignment::Center);
                line.Children().Append(caption);
                C::Grid::SetColumn(value.template as<X::FrameworkElement>(),1);
                line.Children().Append(value);
                details.Children().Append(line);
            };
            C::StackPanel version;
            version.Spacing(8);
            version.Orientation(C::Orientation::Horizontal);
            auto value = text(XST_VERSION,14);
            value.VerticalAlignment(X::VerticalAlignment::Center);
            version.Children().Append(value);
            version.Children().Append(check);
            detail(L"版本",version);
            detail(L"项目仓库",repository);
            visibleSettings.emplace(L"检查更新",check);
            visibleSettings.emplace(L"项目仓库",repository);
            summary.SizeChanged([version](auto &&,auto const &args) {
                version.Orientation(args.NewSize().Width < 310 ? C::Orientation::Vertical : C::Orientation::Horizontal);
            });
            C::TextBlock status;
            status.TextWrapping(X::TextWrapping::Wrap);
            status.IsTextSelectionEnabled(true);
            status.Visibility(X::Visibility::Collapsed);
            C::HyperlinkButton link;
            C::ProgressBar progress;
            bindUpdates(window,check,status,link,progress);
            fields.Children().Append(status);
            fields.Children().Append(progress);
            fields.Children().Append(link);
        }
    }
    void addSearch(C::StackPanel sidebar, C::ListView navigation) {
        std::vector<SettingLocation> index;
        // Index setting keys and common names as well as the labels shown in the form.
        const auto defaults=options();
        for (int section=0;section<aboutSection;++section) {
            eachSetting(section,[&](const wchar_t *group,const wchar_t *label,auto) {
                std::wstring title(label), location=sections[section];
                if(location!=group) location+=L" · "+std::wstring(group);
                std::wstring terms=title+L" "+location;
                for(const auto &opt:defaults)
                    if(opt.label.find(title)!=std::wstring::npos || title.find(opt.label)!=std::wstring::npos)
                        terms+=L" "+opt.key;
                if(title==L"等宽字体") terms+=L" font 字体";
                if(title==L"启动命令") terms+=L" shell PowerShell CMD 默认终端";
                if(title==L"打开所在目录") {
                    terms+=L" config.json 配置文件路径 配置目录 文件夹 config folder";
                    index.push_back({section,L"打开配置文件",location,L"终端 打开配置文件 编辑配置文件",L"打开配置文件"});
                }
                if(title==L"背景不透明度") terms+=L" opacity 窗口透明度 窗口不透明度";
                if(title==L"主题") terms+=L" appearance 深色 浅色";
                if(title==L"SSH 主机连接") terms+=L" SFTP 添加主机 密码 私钥";
                if(title==L"代理模式") terms+=L" 系统代理 直连 自定义 proxy HTTP HTTPS SOCKS5 终端 代理地址 端口 代理账号 代理密码 测试连接";
                index.push_back({section,title,location,terms,title});
            });
            if(section<4) {
                auto title=L"恢复默认"+std::wstring(sections[section]);
                index.push_back({section,title,sections[section],title+L" 重置 默认设置 reset",L"reset"});
            }
        }
        index.push_back({aboutSection,L"检查更新",L"关于",L"关于 版本 检查更新 version update",L"检查更新"});
        index.push_back({aboutSection,L"项目仓库",L"关于",L"关于 项目仓库 GitHub repository",L"项目仓库"});
        auto search=settingsQuery;
        search.PlaceholderText(L"搜索设置");
        search.MinHeight(36);
        capsuleInput(search);
        search.FontSize(14);
        search.Padding({34,0,12,0});
        X::Automation::AutomationProperties::SetName(search,L"搜索设置");
        X::Automation::AutomationProperties::SetAutomationId(search,L"SettingsSearch");
        X::Input::KeyboardAccelerator shortcut;
        shortcut.Key(Windows::System::VirtualKey::F);
        shortcut.Modifiers(Windows::System::VirtualKeyModifiers::Control);
        shortcut.Invoked([search](auto &&,auto const &args) {
            search.Focus(X::FocusState::Keyboard);
            search.StartBringIntoView();
            search.SelectAll();
            args.Handled(true);
        });
        // Keep Ctrl+F window-wide without making the entire root a tooltip target.
        root.KeyboardAcceleratorPlacementMode(X::Input::KeyboardAcceleratorPlacementMode::Hidden);
        root.KeyboardAccelerators().Append(shortcut);
        auto empty=text(L"未找到设置项",14);
        empty.Margin({12,12,12,12});
        resultsList.IsItemClickEnabled(true);
        X::Automation::AutomationProperties::SetName(resultsList,L"搜索结果");
        resultsArea.Margin({0,0,0,8});
        resultsArea.Children().Append(resultsList);
        resultsArea.Children().Append(empty);
        resultsArea.Visibility(X::Visibility::Collapsed);
        auto openHit=whileOpen([this,navigation](int pos) {
            if(pos<0 || size_t(pos)>=matches.size()) return;
            auto hit=matches[pos];
            settingsQuery.Text(L"");
            if(navigation.SelectedIndex()!=hit.section) navigation.SelectedIndex(hit.section);
            else if(!visibleSettings.contains(hit.target)) page(hit.section);
            // Navigation replaces the page. Move focus once its controls are loaded.
            root.DispatcherQueue().TryEnqueue(whileOpen([this,target=hit.target] {
                if (!settingsQuery.Text().empty()) return;
                auto row=visibleSettings.find(target);
                if (row==visibleSettings.end()) return;
                root.UpdateLayout();
                auto control=row->second.try_as<C::Control>();
                if (!control) control=X::Input::FocusManager::FindFirstFocusableElement(row->second).try_as<C::Control>();
                if (control) control.Focus(X::FocusState::Keyboard);
                row->second.StartBringIntoView();
            }));
        });
        resultsList.ItemClick([openHit](auto const &sender,auto const &args) {
            uint32_t pos;
            if(sender.template as<C::ListView>().Items().IndexOf(args.ClickedItem(),pos)) openHit(int(pos));
        });
        search.TextChanging(whileOpen([this,index,empty](auto const &sender,auto &&) {
            std::wistringstream in(std::wstring(sender.template as<C::TextBox>().Text()));
            std::vector<std::wstring> words;
            for(std::wstring word;in>>word;) words.push_back(std::move(word));
            bool searching=!words.empty();
            bool opening=searching && resultsArea.Visibility()==X::Visibility::Collapsed;
            settingsScroll.Visibility(searching?X::Visibility::Collapsed:X::Visibility::Visible);
            resultsArea.Visibility(searching?X::Visibility::Visible:X::Visibility::Collapsed);
            resultsList.Items().Clear();
            matches.clear();
            if(!searching) return;
            auto add=[&](const SettingLocation &hit) {
                for(auto &word:words)
                    if(FindStringOrdinal(FIND_FROMSTART,hit.terms.c_str(),-1,word.c_str(),-1,TRUE)<0) return;
                matches.push_back(hit);
                C::StackPanel line;
                line.Spacing(2); line.Margin({4,4,4,4});
                line.Children().Append(text(hit.title.c_str(),14));
                auto path=text(hit.location.c_str(),12); path.Opacity(.72);
                line.Children().Append(path);
                resultsList.Items().Append(line);
            };
            for(auto &hit:index) add(hit);
            std::wstring error;
            for(auto &host:remoteHosts(error))
                add({4,host.name,L"远程主机",host.name+L" "+host.group+L" "+host.host+L" "+host.user+L" 远程主机 SSH",L"host:"+host.name});
            empty.Visibility(matches.empty()?X::Visibility::Visible:X::Visibility::Collapsed);
            if (opening) revealContent(resultsArea,std::chrono::milliseconds(120));
            if(!matches.empty()) resultsList.SelectedIndex(0);
        }));
        search.TextCompositionStarted(whileOpen([this](auto &&,auto &&){composingQuery=true;}));
        search.TextCompositionEnded(whileOpen([this](auto &&,auto &&){composingQuery=false;}));
        search.PreviewKeyDown(whileOpen([this,openHit,navigation](auto &&,auto const &args) {
            if(composingQuery || settingsQuery.Text().empty()) return;
            using Key=Windows::System::VirtualKey;
            auto key=args.Key();
            if(key==Key::Escape) {
                settingsQuery.Text(L"");
                if (compact) compactSections.Focus(X::FocusState::Keyboard);
                else if(auto item=navigation.ContainerFromIndex(navigation.SelectedIndex()).template try_as<C::Control>())
                    item.Focus(X::FocusState::Keyboard);
            } else if(key==Key::Enter) openHit(resultsList.SelectedIndex());
            else if((key==Key::Up || key==Key::Down) && !matches.empty()) {
                int pos=std::clamp(resultsList.SelectedIndex()+(key==Key::Down?1:-1),0,int(matches.size()-1));
                resultsList.SelectedIndex(pos);
                resultsList.ScrollIntoView(resultsList.SelectedItem());
            } else return;
            args.Handled(true);
        }));
        C::Grid searchField;
        searchField.Children().Append(search);
        C::FontIcon magnifier;
        magnifier.Glyph(L"\uE721");
        magnifier.FontSize(14);
        magnifier.Margin({12,0,0,0});
        magnifier.HorizontalAlignment(X::HorizontalAlignment::Left);
        magnifier.VerticalAlignment(X::VerticalAlignment::Center);
        magnifier.IsHitTestVisible(false);
        X::Automation::AutomationProperties::SetAccessibilityView(magnifier,X::Automation::Peers::AccessibilityView::Raw);
        searchField.Children().Append(magnifier);
        C::Grid controls;
        controls.ColumnDefinitions().Append(C::ColumnDefinition());
        C::ColumnDefinition category;
        category.Width({1,X::GridUnitType::Auto});
        controls.ColumnDefinitions().Append(category);
        controls.Children().Append(searchField);
        compactSections=C::ComboBox();
        capsuleInput(compactSections);
        compactSections.Width(114);
        compactSections.MinHeight(36);
        compactSections.Margin({8,0,0,0});
        compactSections.Visibility(X::Visibility::Collapsed);
        X::Automation::AutomationProperties::SetName(compactSections,L"设置分类");
        for (auto title:sections) compactSections.Items().Append(box_value(hstring(title)));
        compactSections.SelectedIndex(navigation.SelectedIndex());
        compactSections.SelectionChanged(whileOpen([this](auto const &sender,auto &&) {
            int i=sender.template as<C::ComboBox>().SelectedIndex();
            if (i>=0 && i!=this->navigation.SelectedIndex()) this->navigation.SelectedIndex(i);
        }));
        C::Grid::SetColumn(compactSections,1);
        controls.Children().Append(compactSections);
        sidebar.Children().Append(controls);

    }

  public:
    GlassSettings(HWND w, bool night, bool ren, int initialSection, const std::wstring &initial, Values v,
                  decltype(connect) open, decltype(save) submit)
        : window(w), dark(night), rename(ren), draft(std::move(v)), save(std::move(submit)), connect(std::move(open)) {
        root.IsTabStop(true);
        root.UseSystemFocusVisuals(false);
        root.PointerPressed(whileOpen([this](auto &&,X::Input::PointerRoutedEventArgs const &args) {
            auto focused=X::Input::FocusManager::GetFocusedElement(root.XamlRoot());
            if (!focused.try_as<C::TextBox>() && !focused.try_as<C::PasswordBox>()) return;
            auto hit=args.OriginalSource().try_as<X::DependencyObject>();
            while (hit && hit!=root) {
                auto control=hit.try_as<C::Control>();
                if (control && (control.IsTabStop() || control.try_as<C::Primitives::ButtonBase>() ||
                    control.try_as<C::Primitives::RangeBase>()) && !control.try_as<C::ScrollViewer>()) return;
                hit=M::VisualTreeHelper::GetParent(hit);
            }
            root.Focus(X::FocusState::Programmatic);
        }));
        persisted = draft;
        if (!ren && Microsoft::UI::Windowing::AppWindowTitleBar::IsCustomizationSupported()) {
            auto appWindow = Microsoft::UI::Windowing::AppWindow::GetFromWindowId(Microsoft::UI::GetWindowIdFromWindow(w));
            settingsTitleBar = appWindow.TitleBar();
            settingsTitleBar.ExtendsContentIntoTitleBar(true);
        }
        island.Initialize(Microsoft::UI::GetWindowIdFromWindow(w));
        root.RequestedTheme(dark ? X::ElementTheme::Dark : X::ElementTheme::Light);
        settingsMaterial();
        if (!Windows::UI::ViewManagement::AccessibilitySettings().HighContrast()) {
            for (bool nightTheme : {false,true}) {
                X::ResourceDictionary theme;
                auto field = [&](uint8_t alpha) {
                    return M::SolidColorBrush(nightTheme ? Windows::UI::Color{alpha,225,234,244}
                                                         : Windows::UI::Color{alpha,255,255,255});
                };
                auto rest = field(nightTheme ? 18 : 112);
                auto hover = field(nightTheme ? 27 : 152);
                auto active = field(nightTheme ? 38 : 205);
                for (auto key : {L"TextControlBackground", L"ComboBoxBackground"})
                    theme.Insert(box_value(hstring(key)),rest);
                for (auto key : {L"TextControlBackgroundPointerOver", L"ComboBoxBackgroundPointerOver"})
                    theme.Insert(box_value(hstring(key)),hover);
                theme.Insert(box_value(L"TextControlBackgroundFocused"),active);
                root.Resources().ThemeDictionaries().Insert(box_value(hstring(nightTheme ? L"Dark" : L"Light")),theme);
            }
            auto clear = M::SolidColorBrush(Windows::UI::Color{0, 0, 0, 0});
            for (auto key : {L"TextControlBorderBrush", L"TextControlBorderBrushPointerOver", L"TextControlBorderBrushFocused",
                             L"ComboBoxBorderBrushFocused", L"ListViewItemSelectionIndicatorBrush",
                             L"ComboBoxBorderBrush", L"ComboBoxBorderBrushPointerOver",
                             L"ButtonBorderBrush", L"ButtonBorderBrushPointerOver",
                             L"ButtonBorderBrushPressed", L"ComboBoxBorderBrushPressed",
                             L"ListViewItemBorderBrush", L"ListViewItemBorderBrushSelected",
                             L"ListViewItemBorderBrushPointerOver", L"ListViewItemBorderBrushSelectedPointerOver"}) {
                root.Resources().Insert(box_value(hstring(key)), clear);
            }
        }
        layout.Padding(ren ? X::Thickness{12,12,24,8} : X::Thickness{0,0,16,0});
        layout.RowSpacing(4);
        layout.ColumnSpacing(16);
        C::ColumnDefinition nav, main;
        nav.Width({ren ? 0. : 164., X::GridUnitType::Pixel});
        layout.ColumnDefinitions().Append(nav);
        layout.ColumnDefinitions().Append(main);
        C::RowDefinition content, footer;
        footer.Height({1, X::GridUnitType::Auto});
        layout.RowDefinitions().Append(content);
        layout.RowDefinitions().Append(footer);
        if (!ren) {
            navigation=C::ListView();
            auto list=navigation;
            // Each outline uses the same 20-DIP canvas and rounded stroke.
            static constexpr const wchar_t *icons[] = {
                L"M10 6 A4 4 0 1 1 9.99 6 Z M10 1.5 V3 M10 17 V18.5 M1.5 10 H3 M17 10 H18.5 M4 4 L5 5 M15 15 L16 16 M16 4 L15 5 M5 15 L4 16",
                L"M9.8 2.4 C5.3 2.4 2 5.8 2 10.2 C2 14.6 5.4 17.7 9.4 17.7 C11 17.7 11.8 16.6 11.2 15.2 L10.8 14.3 C10.4 13.2 11.2 12.1 12.5 12.1 H14.5 C16.8 12.1 18 10.7 18 8.9 C18 5.4 14.5 2.4 9.8 2.4 Z M5.7 9 H6 M8.4 6 H8.7 M12.4 5.9 H12.7 M15 8.6 H15.3",
                L"M4 3.5 H16 Q18 3.5 18 5.5 V14.5 Q18 16.5 16 16.5 H4 Q2 16.5 2 14.5 V5.5 Q2 3.5 4 3.5 Z M5.5 7 L8.5 10 L5.5 13 M10.5 13 H14.5",
                L"M3.5 4.3 H16.5 Q18.5 4.3 18.5 6.3 V13.7 Q18.5 15.7 16.5 15.7 H3.5 Q1.5 15.7 1.5 13.7 V6.3 Q1.5 4.3 3.5 4.3 Z M5 8 H5.3 M8.3 8 H8.6 M11.6 8 H11.9 M15 8 H15.3 M6 12 H14",
                L"M4 3 H16 Q17.5 3 17.5 4.5 V7 Q17.5 8.5 16 8.5 H4 Q2.5 8.5 2.5 7 V4.5 Q2.5 3 4 3 Z M4 11.5 H16 Q17.5 11.5 17.5 13 V15.5 Q17.5 17 16 17 H4 Q2.5 17 2.5 15.5 V13 Q2.5 11.5 4 11.5 Z M5.5 5.8 H6 M5.5 14.2 H6",
                L"M10 2 A8 8 0 1 1 9.99 2 Z M2 10 H18 M10 2 C5 6 5 14 10 18 C15 14 15 6 10 2 Z",
                L"M10 2 A8 8 0 1 1 9.99 2 Z M10 9 V14 M10 6 V6.3"
            };
            static_assert(std::size(icons)==std::size(sections));
            for (int i = 0; i < int(std::size(sections)); i++) {
                C::StackPanel line;
                line.Spacing(8);
                line.Orientation(C::Orientation::Horizontal);
                std::wstring markup = LR"(<Path xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Width="20" Height="20" Stretch="None" Stroke="{ThemeResource TextFillColorPrimaryBrush}" StrokeThickness="1.45" StrokeStartLineCap="Round" StrokeEndLineCap="Round" StrokeLineJoin="Round" Data=")";
                markup += icons[i];
                markup += L"\"/>";
                auto icon = X::Markup::XamlReader::Load(markup).as<X::FrameworkElement>();
                icon.VerticalAlignment(X::VerticalAlignment::Center);
                icon.IsHitTestVisible(false);
                line.Children().Append(icon);
                auto caption=text(sections[i],14);
                caption.VerticalAlignment(X::VerticalAlignment::Center);
                line.Children().Append(caption);
                C::ListViewItem entry;
                entry.Content(line);
                if (!Windows::UI::ViewManagement::AccessibilitySettings().HighContrast()) {
                    entry.UseSystemFocusVisuals(false);
                    entry.GotFocus([caption](auto const &sender,auto &&) {
                        auto item=sender.template as<C::ListViewItem>();
                        if (item.FocusState()!=X::FocusState::Keyboard) return;
                        caption.FontWeight(Windows::UI::Text::FontWeight{600});
                        item.Background(M::SolidColorBrush(item.ActualTheme()==X::ElementTheme::Dark ?
                            UiColor{52,255,255,255} : UiColor{42,0,0,0}));
                    });
                    entry.LostFocus([caption](auto const &sender,auto &&) {
                        caption.FontWeight(Windows::UI::Text::FontWeight{400});
                        sender.template as<C::ListViewItem>().ClearValue(C::Control::BackgroundProperty());
                    });
                }
                entry.Loaded([](auto const &sender, auto &&) {
                    auto item = sender.template as<C::ListViewItem>();
                    auto presenter = M::VisualTreeHelper::GetChild(item,0).template try_as<C::Primitives::ListViewItemPresenter>();
                    if (presenter) presenter.SelectionIndicatorVisualEnabled(false);
                });
                list.Items().Append(entry);
            }
            list.SelectedIndex(initialSection);
            list.SelectionChanged(whileOpen([this](auto const &l, auto &&) {
                int i = l.template as<C::ListView>().SelectedIndex();
                if (i >= 0) {
                    compactSections.SelectedIndex(i);
                    settingsQuery.Text(L"");
                    page(i);
                    revealContent(groups,std::chrono::milliseconds(150));
                }
            }));
            C::StackPanel sidebar;
            sidebar.Spacing(16);
            brand = C::StackPanel();brand.Orientation(C::Orientation::Horizontal);brand.Spacing(4);
            brand.Children().Append(brandMark(draft.at(L"appIcon"), 36));
            auto wordmark=text(L"xst",22);wordmark.VerticalAlignment(X::VerticalAlignment::Center);brand.Children().Append(wordmark);sidebar.Children().Append(brand);
            addSearch(sidebar, list);
            sidebar.Children().Append(list);
            C::ScrollViewer navScroll;
            navScroll.Content(sidebar);
            sidebarSurface=C::Border();
            sidebarSurface.Padding({12,12,8,8});
            sidebarSurface.Child(navScroll);
            C::Grid::SetRowSpan(sidebarSurface,2);
            layout.Children().Append(sidebarSurface);
            navColumn=nav;
        }
        C::StackPanel body;
        body.Spacing(12);
        heading.FontSize(20);
        if (ren)
            body.Children().Append(heading);
        groups.Spacing(8);
        body.Children().Append(groups);
        if (!ren) body.Margin({0,0,20,0});
        auto scroll=settingsScroll;
        scroll.Content(body);
        if (!ren) scroll.Padding({0,0,0,8});
        C::Grid::SetColumn(scroll, ren ? 0 : 1);
        if (ren)
            C::Grid::SetColumnSpan(scroll, 2);
        layout.Children().Append(scroll);
        if(!ren) { C::Grid::SetColumn(resultsArea,1); layout.Children().Append(resultsArea); }
        if (ren) {
            heading.Text(L"标签名称");
            name = C::TextBox();
            capsuleInput(name);
            name.Text(initial);
            groups.Children().Append(name);
        } else
            page(initialSection);
        C::StackPanel actionsRow;
        actionsRow.Spacing(8);
        actionsRow.HorizontalAlignment(X::HorizontalAlignment::Right);
        actionsRow.Orientation(C::Orientation::Horizontal);
        C::Button cancel, ok;
        cancel.Content(box_value(L"取消"));
        ok.Content(box_value(L"保存"));
        cancel.Click(whileOpen([this](auto &&, auto &&) { PostMessage(window, WM_CLOSE, 0, 0); }));
        ok.Click(whileOpen([this](auto &&, auto &&) {
            auto problem = save(draft, rename ? std::wstring(name.Text()) : L"");
            if (problem.empty())
                PostMessage(window, WM_CLOSE, 0, 0);
            else
                error.Text(problem);
        }));
        actionsRow.Children().Append(cancel);
        actionsRow.Children().Append(ok);
        C::StackPanel bottom;
        bottom.Spacing(4);
        bottom.Children().Append(error);
        if (ren)
            bottom.Children().Append(actionsRow);
        C::Grid::SetRow(bottom, 1);
        C::Grid::SetColumnSpan(bottom, 2);
        layout.Children().Append(bottom);
        if (ren) root.Children().Append(layout);
        else {
            // Even below the space needed by a single control, the window follows
            // the OS size limits. Scroll the compact layout instead of clipping it.
            viewport=C::ScrollViewer();
            viewport.Content(layout);
            root.Children().Append(viewport);
        }
        island.Content(root);
        island.SiteBridge().Show();
        if(!ren) createGrip();
    }
    void resize(int width, int height) override {
        island.SiteBridge().MoveAndResize({0,0,width,height});
        if (rename) return;
        const UINT dpi=GetDpiForWindow(window);
        const double w=width*96./dpi, h=height*96./dpi;
        const double caption=settingsTitleBar ? std::ceil(settingsTitleBar.Height()*96.0/dpi) : 0.0;
        const double top=settingsTitleBar ? std::max(32.0,caption)+8.0 : 14.0;
        if (compact != (w<454)) {
            compact=w<454;
            auto side=compact?X::Visibility::Collapsed:X::Visibility::Visible;
            brand.Visibility(side);
            navigation.Visibility(side);
            compactSections.Visibility(compact?X::Visibility::Visible:X::Visibility::Collapsed);
            C::Grid::SetColumnSpan(sidebarSurface,compact?2:1);
            sidebarSurface.VerticalAlignment(compact?X::VerticalAlignment::Top:X::VerticalAlignment::Stretch);
        }
        positionGrip();
        // Keep the caption outside the scrollable area even in very short windows.
        const double inset=h<180 ? top : 0.;
        viewport.Margin({0,inset,0,0});
        sidebarSurface.Margin({0,compact?top-inset:0.,0,0});
        sidebarSurface.Padding(compact?X::Thickness{16,0,0,0}:X::Thickness{12,12,8,8});
        layout.Width(std::max(300.,w));
        layout.Height(std::max(180.,h)-inset);
        viewport.HorizontalScrollMode(w<300?C::ScrollMode::Enabled:C::ScrollMode::Disabled);
        viewport.HorizontalScrollBarVisibility(w<300?C::ScrollBarVisibility::Auto:C::ScrollBarVisibility::Disabled);
        viewport.VerticalScrollMode(h<180?C::ScrollMode::Enabled:C::ScrollMode::Disabled);
        viewport.VerticalScrollBarVisibility(h<180?C::ScrollBarVisibility::Auto:C::ScrollBarVisibility::Disabled);
        const double bodyTop=top-inset+(compact?48.:0.);
        settingsScroll.Margin({0,bodyTop,0,0});
        resultsArea.Margin({0,bodyTop,0,8});
        if (settingsTitleBar) {
            int end=width-settingsTitleBar.RightInset();
            if (end>0) settingsTitleBar.SetDragRectangles({{0,0,end,MulDiv(32,dpi,96)}});
            else settingsTitleBar.SetDragRectangles({});
            if (captionRegions.input) settingsBorders(window,captionRegions.input);
        }
    }
    void setAppIcon(const std::wstring &value) override {
        if (aboutIcon) aboutIcon.Child(brandMark(value, 72));
        draft[L"appIcon"] = value;
        persisted[L"appIcon"] = value;
        if (brand)
            brand.Children().SetAt(0, brandMark(value, 36));
        if (catChoice)
            (value == L"classic" ? classicChoice : catChoice).IsChecked(true);
    }
    void syncPalette(const Values &values) override {
        for(auto prefix:{L"light-",L"dark-"}) for(auto suffix:{L"background",L"foreground",L"accent"}) {
            auto key=std::wstring(prefix)+suffix;
            if(draft[key]==persisted[key]) draft[key]=values.at(key);
            persisted[key]=values.at(key);
        }
        settingsMaterial();
    }
    void setTheme(bool night) override {
        if (dark == night) return;
        dark = night;
        root.RequestedTheme(night ? X::ElementTheme::Dark : X::ElementTheme::Light);
        settingsMaterial();
    }
    void reveal() override {
        if (settingsTitleBar) {
            borderlessFrame(window,island,captionRegions,true);
            RECT client{};
            GetClientRect(window,&client);
            resize(client.right,client.bottom);
        }
        revealAfterLayout(window,root);
    }
    void confirm(const wchar_t *title,const std::wstring &question,const wchar_t *action,std::function<void()> accepted) override {
        if (confirmation) return;
        auto prompt=appPrompt(root,schemeColor(persisted,dark,L"background"),schemeColor(persisted,dark,L"foreground"),
                              schemeColor(persisted,dark,L"accent"),title,action,C::ContentDialogButton::Close);
        C::TextBlock message;
        message.Text(question);
        message.TextWrapping(X::TextWrapping::Wrap);
        prompt.Content(message);
        showPrompt(prompt,std::move(accepted));
    }
    void showPrompt(C::ContentDialog prompt,std::function<void()> accepted) {
        prompt.Closed(whileOpen([this,accepted=std::move(accepted)](auto &&,auto const &args) {
            confirmation=nullptr;
            if (args.Result()==C::ContentDialogResult::Primary) accepted();
        }));
        confirmation=prompt;
        try {prompt.ShowAsync();}
        catch (hresult_error const &e) {confirmation=nullptr;error.Text(e.message());}
    }
    std::wstring saveError() const override { return std::wstring(error.Text()); }
    bool flush() override {
        commit();
        return rename || persisted == draft;
    }
    ~GlassSettings() { lifetime.reset(); if(gripWindow) DestroyWindow(gripWindow); island.Close(); }
};
std::unique_ptr<SettingsView>
makeSettingsView(HWND w, bool dark, bool rename, int initialSection, const std::wstring &name, Values values,
                 std::function<bool(const RemoteHost &)> connect,
                 std::function<std::wstring(const Values &, const std::wstring &)> save) {
    return std::make_unique<GlassSettings>(w, dark, rename, initialSection, name, std::move(values), std::move(connect), std::move(save));
}
bool winuiMessage(MSG &msg) {
    using Filter = BOOL(WINAPI *)(MSG *);
    static auto filter = reinterpret_cast<Filter>(
        GetProcAddress(GetModuleHandleW(L"Microsoft.UI.Windowing.Core.dll"), "ContentPreTranslateMessage"));
    return filter && filter(&msg);
}
