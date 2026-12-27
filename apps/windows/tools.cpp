#define NOMINMAX
#include "winui.hpp"
#include "glass.hpp"
#include "settings.hpp"
#include "chrome.hpp"
#include "../common/pane_drop.h"
#include "xst_core.h"
#include <windowsx.h>
#include <commctrl.h>
#include <commdlg.h>
#include <wincred.h>
#include <wincodec.h>
#undef GetCurrentTime
#include <winrt/Windows.Data.Json.h>
#include <winrt/Windows.Foundation.Collections.h>
#include <winrt/Windows.UI.h>
#include <winrt/Windows.Graphics.h>
#include <winrt/Microsoft.UI.Interop.h>
#include <winrt/Microsoft.UI.Input.h>
#include <winrt/Microsoft.UI.Content.h>
#include <winrt/Microsoft.UI.Xaml.Hosting.h>
#include <winrt/Microsoft.UI.Xaml.Controls.h>
#include <winrt/Microsoft.UI.Xaml.Controls.Primitives.h>
#include <winrt/Microsoft.UI.Xaml.Input.h>
#include <winrt/Microsoft.UI.Xaml.Automation.h>
#include <winrt/Microsoft.UI.Xaml.Media.h>
#include <winrt/Microsoft.UI.Xaml.Shapes.h>
#include <array>
#include <chrono>
#include <cmath>
#include <dwmapi.h>
#include <winrt/Windows.UI.ViewManagement.h>
#include <deque>
#include <ctime>
#include <functional>

void revealContent(winrt::Microsoft::UI::Xaml::UIElement const &, std::chrono::milliseconds);
namespace {
using namespace winrt;
namespace J = Windows::Data::Json;
namespace X = Microsoft::UI::Xaml;
namespace C = X::Controls;
namespace M = X::Media;
using Object = J::JsonObject;
using String = std::wstring;

M::SolidColorBrush brush(COLORREF c) {
    return M::SolidColorBrush(Windows::UI::Color{255, GetRValue(c), GetGValue(c), GetBValue(c)});
}
String number(double n) {
    wchar_t out[64]{};
    swprintf_s(out, n >= 100 || n == std::floor(n) ? L"%.0f" : L"%.1f", n);
    return out;
}
String bytes(double n) {
    const wchar_t *units[] = {L"B", L"KB", L"MB", L"GB", L"TB", L"PB"};
    int i = 0;
    while (n >= 1024 && i < 5) {
        n /= 1024;
        ++i;
    }
    return number(n) + L" " + units[i];
}
String field(Object const &o, const wchar_t *key) {
    return String(o.GetNamedString(key));
}
Object imported(char *raw) {
    if (!raw)
        return nullptr;
    std::unique_ptr<char, decltype(&xst_otp_free)> result(raw, xst_otp_free);
    return Object::Parse(to_hstring(raw));
}
Object imageAccount(HWND window) {
    wchar_t file[32768]{};
    OPENFILENAMEW pick{sizeof pick};
    pick.hwndOwner = window;
    pick.lpstrFile = file;
    pick.nMaxFile = DWORD(std::size(file));
    pick.lpstrFilter = L"二维码图片\0*.png;*.jpg;*.jpeg;*.bmp;*.gif;*.tif;*.tiff\0\0";
    pick.Flags = OFN_FILEMUSTEXIST | OFN_NOCHANGEDIR;
    if (!GetOpenFileNameW(&pick))
        return nullptr;
    auto factory = create_instance<IWICImagingFactory>(CLSID_WICImagingFactory);
    com_ptr<IWICBitmapDecoder> decoder;
    com_ptr<IWICBitmapFrameDecode> frame;
    com_ptr<IWICBitmapSource> gray;
    check_hresult(factory->CreateDecoderFromFilename(file, nullptr, GENERIC_READ, WICDecodeMetadataCacheOnDemand,
                                                     decoder.put()));
    check_hresult(decoder->GetFrame(0, frame.put()));
    UINT w = 0, h = 0;
    check_hresult(frame->GetSize(&w, &h));
    if (w > 4096 || h > 4096 || w < 21 || h < 21)
        return nullptr;
    check_hresult(WICConvertBitmapSource(GUID_WICPixelFormat8bppGray, frame.get(), gray.put()));
    std::vector<uint8_t> pixels(w * h);
    check_hresult(gray->CopyPixels(nullptr, w, w * h, pixels.data()));
    return imported(xst_otp_qr(pixels.data(), w, h));
}

String clipboardLink(HWND host) {
    String result;
    if (OpenClipboard(host)) {
        HANDLE h = GetClipboardData(CF_UNICODETEXT);
        if (auto p = static_cast<const wchar_t *>(GlobalLock(h))) {
            size_t length = wcsnlen_s(p, std::min<size_t>(4097, GlobalSize(h) / sizeof(wchar_t)));
            if (length <= 4096)
                result.assign(p, length);
            GlobalUnlock(h);
        }
        CloseClipboard();
    }
    return result;
}
bool copyCode(HWND host, const String &code) {
    size_t size = (code.size() + 1) * sizeof(wchar_t);
    auto memory = GlobalAlloc(GMEM_MOVEABLE, size);
    if (!memory)
        return false;
    auto p = GlobalLock(memory);
    if (!p) {
        GlobalFree(memory);
        return false;
    }
    memcpy(p, code.c_str(), size);
    GlobalUnlock(memory);
    if (OpenClipboard(host)) {
        EmptyClipboard();
        if (SetClipboardData(CF_UNICODETEXT, memory))
            memory = nullptr;
        CloseClipboard();
    }
    if (memory)
        GlobalFree(memory);
    return !memory;
}

String currentCode(const Object &account) {
    auto period = uint64_t(account.GetNamedNumber(L"period"));
    if (!period)
        return {};
    auto digits = uint32_t(account.GetNamedNumber(L"digits"));
    auto counter = account.GetNamedValue(L"counter");
    auto factor = counter.ValueType() == J::JsonValueType::Null ? uint64_t(time(nullptr)) / period
                                                                : uint64_t(counter.GetNumber());
    auto code = xst_otp_code(to_string(account.GetNamedString(L"secret")).c_str(),
                             to_string(account.GetNamedString(L"algorithm")).c_str(), digits, factor);
    if (code == UINT32_MAX)
        return {};
    wchar_t value[12]{};
    swprintf_s(value, L"%0*u", int(digits), code);
    return value;
}

bool storeOTP(String id, const Object &account) {
    if (id.empty()) {
        GUID guid{};
        wchar_t key[40]{};
        if (FAILED(CoCreateGuid(&guid)) || !StringFromGUID2(guid, key, 40))
            return false;
        id = String(L"xst/otp/") + key;
    }
    auto data = to_string(account.Stringify());
    if (data.size() > CRED_MAX_CREDENTIAL_BLOB_SIZE)
        return false;
    CREDENTIALW entry{};
    entry.Type = CRED_TYPE_GENERIC;
    entry.TargetName = id.data();
    entry.CredentialBlob = reinterpret_cast<BYTE *>(data.data());
    entry.CredentialBlobSize = DWORD(data.size());
    entry.Persist = CRED_PERSIST_LOCAL_MACHINE;
    bool ok = CredWriteW(&entry, 0) != FALSE;
    SecureZeroMemory(data.data(), data.size());
    return ok;
}

class SideTool final : public ToolPanel {
    HWND host, window{};
    WindowGlass glass;
    int action;
    X::Hosting::DesktopWindowXamlSource island{nullptr};
    C::Grid root, header;
    C::StackPanel body, tabs;
    std::array<C::Border,4> grips;
    C::ScrollViewer scroll;
    C::Button dock, primary;
    C::TextBlock title, message;
    C::FontIcon toolIcon;
    M::SolidColorBrush highlight, mint;
    std::shared_ptr<int> life = std::make_shared<int>(0);
    bool transition = true, floating = false, visible = false, night = false, dragging = false, resizing = false,
         started = false, snap = false;
    POINT start{};
    RECT origin{};
    int width = 278, floatingWidth = 0, floatingHeight = 0;
    int resizeX = 0, resizeY = 0;
    bool snapLeft = false;
    std::unique_ptr<XMonitor, decltype(&xst_monitor_close)> monitor{nullptr, xst_monitor_close};
    std::map<uint64_t, RemoteHost> hosts;
    uint64_t following = 0, source = UINT64_MAX, updated = 0;
    std::optional<uint64_t> pinned;
    struct Point {
        ULONGLONG time;
        double cpu, down, up;
    };
    std::deque<Point> history;
    C::Button selector;
    struct Token {
        String key;
        Object data;
        C::Button button{nullptr};
        C::Grid card{nullptr};
        C::Button more{nullptr};
    };
    std::vector<Token> entries;
    std::optional<size_t> pressedCode;
    size_t codeTarget = 0;
    bool movingCode = false;
    POINT codeStart{};
    double codeScroll = 0;
    static auto orderPath() { return settingsPath().parent_path() / L"otp-order.txt"; }
    static std::string orderID(const Token &entry) {return utf8(entry.key.substr(8));}
    bool editing = false;
    ULONGLONG feedback = 0;

    template <class F> auto safe(F f) {
        return [weak = std::weak_ptr<int>(life), f = std::move(f)](auto &&...args) {
            if (!weak.expired())
                f(args...);
        };
    }
    static void glyph(C::Button const &button, const wchar_t *symbol) {
        C::FontIcon icon;
        icon.Glyph(symbol);
        icon.FontSize(14);
        button.Content(icon);
    }
    C::TextBlock label(const String &text, double size = 12, double opacity = 1) {
        C::TextBlock t;
        t.Text(text);
        t.FontSize(size);
        t.Opacity(opacity);
        t.FontFamily(M::FontFamily(interfaceFontFamily()));
        t.TextTrimming(X::TextTrimming::CharacterEllipsis);
        return t;
    }
    C::Button button(const String &text, std::function<void()> fn) {
        C::Button b;
        b.Content(box_value(hstring(text)));
        b.BorderThickness({0, 0, 0, 0});
        b.CornerRadius({14, 14, 14, 14});
        b.HorizontalAlignment(X::HorizontalAlignment::Stretch);
        b.Click(safe([fn](auto &&, auto &&) { fn(); }));
        return b;
    }
    void hint(const String &text) {
        message.Text(text);
        feedback = GetTickCount64() + 2400;
    }
    void addRow(const String &name, const String &value) {
        C::Grid g;
        C::ColumnDefinition a, b;
        b.Width({1, X::GridUnitType::Auto});
        g.ColumnDefinitions().Append(a);
        g.ColumnDefinitions().Append(b);
        auto left = label(name, 13), right = label(value, 12, .82);
        C::Grid::SetColumn(right, 1);
        g.Children().Append(left);
        g.Children().Append(right);
        body.Children().Append(g);
    }
    void meter(const String &name, double total, double available) {
        double used = std::max(0., total - available);
        addRow(name, bytes(used) + L" / " + bytes(total));
        C::ProgressBar bar;
        bar.Maximum(std::max(1., total));
        bar.Value(used);
        bar.Foreground(name.starts_with(L"内存") ? mint : highlight);
        bar.BorderThickness({0, 0, 0, 0});
        body.Children().Append(bar);
    }
    void chart(bool cpu, double cpuMax = 100) {
        C::Canvas plot;
        plot.Height(32);
        double peak = 1024;
        for (auto &p : history)
            peak = std::max({peak, p.down, p.up});
        for (int series = 0; series < (cpu ? 1 : 2); ++series) {
            X::Shapes::Polyline line;
            line.Stroke(cpu || series ? highlight : mint);
            line.StrokeThickness(1.8);
            M::PointCollection points;
            for (auto &p : history) {
                double y = cpu ? p.cpu / cpuMax : (series ? p.up : p.down) / peak;
                if (y < 0)
                    continue;
                float x = float(((floating ? MulDiv(floatingWidth,96,GetDpiForWindow(host)) : width) - 45) *
                                (1. - double(history.back().time - p.time) /
                                          std::max(4000., double(history.back().time - history.front().time))));
                points.Append({x, float(31 - 30 * y)});
            }
            line.Points(points);
            plot.Children().Append(line);
        }
        body.Children().Append(plot);
    }
    void display(const Object &s) {
        auto num = [&](auto name) { return s.GetNamedNumber(name); };
        auto pair = [&](auto name, int i) {
            auto v = s.GetNamedValue(name);
            return v.ValueType() == J::JsonValueType::Array ? v.GetArray().GetNumberAt(i) : -1.;
        };
        auto rate = [](double n) { return n < 0 ? String(L"—") : bytes(n) + L"/s"; };
        auto cpu = s.GetNamedValue(L"cpu");
        double percent = cpu.ValueType() == J::JsonValueType::Number ? cpu.GetNumber() : -1;
        auto now = GetTickCount64();
        history.push_back({now, percent, pair(L"network", 0), pair(L"network", 1)});
        while (now - history.front().time > 60000 || history.size() > 32)
            history.pop_front();
        auto children = body.Children();
        while (children.Size() > 1)
            children.RemoveAtEnd();
        auto system = label(field(s, L"system") + L" · " + field(s, L"arch"), 12, .8);
        system.TextTrimming(X::TextTrimming::None);
        system.TextWrapping(X::TextWrapping::Wrap);
        children.Append(system);
        auto min = uint64_t(num(L"uptime")) / 60;
        addRow(field(s, L"name"), std::to_wstring(min / 1440) + L"天 " + std::to_wstring(min / 60 % 24) + L"时 " +
                                      std::to_wstring(min % 60) + L"分");
        auto temp = s.GetNamedValue(L"temperature");
        auto degrees = temp.ValueType() == J::JsonValueType::Number ? number(temp.GetNumber()) : L"—";
        double peak = 0;
        for (const auto &point : history)
            peak = std::max(peak, point.cpu);
        int ceiling = 100;
        for (int limit : {1, 5, 10, 25, 50, 100}) {
            if (peak <= limit) {
                ceiling = limit;
                break;
            }
        }
        String usageText = percent < 0 ? L"—" : percent > 0 && percent < 0.1 ? L"<0.1%" : number(percent) + L"%";
        addRow(L"CPU · " + number(num(L"cores")) + L" 核 · " + degrees + L" °C", usageText);
        addRow(field(s, L"model"), L"0–" + std::to_wstring(ceiling) + L"%");
        chart(true, ceiling);
        auto usage = 100 * (num(L"memory") - num(L"available")) / std::max(1.,num(L"memory"));
        meter(L"内存  " + number(std::round(usage)) + L"%", num(L"memory"), num(L"available"));
        addRow(L"Swap", bytes(num(L"swap") - num(L"swap_free")) + L" / " + bytes(num(L"swap")));
        for (auto v : s.GetNamedArray(L"disks")) {
            auto d = v.GetObject();
            meter(field(d, L"path"), d.GetNamedNumber(L"total"), d.GetNamedNumber(L"free"));
        }
        addRow(L"磁盘读写", rate(pair(L"io", 0)) + L" · " + rate(pair(L"io", 1)));
        addRow(L"网络  ↓ " + rate(history.back().down), L"↑ " + rate(history.back().up));
        chart(false);
        for (auto ip : s.GetNamedArray(L"addresses"))
            children.Append(label(String(ip.GetString()), 11, .75));
        if (pair(L"load", 0) >= 0)
            addRow(L"负载", number(pair(L"load", 0)) + L" / " + number(pair(L"load", 1)) + L" / " +
                                number(pair(L"load", 2)));
    }
    void chooseHost() {
        C::MenuFlyout menu;
        auto add = [&](String name, std::optional<uint64_t> id) {
            C::MenuFlyoutItem item;
            item.Text(name);
            item.Click(safe([this, id](auto &&, auto &&) {
                pinned = id;
                source = UINT64_MAX;
            }));
            glassMenuItem(item);
            menu.Items().Append(item);
        };
        add(L"跟随当前分屏", std::nullopt);
        add(L"本机", 0);
        for (auto &[id, h] : hosts)
            add(h.name + L" · " + h.host, id);
        menu.ShowAt(selector);
    }
    void sampleHost() {
        if (pinned && *pinned && !hosts.contains(*pinned))
            pinned.reset();
        auto id = pinned.value_or(following);
        if (source != id) {
            revealContent(body, std::chrono::milliseconds(150));
            monitor.reset();
            source = id;
            history.clear();
            scroll.ChangeView(nullptr, box_value(0.).as<Windows::Foundation::IReference<double>>(), nullptr, true);
            String name = L"本机";
            if (id) {
                auto &h = hosts.at(id);
                name = h.name;
                auto hostName = utf8(h.user.empty() ? h.host : h.user + L"@" + h.host);
                monitor.reset(xst_monitor_open(hostName.c_str(), h.port, utf8(h.identity).c_str(), nullptr,
                                               utf8(h.passwordRef).c_str(), utf8(proxyEndpoint(h)).c_str()));
            } else
                monitor.reset(xst_monitor_open(nullptr, 0, nullptr, nullptr, nullptr, nullptr));
            selector.Content(box_value(hstring(name + L"  ▾")));
            glyph(primary, pinned ? L"\uE77A" : L"\uE718");
            auto children = body.Children();
            children.Clear();
            children.Append(selector);
            children.Append(message);
            message.Text(L"正在采集…");
            updated = GetTickCount64();
        }
        if (auto raw = xst_monitor_read(monitor.get())) {
            Object data{nullptr};
            if (Object::TryParse(to_hstring(raw), data) && data.HasKey(L"memory")) {
                display(data);
                updated = GetTickCount64();
                return;
            }
            monitor.reset();
        }
        if (!monitor && message.Text() == L"采集失败，请重新选择主机")
            return;
        if (!monitor || GetTickCount64() - updated > 30000) {
            monitor.reset();
            auto children = body.Children();
            children.Clear();
            children.Append(selector);
            children.Append(message);
            message.Text(L"采集失败，请重新选择主机");
        }
    }
    void save(String id, Object const &account) {
        if (currentCode(account).empty()) {
            hint(L"请检查 Base32 密钥与参数");
            return;
        }
        if (!storeOTP(id, account)) {
            hint(L"无法写入凭据管理器");
            return;
        }
        accounts();
    }
    void editor(String id, Object old) {
        editing = true;
        revealContent(body, std::chrono::milliseconds(150));
        auto children = body.Children();
        children.Clear();
        auto input = [&](const wchar_t *name, String value) {
            children.Append(label(name));
            C::TextBox box;
            box.Text(value);
            capsuleInput(box);
            X::Automation::AutomationProperties::SetName(box, name);
            children.Append(box);
            return box;
        };
        auto choose = [&](const wchar_t *name, std::initializer_list<const wchar_t *> values, String value) {
            children.Append(label(name));
            C::ComboBox combo;
            combo.HorizontalAlignment(X::HorizontalAlignment::Stretch);
            capsuleInput(combo);
            X::Automation::AutomationProperties::SetName(combo, name);
            for (auto item : values) {
                combo.Items().Append(box_value(hstring(item)));
                if (value == item)
                    combo.SelectedIndex(int(combo.Items().Size()) - 1);
            }
            children.Append(combo);
            return combo;
        };
        auto name = input(L"账号名称", old ? field(old, L"name") : L"");
        children.Append(label(L"密钥"));
        C::PasswordBox secret;
        secret.PlaceholderText(old ? L"留空保留密钥" : L"Base32 密钥");
        capsuleInput(secret);
        X::Automation::AutomationProperties::SetName(secret, L"密钥");
        children.Append(secret);
        bool hotp = old && old.GetNamedValue(L"counter").ValueType() != J::JsonValueType::Null;
        auto kind = choose(L"类型", {L"TOTP", L"HOTP"}, hotp ? L"HOTP" : L"TOTP");
        auto algo = choose(L"算法", {L"SHA1", L"SHA256", L"SHA512"}, old ? field(old, L"algorithm") : L"SHA1");
        auto digits = choose(L"位数", {L"6", L"7", L"8"}, old ? number(old.GetNamedNumber(L"digits")) : L"6");
        auto period = input(L"周期（秒）", old ? number(old.GetNamedNumber(L"period")) : L"30");
        auto counter = input(L"计数器", hotp ? std::to_wstring(uint64_t(old.GetNamedNumber(L"counter"))) : L"0");
        auto change = [period, counter](bool h) {
            period.IsEnabled(!h);
            counter.IsEnabled(h);
        };
        change(hotp);
        kind.SelectionChanged([change](auto const &sender, auto &&) {
            change(sender.template as<C::ComboBox>().SelectedIndex() == 1);
        });
        message.Text(L"");
        children.Append(message);
        children.Append(button(L"保存", [=, this] {
            auto key = String(secret.Password());
            if (key.empty() && old)
                key = field(old, L"secret");
            bool h = kind.SelectedIndex() == 1;
            String n = h ? String(counter.Text()) : String(period.Text());
            if (name.Text().empty() || n.empty() || n.find_first_not_of(L"0123456789") != n.npos || n.size() > 16 ||
                _wcstoui64(n.c_str(), nullptr, 10) > 9007199254740991ULL) {
                hint(L"请检查名称和数字");
                return;
            }
            auto v = double(_wcstoui64(n.c_str(), nullptr, 10));
            if (!h && (v < 1 || v > 86400)) {
                hint(L"周期应为 1–86400 秒");
                return;
            }
            Object entry;
            entry.SetNamedValue(L"name", J::JsonValue::CreateStringValue(name.Text()));
            entry.SetNamedValue(L"secret", J::JsonValue::CreateStringValue(key));
            entry.SetNamedValue(L"algorithm",
                                J::JsonValue::CreateStringValue(unbox_value<hstring>(algo.SelectedItem())));
            entry.SetNamedValue(L"digits", J::JsonValue::CreateNumberValue(6 + digits.SelectedIndex()));
            entry.SetNamedValue(L"period", J::JsonValue::CreateNumberValue(h ? 30 : v));
            entry.SetNamedValue(L"counter",
                                h ? J::JsonValue::CreateNumberValue(v) : J::JsonValue::CreateNullValue());
            save(id, entry);
        }));
        children.Append(button(L"取消", [this] { accounts(); }));
    }
    void importMenu() {
        C::MenuFlyout menu;
        for (int i = 0; i < 3; ++i) {
            C::MenuFlyoutItem item;
            item.Text(i == 0 ? L"导入二维码图片…" : i == 1 ? L"粘贴 OTP 链接" : L"手动输入…");
            item.Click(safe([this, i](auto &&, auto &&) {
                if (i == 2) {
                    editor({}, nullptr);
                    return;
                }
                try {
                    auto value = i == 0 ? imageAccount(window)
                                        : imported(xst_otp_parse(utf8(clipboardLink(window)).c_str()));
                    if (value) {
                        editor({}, value);
                        return;
                    }
                } catch (const hresult_error &) {
                    hint(L"无法读取动态口令");
                    return;
                }
                hint(i ? L"请先复制有效的 otpauth:// 链接" : L"请选择仅含一个 OTP 二维码的图片");
            }));
            glassMenuItem(item);
            menu.Items().Append(item);
        }
        menu.ShowAt(primary);
    }
    void accountMenu(size_t index, C::Button const &anchor) {
        auto id = entries[index].key;
        Object data = entries[index].data;
        C::MenuFlyout menu;
        auto add = [&](const wchar_t *label, std::function<void()> fn) {
            C::MenuFlyoutItem item;
            item.Text(label);
            item.Click(safe([fn](auto &&, auto &&) { fn(); }));
            glassMenuItem(item);
            menu.Items().Append(item);
        };
        if (data.GetNamedValue(L"counter").ValueType() == J::JsonValueType::Number) {
            add(L"下一码", [this, id, data] {
                auto updated = Object::Parse(data.Stringify());
                auto n = data.GetNamedNumber(L"counter");
                if (n >= 9007199254740991.) {
                    hint(L"计数器已达上限");
                    return;
                }
                updated.SetNamedValue(L"counter", J::JsonValue::CreateNumberValue(n + 1));
                save(id, updated);
            });
        }
        add(L"编辑…", [this, id, data] { editor(id, data); });
        add(L"删除…", [this, id, data] {
            editing = true;
            auto children = body.Children();
            children.Clear();
            children.Append(label(L"删除动态口令？", 15));
            children.Append(label(field(data, L"name")));
            children.Append(button(L"取消", [this] { accounts(); }));
            children.Append(button(L"删除", [this, id] {
                auto ok = CredDeleteW(id.c_str(), CRED_TYPE_GENERIC, 0);
                accounts();
                if (!ok)
                    hint(L"删除失败");
            }));
        });
        menu.ShowAt(anchor);
    }
    void codes() {
        if (editing)
            return;
        if (GetTickCount64() > feedback)
            message.Text(entries.empty()      ? L"点 + 添加账号或导入二维码"
                         : entries.size() > 1 ? L"点击复制，拖动排序"
                                              : L"点击口令即可复制");
        for (auto &token : entries) {
            auto code = currentCode(token.data);
            if (code.empty())
                continue;
            code.insert(code.size() / 2, L" ");
            auto period = uint64_t(token.data.GetNamedNumber(L"period"));
            auto suffix = token.data.GetNamedValue(L"counter").ValueType() == J::JsonValueType::Null
                              ? std::to_wstring(period - uint64_t(time(nullptr)) % period) + L" s"
                              : L"HOTP";
            token.button.Content(box_value(hstring(code + L"    " + suffix)));
        }
    }
    void copyEntry(size_t index) {
        auto code = currentCode(entries.at(index).data);
        hint(!code.empty() && copyCode(window, code) ? L"已复制" : L"复制失败");
    }
    void finishCodeDrag(bool drop) {
        if (!pressedCode)
            return;
        size_t source = *pressedCode;
        pressedCode.reset();
        if (!movingCode) {
            if (drop)
                copyEntry(source);
            return;
        }
        movingCode = false;
        for (auto &entry : entries) {
            entry.card.RenderTransform(nullptr);
            C::Canvas::SetZIndex(entry.card, 0);
        }
        if (!drop || codeTarget == source)
            return;
        // Store only the generated credential identifiers. Never rewrite passwords or HOTP counters.
        auto order = entries;
        auto moved = order[source];
        order.erase(order.begin() + source);
        order.insert(order.begin() + codeTarget, moved);
        std::string bytes;
        for (auto &entry : order)
            bytes += orderID(entry) + "\n";
        if (writeAtomic(orderPath(), bytes))
            accounts();
        else
            hint(L"无法保存口令顺序");
    }
    void trackCode() {
        if (!pressedCode)
            return;
        if (editing || !visible || (GetAsyncKeyState(VK_ESCAPE) & 0x8000)) {
            finishCodeDrag(false);
            return;
        }
        POINT point;
        GetCursorPos(&point);
        const auto scale = GetDpiForWindow(window) / 96.;
        auto index = *pressedCode;
        auto card = entries[index].card;
        const double stride = card.ActualHeight() + body.Spacing();
        if (!movingCode && paneDragThresholdReached(point.x - codeStart.x, point.y - codeStart.y, scale)) {
            movingCode = true;
            C::Canvas::SetZIndex(card, 1);
        }
        RECT r;
        GetWindowRect(window, &r);
        r.top += dip(window, 42);
        if (movingCode) {
            SetCursor(LoadCursorW(nullptr, IDC_SIZEALL));
            int step = point.y < r.top + dip(window, 20) ? -6 : point.y > r.bottom - dip(window, 20) ? 6 : 0;
            if (step && (GetAsyncKeyState(VK_LBUTTON) & 0x8000))
                scroll.ChangeView(
                    nullptr,
                    box_value(std::clamp(scroll.VerticalOffset() + step, 0., scroll.ScrollableHeight()))
                        .as<Windows::Foundation::IReference<double>>(),
                    nullptr, true);
            const double dy = std::clamp((point.y - codeStart.y) / scale + scroll.VerticalOffset() - codeScroll,
                                         -double(index) * stride, double(entries.size() - 1 - index) * stride);
            codeTarget = size_t(std::lround(double(index) + dy / stride));
            for (size_t i = 0; i < entries.size(); ++i) {
                auto row = entries[i].card;
                auto shift = row.RenderTransform().try_as<M::TranslateTransform>();
                if (!shift) {
                    shift = M::TranslateTransform();
                    row.RenderTransform(shift);
                }
                shift.Y(i == index                     ? dy
                        : i > index && i <= codeTarget ? -stride
                        : i < index && i >= codeTarget ? stride
                                                       : 0.);
            }
        }
        if (!(GetAsyncKeyState(VK_LBUTTON) & 0x8000))
            finishCodeDrag(PtInRect(&r, point) != FALSE);
    }
    void accounts() {
        pressedCode.reset();
        movingCode = false;
        entries.clear();
        editing = false;
        feedback = 0;
        auto children = body.Children();
        children.Clear();
        children.Append(message);
        revealContent(body, std::chrono::milliseconds(150));
        DWORD count = 0;
        PCREDENTIALW *records = nullptr;
        if (!CredEnumerateW(L"xst/otp/*", 0, &count, &records)) {
            if (GetLastError() != ERROR_NOT_FOUND)
                hint(L"无法读取凭据管理器");
            codes();
            return;
        }
        for (DWORD i = 0; i < count; ++i) {
            auto r = records[i];
            Object item{nullptr};
            if (!r->CredentialBlobSize ||
                !Object::TryParse(
                    wide(reinterpret_cast<const char *>(r->CredentialBlob), int(r->CredentialBlobSize)), item))
                continue;
            try {
                if (currentCode(item).empty())
                    continue;
                entries.push_back({r->TargetName, item});
            } catch (const hresult_error &) {
                hint(L"无法读取某个动态口令");
            }
            SecureZeroMemory(r->CredentialBlob, r->CredentialBlobSize);
        }
        CredFree(records);
        std::map<std::string, size_t> rank;
        std::ifstream in(orderPath(), std::ios::binary);
        for (std::string id; std::getline(in, id);)
            rank.emplace(id, rank.size());
        auto position = [&](const Token &entry) {
            auto it = rank.find(orderID(entry));
            return it == rank.end() ? rank.size() : it->second;
        };
        std::stable_sort(entries.begin(), entries.end(),
                         [&](const auto &a, const auto &b) { return position(a) < position(b); });
        for (size_t index = 0; index < entries.size(); ++index) {
            auto &token = entries[index];
            auto name = field(token.data, L"name");
            token.card = C::Grid();
            token.card.CornerRadius({14,14,14,14});
            token.card.Background(M::SolidColorBrush(Windows::UI::Color{28,153,157,200}));
            auto more = button(L"", [this, index] { accountMenu(index, entries.at(index).more); });
            glyph(more, L"\uE712");
            more.HorizontalAlignment(X::HorizontalAlignment::Right);
            more.VerticalAlignment(X::VerticalAlignment::Top);
            more.Width(32);
            more.Height(32);
            more.MinWidth(0);
            more.Padding({});
            X::Automation::AutomationProperties::SetName(more, L"更多操作 " + name);
            auto copy = button(L"", [this, index] { copyEntry(index); });
            copy.FontSize(22);
            copy.Foreground(highlight);
            copy.Background(M::SolidColorBrush(Windows::UI::Color{}));
            copy.HorizontalContentAlignment(X::HorizontalAlignment::Left);
            X::Automation::AutomationProperties::SetName(copy, L"复制 " + name);
            token.button = copy;
            C::StackPanel group;
            group.Spacing(4);
            auto caption = label(name, 13);
            caption.Margin({10, 5, 36, 0});
            caption.Height(25);
            group.Children().Append(caption);
            group.Children().Append(copy);
            token.card.Children().Append(group);
            if (entries.size() > 1) {
                C::Border grip;

                grip.Background(M::SolidColorBrush(Windows::UI::Color{0, 0, 0, 0}));
                grip.PointerMoved(safe([this](auto &&, auto &&) {
                    SetCursor(LoadCursorW(nullptr, movingCode ? IDC_SIZEALL : IDC_HAND));
                }));
                grip.PointerPressed(safe([this, index](auto &&, auto const &args) {
                    if (!(GetAsyncKeyState(VK_LBUTTON) & 0x8000))
                        return;
                    GetCursorPos(&codeStart);
                    pressedCode=index;
                    codeTarget = index;
                    movingCode = false;
                    codeScroll=scroll.VerticalOffset();
                    args.Handled(true);
                }));
                token.card.Children().Append(grip);
            }
            token.more=more;
            token.card.Children().Append(more);
            children.Append(token.card);
        }
        codes();
    }
    void stop() {
        monitor.reset();
        source = UINT64_MAX;
    }
    void attachContent() {
        island = X::Hosting::DesktopWindowXamlSource();
        island.Initialize(Microsoft::UI::GetWindowIdFromWindow(window));
        island.Content(root);
        island.SiteBridge().Show();
    }
    void setFloating(bool free) {
        if (free == floating || !island) return;
        if (!free) glass.reset();
        // Reparenting an HWND disconnects its XAML site. Move the live tree
        // across the change without using a bridge owned by the old parent.
        auto old=std::exchange(island,nullptr);
        old.Content(nullptr);
        old.Close();
        RECT r;
        GetWindowRect(window, &r);
        floating = free;
        transition = true;
        if (free) {
            SetParent(window, nullptr);
            SetWindowLongPtrW(window, GWL_STYLE, WS_POPUP | WS_VISIBLE | WS_CLIPCHILDREN);
            SetWindowLongPtrW(window, GWLP_HWNDPARENT, reinterpret_cast<LONG_PTR>(host));
            if (!floatingWidth) {
                floatingWidth = dip(host,width);
                floatingHeight = std::clamp<int>(r.bottom-r.top,dip(host,410),dip(host,660));
            }
            SetWindowPos(window, (GetWindowLongPtr(host,GWL_EXSTYLE)&WS_EX_TOPMOST)?HWND_TOPMOST:HWND_TOP, r.left + (left ? 20:-20), r.top - 16, floatingWidth, floatingHeight, SWP_FRAMECHANGED | SWP_NOACTIVATE);
        } else {
            SetWindowLongPtrW(window, GWL_STYLE, WS_CHILD | WS_VISIBLE | WS_CLIPCHILDREN);
            SetParent(window, host);
        }
        attachContent();
        glyph(dock, free ? (left ? L"\uE90C" : L"\uE90D") : L"\uE8A7");
        X::Automation::AutomationProperties::SetName(dock, free ? (left ? L"吸附到左侧" : L"吸附到右侧") : L"独立浮层");
        PostMessageW(host, ToolLayoutChanged, action, 0);
    }
    void fitContent() {
        if (!island) return;
        auto bridge=island.SiteBridge();
        RECT r{};
        if (!bridge || !GetClientRect(window,&r) || r.right<=0 || r.bottom<=0) return;
        bridge.MoveAndResize({0,0,r.right,r.bottom});
        int radius=dip(host,32);
        if (auto region=CreateRoundRectRgn(0,0,r.right+1,r.bottom+1,radius,radius))
            if (!SetWindowRgn(window,region,TRUE)) DeleteObject(region);
    }
    static LRESULT CALLBACK procedure(HWND w, UINT msg, WPARAM wp, LPARAM lp, UINT_PTR id, DWORD_PTR ref) {
        auto self = reinterpret_cast<SideTool *>(ref);
        if (msg==WM_SIZE && self->floating && wp!=SIZE_MINIMIZED) self->fitContent();
        if (msg == WM_CLOSE) {
            PostMessageW(self->host, WM_COMMAND, 100 + self->action, 0);
            return 0;
        }
        if (msg == WM_NCDESTROY)
            RemoveWindowSubclass(w, procedure, id);
        return DefSubclassProc(w, msg, wp, lp);
    }

  public:
    SideTool(HWND parent, int id) : host(parent), action(id) {
        window = CreateWindowExW(WS_EX_TOOLWINDOW | WS_EX_NOREDIRECTIONBITMAP, L"STATIC", L"", WS_CHILD | WS_CLIPCHILDREN, 0, 0, 1, 1, host,
                                 nullptr, GetModuleHandleW(nullptr), nullptr);
        check_bool(window != nullptr);
        SetWindowSubclass(window, procedure, 1, reinterpret_cast<DWORD_PTR>(this));
        C::RowDefinition heading, content;
        heading.Height({42, X::GridUnitType::Pixel});
        root.RowDefinitions().Append(heading);
        root.RowDefinitions().Append(content);
        toolIcon.Glyph(id==OtpCodes ? L"\uE8D7" : L"\uE9D9");
        toolIcon.FontSize(15);
        toolIcon.Foreground(highlight);
        toolIcon.HorizontalAlignment(X::HorizontalAlignment::Left);
        toolIcon.Margin({16,0,0,0});
        toolIcon.IsHitTestVisible(false);
        header.Children().Append(toolIcon);
        title = label(id == OtpCodes ? L"动态口令" : L"资源监控", 14);
        title.FontWeight(Windows::UI::Text::FontWeight{600});
        title.VerticalAlignment(X::VerticalAlignment::Center);
        title.Margin({82, 0, 90, 0});
        title.PointerMoved(safe([this](auto&&,auto&&){SetCursor(LoadCursorW(nullptr,dragging?IDC_SIZEALL:IDC_HAND));}));
        title.PointerPressed(safe([this](auto &&, auto &&) {
            GetCursorPos(&start);
            GetWindowRect(window, &origin);
            dragging = true;
            SetCursor(LoadCursorW(nullptr,IDC_SIZEALL));
        }));
        header.Children().Append(title);
        C::StackPanel actions;
        tabs.Orientation(C::Orientation::Horizontal);
        tabs.HorizontalAlignment(X::HorizontalAlignment::Left);
        tabs.VerticalAlignment(X::VerticalAlignment::Center);
        tabs.Margin({9, 0, 0, 0});
        tabs.Padding({2, 2, 2, 2});
        tabs.CornerRadius({16, 16, 16, 16});
        tabs.Background(M::SolidColorBrush(Windows::UI::Color{24, 128, 128, 128}));
        actions.Orientation(C::Orientation::Horizontal);
        actions.HorizontalAlignment(X::HorizontalAlignment::Right);
        actions.VerticalAlignment(X::VerticalAlignment::Center);
        auto control = [&](const wchar_t *symbol, const wchar_t *name, std::function<void()> fn) {
            auto b = button(L"", fn);
            glyph(b, symbol);
            b.Width(29);
            b.Height(29);
            b.MinWidth(0);
            b.MinHeight(0);
            b.Padding({});
            b.Background(M::SolidColorBrush(Windows::UI::Color{0, 0, 0, 0}));
            X::Automation::AutomationProperties::SetName(b, name);
            C::ToolTipService::SetToolTip(b, box_value(hstring(name)));
            actions.Children().Append(b);
            return b;
        };
        for (int target : {ResourceMonitor, OtpCodes}) {
            auto tab = control(target == ResourceMonitor ? L"\uE9D9" : L"\uE8D7",
                               target == ResourceMonitor ? L"资源监控" : L"动态口令", [this, target] {
                                   if (target != action)
                                       PostMessageW(host, ToolLayoutChanged, target, 1);
                               });
            actions.Children().RemoveAtEnd();
            if (id == target)
                tab.Background(M::SolidColorBrush(Windows::UI::Color{74, 128, 128, 128}));
            tabs.Children().Append(tab);
        }
        header.Children().Append(tabs);
        primary = control(id == OtpCodes ? L"\uE710" : L"\uE718",
                          id == OtpCodes ? L"添加动态口令" : L"固定或跟随主机", [this] {
                              if (action == OtpCodes)
                                  importMenu();
                              else {
                                  if (pinned)
                                      pinned.reset();
                                  else
                                      pinned = following;
                                  glyph(primary, pinned ? L"\uE77A" : L"\uE718");
                              }
                          });
        dock = control(L"\uE8A7", L"独立浮层 / 吸附", [this] { setFloating(!floating); });
        control(L"\uE711", L"隐藏面板", [this] { PostMessageW(host, WM_COMMAND, 100 + action, 0); });
        header.Children().Append(actions);
        root.Children().Append(header);
        body.Spacing(9);
        body.Margin({14, 0, 14, 14});
        scroll.Content(body);
        C::Grid::SetRow(scroll, 1);
        root.Children().Append(scroll);
        for(int i=0;i<4;++i) {
            auto &grip=grips[i];
            if(i<2) {
                grip.Width(6);
                grip.HorizontalAlignment(i==0?X::HorizontalAlignment::Left:X::HorizontalAlignment::Right);
            } else {
                grip.Height(6);
                grip.VerticalAlignment(i==2?X::VerticalAlignment::Top:X::VerticalAlignment::Bottom);
            }
            grip.Background(M::SolidColorBrush(Windows::UI::Color{0,0,0,0}));
            grip.PointerMoved(safe([this,i](auto&&,auto&&){
                if(!resizing) SetCursor(LoadCursorW(nullptr,i<2?IDC_SIZEWE:IDC_SIZENS));
            }));
            grip.PointerPressed(safe([this,i](auto&&,auto&&){
                GetCursorPos(&start);
                GetWindowRect(window,&origin);
                const auto pad=dip(host,10);
                resizeX = !floating?(left?1:-1):start.x-origin.left<pad?-1:origin.right-start.x<pad?1:0;
                resizeY = !floating?0:start.y-origin.top<pad?-1:origin.bottom-start.y<pad?1:0;
                resizing=true;
            }));
            C::Grid::SetRowSpan(grip,2);
            root.Children().Append(grip);
        }
        selector = button(L"本机", [this] { chooseHost(); });
        message = label(L"");
        if (id == OtpCodes)
            accounts();
        attachContent();
    }
    ~SideTool() override {
        life.reset();
        stop();
        if (island) island.Close();
        if (IsWindow(window))
            DestroyWindow(window);
    }
    bool detached() const override { return floating; }
    bool resizingDock() const override { return resizing && !floating; }
    void detach() override { if(!floating) setFloating(true); }
    void reveal() override {
        if (floating)
            SetWindowPos(window, HWND_TOP, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
        revealContent(root, std::chrono::milliseconds(150));
    }
    int place(int client, int top, int height, bool dark, bool show, bool merged, int maxWidth) override {
        if (!island) return 0;
        bool refreshStyle = transition || night != dark || !visible;
        night = dark;
        visible = show;
        if (!show) {
            stop();
            ShowWindow(window, SW_HIDE);
            return 0;
        }
        int pad = dip(host, 6);
        tabs.Visibility(merged?X::Visibility::Visible:X::Visibility::Collapsed);
        toolIcon.Visibility(merged?X::Visibility::Collapsed:X::Visibility::Visible);
        title.Margin({merged?82.:40.,0,90,0});
        for(int i=0;i<4;++i)
            grips[i].Visibility(floating || i==(left?1:0)?X::Visibility::Visible:X::Visibility::Collapsed);
        int w = std::max(1,std::min({dip(host,width),client-pad*2,maxWidth})), h = std::max(1,height-pad*2);
        if (!floating)
            SetWindowPos(window, HWND_TOP, left ? pad : client - w - pad, top + pad, w, h, SWP_NOACTIVATE);
        root.RequestedTheme(night ? X::ElementTheme::Dark : X::ElementTheme::Light);
        bool contrast = Windows::UI::ViewManagement::AccessibilitySettings().HighContrast();
        bool effects = glassEnabled();
        if (floating && effects) effects=glass.attach(window);
        else glass.reset();
        auto tint=brush(night ? RGB(65,65,82) : RGB(236,238,248)).Color();
        highlight.Color(brush(contrast?GetSysColor(COLOR_WINDOWTEXT):night?RGB(203,166,247):RGB(111,61,180)).Color());
        mint.Color(brush(contrast?GetSysColor(COLOR_WINDOWTEXT):night?RGB(94,211,196):RGB(0,119,110)).Color());
        if (effects) {
            tint.A = night ? 171 : 181;
            root.Background(M::SolidColorBrush(tint));
        } else if (contrast)
            root.Background(brush(GetSysColor(COLOR_WINDOW)));
        else
            root.Background(brush(chrome(night).bar));
        if (refreshStyle)
            revealContent(root, std::chrono::milliseconds(150));
        transition = false;
        fitContent();
        ShowWindow(window, SW_SHOWNOACTIVATE);
        return floating ? 0 : w + 2 * pad;
    }
    void track() override {
        if (pressedCode) {trackCode();return;}
        if (!dragging && !resizing)
            return;
        POINT p;
        GetCursorPos(&p);
        auto dx = p.x - start.x, dy = p.y - start.y;
        if (!(GetAsyncKeyState(VK_LBUTTON) & 0x8000)) {
            if (dragging && snap) {
                left=snapLeft;
                setFloating(false);
            }
            title.Text(action == OtpCodes ? L"动态口令" : L"资源监控");
            if (resizingDock()) PostMessageW(host, ToolLayoutChanged, action, 0);
            started = snap = resizing = dragging = false;
            return;
        }
        if (resizing) {
            if (floating) {
                floatingWidth=std::max<int>(dip(host,248),origin.right-origin.left+resizeX*dx);
                floatingHeight=std::max<int>(dip(host,170),origin.bottom-origin.top+resizeY*dy);
                SetWindowPos(window,nullptr,resizeX<0?origin.right-floatingWidth:origin.left,
                    resizeY<0?origin.bottom-floatingHeight:origin.top,floatingWidth,floatingHeight,SWP_NOACTIVATE|SWP_NOZORDER);
            } else width=std::clamp(MulDiv(origin.right-origin.left+resizeX*dx,96,GetDpiForWindow(host)),248,420);
            SetCursor(LoadCursorW(nullptr,resizeX && resizeY ? (resizeX==resizeY?IDC_SIZENWSE:IDC_SIZENESW):resizeX?IDC_SIZEWE:IDC_SIZENS));
            if (!floating) PostMessageW(host,ToolLayoutChanged,action,0);
            return;
        }
        SetCursor(LoadCursorW(nullptr,IDC_SIZEALL));
        if (!started && std::hypot(dx, dy) < dip(host, 4))
            return;
        started = true;
        if (!floating)
            setFloating(true);
        SetWindowPos(window, nullptr, origin.left + dx, origin.top + dy, 0, 0,
                     SWP_NOACTIVATE | SWP_NOSIZE | SWP_NOZORDER);
        ScreenToClient(host, &p);
        RECT r;
        GetClientRect(host, &r);
        RECT moving{};
        GetWindowRect(window, &moving);
        MapWindowPoints(nullptr, host, reinterpret_cast<POINT *>(&moving), 2);
        auto zone = toolDockZone(p.x, moving.left, moving.right, r.right, GetDpiForWindow(host) / 96.);
        snapLeft = zone == ToolDockLeft;
        snap = zone != ToolDockNone && p.y >= 0 && p.y <= r.bottom;
        title.Text(snap ? (snapLeft?L"松开吸附到左侧":L"松开吸附到右侧") : action == OtpCodes ? L"动态口令" : L"资源监控");
    }
    void sample(uint64_t active, const std::map<uint64_t, RemoteHost> &sessions) override {
        if (!visible || !IsWindowVisible(host) || IsIconic(host)) {
            stop();
            if (floating)
                ShowWindow(window, SW_HIDE);
            return;
        }
        if (floating && !IsWindowVisible(window))
            ShowWindow(window, SW_SHOWNOACTIVATE);
        if (action == OtpCodes) {
            codes();
            return;
        }
        hosts = sessions;
        following = hosts.contains(active) ? active : 0;
        sampleHost();
    }
};
} // namespace
std::unique_ptr<ToolPanel> makeToolPanel(HWND host, int action) {
    return std::make_unique<SideTool>(host, action);
}
