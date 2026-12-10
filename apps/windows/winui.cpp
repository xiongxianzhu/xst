#define NOMINMAX
#include "winui.hpp"
#include <appmodel.h>
#include <commdlg.h>
#include <shlwapi.h>
#include <shcore.h>
#include <winrt/Windows.Storage.Streams.h>
#include <winrt/Windows.System.h>
#undef GetCurrentTime
#include <winrt/Windows.Foundation.Collections.h>
#include <winrt/Windows.Graphics.h>
#include <winrt/Windows.UI.h>
#include <winrt/Microsoft.UI.Dispatching.h>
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
#include <winrt/Microsoft.UI.Xaml.Automation.h>
#include <winrt/Microsoft.UI.Interop.h>
#include "settings.hpp"
#include "icon_resources.h"
using namespace winrt;
namespace X = Microsoft::UI::Xaml;
namespace C = X::Controls;
namespace M = X::Media;
using Microsoft::UI::Dispatching::DispatcherQueueController;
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
static PACKAGEDEPENDENCY_CONTEXT dependency{};
static PWSTR dependencyId{};

void startWinUI() try {
    PACKAGE_VERSION minimum{};
    minimum.Major = 2;
    minimum.Minor = 7;
    check_hresult(TryCreatePackageDependency(nullptr, L"Microsoft.WindowsAppRuntime.2_8wekyb3d8bbwe", minimum,
                                             PackageDependencyProcessorArchitectures_X64,
                                             PackageDependencyLifetimeKind_Process, nullptr,
                                             CreatePackageDependencyOptions_None, &dependencyId));
    check_hresult(
        AddPackageDependency(dependencyId, 0, AddPackageDependencyOptions_None, &dependency, nullptr));
    dispatcher = DispatcherQueueController::CreateOnCurrentThread();
    application = make_self<HostApplication>();

    manager = X::Hosting::WindowsXamlManager::InitializeForCurrentThread();
} catch (const hresult_error &e) {
    fwprintf(stderr, L"WinUI startup: %08x %ls\n", int(e.code()), e.message().c_str());
    throw;
}
void stopWinUI() {
    application = nullptr;
    if (manager) {
        manager.Close();
        manager = nullptr;
    }
    if (dispatcher) {
        dispatcher.ShutdownQueue();
        dispatcher = nullptr;
    }
    if (dependency)
        RemovePackageDependency(dependency);
    if (dependencyId) {
        DeletePackageDependency(dependencyId);
        HeapFree(GetProcessHeap(), 0, dependencyId);
    }
}

static C::Grid brandMark(const std::wstring &style, double side, bool asTemplate){
    auto module=GetModuleHandleW(nullptr);
    auto id = style == L"classic" ? XST_MARK_CLASSIC : XST_MARK_CURSOR_CAT;
    auto resource=FindResourceW(module,MAKEINTRESOURCEW(id),RT_RCDATA);
    check_bool(resource!=nullptr);
    auto bytes=static_cast<const BYTE*>(LockResource(LoadResource(module,resource)));
    com_ptr<IStream> stream;stream.attach(SHCreateMemStream(bytes,SizeofResource(module,resource)));
    check_bool(bool(stream));
    Windows::Storage::Streams::IRandomAccessStream random{nullptr};
    check_hresult(CreateRandomAccessStreamOverStream(stream.get(),BSOS_DEFAULT,guid_of<Windows::Storage::Streams::IRandomAccessStream>(),put_abi(random)));
    C::Grid mark;mark.Width(side);mark.Height(side);
    auto comp=X::Hosting::ElementCompositionPreview::GetElementVisual(mark).Compositor();
    auto image=M::LoadedImageSurface::StartLoadFromStream(random);
    auto surface = comp.CreateSurfaceBrush(image);
    auto visual=comp.CreateSpriteVisual();visual.RelativeSizeAdjustment({1,1});
    if (asTemplate) {
        auto mask=comp.CreateMaskBrush();mask.Mask(surface);
        auto ink=comp.CreateColorBrush();mask.Source(ink);
        auto tint=[ink](auto const& element){ink.Color(element.ActualTheme()==X::ElementTheme::Dark?
            Windows::UI::Color{255,234,236,241}:Windows::UI::Color{255,37,40,45});};
        tint(mark);mark.ActualThemeChanged([tint](auto&& element,auto&&){tint(element);});
        visual.Brush(mask);
    } else {
        visual.Brush(surface);
    }
    X::Hosting::ElementCompositionPreview::SetElementChildVisual(mark,visual);
    return mark;
}
// A moving reflection is composited independently of the terminal's paint loop.
static void reflection(C::Grid surface) {
    using Preview = X::Hosting::ElementCompositionPreview;
    Windows::UI::ViewManagement::UISettings system;
    if (!system.AdvancedEffectsEnabled() || !system.AnimationsEnabled() ||
        Windows::UI::ViewManagement::AccessibilitySettings().HighContrast())
        return;
    C::Grid layer;
    layer.IsHitTestVisible(false);
    surface.Children().InsertAt(0, layer);
    auto compositor = Preview::GetElementVisual(layer).Compositor();
    auto highlight = compositor.CreateRadialGradientBrush();
    highlight.MappingMode(Microsoft::UI::Composition::CompositionMappingMode::Absolute);
    highlight.EllipseRadius({170, 82});
    highlight.ColorStops().Append(compositor.CreateColorGradientStop(0, {75, 245, 255, 255}));
    highlight.ColorStops().Append(compositor.CreateColorGradientStop(1, {0, 220, 240, 255}));
    auto track = compositor.CreateExpressionAnimation(L"pointer.Position.XY");
    track.SetReferenceParameter(L"pointer", Preview::GetPointerPositionPropertySet(surface));
    highlight.StartAnimation(L"EllipseCenter", track);
    auto light = compositor.CreateSpriteVisual();
    light.RelativeSizeAdjustment({1, 1});
    light.Brush(highlight);
    light.Opacity(0);
    Preview::SetElementChildVisual(layer, light);
    surface.PointerEntered([light](auto &&, auto &&) { light.Opacity(1); });
    surface.PointerExited([light](auto &&, auto &&) { light.Opacity(0); });
}
// Keep the dense PTY grid on Direct2D; the island owns only interactive chrome.
static void material(C::Grid root, bool dark);
class GlassBar final : public WindowBar {
    X::Hosting::DesktopWindowXamlSource island;
    C::Grid root;
    C::TabView tabs;

    bool syncing = false;
    C::Button settings, files;
    int lastTheme = -1;
    std::function<void(size_t)> select;
    std::function<void(size_t, size_t)> reorder;
    std::function<void(int)> command;

  public:
    GlassBar(HWND parent, std::function<void(size_t)> pick, std::function<void(size_t, size_t)> move,
             std::function<void(int)> act)
        : select(std::move(pick)), reorder(std::move(move)), command(std::move(act)) {
        auto id = Microsoft::UI::GetWindowIdFromWindow(parent);
        island.Initialize(id);
        // Leave the non-client caption and its hit testing entirely to Windows.
        C::ColumnDefinition tabColumn, settingsColumn;
        settingsColumn.Width({1,X::GridUnitType::Auto});
        root.ColumnDefinitions().Append(tabColumn);
        root.ColumnDefinitions().Append(settingsColumn);
        C::StackPanel label;
        label.Orientation(C::Orientation::Horizontal);label.Spacing(6);
        C::FontIcon gear;gear.Glyph(L"\uE713");gear.FontSize(15);
        C::TextBlock caption;caption.Text(L"设置");
        label.Children().Append(gear);label.Children().Append(caption);
        settings.Content(label);settings.Margin({4,0,6,0});
        settings.VerticalAlignment(X::VerticalAlignment::Center);
        X::Automation::AutomationProperties::SetName(settings,L"设置");
        C::ToolTipService::SetToolTip(settings,box_value(L"打开设置（Ctrl+,）"));
        settings.Click([this](auto&&,auto&&){command(Settings);});
        C::StackPanel buttons;
        buttons.Orientation(C::Orientation::Horizontal);
        buttons.VerticalAlignment(X::VerticalAlignment::Center);
        files.Content(box_value(L"远程文件"));
        files.Visibility(X::Visibility::Collapsed);
        files.Click([this](auto &&, auto &&) { command(RemoteFiles); });
        buttons.Children().Append(files);
        buttons.Children().Append(settings);
        C::Grid::SetColumn(buttons,1);root.Children().Append(buttons);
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
        tabs.AddTabButtonClick([this](auto &&, auto &&) { command(Tab); });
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
        root.Children().Append(tabs);
        reflection(root);
        island.Content(root);
        island.SiteBridge().Show();
    }
    ~GlassBar() {
        syncing = true;
        island.Close();
    }
    void resize(int w, int h) override {
        island.SiteBridge().MoveAndResize({0,0,std::max(1,w),std::max(1,h)});
    }
    void focus() override { settings.Focus(X::FocusState::Keyboard); }
    void update(const std::vector<std::wstring> &titles, size_t selected, bool dark, bool compact, bool remoteFiles) override {
        files.Visibility(remoteFiles ? X::Visibility::Visible : X::Visibility::Collapsed);
        if (syncing)
            return;
        syncing = true;
        if (lastTheme != int(dark)) {
            lastTheme = dark;
            root.RequestedTheme(dark ? X::ElementTheme::Dark : X::ElementTheme::Light);
            material(root, dark);
            M::AcrylicBrush glass;
            auto tint = dark ? Windows::UI::Color{255, 47, 58, 75} : Windows::UI::Color{255, 232, 241, 249};
            glass.TintColor(tint);
            glass.TintOpacity(.33);
            glass.FallbackColor(tint);
            if (Windows::UI::ViewManagement::AccessibilitySettings().HighContrast())
                tabs.ClearValue(C::Control::BackgroundProperty());
            else
                tabs.Background(glass);
        }
        tabs.Visibility(compact ? X::Visibility::Collapsed : X::Visibility::Visible);
        auto items = tabs.TabItems();
        while (items.Size() > titles.size())
            items.RemoveAtEnd();
        for (size_t i = 0; i < titles.size(); i++) {
            C::TabViewItem item{nullptr};
            if (i >= items.Size()) {
                item = C::TabViewItem();
                item.IsClosable(true);
                items.Append(item);
                item.DoubleTapped([this](auto &&, auto &&) { command(Rename); });
            } else
                item = items.GetAt(i).as<C::TabViewItem>();
            item.Tag(box_value(int(i)));
            item.Header(box_value(hstring(titles[i])));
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
    bool effects = Windows::UI::ViewManagement::UISettings().AdvancedEffectsEnabled();
    bool contrast = Windows::UI::ViewManagement::AccessibilitySettings().HighContrast();
    if (contrast) {
        root.ClearValue(C::Panel::BackgroundProperty());
        return;
    }
    Color base = dark ? Color{255, 19, 20, 23} : Color{255, 233, 242, 250};
    if (!effects) {
        root.Background(M::SolidColorBrush(base));
        return;
    }
    M::LinearGradientBrush light;
    light.StartPoint({0, 0});
    light.EndPoint({1, 1});
    auto stop = [&](double at, Color color) {
        M::GradientStop s;
        s.Offset(at);
        s.Color(color);
        light.GradientStops().Append(s);
    };
    stop(0, dark ? Color{255, 30, 33, 39} : Color{255, 215, 239, 241});
    stop(.52, base);
    stop(1, dark ? Color{255, 27, 26, 32} : Color{255, 225, 221, 245});
    root.Background(light);
}
static C::Border glassCard(bool dark) {
    C::Border card;
    card.CornerRadius({10, 10, 10, 10});
    card.Padding({18, 16, 18, 16});
    if (Windows::UI::ViewManagement::AccessibilitySettings().HighContrast())
        return card;
    M::AcrylicBrush glass;
    auto tint = dark ? Windows::UI::Color{255, 34, 35, 39} : Windows::UI::Color{255, 250, 253, 255};
    glass.TintColor(tint);
    glass.TintOpacity(.78);
    glass.FallbackColor(tint);
    card.Background(glass);
    card.BorderBrush(M::SolidColorBrush(dark ? Windows::UI::Color{60, 229, 244, 255}
                                             : Windows::UI::Color{210, 255, 255, 255}));
    card.BorderThickness({1, 1, 1, 1});
    return card;
}
class GlassSettings final : public SettingsView {
    HWND window;
    bool dark, rename;
    Values draft;
    std::function<std::wstring(const Values &, const std::wstring &)> save;
    X::Hosting::DesktopWindowXamlSource island;
    C::Grid root;
    C::StackPanel fields, groups;
    std::function<bool(const RemoteHost &)> connect;
    C::StackPanel brand{nullptr};
    C::RadioButton catChoice{nullptr}, classicChoice{nullptr};
    C::TextBlock error, heading;
    static constexpr const wchar_t *sections[] = {L"外观", L"配色", L"终端", L"快捷键", L"远程主机", L"关于"};
    struct SettingLocation {
        int section;
        std::wstring title, group, display;
        bool matches(const hstring &query) const {
            if (query.empty())
                return false;
            auto text = display + L" " + group;
            return FindStringOrdinal(FIND_FROMSTART, text.c_str(), -1, query.c_str(), -1, TRUE) >= 0;
        }
    };
    std::map<std::wstring, X::UIElement> visibleSettings;
    C::TextBox name{nullptr};
    Values persisted;
    void commit() {
        if (rename || draft == persisted)
            return;
        auto problem = save(draft, L"");
        error.Text(problem);
        if (problem.empty()) {
            persisted = draft;
            if (draft[L"appearance"] == L"system")
                root.RequestedTheme(X::ElementTheme::Default);
            else
                root.RequestedTheme(draft[L"appearance"] == L"dark" ? X::ElementTheme::Dark
                                                                    : X::ElementTheme::Light);
            dark = root.ActualTheme() == X::ElementTheme::Dark;
            material(root, dark);
        }
    }
    static C::TextBlock text(const wchar_t *value, double size) {
        C::TextBlock t;
        t.Text(value);
        t.FontSize(size);
        return t;
    }
    void group(const wchar_t *label) {
        groups.Children().Append(text(label, 14));
        fields = C::StackPanel();
        fields.Spacing(9);
        auto card = glassCard(dark);
        C::Grid lens;
        lens.Children().Append(fields);
        reflection(lens);
        card.Child(lens);
        groups.Children().Append(card);
    }
    C::Grid row(const wchar_t *label) {
        C::Grid r;
        r.ColumnSpacing(12);
        C::ColumnDefinition left, right;
        left.Width({104, X::GridUnitType::Pixel});
        r.ColumnDefinitions().Append(left);
        r.ColumnDefinitions().Append(right);
        auto l = text(label, 14);
        l.VerticalAlignment(X::VerticalAlignment::Center);
        r.Children().Append(l);
        fields.Children().Append(r);
        return r;
    }
    void put(C::Grid r, X::FrameworkElement control) {
        C::Grid::SetColumn(control, 1);
        r.Children().Append(control);
    }
    void iconPicker() {
        C::Grid cards;
        cards.ColumnSpacing(8);
        catChoice = C::RadioButton();
        classicChoice = C::RadioButton();
        auto card = [&](C::RadioButton button, const wchar_t *label, std::wstring value, int column) {
            cards.ColumnDefinitions().Append(C::ColumnDefinition());
            button.HorizontalAlignment(X::HorizontalAlignment::Stretch);
            button.HorizontalContentAlignment(X::HorizontalAlignment::Center);
            button.MinWidth(0);
            button.Padding({4, 5, 4, 5});
            button.CornerRadius({7, 7, 7, 7});
            if (!Windows::UI::ViewManagement::AccessibilitySettings().HighContrast())
                button.Background(M::SolidColorBrush(Windows::UI::Color{22, 128, 128, 128}));
            C::StackPanel artwork;
            artwork.Children().Append(brandMark(value, 40, value == L"classic"));
            auto caption = text(label, 13);
            caption.HorizontalAlignment(X::HorizontalAlignment::Center);
            artwork.Children().Append(caption);
            button.Content(artwork);
            X::Automation::AutomationProperties::SetName(button, label);
            button.IsChecked(draft.at(L"appIcon") == value);
            button.Checked([this, value](auto &&, auto &&) {
                if (draft.at(L"appIcon") != value) {
                    draft[L"appIcon"] = value;
                    commit();
                }
            });
            C::Grid::SetColumn(button, column);
            cards.Children().Append(button);
        };
        card(catChoice, L"幻彩光标猫", L"cursor-cat", 0);
        card(classicChoice, L"经典", L"classic", 1);
        fields.Children().Append(cards);
    }
    void slider(const wchar_t *label, std::wstring key, int min) {
        auto r = row(label);
        C::Slider s;
        s.Minimum(min);
        s.Maximum(100);
        s.Value(_wtoi(draft[key].c_str()));
        X::Automation::AutomationProperties::SetName(s, label);
        C::Grid g;
        C::ColumnDefinition track, num;
        num.Width({45, X::GridUnitType::Pixel});
        g.ColumnDefinitions().Append(track);
        g.ColumnDefinitions().Append(num);
        g.ColumnSpacing(8);
        auto value = text((draft[key] + L"%").c_str(), 13);
        value.VerticalAlignment(X::VerticalAlignment::Center);
        s.LostFocus([this](auto &&, auto &&) { commit(); });
        s.ValueChanged([this, key, value](auto &&, auto const &args) {
            draft[key] = std::to_wstring(int(args.NewValue()));
            value.Text(draft[key] + L"%");
        });
        g.Children().Append(s);
        C::Grid::SetColumn(value, 1);
        g.Children().Append(value);
        put(r, g);
    }
    void toggle(const wchar_t *label, std::wstring key) {
        auto r = row(label);
        C::ToggleSwitch sw;
        sw.OnContent(box_value(L""));
        sw.OffContent(box_value(L""));
        sw.IsOn(draft[key] == L"true");
        X::Automation::AutomationProperties::SetName(sw, label);
        sw.Toggled([this, key](auto const &box, auto &&) {
            draft[key] = box.template as<C::ToggleSwitch>().IsOn() ? L"true" : L"false";
            commit();
        });
        put(r, sw);
    }
    void imagePicker(const wchar_t *label) {
        auto r = row(label);
        C::StackPanel panel;
        panel.Spacing(4);
        C::StackPanel buttons;
        buttons.Orientation(C::Orientation::Horizontal);
        C::Button choose, clear;
        choose.Content(box_value(L"选择图片…"));
        clear.Content(box_value(L"移除"));
        auto file = text(std::filesystem::path(draft[L"image"]).filename().c_str(), 12);
        file.TextTrimming(X::TextTrimming::CharacterEllipsis);
        choose.Click([this, file](auto &&, auto &&) {
            wchar_t path[32768]{};
            OPENFILENAMEW f{sizeof f};
            f.hwndOwner = window;
            f.lpstrFile = path;
            f.nMaxFile = 32768;
            f.lpstrFilter = L"图片\0*.png;*.jpg;*.jpeg;*.bmp;*.tif;*.tiff\0\0";
            f.Flags = OFN_FILEMUSTEXIST | OFN_NOCHANGEDIR;
            if (GetOpenFileNameW(&f)) {
                draft[L"image"] = path;
                file.Text(std::filesystem::path(path).filename().wstring());
                commit();
            }
        });
        clear.Click([this, file](auto &&, auto &&) {
            draft[L"image"].clear();
            file.Text(L"");
            commit();
        });
        buttons.Spacing(6);
        buttons.Children().Append(choose);
        buttons.Children().Append(clear);
        panel.Children().Append(buttons);
        panel.Children().Append(file);
        put(r, panel);
    }
    void input(const wchar_t *label, std::wstring key) {
        auto r = row(label);
        C::TextBox box;
        box.Text(draft[key]);
        box.MinWidth(100);
        X::Automation::AutomationProperties::SetName(box, label);
        box.TextChanged([this, key](auto const &sender, auto &&) {
            draft[key] = sender.template as<C::TextBox>().Text();
        });
        box.LostFocus([this](auto &&, auto &&) { commit(); });
        put(r, box);
    }
    void choices(const wchar_t *label, std::wstring key, std::vector<std::wstring> labels,
                 std::vector<std::wstring> values) {
        auto r = row(label);
        C::ComboBox box;
        box.HorizontalAlignment(X::HorizontalAlignment::Stretch);
        X::Automation::AutomationProperties::SetName(box, label);
        for (auto &s : labels)
            box.Items().Append(box_value(hstring(s)));
        auto it = std::find(values.begin(), values.end(), draft[key]);
        box.SelectedIndex(it == values.end() ? 0 : int(it - values.begin()));
        box.SelectionChanged([this, key, values](auto const &sender, auto &&) {
            int i = sender.template as<C::ComboBox>().SelectedIndex();
            if (i >= 0) {
                draft[key] = values[i];
                commit();
            }
        });
        put(r, box);
    }
    void cursorColor(const wchar_t *label) {
        auto r = row(label);
        C::StackPanel line;
        line.Spacing(8);
        line.Orientation(C::Orientation::Horizontal);
        C::Button chip;
        chip.Width(38);
        chip.Height(24);
        chip.Padding({0, 0, 0, 0});
        X::Automation::AutomationProperties::SetName(chip, L"选择光标颜色");
        C::TextBox hex;
        hex.Width(112);
        hex.Text(draft[L"cursor-color"]);
        X::Automation::AutomationProperties::SetName(hex, L"光标颜色");
        auto tint = [](std::wstring const &s) {
            auto n = wcstoul(s.c_str() + (s.starts_with(L"#") ? 1 : 0), nullptr, 16);
            return Windows::UI::Color{255, uint8_t(n >> 16), uint8_t(n >> 8), uint8_t(n)};
        };
        chip.Background(M::SolidColorBrush(tint(draft[L"cursor-color"])));
        auto weakChip = make_weak(chip);
        auto weakHex = make_weak(hex);
        hex.TextChanged([this, weakChip, tint](auto const &sender, auto &&) {
            auto value = std::wstring(sender.template as<C::TextBox>().Text());
            draft[L"cursor-color"] = value;
            if (auto b = weakChip.get(); b && value.size() == 7)
                b.Background(M::SolidColorBrush(tint(value)));
        });
        hex.LostFocus([this](auto &&, auto &&) { commit(); });
        chip.Click([this, weakHex, tint](auto const &sender, auto &&) {
            C::ColorPicker picker;
            picker.IsAlphaEnabled(false);
            picker.Color(tint(draft[L"cursor-color"]));
            picker.ColorChanged([weakHex](auto &&, auto const &args) {
                auto c = args.NewColor();
                wchar_t s[8];
                swprintf_s(s, L"#%02X%02X%02X", c.R, c.G, c.B);
                if (auto box = weakHex.get())
                    box.Text(s);
            });
            C::Flyout fly;
            fly.Content(picker);
            fly.Closed([this](auto &&, auto &&) { commit(); });
            fly.ShowAt(sender.template as<C::Button>());
        });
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
                chip.Click([this, key, index](auto const &sender, auto &&) {
                    auto button = sender.template as<C::Button>();
                    auto weak = make_weak(button);
                    C::Flyout fly;
                    C::ColorPicker picker;
                    picker.IsAlphaEnabled(false);
                    picker.Color(button.Background().template as<M::SolidColorBrush>().Color());
                    picker.ColorChanged([this, key, index, weak](auto &&, auto const &args) {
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
                    });
                    fly.Content(picker);
                    fly.Closed([this](auto &&, auto &&) { commit(); });
                    fly.ShowAt(button);
                });
                strip.Children().Append(chip);
            }
            put(r, strip);
        }
    }
    void hostList() {
        C::StackPanel list;
        list.Spacing(8);
        C::Button add;
        add.Content(box_value(L"添加主机"));
        add.Click([this](auto &&, auto &&) { if (editRemoteHost(window, nullptr)) page(4); });
        list.Children().Append(add);
        std::wstring problem;
        for (const auto &host : remoteHosts(problem)) {
            C::Grid row;
            row.ColumnSpacing(4);
            for (int i = 0; i < 3; ++i) {
                C::ColumnDefinition column;
                if (i) column.Width({1, X::GridUnitType::Auto});
                row.ColumnDefinitions().Append(column);
            }
            C::Button open, edit, remove;
            open.Content(box_value(hstring(host.name)));
            open.HorizontalAlignment(X::HorizontalAlignment::Stretch);
            open.HorizontalContentAlignment(X::HorizontalAlignment::Left);
            C::ToolTipService::SetToolTip(open, box_value(hstring(host.host)));
            open.Click([this, host](auto &&, auto &&) {
                if (flush() && connect(host)) PostMessageW(window, WM_CLOSE, 0, 0);
            });
            edit.Content(box_value(L"编辑"));
            X::Automation::AutomationProperties::SetName(edit, L"编辑 " + host.name);
            edit.Click([this, host](auto &&, auto &&) { if (editRemoteHost(window, &host)) page(4); });
            remove.Content(box_value(L"删除"));
            X::Automation::AutomationProperties::SetName(remove, L"删除 " + host.name);
            remove.Click([this, host](auto &&, auto &&) { if (deleteRemoteHost(window, host)) page(4); });
            C::Grid::SetColumn(edit, 1);
            C::Grid::SetColumn(remove, 2);
            row.Children().Append(open);
            row.Children().Append(edit);
            row.Children().Append(remove);
            list.Children().Append(row);
        }
        if (!problem.empty()) list.Children().Append(text(problem.c_str(), 13));
        fields.Children().Append(list);
    }
    template<class F> void eachSetting(int section, F add) {
        if (section == 0) {
            add(L"应用图标", L"应用图标", [&](auto) { iconPicker(); });
            add(L"文字", L"等宽字体", [&](auto label) { input(label, L"font"); });
            add(L"文字", L"字号（pt）", [&](auto label) { input(label, L"size"); });
            add(L"窗口", L"窗口不透明度", [&](auto label) { slider(label, L"opacity", 20); });
            add(L"窗口", L"主题", [&](auto label) {
                choices(label, L"appearance", {L"跟随系统", L"浅色", L"深色"}, {L"system", L"light", L"dark"});
            });
            add(L"窗口", L"背景图片", [&](auto label) { imagePicker(label); });
            add(L"窗口", L"图片强度", [&](auto label) { slider(label, L"image-strength", 0); });
            add(L"输入光标", L"光标", [&](auto label) {
                choices(label, L"cursor", {L"竖线", L"下划线", L"方块"}, {L"bar", L"underline", L"block"});
            });
            add(L"输入光标", L"光标颜色", [&](auto label) { cursorColor(label); });
            add(L"输入光标", L"跟随强调色", [&](auto label) { toggle(label, L"cursor-accent"); });
            add(L"输入光标", L"光标闪烁", [&](auto label) { toggle(label, L"cursor-blink"); });
        } else if (section == 1) {
            add(L"深色 ANSI 调色板", L"深色 ANSI 调色板", [&](auto) { palette(L"dark-ansi"); });
            add(L"浅色 ANSI 调色板", L"浅色 ANSI 调色板", [&](auto) { palette(L"light-ansi"); });
        } else if (section == 2) {
            add(L"会话", L"启动命令", [&](auto label) { input(label, L"shell"); });
        } else if (section == 3) {
            for (auto &action : actions)
                add(L"组合键", action.label, [&](auto label) { input(label, std::wstring(L"key.") + action.id); });
        } else if (section == 4) {
            add(L"远程主机", L"SSH 主机连接", [&](auto) { hostList(); });
        }
    }
    void page(int i) {
        visibleSettings.clear();
        groups.Children().Clear();
        catChoice = nullptr;
        classicChoice = nullptr;
        error.Text(L"");
        heading.Text(sections[i]);
        if (i == 0) {
            auto preview = glassCard(dark);
            auto sample = text(L"❯ xst    Aa 0123    中文", 18);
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
        if (i == 5) {
            group(L"xst");
            fields.Children().Append(text(L"Super Terminal · Windows 11", 16));
            fields.Children().Append(text(L"Rust / WinUI 3 / DirectWrite", 13));
        }
    }
    void addSearch(C::StackPanel sidebar, C::ListView navigation) {
        std::vector<SettingLocation> index;
        for (int section = 0; section < 5; ++section)
            eachSetting(section, [&](const wchar_t *group, const wchar_t *title, auto) {
                index.push_back({section, title, group, std::wstring(title) + L" · " + sections[section]});
            });

        C::AutoSuggestBox search;
        search.PlaceholderText(L"搜索设置");
        search.UpdateTextOnSelect(false);
        X::Automation::AutomationProperties::SetName(search, L"搜索设置");
        X::Automation::AutomationProperties::SetAutomationId(search, L"SettingsSearch");
        X::Input::KeyboardAccelerator shortcut;
        shortcut.Key(Windows::System::VirtualKey::F);
        shortcut.Modifiers(Windows::System::VirtualKeyModifiers::Control);
        shortcut.Invoked([search](auto &&, auto const &args) {
            search.Focus(X::FocusState::Keyboard);
            args.Handled(true);
        });
        root.KeyboardAccelerators().Append(shortcut);
        auto empty = text(L"未找到设置项", 12);
        empty.Visibility(X::Visibility::Collapsed);
        search.TextChanged([index, empty](C::AutoSuggestBox const &box, auto const &) {
            auto query = box.Text();
            box.Items().Clear();
            for (const auto &setting : index)
                if (setting.matches(query))
                    box.Items().Append(box_value(hstring(setting.display)));
            empty.Visibility(!query.empty() && box.Items().Size() == 0 ? X::Visibility::Visible
                                                                        : X::Visibility::Collapsed);
            box.IsSuggestionListOpen(box.Items().Size() != 0);
        });
        search.PreviewKeyDown([](auto const &sender, X::Input::KeyRoutedEventArgs const &args) {
            auto box = sender.template as<C::AutoSuggestBox>();
            if (args.Key() == Windows::System::VirtualKey::Escape && !box.Text().empty()) {
                box.Text(L"");
                box.IsSuggestionListOpen(false);
                args.Handled(true);
            }
        });
        search.QuerySubmitted([this, index, navigation](C::AutoSuggestBox const &box, auto const &args) {
            auto chosen = args.ChosenSuggestion();
            auto display = chosen ? std::wstring(unbox_value<hstring>(chosen)) : std::wstring{};
            auto query = args.QueryText();
            auto hit = std::find_if(index.begin(), index.end(), [&](const auto &s) {
                return chosen ? s.display == display : s.matches(query);
            });
            if (hit == index.end())
                return;
            box.Text(L"");
            box.IsSuggestionListOpen(false);
            navigation.SelectedIndex(hit->section);
            auto row = visibleSettings.find(hit->title);
            if (row != visibleSettings.end()) {
                root.UpdateLayout();
                row->second.StartBringIntoView();
                auto first = X::Input::FocusManager::FindFirstFocusableElement(row->second);
                if (auto control = first.try_as<C::Control>())
                    control.Focus(X::FocusState::Keyboard);
            }
        });
        sidebar.Children().Append(search);
        sidebar.Children().Append(empty);
    }

  public:
    GlassSettings(HWND w, bool night, bool ren, bool remotePage, const std::wstring &initial, Values v,
                  decltype(connect) open, decltype(save) submit)
        : window(w), dark(night), rename(ren), draft(std::move(v)), save(std::move(submit)), connect(std::move(open)) {
        persisted = draft;
        island.Initialize(Microsoft::UI::GetWindowIdFromWindow(w));
        root.RequestedTheme(dark ? X::ElementTheme::Dark : X::ElementTheme::Light);
        material(root, dark);
        C::Grid layout;
        layout.Padding({12, 12, 24, 8});
        layout.RowSpacing(4);
        layout.ColumnSpacing(32);
        C::ColumnDefinition nav, main;
        nav.Width({ren ? 0. : 150., X::GridUnitType::Pixel});
        layout.ColumnDefinitions().Append(nav);
        layout.ColumnDefinitions().Append(main);
        C::RowDefinition content, footer;
        footer.Height({1, X::GridUnitType::Auto});
        layout.RowDefinitions().Append(content);
        layout.RowDefinitions().Append(footer);
        if (!ren) {
            C::ListView list;
            C::Symbol icons[] = {C::Symbol::Font, C::Symbol::Pictures, C::Symbol::DockLeft,
                                 C::Symbol::Keyboard, C::Symbol::Globe, C::Symbol::Help};
            for (int i = 0; i < 6; i++) {
                C::StackPanel line;
                line.Spacing(8);
                line.Orientation(C::Orientation::Horizontal);
                C::SymbolIcon icon(icons[i]);
                line.Children().Append(icon);
                line.Children().Append(text(sections[i], 13));
                list.Items().Append(line);
            }
            list.SelectedIndex(remotePage ? 4 : 0);
            list.SelectionChanged([this](auto const &l, auto &&) {
                int i = l.template as<C::ListView>().SelectedIndex();
                if (i >= 0)
                    page(i);
            });
            C::StackPanel sidebar;
            sidebar.Spacing(14);
            brand = C::StackPanel();brand.Orientation(C::Orientation::Horizontal);brand.Spacing(4);
            brand.Children().Append(brandMark(draft.at(L"appIcon"), 36, true));
            auto wordmark=text(L"xst",22);wordmark.VerticalAlignment(X::VerticalAlignment::Center);brand.Children().Append(wordmark);sidebar.Children().Append(brand);
            addSearch(sidebar, list);
            sidebar.Children().Append(list);
            layout.Children().Append(sidebar);
        }
        C::StackPanel body;
        body.Spacing(12);
        heading.FontSize(23);
        if (ren)
            body.Children().Append(heading);
        groups.Spacing(10);
        body.Children().Append(groups);
        C::ScrollViewer scroll;
        scroll.Content(body);
        C::Grid::SetColumn(scroll, ren ? 0 : 1);
        if (ren)
            C::Grid::SetColumnSpan(scroll, 2);
        layout.Children().Append(scroll);
        if (ren) {
            heading.Text(L"标签名称");
            name = C::TextBox();
            name.Text(initial);
            groups.Children().Append(name);
        } else
            page(remotePage ? 4 : 0);
        C::StackPanel actionsRow;
        actionsRow.Spacing(8);
        actionsRow.HorizontalAlignment(X::HorizontalAlignment::Right);
        actionsRow.Orientation(C::Orientation::Horizontal);
        C::Button cancel, ok;
        cancel.Content(box_value(L"取消"));
        ok.Content(box_value(L"保存"));
        cancel.Click([this](auto &&, auto &&) { PostMessage(window, WM_CLOSE, 0, 0); });
        ok.Click([this](auto &&, auto &&) {
            auto problem = save(draft, rename ? std::wstring(name.Text()) : L"");
            if (problem.empty())
                PostMessage(window, WM_CLOSE, 0, 0);
            else
                error.Text(problem);
        });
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
        root.Children().Append(layout);
        island.Content(root);
        island.SiteBridge().Show();
    }
    void resize(int width, int height) override { island.SiteBridge().MoveAndResize({0, 0, width, height}); }
    void setAppIcon(const std::wstring &value) override {
        draft[L"appIcon"] = value;
        persisted[L"appIcon"] = value;
        if (brand)
            brand.Children().SetAt(0, brandMark(value, 36, true));
        if (catChoice)
            (value == L"classic" ? classicChoice : catChoice).IsChecked(true);
    }
    bool flush() override {
        commit();
        return rename || persisted == draft;
    }
    ~GlassSettings() { island.Close(); }
};
std::unique_ptr<SettingsView>
makeSettingsView(HWND w, bool dark, bool rename, bool remotePage, const std::wstring &name, Values values,
                 std::function<bool(const RemoteHost &)> connect,
                 std::function<std::wstring(const Values &, const std::wstring &)> save) {
    return std::make_unique<GlassSettings>(w, dark, rename, remotePage, name, std::move(values), std::move(connect), std::move(save));
}
bool winuiMessage(MSG &msg) {
    using Filter = BOOL(WINAPI *)(MSG *);
    static auto filter = reinterpret_cast<Filter>(
        GetProcAddress(GetModuleHandleW(L"Microsoft.UI.Windowing.Core.dll"), "ContentPreTranslateMessage"));
    return filter && filter(&msg);
}
