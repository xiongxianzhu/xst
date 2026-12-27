
#define NOMINMAX
#include "winui.hpp"
#include <windows.h>
#include <windowsx.h>
#include <shellapi.h>
#include <shlwapi.h>
#include <commctrl.h>

#include <iomanip>
#include <imm.h>
#include <olectl.h>
#include "text_store.hpp"
#include <d2d1.h>
#include <dwrite.h>
#include <dwmapi.h>
#include <wincodec.h>
#include <wrl/client.h>
#include <algorithm>
#include <cmath>
#include <memory>
#include "settings.hpp"
#include "error_dialog.hpp"
#include "icon_resources.h"
#include <tuple>
#include <type_traits>
#include "session.hpp"
#include "session_environment.hpp"
#include "ssh_resize.hpp"
#include "chrome.hpp"
#include "remote_theme.hpp"
#include "xst_core.h"
#include "../common/colors.h"
#include "../common/pane_drop.h"
#include "glass_mask.hpp"
#include "glass.hpp"
#include "json_file.hpp"
#include "host_json.hpp"
using Microsoft::WRL::ComPtr;
static ComPtr<ID2D1Factory1> d2d;
static ComPtr<IDWriteFactory> dw;
static ComPtr<IWICImagingFactory> wic;
static ComPtr<ITfThreadMgr> textManager;
static ComPtr<ITfKeystrokeMgr> keyFilter;
static TfClientId textClient;
static Values config;
static HINSTANCE instance;
constexpr UINT Refresh = WM_APP + 1;
static HWND newWindow(std::wstring directory = {});
static void showEditor(HWND owner, bool rename, int initialSection = 0);
static void notifyTraySettingsChanged();

static bool lightClassicIcon(HWND window) {
    HIGHCONTRASTW contrast{sizeof contrast};
    COLORREF background=CLR_INVALID;
    if (SystemParametersInfoW(SPI_GETHIGHCONTRAST,sizeof contrast,&contrast,0) &&
        (contrast.dwFlags&HCF_HIGHCONTRASTON)) background=GetSysColor(COLOR_WINDOW);
    if (background==CLR_INVALID) {
        HWND bar=FindWindowW(L"Shell_TrayWnd",nullptr);
        auto monitor=MonitorFromWindow(window,MONITOR_DEFAULTTONEAREST);
        if (bar && MonitorFromWindow(bar,MONITOR_DEFAULTTONULL)!=monitor) {
            for(HWND other=nullptr;(other=FindWindowExW(nullptr,other,L"Shell_SecondaryTrayWnd",nullptr));)
                if(MonitorFromWindow(other,MONITOR_DEFAULTTONULL)==monitor){bar=other;break;}
        }
        RECT r{};
        if (bar && IsWindowVisible(bar) && GetWindowRect(bar,&r) && r.right-r.left>4 && r.bottom-r.top>4) {
            HDC dc=GetDC(nullptr);
            std::vector<double> samples;
            // Sample only the taskbar's exposed outer padding, away from glyphs.
            for(int pct:{12,32,52,72,88}) {
                bool horizontal=r.right-r.left>=r.bottom-r.top;
                POINT pt{horizontal?r.left+(r.right-r.left)*pct/100:r.left+3,
                         horizontal?r.top+3:r.top+(r.bottom-r.top)*pct/100};
                HWND hit=WindowFromPoint(pt);
                if(!dc || !hit || GetAncestor(hit,GA_ROOT)!=bar) continue;
                auto color=GetPixel(dc,pt.x,pt.y);
                if(color!=CLR_INVALID) samples.push_back(relativeLuminance(color));
            }
            if(dc) ReleaseDC(nullptr,dc);
            if(samples.size()>=3) {
                std::sort(samples.begin(),samples.end());
                return samples[samples.size()/2]+.05 < std::sqrt(1.05*(relativeLuminance(RGB(37,40,45))+.05));
            }
        }
        DWORD light=0,size=sizeof light;
        RegGetValueW(HKEY_CURRENT_USER,L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize",
                     L"SystemUsesLightTheme",RRF_RT_REG_DWORD,nullptr,&light,&size);
        background=light?RGB(245,245,245):RGB(32,32,32);
    }
    return relativeLuminance(background)+.05 < std::sqrt(1.05*(relativeLuminance(RGB(37,40,45))+.05));
}

static void applyWindowIcons(HWND window) {
    struct DestroyLoadedIcon {
        void operator()(HICON icon) const { DestroyIcon(icon); }
    };
    // Each window borrows these handles. Release them after the last window closes.
    using Icon = std::unique_ptr<std::remove_pointer_t<HICON>, DestroyLoadedIcon>;
    static std::map<std::tuple<int, int, int>, Icon> icons;
    const int resource = config.at(L"appIcon") == L"cursor-cat" ? XST_ICON_CURSOR_CAT :
                         lightClassicIcon(window) ? XST_ICON_CLASSIC_WHITE : XST_ICON_CLASSIC;
    const UINT dpi = GetDpiForWindow(window);
    for (int kind : {ICON_SMALL, ICON_BIG}) {
        int width = GetSystemMetricsForDpi(kind == ICON_SMALL ? SM_CXSMICON : SM_CXICON, dpi);
        int height = GetSystemMetricsForDpi(kind == ICON_SMALL ? SM_CYSMICON : SM_CYICON, dpi);
        auto &icon = icons[{resource, width, height}];
        if (!icon)
            icon.reset(static_cast<HICON>(LoadImageW(instance, MAKEINTRESOURCEW(resource), IMAGE_ICON,
                                                     width, height, 0)));
        if (icon && SendMessageW(window, WM_GETICON, kind, 0) != reinterpret_cast<LRESULT>(icon.get()))
            SendMessageW(window, WM_SETICON, kind, reinterpret_cast<LPARAM>(icon.get()));
    }
}

struct GridRaster {
    ComPtr<ID2D1BitmapRenderTarget> target;
    int first = 0;
    bool selected = false;
};

struct Pane {
    static inline uint64_t nextId = 0;
    const uint64_t id = ++nextId;
    Session session;
    SshResize sshResize;
    std::wstring shell, directory;
    std::optional<RemoteHost> remote;
    bool detachedHost = false;
    bool interactiveSftp = false;
    bool searching = false;
    Grid *grid = xst_new(80, 24);
    GridRaster raster;
    int cols = 80, rows = 24;
    uint64_t anchor = 0, head = 0;
    std::wstring title = L"PowerShell";
    bool longPowerShellCommand = false;
    enum { Text, Escape, Osc, OscEscape } stream = Text;
    std::string osc;
    bool truncated = false;
    template<class BeforeDirectoryChange>
    void receiveTitle(const std::string &bytes, BeforeDirectoryChange beforeChange) {
        if (remote) return;
        size_t consumed = 0;
        for (unsigned char c : bytes) {
            ++consumed;
            if (stream == Text) {
                if (c == 27)
                    stream = Escape;
                continue;
            }
            if (stream == Escape) {
                if (c == ']') {
                    osc.clear();
                    truncated = false;
                    stream = Osc;
                } else
                    stream = c == 27 ? Escape : Text;
                continue;
            }
            if (c == 7 || (stream == OscEscape && c == '\\')) {
                if (!truncated) {
                    auto prefix = osc.rfind("9;9;", 0) == 0                            ? 4u
                                  : osc.rfind("0;", 0) == 0 || osc.rfind("2;", 0) == 0 ? 2u
                                                                                       : 0u;
                    if (prefix && osc.size() > prefix) {
                        auto name = wide(osc.data() + prefix, int(osc.size() - prefix));
                        // ConPTY forwards console-title changes even when it consumes OSC 9;9.
                        bool shellLocation = prefix == 2 && name.rfind(L"xst-cwd:", 0) == 0;
                        if (prefix == 2 && name.starts_with(L"xst-done-cwd:")) {
                            longPowerShellCommand = true;
                            name.erase(0, 13);
                            shellLocation = true;
                        } else if (shellLocation) name.erase(0, 8);
                        if (prefix == 4 || shellLocation) {
                            if (name.size() > 2 && name.front() == L'"' && name.back() == L'"')
                                name = name.substr(1, name.size() - 2);
                            if (name != directory && std::filesystem::path(name).is_absolute()) {
                                beforeChange(consumed);
                                directory = name;
                            }
                            auto leaf = std::filesystem::path(name).filename().wstring();
                            if (!leaf.empty())
                                name = leaf;
                        }
                        title = name.substr(0, 120);
                    }
                }
                stream = Text;
                continue;
            }
            if (c == 27) {
                stream = OscEscape;
                continue;
            }
            stream = Osc;
            if (c >= 32 && !truncated) {
                if (osc.size() == 4096)
                    truncated = true;
                else
                    osc += char(c);
            }
        }
    }
    ComPtr<TextStore> store;
    ComPtr<ITfDocumentMgr> document;
    ~Pane() {
        if (document)
            document->Pop(TF_POPF_ALL);
        xst_free(grid);
    }
    void drainText() {
        if (!store)
            return;
        auto bytes = utf8(store->take());
        if (!bytes.empty()) {
            sshResize.cancel();
            xst_scroll(grid, -1000000);
            anchor = head = 0;
            session.send(bytes.data(), bytes.size());
        }
    }
};
struct Node {
    RECT bounds{};
    std::wstring caption;
    int contentTop = 0;
    std::unique_ptr<Pane> pane;
    std::vector<std::unique_ptr<Pane>> underneath;
    std::unique_ptr<Node> a, b;
    bool side = true;
    double ratio = .5;
};
struct Page {
    static inline uint64_t nextId = 0;
    uint64_t id = ++nextId;
    std::unique_ptr<Node> root;
    Pane *active = nullptr;
    bool completed = false;
    std::wstring name;
};
template <class F> static void visit(Node *n, F f) {
    if (n->pane)
        f(n);
    else {
        visit(n->a.get(), f);
        visit(n->b.get(), f);
    }
}
namespace saved_layout {
using namespace winrt::Windows::Data::Json;
namespace fs = std::filesystem;

static fs::path path() { return settingsPath().parent_path() / L"layout.json"; }

static JsonObject describePane(const Pane &pane) {
    JsonObject result;
    result.SetNamedValue(L"shell", JsonValue::CreateStringValue(pane.shell));
    result.SetNamedValue(L"directory", JsonValue::CreateStringValue(pane.directory));
    if (pane.remote) {
        const auto &host = *pane.remote;
        if (pane.detachedHost || host.id.empty()) result.SetNamedValue(L"profile", hostJson(host));
        else result.SetNamedValue(L"remoteHost", JsonValue::CreateStringValue(host.id));
        if (pane.interactiveSftp) result.SetNamedValue(L"sftp", JsonValue::CreateBooleanValue(true));
    }
    return result;
}

static JsonObject describeNode(const Node &node, const Pane *active, int &index, int &selected) {
    if (!node.pane) {
        JsonObject split;
        split.SetNamedValue(L"vertical", JsonValue::CreateBooleanValue(node.side));
        split.SetNamedValue(L"ratio", JsonValue::CreateNumberValue(node.ratio));
        split.SetNamedValue(L"first", describeNode(*node.a, active, index, selected));
        split.SetNamedValue(L"second", describeNode(*node.b, active, index, selected));
        return split;
    }
    if (node.pane.get() == active) selected = index;
    ++index;
    auto leaf = describePane(*node.pane);
    if (!node.caption.empty()) leaf.SetNamedValue(L"title", JsonValue::CreateStringValue(node.caption));
    if (!node.underneath.empty()) {
        JsonArray layers;
        for (auto &pane : node.underneath) layers.Append(describePane(*pane));
        leaf.SetNamedValue(L"underneath", layers);
    }
    return leaf;
}

static bool save(const Page &tab, bool replace = true) try {
    JsonObject document;
    int index = 0, selected = -1;
    document.SetNamedValue(L"version", JsonValue::CreateNumberValue(1));
    document.SetNamedValue(L"platform", JsonValue::CreateStringValue(L"windows"));
    document.SetNamedValue(L"name", JsonValue::CreateStringValue(tab.name));
    document.SetNamedValue(L"root", describeNode(*tab.root, tab.active, index, selected));
    if (selected < 0) return false;
    document.SetNamedValue(L"active", JsonValue::CreateNumberValue(selected));
    return json_file::write(path(), document, replace);
} catch (const winrt::hresult_error &) {
    return false;
}

static std::wstring field(const JsonObject &obj, const wchar_t *name) {
    std::wstring value(obj.GetNamedString(name));
    if (value.find_first_of(L"\r\n\0", 0, 3) != value.npos) throw winrt::hresult_invalid_argument();
    return value;
}

// Resolve every leaf before launching any child processes. A missing host must
// never turn a remote pane into a local command or refer to a different host.
struct Reader {
    bool native = false;
    size_t nodes = 0;
    std::vector<Pane *> leaves;
    std::optional<std::vector<RemoteHost>> hosts;
    std::wstring error;

    std::unique_ptr<Pane> pane(const JsonObject &obj) {
        auto shell = field(obj, L"shell"), directory = field(obj, L"directory");
        if (shell.empty() || obj.HasKey(L"first") || obj.HasKey(L"second") ||
            obj.HasKey(L"vertical") || obj.HasKey(L"ratio")) return {};
        auto p = std::make_unique<Pane>();
        if (obj.HasKey(L"remoteHost")) {
            if (obj.HasKey(L"profile")) return {};
            auto id = field(obj, L"remoteHost");
            if (!hosts) hosts = remoteHosts(error);
            if (!error.empty()) return {};
            auto it = std::find_if(hosts->begin(), hosts->end(),
                [&](const RemoteHost &h) { return !_wcsicmp(h.id.c_str(), id.c_str()); });
            if (it == hosts->end()) {
                error = L"布局引用的远程主机不存在，请检查 ssh-hosts.json。";
                return {};
            }
            p->remote = *it;
        } else if (obj.HasKey(L"profile")) {
            p->remote = hostFromJson(obj.GetNamedObject(L"profile"));
            if (!p->remote) return {};
            p->detachedHost = true;
        }
        p->interactiveSftp = obj.HasKey(L"sftp") && obj.GetNamedBoolean(L"sftp");
        if (p->remote) {
            p->shell = p->interactiveSftp ? L"sftp" : L"ssh";
        } else {
            if (p->interactiveSftp) return {};
            p->shell = native ? shell : config.at(L"shell");
        }
        if (native) p->directory = std::move(directory);
        return p;
    }

    std::unique_ptr<Node> node(const JsonObject &obj, unsigned depth) {
        if (depth > 64 || ++nodes > 511) return {};
        auto result = std::make_unique<Node>();
        if (obj.HasKey(L"shell")) {
            if (obj.HasKey(L"title")) result->caption = field(obj, L"title");
            if (result->caption.size() > 128) return {};
            if (obj.HasKey(L"underneath")) {
                auto layers = obj.GetNamedArray(L"underneath");
                if (layers.Size() > 511 - nodes) return {};
                nodes += layers.Size();
                for (auto item : layers) {
                    auto layer = item.GetObject();
                    if (layer.HasKey(L"underneath")) return {};
                    auto covered = pane(layer);
                    if (!covered) return {};
                    result->underneath.push_back(std::move(covered));
                }
            }
            result->pane = pane(obj);
            if (!result->pane) return {};
            leaves.push_back(result->pane.get());
        } else {
            for (auto key : {L"remoteHost", L"profile", L"underneath", L"sftp", L"directory", L"title"})
                if (obj.HasKey(key)) return {};
            result->side = obj.GetNamedBoolean(L"vertical");
            result->ratio = obj.GetNamedNumber(L"ratio");
            if (!(result->ratio >= 0 && result->ratio <= 1)) return {};
            result->a = node(obj.GetNamedObject(L"first"), depth + 1);
            if (!result->a) return {};
            result->b = node(obj.GetNamedObject(L"second"), depth + 1);
            if (!result->b) return {};
        }
        return result;
    }
};

static bool load(Page &tab, std::wstring &error) try {
    auto file = path();
    std::error_code ec;
    if (fs::file_size(file, ec) > 4 * 1024 * 1024 || ec) return false;
    bool missing;
    auto document = json_file::read(file, missing);
    if (!document || document.GetNamedNumber(L"version") != 1) return false;
    auto platform = field(document, L"platform");
    if (platform != L"windows" && platform != L"macos") return false;
    auto active = document.GetNamedNumber(L"active");
    if (!(active >= 0 && active < 256 && std::floor(active) == active)) return false;
    tab.name = field(document, L"name");
    Reader reader;
    reader.native = platform == L"windows";
    tab.root = reader.node(document.GetNamedObject(L"root"), 0);
    if (!tab.root || active >= reader.leaves.size()) {
        error = reader.error;
        return false;
    }
    tab.active = reader.leaves[static_cast<size_t>(active)];
    return true;
} catch (const winrt::hresult_error &) {
    return false;
}

static std::unique_ptr<Pane> readLegacyPane(std::istream &in, const std::string &kind, bool &active) {
    auto pane = std::make_unique<Pane>();
    if (kind == "remote" || kind == "remote-password" || kind == "remote-profile" || kind == "remote-proxy-auth") {
        bool sftp;
        unsigned port;
        std::string name, host, user, key;
        if (!(in >> active >> sftp >> port >> std::quoted(name) >> std::quoted(host) >> std::quoted(user)
                >> std::quoted(key)) || port > 65535) return {};
        RemoteHost h{wide(name.data(), int(name.size())), wide(host.data(), int(host.size())),
                     wide(user.data(), int(user.size())), wide(key.data(), int(key.size())), uint16_t(port)};
        if (kind != "remote") {
            std::string ref; if (!(in >> std::quoted(ref))) return {};
            h.passwordRef=wide(ref.data(),int(ref.size()));
        }
        if (kind == "remote-profile" || kind == "remote-proxy-auth") {
            std::string group, proxy;
            if (!(in >> std::quoted(group) >> std::quoted(proxy))) return {};
            h.group=wide(group.data(),int(group.size()));
            h.proxy=wide(proxy.data(),int(proxy.size()));
        }
        if (kind == "remote-proxy-auth") {
            std::string userName, reference;
            if (!(in >> std::quoted(userName) >> std::quoted(reference)) || reference.empty()) return {};
            h.proxyUser=wide(userName.data(),int(userName.size()));
            h.proxyPasswordRef=wide(reference.data(),int(reference.size()));
        }
        if (!validRemoteHost(h)) return {};
        pane->remote = std::move(h);
        pane->interactiveSftp = sftp;
        pane->shell = sftp ? L"sftp" : L"ssh";
    } else if (kind == "pane") {
        std::string shell, cwd;
        if (!(in >> active >> std::quoted(shell) >> std::quoted(cwd)) || shell.empty()) return {};
        pane->shell = wide(shell.data(), int(shell.size()));
        pane->directory = wide(cwd.data(), int(cwd.size()));
    } else return {};
    return pane;
}
static std::unique_ptr<Node> readLegacyNode(std::istream &in, Page &tab, int depth, size_t &count) {
    std::string kind;
    if (depth > 64 || ++count > 511 || !(in >> kind)) return {};
    std::string caption;
    if (kind=="title") {
        if (!(in >> std::quoted(caption) >> kind) || caption.size()>512 ||
            caption.find_first_of("\r\n")!=std::string::npos || kind=="right" || kind=="down") return {};
    }
    if (kind == "pane" || kind == "remote" || kind == "remote-password" || kind == "remote-profile" || kind == "remote-proxy-auth" || kind == "layers") {
        auto node = std::make_unique<Node>();
        node->caption=wide(caption.data(),int(caption.size()));
        if (node->caption.size()>128) return {};
        bool active = false;
        if (kind == "layers") {
            size_t covered;
            if (!(in >> covered) || covered > 511 - count) return {};
            count += covered;
            for (size_t i = 0; i < covered; ++i) {
                if (!(in >> kind)) return {};
                auto under = readLegacyPane(in, kind, active);
                if (!under || active) return {};
                node->underneath.push_back(std::move(under));
            }
            if (!(in >> kind)) return {};
        }
        node->pane = readLegacyPane(in, kind, active);
        if (!node->pane) return {};
        if (active || !tab.active) tab.active = node->pane.get();
        return node;
    }
    auto node = std::make_unique<Node>();
    node->side = kind == "right";
    if ((!node->side && kind != "down") || !(in >> node->ratio) ||
        !(node->ratio >= 0 && node->ratio <= 1)) return {};
    node->a = readLegacyNode(in, tab, depth + 1, count);
    if (!node->a) return {};
    node->b = readLegacyNode(in, tab, depth + 1, count);
    if (!node->b) return {};
    return node;
}

// Import only from this configuration directory. Keep the source for rollback
// and never overwrite a newer file, even if another instance won the race.
static bool migrate() {
    const auto file = path();
    const auto old = file.parent_path() / L"layout.txt";
    std::error_code ec;
    if (fs::exists(file, ec)) return true;
    if (ec || !fs::exists(old, ec)) return !ec;
    if (fs::file_size(old, ec) > 4 * 1024 * 1024 || ec) return false;
    std::ifstream in(old, std::ios::binary);
    std::string version, name;
    Page tab;
    size_t count = 0;
    if (!(in >> version >> std::quoted(name)) || version != "xst-layout-1") return false;
    tab.root = readLegacyNode(in, tab, 0, count);
    if (!tab.root || !(in >> std::ws).eof()) return false;
    tab.name = wide(name.data(), int(name.size()));
    return save(tab, false) || fs::is_regular_file(file, ec);
}
} // namespace saved_layout

static std::unique_ptr<Node> *find(std::unique_ptr<Node> &node, Pane *p) {
    if (node->pane)
        return node->pane.get() == p ? &node : nullptr;
    auto hit = find(node->a, p);
    return hit ? hit : find(node->b, p);
}
static bool inside(RECT r, int x, int y) { return x >= r.left && x < r.right && y >= r.top && y < r.bottom; }
static Node *at(Node *node, int x, int y) {
    if (!inside(node->bounds, x, y))
        return nullptr;
    if (!node->pane) {
        if (auto n = at(node->a.get(), x, y))
            return n;
        if (auto n = at(node->b.get(), x, y))
            return n;
    }
    return node;
}
static bool paneMotionEnabled() {
    BOOL animate = FALSE;
    HIGHCONTRASTW hc{sizeof hc};
    SystemParametersInfoW(SPI_GETCLIENTAREAANIMATION,0,&animate,0);
    SystemParametersInfoW(SPI_GETHIGHCONTRAST,sizeof hc,&hc,0);
    return animate && !(hc.dwFlags & HCF_HIGHCONTRASTON);
}
static float paneProgress(ULONGLONG now, ULONGLONG started, int duration) {
    if (!started || now-started>=static_cast<ULONGLONG>(duration)) return 1.f;
    float t=1.f-float(now-started)/duration;
    return 1.f-t*t*t;
}
// Reuse the window's frame timer. The visual never resizes a PTY or changes hit regions.
struct PanePreview {
    uint64_t target = 0;
    RECT from{}, to{};
    float startOpacity = 0;
    ULONGLONG started = 0;

    RECT frame(ULONGLONG now, float &opacity) const {
        double remaining = 1.-paneProgress(now,started,PanePreviewMs);
        auto mix = [remaining](LONG a,LONG b) { return std::lround(b+(a-b)*remaining); };
        opacity = float(.18 + (startOpacity-.18)*remaining);
        return {mix(from.left,to.left), mix(from.top,to.top),
                mix(from.right,to.right), mix(from.bottom,to.bottom)};
    }
    void show(HWND window, uint64_t id, RECT rect) {
        if (target == id && EqualRect(&to,&rect)) return;
        auto now = GetTickCount64();
        InvalidateRect(window,&to,FALSE);
        if (id == target) from = frame(now,startOpacity);
        else { from = rect; startOpacity = .07f; }
        target = id;
        to = rect;
        started = paneMotionEnabled() ? now : 0;
        InvalidateRect(window,&to,FALSE);
    }
};
struct PaneLift {
    bool active = false;
    RECT source{};
    POINT grab{}, pointer{};
    ULONGLONG started = 0;
    ComPtr<ID2D1Bitmap> image;
    ComPtr<ID2D1Layer> layer;
    ComPtr<ID2D1RoundedRectangleGeometry> mask;
    bool captured = false;

    void draw(ID2D1RenderTarget *rt, ID2D1SolidColorBrush *ink, RECT area, int pad, unsigned bg) {
        auto w=source.right-source.left, h=source.bottom-source.top;
        float radius=std::min<float>(pad*1.2f,std::min(w,h)*.5f);
        if (!captured) {
            captured=true;
            auto crop=D2D1::RectU(source.left,source.top,source.right,source.bottom);
            auto shape=D2D1::RoundedRect(D2D1::RectF(0,0,float(w),float(h)),radius,radius);
            if (FAILED(rt->CreateBitmap(D2D1::SizeU(w,h),D2D1::BitmapProperties(rt->GetPixelFormat()),&image)) ||
                FAILED(image->CopyFromRenderTarget(nullptr,rt,&crop)) ||
                FAILED(rt->CreateLayer(nullptr,&layer)) || FAILED(d2d->CreateRoundedRectangleGeometry(shape,&mask))) {
                image.Reset();
                started=0;
            }
        }
        if (!image) return;
        float t=paneProgress(GetTickCount64(),started,PaneLiftMs);
        if (t==1.f) started=0;
        float scale=1.f-(1.f-float(XST_PANE_LIFT_SCALE))*t;
        float x=pointer.x-(grab.x-source.left)*scale;
        float y=pointer.y-(grab.y-source.top)*scale-pad*.75f*t;
        // Keep the whole snapshot visible even for a full-height source.
        float inset=std::min<float>(pad*.55f*t,std::min(w,h)*(1.f-scale)*.5f);
        x=std::clamp(x,area.left+inset,std::max(area.left+inset,area.right-w*scale-inset));
        y=std::clamp(y,area.top+inset,std::max(area.top+inset,area.bottom-h*scale-inset));
        ink->SetColor(D2D1::ColorF(bg,.97f));
        rt->FillRectangle(D2D1::RectF(source.left,source.top,source.right,source.bottom),ink);
        rt->PushAxisAlignedClip(D2D1::RectF(area.left,area.top,area.right,area.bottom),D2D1_ANTIALIAS_MODE_ALIASED);
        rt->SetTransform(D2D1::Matrix3x2F::Scale(scale,scale)*D2D1::Matrix3x2F::Translation(x,y));
        ink->SetColor(D2D1::ColorF(0u,.020f*t));
        for (int i=1;i<=10;++i) {
            float d=i*pad*.12f, shift=pad*.38f;
            rt->FillRoundedRectangle(D2D1::RoundedRect(D2D1::RectF(-d,shift-d,w+d,h+shift+d),radius+d,radius+d),ink);
        }
        rt->PushLayer(D2D1::LayerParameters(D2D1::InfiniteRect(),mask.Get()),layer.Get());
        rt->DrawBitmap(image.Get());
        rt->PopLayer();
        rt->SetTransform(D2D1::Matrix3x2F::Identity());
        rt->PopAxisAlignedClip();
    }
};
struct Workspace {
    HWND hwnd{};
    std::unique_ptr<WindowBar> toolbar;
    std::vector<Page> pages;
    size_t index = 0;
    TerminalGlass glass;
    ComPtr<ID2D1RenderTarget> canvas;
    ComPtr<ID2D1SolidColorBrush> brush;
    ComPtr<ID2D1Bitmap> wallpaper;
    ComPtr<ID2D1Layer> wallpaperLayer;
    int opacity = 100;
    void releaseCanvas() {
        for (auto &tab : pages)
            visit(tab.root.get(), [](Node *n) { n->pane->raster = {}; });
        wallpaper.Reset();
        wallpaperLayer.Reset();
        brush.Reset();
        findLayer.Reset();
        canvas.Reset();
    }
    void releaseSurface() {
        releaseCanvas();
        glass.reset();
    }
    void setOpacity(int percent) {
        percent=std::clamp(percent,0,100);
        if (!glassEnabled()) percent=100;
        if ((opacity==100)!=(percent==100) && !clearWindowSurface(hwnd,percent<100))
            percent=100;
        auto translucent=[](int value) { return value>0 && value<100; };
        if (translucent(opacity)!=translucent(percent)) releaseSurface();
        opacity=percent;
        InvalidateRect(hwnd,nullptr,FALSE);
    }
    float imageStrength = .10f;
    unsigned background=0x181818, foreground=0xffffff;
    bool promptFontFollows = true;
    unsigned cursorColor = 0x339cff;
    bool cursorLit = true;
    ComPtr<IDWriteTextFormat> regular, bold, symbols, promptRegular, promptBold;
    int cw = 10, ch = 20, bar = 32, pad = 6;
    float em = 18;
    bool dark = true, selecting = false, selectionMoved = false;
    POINT dragPoint{};
    ULONGLONG nextSelectionScroll = 0;
    uint64_t scrollDragPane = 0;
    int thumbGrabOffset = 0;
    Node *divider = nullptr;
    bool sizingWindow = false;
    bool resizeRegion = false;
    int dividerGrabOffset = 0;
    uint64_t pressedPane = 0;
    PanePreview panePreview;
    PaneLift lift;
    RECT findBounds{};
    ComPtr<ID2D1GeometryGroup> findMask;
    ComPtr<ID2D1Layer> findLayer;
    unsigned accent = 0x339cff;
    wchar_t surrogate = 0;
    uint32_t ansi[16]{};

    std::map<int,std::unique_ptr<ToolPanel>> tools;
    int docked = ResourceMonitor;
    ULONGLONG sampleAfter = 0;
    int leftInset = 0, rightInset = 0;
    bool separateTools() const {
        if (tools.size()!=2) return false;
        auto &a=*tools.at(ResourceMonitor);
        auto &b=*tools.at(OtpCodes);
        return a.detached() || b.detached() || a.left!=b.left;
    }
    void arrangeTools(int preferred = -1) {
        if (tools.contains(preferred) && !tools[preferred]->detached()) docked=preferred;
        if (!tools.contains(docked) || tools[docked]->detached()) {
            for (auto &[id,panel]:tools) if (!panel->detached()) docked=id;
        }
        sampleAfter=0;
        SetFocus(hwnd);
        if (!pages.empty()) layout();
    }
    void toggleTool(int id) {
        if (tools.contains(id)) tools.erase(id);
        else {
            try {
                auto tool=makeToolPanel(hwnd,id);
                tool->left=id==OtpCodes;
                tools.emplace(id,std::move(tool));
            }
            catch (...) { showAppError(hwnd,L"xst",L"无法打开工具面板。"); return; }
        }
        if (toolbar) toolbar->setToolChecked(id,tools.contains(id));
        arrangeTools(id);
    }
    void updateTools() {
        if (tools.empty() || pages.empty()) return;
        for (auto &[_,panel]:tools) panel->track();
        auto now=GetTickCount64();
        if (now<sampleAfter) return;
        sampleAfter=now+500;
        std::map<uint64_t,RemoteHost> hosts;
        if (tools.contains(ResourceMonitor)) {
            for (auto &tab:pages) visit(tab.root.get(),[&](Node *node) {
                if (node->pane->remote) hosts.emplace(node->pane->id,*node->pane->remote);
            });
        }
        for (auto &[_,panel]:tools) panel->sample(page().active->id,hosts);
    }
    std::unique_ptr<OutputSearchBar> findBar;
    std::unique_ptr<PaneTitleEditor> paneEditor;
    uint64_t editingPane = 0;
    UINT_PTR editorToken = 0;
    ComPtr<IDWriteTextFormat> captionFont;
    std::wstring searchText;
    bool searchPending = false;
    bool outputPending = false;
    ULONGLONG searchUpdated = 0;
    Page &page() { return pages[index]; }
    bool startPane(Pane &pane) {
        auto &shell = pane.shell;
        auto &directory = pane.directory;
        std::error_code ec;
        if (directory.empty() || !std::filesystem::is_directory(directory, ec)) {
            PWSTR profile = nullptr;
            if (SUCCEEDED(SHGetKnownFolderPath(FOLDERID_Profile, 0, nullptr, &profile)))
                directory = profile;
            else if (auto fallback = _wgetenv(L"USERPROFILE"))
                directory = fallback;
            CoTaskMemFree(profile);
            if (directory.empty() || !std::filesystem::is_directory(directory, ec))
                directory = std::filesystem::current_path(ec).wstring();
        }
        std::wstring program, command = shell;
        if (pane.remote) {
            if (!validRemoteHost(*pane.remote)) return false;
            program = sshProgram(pane.interactiveSftp);
            if (program.empty() || GetFileAttributesW(program.c_str()) == INVALID_FILE_ATTRIBUTES) {
                showAppError(hwnd,L"远程主机",L"请在 Windows 设置的可选功能中安装 OpenSSH 客户端。");
                return false;
            }
            command = sshCommand(*pane.remote, pane.interactiveSftp);
            if (command.empty()) return false;
        }
        if (!_wcsicmp(command.c_str(), L"powershell.exe -NoLogo") ||
            !_wcsicmp(command.c_str(), L"powershell.exe -NoLogo -NoProfile")) {
            auto resource = FindResourceW(instance, L"XST_POWERSHELL_INIT", RT_RCDATA);
            if (resource) {
                auto bytes = static_cast<const char *>(LockResource(LoadResource(instance,resource)));
                if (bytes) command += L" -NoExit -Command \"" + wide(bytes,SizeofResource(instance,resource)) + L"\"";
            }
        }
        std::vector<wchar_t> env;
        auto error = session_environment::forPane(pane.remote, config, env);
        if (!error.empty()) {
            showAppError(hwnd, L"启动终端", error.c_str());
            return false;
        }
        HRESULT hr = pane.session.start(command, {SHORT(pane.cols), SHORT(pane.rows)}, directory.empty() ? nullptr : directory.c_str(),
                                        program.empty() ? nullptr : program.c_str(), env.empty()?nullptr:env.data(), hwnd);
        if (!env.empty()) SecureZeroMemory(env.data(), env.size() * sizeof(wchar_t));
        if (FAILED(hr)) {
            wchar_t msg[128];
            swprintf_s(msg, L"Shell 启动失败 (0x%08lx)", hr);
            showAppError(hwnd,L"xst",msg);
            return false;
        }
        pane.title = pane.remote ? (pane.interactiveSftp ? L"SFTP · " : L"SSH · ") + pane.remote->name :
            std::filesystem::path(shell.substr(0, shell.find(L' '))).stem().wstring();
        if (textManager && SUCCEEDED(textManager->CreateDocumentMgr(&pane.document))) {
            pane.store.Attach(new TextStore(hwnd));
            ComPtr<ITfContext> context;
            TfEditCookie cookie;
            if (FAILED(pane.document->CreateContext(textClient, 0, static_cast<ITextStoreACP *>(pane.store.Get()),
                                                   &context, &cookie)) ||
                FAILED(pane.document->Push(context.Get()))) {
                pane.document.Reset();
                pane.store.Reset();
            }
        }
        return true;
    }
    int barHeight(bool single) const { return dip(hwnd, single ? 36 : 78); }
    RECT newTabBounds() const {
        RECT r{};
        GetClientRect(hwnd, &r);
        r.left += leftInset;
        r.right -= rightInset;
        r.top = barHeight(pages.empty());
        return r;
    }
    std::unique_ptr<Node> makePane(const RemoteHost *host = nullptr, bool sftp = false,
                                   const wchar_t *initialDirectory = L"", const Node *replace = nullptr) {
        auto node = std::make_unique<Node>();
        node->pane = std::make_unique<Pane>();
        node->pane->shell = host ? (sftp ? L"sftp" : L"ssh") : config[L"shell"];
        if (host) node->pane->remote = *host;
        node->pane->interactiveSftp = sftp;
        node->pane->directory = pages.empty() ? initialDirectory : page().active->directory;
        // Negotiate the real PTY size on login, before the first prompt arrives.
        if (host) {
            if (replace) node->caption = replace->caption;
            layoutNode(node.get(), replace ? replace->bounds : newTabBounds(), true);
        }
        if (!startPane(*node->pane)) return {};
        return node;
    }
    void layoutFind() {
        findBounds = {};
        if (!findBar) return;
        RECT r;GetClientRect(hwnd,&r);
        auto bounds=D2D1::RectF(0,0,float(r.right),float(r.bottom));
        r.left+=leftInset; r.right-=rightInset;
        int margin=dip(hwnd,5);
        int width=std::min<int>(dip(hwnd,340),std::max(1L,r.right-r.left-2*margin));
        int top=bar+margin;
        if (!pages.empty()) visit(page().root.get(),[&](Node *n) {
            if (n->bounds.top==bar && n->bounds.right>r.right-width-margin && (!page().root->pane || !n->caption.empty()))
                top=std::max(top,n->contentTop+dip(hwnd,2));
        });
        int height=dip(hwnd,OutputSearchBar::barHeight);
        findBounds={r.right-width-margin,top,r.right-margin,top+height};
        findBar->place(findBounds.left,top,width,height);
        // Keep the live backdrop and wallpaper under the search capsule while
        // excluding terminal glyphs, selections and cursor from its interior.
        findMask.Reset();
        auto box=D2D1::RectF(float(findBounds.left),float(top),float(findBounds.right),float(top+height));
        glassCutout(d2d.Get(),bounds,D2D1::RoundedRect(box,height*.5f,height*.5f),&findMask);
    }
    void updateFind(int step = 0) {
        if (!findBar || pages.empty()) return;
        Pane &p = *page().active;
        p.searching = true;
        auto text = utf8(searchText);
        uint32_t current = 0;
        auto total = xst_search(p.grid, reinterpret_cast<const uint8_t *>(text.data()), text.size(), step, &current);
        auto label = std::to_wstring(current) + L"/" + std::to_wstring(total);
        findBar->setCount(label,total!=0);
        searchUpdated = GetTickCount64();
        searchPending = false;
        InvalidateRect(hwnd, nullptr, FALSE);
    }
    void bindFind() {
        if (!findBar || pages.empty()) return;
        for (auto &tab : pages) visit(tab.root.get(), [&](Node *node) {
            Pane &p = *node->pane;
            if (p.searching && &p != page().active) {
                uint32_t current;
                xst_search(p.grid, nullptr, 0, 0, &current);
                p.searching = false;
            }
        });
        if (!page().active->searching) updateFind();
    }
    void showFind() {
        if (!findBar) {
            findBar=makeOutputSearchBar(hwnd,searchText,[this](std::wstring value) {
                searchText=std::move(value);updateFind();
            });
            findBar->theme(config);layoutFind();updateFind();
        }
        findBar->focus();
    }
    void closeFind() {
        if (!findBar) return;
        if (!pages.empty()) {
            uint32_t current;
            xst_search(page().active->grid, nullptr, 0, 0, &current);
            page().active->searching = false;
        }
        findBar.reset();
        findLayer.Reset();findMask.Reset();
        searchPending = false;
        SetFocus(hwnd);
        InvalidateRect(hwnd, nullptr, FALSE);
    }
    void savedLayout(bool restore) {
        if (!restore) {
            if (!saved_layout::save(page())) showAppError(hwnd,L"xst",L"无法保存布局。");
            return;
        }
        Page tab;
        std::wstring error;
        if (!saved_layout::load(tab, error)) {
            showAppError(hwnd,L"xst",error.empty()?L"无法读取已存布局，请检查 layout.json。":error.c_str());
            return;
        }
        layoutNode(tab.root.get(), newTabBounds(), true);
        bool started = true;
        visit(tab.root.get(), [&](Node *node) {
            for (auto &under : node->underneath)
                if (started) started = startPane(*under);
            if (started) started = startPane(*node->pane);
        });
        if (!started) return;
        insertTabAfterCurrent(std::move(tab));
    }
    void focusInput() {
        bindFind();
        if (!textManager || pages.empty())
            return;
        ComPtr<ITfDocumentMgr> old;
        textManager->AssociateFocus(hwnd, page().active->document.Get(), &old);
        if (GetFocus() == hwnd)
            textManager->SetFocus(page().active->document.Get());
    }
    bool resizingGrid() const {
        return sizingWindow || divider ||
            std::any_of(tools.begin(), tools.end(), [](const auto &tool) { return tool.second->resizingDock(); });
    }
    void layoutNode(Node *n, RECT r, bool initial = false) {
        n->bounds = r;
        if (n->pane) {
            Pane &p = *n->pane;
            n->contentTop=r.top+(n->caption.empty() ? pad : dip(hwnd,28));
            // Clip the old grid to the moving viewport. Commit the grid and PTY together on release.
            if (!initial && resizingGrid()) return;
            int cols = std::clamp<int>((r.right - r.left - 2 * pad) / cw, 1, 1000);
            int rows = std::clamp<int>((r.bottom - n->contentTop - pad) / ch, 1, 500);
            auto fit = [&](Pane &pane) {
                if (cols == pane.cols && rows == pane.rows) return;
                // Interpret queued output using the grid dimensions it was written for.
                if (!initial) {
                    pollPane(pane, true);
                    if (pane.remote && !pane.interactiveSftp) pane.sshResize.begin(pane.grid, pane.cols, cols);
                }
                pane.cols = cols;
                pane.rows = rows;
                pane.anchor = pane.head = 0;
                xst_resize(pane.grid, cols, rows);
                if (!initial) pane.session.resize({SHORT(cols), SHORT(rows)});
            };
            fit(p);
            for (auto &under : n->underneath) fit(*under);
            return;
        }
        RECT a = r, b = r;
        const LONG gutter = dip(hwnd, 10);
        if (n->side) {
            a.right = r.left + LONG((r.right - r.left) * n->ratio);
            b.left = std::min(r.right, a.right + gutter);
        } else {
            a.bottom = r.top + LONG((r.bottom - r.top) * n->ratio);
            b.top = std::min(r.bottom, a.bottom + gutter);
        }
        layoutNode(n->a.get(), a, initial);
        layoutNode(n->b.get(), b, initial);
    }
    void layout() {
        RECT r;
        GetClientRect(hwnd, &r);
        bar = barHeight(pages.size() == 1 && page().name.empty());
        if (toolbar)
            toolbar->resize(r.right, bar);
        if (canvas && r.right>0 && r.bottom>0) {
            auto size=canvas->GetPixelSize();
            if (glass.chain) {
                if (!glass.resize(r.right,r.bottom,sizingWindow)) releaseSurface();
            } else if (size.width!=r.right || size.height!=r.bottom) {
                ComPtr<ID2D1HwndRenderTarget> direct;
                if (FAILED(canvas.As(&direct)) || FAILED(direct->Resize(D2D1::SizeU(r.right,r.bottom))))
                    releaseCanvas();
            }
        }
        r.top = std::min<LONG>(bar, r.bottom);
        leftInset=rightInset=0;
        const bool separate=separateTools();
        const bool opposite=separate && !tools.at(ResourceMonitor)->detached() && !tools.at(OtpCodes)->detached();
        const bool twoDocks = opposite && r.right >= dip(hwnd,660);
        if (opposite && r.right>0 && !twoDocks)
            tools.at(docked==ResourceMonitor ? OtpCodes : ResourceMonitor)->detach();
        const int limit=(r.right-dip(hwnd,164))/(twoDocks ? 2 : 1);
        for (auto &[id,panel]:tools) {
            bool show=separate || panel->detached() || id==docked;
            int inset=panel->place(r.right,r.top,r.bottom-r.top,dark,show,tools.size()==2 && !separate,limit);
            if (panel->left) leftInset+=inset;else rightInset+=inset;
        }
        if (r.right-leftInset-rightInset<dip(hwnd,140)) leftInset=rightInset=0;
        r.left+=leftInset;
        r.right-=rightInset;
        if (!pages.empty())
            layoutNode(page().root.get(), r);
        if (paneEditor) {
            if (pages.empty() || editingPane!=page().active->id) finishPaneTitle(true,false);
            else paneEditor->place(editorBounds(find(page().root,page().active)->get()));
        }
        layoutFind();
        if (findBar && !resizingGrid()) updateFind();
        InvalidateRect(hwnd, nullptr, FALSE);
    }
    void tabText(size_t i) {
        if (!toolbar || pages.empty())
            return;
        std::vector<std::wstring> titles;
        for (auto &p : pages)
            titles.push_back((p.completed ? L"● " : L"") + (p.name.empty() ? p.active->title : p.name));
        toolbar->update(titles, index, dark, pages.size() == 1 && page().name.empty(),
                        page().active->remote.has_value() && !page().active->interactiveSftp);
    }
    void activate(size_t i) {
        if (i >= pages.size())
            return;
        cancelPaneMove();
        if (i != index && index < pages.size())
            visit(page().root.get(), [](Node *n) { n->pane->raster = {}; });
        index = i;
        page().completed = false;
        divider = nullptr;
        selecting = false;
        surrogate = 0;
        tabText(i);
        SetFocus(hwnd);
        focusInput();
        layout();
    }
    void insertTabAfterCurrent(Page tab) {
        size_t position = pages.empty() ? 0 : index + 1;
        pages.insert(pages.begin() + position, std::move(tab));
        activate(position);
    }
    bool addTab(const RemoteHost *host = nullptr, bool sftp = false, const wchar_t *initialDirectory = L"") {
        auto n = makePane(host, sftp, initialDirectory);
        if (!n) return false;
        Page p;
        p.active = n->pane.get();
        p.root = std::move(n);
        insertTabAfterCurrent(std::move(p));
        return true;
    }
    void connectHere(const RemoteHost &host) {
        auto &leaf = *find(page().root, page().active);
        auto pane = makePane(&host, false, L"", leaf.get());
        if (!pane) return;
        leaf->pane->raster = {};
        leaf->underneath.push_back(std::move(leaf->pane));
        leaf->pane = std::move(pane->pane);
        page().active = leaf->pane.get();
        activate(index);
    }
    bool focusPane(uint64_t id) {
        for (size_t i = 0; i < pages.size(); ++i) {
            Pane *target = nullptr;
            visit(pages[i].root.get(), [&](Node *n) {
                if (n->pane->id == id) target = n->pane.get();
            });
            if (target) {
                pages[i].active = target;
                activate(i);
                return true;
            }
        }
        return false;
    }
    void insertBeside(Pane *target, std::unique_ptr<Node> child, bool side, bool before) {
        auto leaf = find(page().root, target);
        auto tree = std::make_unique<Node>();
        tree->side = side;
        tree->a = std::move(*leaf);
        tree->b = std::move(child);
        page().active = tree->b->pane.get();
        if (before) std::swap(tree->a, tree->b);
        *leaf = std::move(tree);
    }
    void split(bool side, bool before = false) {
        cancelPaneMove();
        auto child = makePane();
        if (!child)
            return;
        insertBeside(page().active, std::move(child), side, before);
        tabText(index);
        layout();
        SetFocus(hwnd);
        focusInput();
    }
    Pane *prune(std::unique_ptr<Node> &root, Pane *p, std::unique_ptr<Node> *detached = nullptr) {
        if (root->pane)
            return nullptr;
        if (root->a->pane.get() == p || root->b->pane.get() == p) {
            bool first = root->a->pane.get() == p;
            if (detached) *detached = std::move(first ? root->a : root->b);
            auto survivor = first ? std::move(root->b) : std::move(root->a);
            root = std::move(survivor);
            Node *nearest = root.get();
            while (!nearest->pane)
                nearest = nearest->a.get();
            return nearest->pane.get();
        }
        if (auto next = prune(root->a, p, detached))
            return next;
        return prune(root->b, p, detached);
    }
    RECT editorBounds(Node *n) {
        auto r=n->bounds;
        int mid=(r.left+r.right)/2;
        int half=std::max(1,std::min<int>(dip(hwnd,110),(r.right-r.left)/2-pad));
        return {mid-half,r.top,mid+half,r.top+dip(hwnd,28)};
    }
    void finishPaneTitle(bool save,bool focus) {
        if (!paneEditor) return;
        auto editor=std::move(paneEditor);
        auto name=editor->value();
        ++editorToken;
        editor.reset();
        if (save) {
            auto start=name.find_first_not_of(L" \t\r\n");
            name=start==name.npos ? L"" : name.substr(start,name.find_last_not_of(L" \t\r\n")-start+1);
            for (auto &tab:pages) visit(tab.root.get(),[&](Node *n){
                if (n->pane->id==editingPane) n->caption=name;
            });
        }
        editingPane=0;
        if (!pages.empty()) {
            layout();
            if (focus) { SetFocus(hwnd); focusInput(); }
        }
    }
    void editPaneTitle() {
        if (pages.empty() || paneEditor) return;
        cancelPaneMove();
        closeFind();
        auto n=find(page().root,page().active)->get();
        editingPane=n->pane->id;
        paneEditor=makePaneTitleEditor(hwnd,++editorToken,n->caption,dark);
        paneEditor->place(editorBounds(n));
        paneEditor->focus();
    }
    RECT paneGrip(Node *n) {
        if (!n || !n->pane || (page().root->pane && n->caption.empty())) return {};
        auto r=n->bounds;
        if (!n->caption.empty()) return editorBounds(n);
        int mid=(r.left+r.right)/2;
        int half=std::min<int>(dip(hwnd,32),(r.right-r.left)/2-pad);
        if (half<pad || r.bottom-r.top<2*pad) return {};
        return {mid-half,r.top,mid+half,r.top+pad};
    }
    void cancelPaneMove() {
        if (!pressedPane) return;
        pressedPane=0;
        lift={};
        panePreview={};
        if (GetCapture()==hwnd) ReleaseCapture();
        InvalidateRect(hwnd,nullptr,FALSE);
    }
    void movePaneAt(int x,int y,bool drop) {
        if (pages.empty()) return cancelPaneMove();
        auto &tab=page();
        Node *target=at(tab.root.get(),x,y);
        if (tab.active->id!=pressedPane) return cancelPaneMove();
        double scale=GetDpiForWindow(hwnd)/96.;
        if (!lift.active) {
            if (drop) return cancelPaneMove();
            if (!paneDragThresholdReached(x-lift.grab.x, y-lift.grab.y, scale)) return;
            lift.active=true;
            lift.started=paneMotionEnabled()?GetTickCount64():0;
            SetCursor(LoadCursorW(nullptr,IDC_SIZEALL));
        }
        if (!drop && (x!=lift.pointer.x || y!=lift.pointer.y)) {
            lift.pointer={x,y};
            InvalidateRect(hwnd,nullptr,FALSE);
        }
        if (!target || !target->pane || target->pane.get()==tab.active ||
            (findBar && inside(findBounds,x,y))) {
            if (drop) return cancelPaneMove();
            if (panePreview.target) {
                InvalidateRect(hwnd,&panePreview.to,FALSE);
                panePreview={};
            }
            return;
        }
        RECT r=target->bounds;
        auto zone=paneDropZone((x-r.left)/scale,(y-r.top)/scale,(r.right-r.left)/scale,(r.bottom-r.top)/scale);
        if (!drop) {
            if (zone==PaneLeft) r.right=(r.left+r.right)/2;
            if (zone==PaneRight) r.left=(r.left+r.right)/2;
            if (zone==PaneTop) r.bottom=(r.top+r.bottom)/2;
            if (zone==PaneBottom) r.top=(r.top+r.bottom)/2;
            panePreview.show(hwnd,target->pane->id,r);
            return;
        }
        cancelPaneMove();
        // Keep the complete leaf, including any shell underneath an in-place SSH session.
        Pane *dest=target->pane.get();
        if (zone==PaneSwap) {
            std::swap(*find(tab.root,tab.active),*find(tab.root,dest));
        } else {
            std::unique_ptr<Node> moved;
            prune(tab.root,tab.active,&moved);
            insertBeside(dest,std::move(moved),zone==PaneLeft || zone==PaneRight,zone==PaneLeft || zone==PaneTop);
        }
        activate(index);
    }
    std::wstring runningPrograms(Node *root = nullptr) {
        if (config.at(L"confirm-running") == L"false") return {};
        std::wstring programs;
        auto append = [&](Pane &p) {
            auto names = p.session.runningPrograms(p.remote ? (p.interactiveSftp ? L"sftp · " : L"ssh · ") + p.remote->name : L"");
            if (!names.empty()) programs += L"\n" + names;
        };
        auto collect = [&](Node *n) {
            append(*n->pane);
            for (auto &under : n->underneath) append(*under);
        };
        if (root) visit(root, collect);
        else for (auto &tab : pages) visit(tab.root.get(), collect);
        return programs;
    }
    bool warnClose(const std::wstring &programs, std::function<void()> close) {
        if (programs.empty()) return false;
        auto detail = L"关闭可能会中断以下程序。\n" + programs;
        confirmAppAction(hwnd, L"确定关闭终端吗？", detail.c_str(), L"仍然关闭",
            [close](bool accepted) { if (accepted) close(); });
        return true;
    }
    void requestClose(size_t i, Pane *pane = nullptr) {
        if (i >= pages.size()) return;
        auto &tab = pages[i];
        auto root = pane ? find(tab.root, pane)->get() : tab.root.get();
        auto close = [window = hwnd, tabId = tab.id, paneId = pane ? pane->id : 0] {
            auto ws = reinterpret_cast<Workspace *>(GetWindowLongPtrW(window, GWLP_USERDATA));
            if (!ws) return;
            // A shell can exit or a tab can move while the confirmation is open.
            for (size_t j = 0; j < ws->pages.size(); ++j) {
                auto &target = ws->pages[j];
                if (target.id != tabId) continue;
                if (!paneId) return ws->removeTab(j);
                Pane *match = nullptr;
                visit(target.root.get(), [&](Node *n) { if (n->pane->id == paneId) match = n->pane.get(); });
                if (match) ws->closePane(j, match);
                return;
            }
        };
        if (!warnClose(runningPrograms(root), close)) close();
    }
    void removeTab(size_t i) {
        if (i >= pages.size())
            return;
        cancelPaneMove();
        divider = nullptr;
        selecting = false;
        pages.erase(pages.begin() + i);

        if (pages.empty()) {
            PostMessage(hwnd, WM_CLOSE, 0, 0);
            return;
        }
        activate(i < index ? index - 1 : std::min(index, pages.size() - 1));
    }
    void closePane(size_t i, Pane *p) {
        cancelPaneMove();
        Page &t = pages[i];
        divider = nullptr;
        selecting = false;
        if (t.root->pane.get() == p) {
            removeTab(i);
        } else {
            bool focus = t.active == p;
            auto nearest = prune(t.root, p);
            if (focus)
                t.active = nearest;
            tabText(i);
            if (i == index)
                focusInput();
            layout();
        }
    }
    void apply() {
        cancelPaneMove();
        applyWindowIcons(hwnd);
        UINT dpi = GetDpiForWindow(hwnd);
        em = std::clamp(_wtof(config[L"size"].c_str()), 6., 72.) * dpi / 72.;
        bar = dip(hwnd, 48);
        pad = MulDiv(10, dpi, 96);
        dark = config.at(L"appearance") == L"dark";
        if (toolbar) toolbar->setBindings(config);
        if (findBar) findBar->theme(config);
        BOOL darkTitle = dark;
        DwmSetWindowAttribute(hwnd, 20, &darkTitle, sizeof darkTitle);
        auto frameColors = chrome(dark);
        COLORREF border = DWMWA_COLOR_NONE;
        DwmSetWindowAttribute(hwnd, DWMWA_BORDER_COLOR, &border, sizeof border);
        DwmSetWindowAttribute(hwnd, 36, &frameColors.text, sizeof frameColors.text);
        memcpy(ansi, dark ? xst_dark_ansi : xst_light_ansi, sizeof ansi);
        std::wistringstream colors(config[dark ? L"dark-ansi" : L"light-ansi"]);
        for (auto &c : ansi) {
            unsigned n;
            if (!(colors >> std::hex >> n))
                break;
            c = n;
        }
        for (int weight = 0; weight < 2; weight++) {
            auto &format = weight ? bold : regular;
            dw->CreateTextFormat(config[L"font"].c_str(), nullptr,
                                 weight ? DWRITE_FONT_WEIGHT_BOLD : DWRITE_FONT_WEIGHT_NORMAL,
                                 DWRITE_FONT_STYLE_NORMAL, DWRITE_FONT_STRETCH_NORMAL, em, L"",
                                 format.ReleaseAndGetAddressOf());
            if (format)
                format->SetWordWrapping(DWRITE_WORD_WRAPPING_NO_WRAP);
        }
        ComPtr<IDWriteTextLayout> sample;
        symbols.Reset();
        ComPtr<IDWriteFontCollection> fonts;
        if (SUCCEEDED(dw->GetSystemFontCollection(&fonts))) {
            for (auto family :
                 {L"MesloLGM Nerd Font Mono", L"Symbols Nerd Font Mono", L"CaskaydiaCove Nerd Font Mono"}) {
                UINT32 index;
                BOOL exists;
                if (SUCCEEDED(fonts->FindFamilyName(family, &index, &exists)) && exists &&
                    SUCCEEDED(dw->CreateTextFormat(family, fonts.Get(), DWRITE_FONT_WEIGHT_NORMAL,
                                                   DWRITE_FONT_STYLE_NORMAL, DWRITE_FONT_STRETCH_NORMAL, em,
                                                   L"", &symbols))) {
                    symbols->SetWordWrapping(DWRITE_WORD_WRAPPING_NO_WRAP);
                    break;
                }
            }
        }
        promptFontFollows=config.at(L"prompt-font-follow")==L"true";
        const wchar_t *promptFamily=L"Consolas";
        UINT32 familyIndex=0;
        BOOL installed=FALSE;
        if(fonts && SUCCEEDED(fonts->FindFamilyName(L"MesloLGM Nerd Font Mono",&familyIndex,&installed)) && installed)
            promptFamily=L"MesloLGM Nerd Font Mono";
        for (int weight=0; weight<2; ++weight) {
            auto &format=weight?promptBold:promptRegular;
            if(SUCCEEDED(dw->CreateTextFormat(promptFamily,nullptr,weight?DWRITE_FONT_WEIGHT_BOLD:DWRITE_FONT_WEIGHT_NORMAL,
                    DWRITE_FONT_STYLE_NORMAL,DWRITE_FONT_STRETCH_NORMAL,em,L"",format.ReleaseAndGetAddressOf())))
                format->SetWordWrapping(DWRITE_WORD_WRAPPING_NO_WRAP);
        }
        if (promptRegular && SUCCEEDED(dw->CreateTextLayout(L"M", 1, promptRegular.Get(), 500, 500, &sample))) {
            DWRITE_TEXT_METRICS m{};
            sample->GetMetrics(&m);
            cw = std::max(1, int(ceil(m.width)));
            ch = std::max(1, int(ceil(m.height)));
        }
        setOpacity(_wtoi(config[L"opacity"].c_str()));
        imageStrength = std::clamp(_wtoi(config[L"image-strength"].c_str()), 0, 100) / 100.f;
        const auto &hex = config[L"cursor-color"];
        cursorColor = hex.size() == 7 ? wcstoul(hex.c_str() + 1, nullptr, 16) : 0x339cff;
        std::wstring mode=dark?L"dark-":L"light-";
        auto role=[&](const wchar_t *name,unsigned fallback) {
            auto &v=config.at(mode+name);
            return v.size()==7 ? unsigned(wcstoul(v.c_str()+1,nullptr,16)) : fallback;
        };
        background=role(L"background",dark?0x181818:0xffffff);
        foreground=role(L"foreground",dark?0xffffff:0x1a1c1f);
        accent=role(L"accent",0x339cff);
        if (config[L"cursor-accent"]==L"true") cursorColor=accent;
        if (SUCCEEDED(dw->CreateTextFormat(interfaceFontFamily(),nullptr,DWRITE_FONT_WEIGHT_MEDIUM,
                DWRITE_FONT_STYLE_NORMAL,DWRITE_FONT_STRETCH_NORMAL,12.f*dpi/96,L"",
                captionFont.ReleaseAndGetAddressOf()))) {
            captionFont->SetTextAlignment(DWRITE_TEXT_ALIGNMENT_CENTER);
            captionFont->SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_CENTER);
            captionFont->SetWordWrapping(DWRITE_WORD_WRAPPING_NO_WRAP);
            ComPtr<IDWriteInlineObject> ellipsis;
            if (SUCCEEDED(dw->CreateEllipsisTrimmingSign(captionFont.Get(),&ellipsis))) {
                DWRITE_TRIMMING trim{DWRITE_TRIMMING_GRANULARITY_CHARACTER,0,0};
                captionFont->SetTrimming(&trim,ellipsis.Get());
            }
        }
        releaseCanvas();
        layout();
    }
    void resources() {
        if (canvas)
            return;
        RECT r;
        GetClientRect(hwnd, &r);
        auto props = D2D1::RenderTargetProperties();
        props.pixelFormat = D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM,D2D1_ALPHA_MODE_PREMULTIPLIED);
        props.dpiX = props.dpiY = 96;
        if (r.right<=0 || r.bottom<=0) return;
        if (glass.create(hwnd,d2d.Get(),r.right,r.bottom,opacity>0 && opacity<100))
            canvas=glass.context.get();
        else glass.reset();
        if (!canvas) {
            ComPtr<ID2D1HwndRenderTarget> direct;
            if (FAILED(d2d->CreateHwndRenderTarget(props,
                D2D1::HwndRenderTargetProperties(hwnd,D2D1::SizeU(r.right,r.bottom)),&direct))) return;
            canvas=std::move(direct);
        }
        if (FAILED(canvas->CreateSolidColorBrush(D2D1::ColorF(0u), &brush))) {
            releaseSurface();
            InvalidateRect(hwnd,nullptr,FALSE);
            return;
        }
        if (wic && !config[L"image"].empty()) {
            ComPtr<IWICBitmapDecoder> decoder;
            ComPtr<IWICBitmapFrameDecode> frame;
            ComPtr<IWICFormatConverter> converted;
            if (SUCCEEDED(wic->CreateDecoderFromFilename(config[L"image"].c_str(), nullptr, GENERIC_READ,
                                                         WICDecodeMetadataCacheOnLoad, &decoder)) &&
                SUCCEEDED(decoder->GetFrame(0, &frame)) &&
                SUCCEEDED(wic->CreateFormatConverter(&converted)) &&
                SUCCEEDED(converted->Initialize(frame.Get(), GUID_WICPixelFormat32bppPBGRA,
                                                WICBitmapDitherTypeNone, nullptr, 0,
                                                WICBitmapPaletteTypeMedianCut)))
                canvas->CreateBitmapFromWicBitmap(converted.Get(), &wallpaper);
        }
    }
    void fill(float x, float y, float w, float h, unsigned rgb, ID2D1RenderTarget *target = nullptr) {
        brush->SetColor(D2D1::ColorF(rgb));
        (target ? target : canvas.Get())->FillRectangle(D2D1::RectF(x, y, x + w, y + h), brush.Get());
    }
    struct Paint {
        Workspace *ws;
        Pane *pane;
        ID2D1RenderTarget *target;
        int left, top;
        int row;
        uint64_t origin;
    };
    static void cell(void *ctx, uint32_t col, const uint8_t *bytes, size_t len, uint8_t width, XStyle style) {
        auto &d = *static_cast<Paint *>(ctx);
        Workspace &w = *d.ws;
        Pane &p = *d.pane;
        uint64_t pos = d.origin + d.row * (p.cols + 1) + col;
        bool sel = pos < std::max(p.head, p.anchor) && pos + width > std::min(p.head, p.anchor);
        bool highlighted = style.flags & (XST_SEARCH_MATCH | XST_SEARCH_CURRENT);
        if (!len && !sel && !highlighted && style.bg == UINT32_MAX && !(style.flags & 6))
            return;
        unsigned fg = xst_rgb(style.fg, w.foreground, w.ansi),
                 bg = xst_rgb(style.bg, w.background, w.ansi);
        if (style.flags & 4)
            std::swap(fg, bg);
        if (style.flags & XST_DIRECTORY_LINK) fg = w.ansi[6];
        if (sel) {
            fg = 0xffffff;
            bg = 0x346999;
        } else if (highlighted) {
            fg = 0x171717;
            bg = style.flags & XST_SEARCH_CURRENT ? 0xffa033 : 0xffda57;
        }
        float x = d.left + col * w.cw, y = d.top;
        if (sel || highlighted || style.bg != UINT32_MAX || (style.flags & 4))
            w.fill(x, y, width * w.cw, w.ch, bg, d.target);
        if (!len)
            return;
        auto str = wide(reinterpret_cast<const char *>(bytes), int(len));
        w.brush->SetColor(D2D1::ColorF(fg));
        auto fmt = style.flags & 1 ? w.bold.Get() : w.regular.Get();
        if (!w.promptFontFollows && (style.flags & XST_PROMPT) && w.promptRegular) fmt = style.flags & 1 ? w.promptBold.Get() : w.promptRegular.Get();
        if (w.symbols && !str.empty() && str.front() >= 0xe000 && str.front() <= 0xf8ff)
            fmt = w.symbols.Get();
        if (fmt)
            d.target->DrawTextW(str.data(), UINT32(str.size()), fmt,
                                D2D1::RectF(x, y, x + width * w.cw, y + w.ch), w.brush.Get(),
                                D2D1_DRAW_TEXT_OPTIONS_CLIP);
        if (style.flags & 2)
            w.fill(x, y + w.ch - 2, width * w.cw, 1, fg, d.target);
    }
    void drawGrid(Node *n) {
        auto &p = *n->pane;
        auto &raster = p.raster;
        const int width = p.cols * cw, height = p.rows * ch;
        const int left = n->bounds.left + pad, top = n->contentTop;
        if (raster.target) {
            auto size = raster.target->GetPixelSize();
            if (size.width != UINT(width) || size.height != UINT(height)) raster = {};
        }
        const bool selected = p.anchor != p.head;
        const bool reuse = raster.target && !selected && !raster.selected;
        auto copy = xst_begin_frame(p.grid, p.rows, reuse);
        const auto origin = xst_viewport_origin(p.grid);
        if (!raster.target)
            canvas->CreateCompatibleRenderTarget(D2D1::SizeF(float(width), float(height)), &raster.target);
        auto target = raster.target.Get();
        if (target) {
            // Rotate the raster's logical first row instead of copying overlapping pixels.
            raster.first = (raster.first + p.rows + int(copy.source) - int(copy.destination)) % p.rows;
            raster.selected = selected;
            bool drawing = false;
            Paint state{this, &p, target, 0, 0, 0, origin};
            for (; state.row < p.rows; ++state.row) {
                if (reuse && !xst_row_dirty(p.grid, state.row)) continue;
                if (!drawing) {
                    target->BeginDraw();
                    drawing = true;
                }
                state.top = (raster.first + state.row) % p.rows * ch;
                target->PushAxisAlignedClip(D2D1::RectF(0, float(state.top), float(width), float(state.top + ch)),
                                             D2D1_ANTIALIAS_MODE_ALIASED);
                target->Clear();
                xst_row(p.grid, state.row, true, &state, cell);
                target->PopAxisAlignedClip();
            }
            ComPtr<ID2D1Bitmap> image;
            if ((!drawing || SUCCEEDED(target->EndDraw())) && SUCCEEDED(target->GetBitmap(&image))) {
                auto draw = [&](int src, int dst, int h) {
                    canvas->DrawBitmap(image.Get(), D2D1::RectF(left, top + dst, left + width, top + dst + h),
                                       1, D2D1_BITMAP_INTERPOLATION_MODE_NEAREST_NEIGHBOR,
                                       D2D1::RectF(0, src, width, src + h));
                };
                const int start = raster.first * ch;
                draw(start, 0, height - start);
                if (start) draw(0, height - start, start);
                return;
            }
            raster = {};
        }
        // A very large grid or device loss may prevent creation of a compatible bitmap.
        Paint state{this, &p, canvas.Get(), left, top, 0, origin};
        for (; state.row < p.rows; ++state.row, state.top += ch)
            xst_row(p.grid, state.row, true, &state, cell);
    }
    struct ScrollThumb {
        int top, height, travel;
        uint32_t history, offset;
    };
    std::optional<ScrollThumb> scrollThumb(Node *n) const {
        uint32_t offset = 0;
        auto history = xst_scroll_position(n->pane->grid, &offset);
        int track = n->bounds.bottom - n->contentTop - pad;
        if (!history || track < 2) return {};
        int height = std::clamp(MulDiv(track, n->pane->rows, history + n->pane->rows),
                                std::min(2 * pad, track - 1), track - 1);
        int travel = track - height;
        int top = n->contentTop + MulDiv(travel, history - offset, history);
        return ScrollThumb{top, height, travel, history, offset};
    }
    void dragThumb(Node *n, int y) {
        auto thumb = scrollThumb(n);
        if (!thumb) return;
        int pos = std::clamp<int>(y - n->contentTop - thumbGrabOffset, 0, thumb->travel);
        int target = MulDiv(thumb->travel - pos, thumb->history, thumb->travel);
        if (xst_scroll(n->pane->grid, target - int(thumb->offset)))
            InvalidateRect(hwnd, &n->bounds, FALSE);
    }
    void paintDividers(Node *node, D2D1_RECT_F area) {
        if (node->pane) return;
        const RECT &a = node->a->bounds, &b = node->b->bounds;
        auto first = area, second = area;
        if (node->side) {
            float x = float((a.right + b.left) / 2);
            canvas->FillRectangle(D2D1::RectF(x, area.top, x + 1, area.bottom), brush.Get());
            first.right = x;
            second.left = x + 1;
        } else {
            float y = float((a.bottom + b.top) / 2);
            canvas->FillRectangle(D2D1::RectF(area.left, y, area.right, y + 1), brush.Get());
            first.bottom = y;
            second.top = y + 1;
        }
        paintDividers(node->a.get(), first);
        paintDividers(node->b.get(), second);
    }
    void paint() {
        resources();
        if (!canvas || !brush)
            return;
        canvas->BeginDraw();
        RECT client{};
        GetClientRect(hwnd, &client);
        auto size = D2D1::SizeF(float(client.right), float(client.bottom));
        // The transparent XAML island shares this single full-client backdrop.
        float coverage=opacity/100.f;
        if (wallpaper && coverage>0 && imageStrength>0) {
            // Tint and wallpaper share the slider's alpha, applied once.
            if (coverage<1 && !wallpaperLayer) canvas->CreateLayer(&wallpaperLayer);
            bool layered=coverage<1 && wallpaperLayer;
            if (layered) {
                canvas->Clear(D2D1::ColorF(0u,0.f));
                auto layer=D2D1::LayerParameters();
                layer.opacity=coverage;
                canvas->PushLayer(layer,wallpaperLayer.Get());
                fill(0,0,size.width,size.height,background);
            } else canvas->Clear(D2D1::ColorF(background,coverage));
            auto image = wallpaper->GetSize();
            float scale = std::max(size.width / image.width, size.height / image.height);
            float width = image.width * scale, height = image.height * scale;
            float left = (size.width - width) / 2, top = (size.height - height) / 2;
            canvas->DrawBitmap(wallpaper.Get(), D2D1::RectF(left, top, left + width, top + height),
                               layered ? imageStrength : imageStrength * coverage);
            if (layered) canvas->PopLayer();
        } else canvas->Clear(D2D1::ColorF(background,coverage));
        if (findMask && !findLayer) canvas->CreateLayer(&findLayer);
        bool masked=findMask && findLayer;
        if (masked) canvas->PushLayer(D2D1::LayerParameters(D2D1::InfiniteRect(),findMask.Get()),findLayer.Get());
        if (!pages.empty())
            visit(page().root.get(), [&](Node *n) {
                RECT r = n->bounds;
                auto rect = D2D1::RectF(r.left, r.top, r.right, r.bottom);
                canvas->PushAxisAlignedClip(rect, D2D1_ANTIALIAS_MODE_ALIASED);
                Pane &p = *n->pane;
                auto localDirectory = utf8(p.directory);
                xst_directory_links(p.grid, p.remote ? nullptr : localDirectory.c_str());
                drawGrid(n);
                uint32_t x=0,y=0;
                bool hasMarkedText = p.store && !p.store->marked().empty();
                bool cursorOnGrid=(xst_cursor(p.grid,&x,&y)&1)!=0;
                bool showCaret=cursorOnGrid && cursorLit && !hasMarkedText && page().active==&p && GetFocus()==hwnd;
                if (showCaret) {
                    auto &shape = config[L"cursor"];
                    float left = r.left + pad + x * cw, top = n->contentTop + y * ch;
                    if (shape == L"block") {
                        brush->SetColor(D2D1::ColorF(cursorColor));
                        canvas->DrawRectangle(D2D1::RectF(left, top, left + cw, top + ch), brush.Get());
                    } else if (shape == L"underline")
                        fill(left, top + ch - 2, cw, 2, cursorColor);
                    else {
                        const int inset = (ch + 8) / 16;
                        fill(left, top + inset, 2, ch - 2 * inset, cursorColor);
                    }
                }
                if (page().active == &p && hasMarkedText) {
                    uint32_t cx, cy;
                    xst_cursor(p.grid, &cx, &cy);
                    auto &marked = p.store->marked();
                    float left = r.left + pad + cx * cw, top = n->contentTop + cy * ch;
                    brush->SetColor(D2D1::ColorF(foreground));
                    canvas->DrawTextW(marked.data(), UINT32(marked.size()), regular.Get(),
                                      D2D1::RectF(left, top, r.right, top + ch), brush.Get());
                }
                if (auto thumb = scrollThumb(n)) {
                    float width = std::max(3, pad / 2);
                    float left = r.right - (pad + width) / 2;
                    auto bounds = D2D1::RectF(left, float(thumb->top), left + width, float(thumb->top + thumb->height));
                    brush->SetColor(D2D1::ColorF(foreground, scrollDragPane == p.id ? .85f : .55f));
                    canvas->FillRoundedRectangle(D2D1::RoundedRect(bounds, width / 2, width / 2), brush.Get());
                }
                RECT grip=paneGrip(n);
                if (!n->caption.empty() && captionFont) {
                    brush->SetColor(D2D1::ColorF(foreground,page().active==&p ? 1.f : .8f));
                    canvas->DrawTextW(n->caption.data(),UINT32(n->caption.size()),captionFont.Get(),
                        D2D1::RectF(grip.left,grip.top,grip.right,grip.bottom),brush.Get(),D2D1_DRAW_TEXT_OPTIONS_CLIP);
                } else if (!IsRectEmpty(&grip)) {
                    float cx=(grip.left+grip.right)*.5f,cy=grip.top+pad*.5f;
                    float radius=pad*.14f;
                    brush->SetColor(D2D1::ColorF(foreground,lift.active && pressedPane==p.id ? .95f : .62f));
                    for (int i=-1;i<=1;++i)
                        canvas->FillEllipse(D2D1::Ellipse(D2D1::Point2F(cx+i*pad*.6f,cy),radius,radius),brush.Get());
                }
                canvas->PopAxisAlignedClip();
            });
        if (!pages.empty()) {
            // A single physical pixel, tinted by the palette over the actual pane background.
            brush->SetColor(D2D1::ColorF(foreground, dark ? .065f : .08f));
            paintDividers(page().root.get(), D2D1::RectF(0, float(bar), size.width, size.height));
            if (panePreview.target) {
                float opacity;
                auto now=GetTickCount64();
                auto r=panePreview.frame(now,opacity);
                if (now-panePreview.started>=PanePreviewMs) panePreview.started=0;
                brush->SetColor(D2D1::ColorF(accent,opacity));
                canvas->FillRectangle(D2D1::RectF(r.left,r.top,r.right,r.bottom),brush.Get());
            }
            // Keep the tint behind the floating pane so its text and colors stay intact.
            if (lift.active) lift.draw(canvas.Get(),brush.Get(),page().root->bounds,pad,background);
        }
        if (masked) canvas->PopLayer();
        if (helpPanelOpen(hwnd)) {
            brush->SetColor(D2D1::ColorF(GetRValue(modalShade)/255.f,GetGValue(modalShade)/255.f,
                                         GetBValue(modalShade)/255.f,modalShadeAlpha/255.f));
            canvas->FillRectangle(D2D1::RectF(0,0,size.width,size.height),brush.Get());
        }
        if (FAILED(canvas->EndDraw()) || (glass.chain && FAILED(glass.chain->Present(sizingWindow ? 0 : 1,0)))) {
            cancelPaneMove();
            releaseSurface();
            InvalidateRect(hwnd, nullptr, FALSE);
        }
    }
    static void reply(void *ctx, const uint8_t *bytes, size_t len) {
        static_cast<Pane *>(ctx)->session.send(reinterpret_cast<const char *>(bytes), len);
    }
    static void promptTitle(void *ctx, const uint8_t *bytes, size_t len) {
        Pane &p = *static_cast<Pane *>(ctx);
        auto line = wide(reinterpret_cast<const char *>(bytes), int(len));
        auto stop = line.find(L'>');
        if (stop != line.npos && line.rfind(L"PS ", 0) == 0) {
            auto path = std::filesystem::path(line.substr(3, stop - 3));
            auto name = path.filename().wstring();
            p.title = name.empty() ? path.wstring() : name;
        } else {
            auto at = line.find(L'@'), colon = line.find(L':', at);
            if (at != line.npos && colon != line.npos && at && colon > at + 1 &&
                line.find_first_of(L" \t") > colon && line.find_first_of(L"#$", colon) != line.npos)
                p.title = line.substr(at + 1, colon - at - 1);
        }
    }
    bool pollPane(Pane &p, bool preserveSelection, bool *hasOutput = nullptr) {
        std::string bytes;
        p.drainText();
        bool alive = p.session.poll(bytes);
        if (hasOutput) *hasOutput = !bytes.empty();
        if (!bytes.empty()) {
            size_t first = 0;
            auto feedThrough = [&](size_t end) {
                if (end == first) return;
                auto cwd = utf8(p.directory);
                xst_output_directory(p.grid, p.remote ? nullptr : cwd.c_str());
                if (xst_feed(p.grid, reinterpret_cast<const uint8_t *>(bytes.data()+first), end-first) && !preserveSelection)
                    p.head = p.anchor = 0;
                first = end;
            };
            p.receiveTitle(bytes, feedThrough);
            feedThrough(bytes.size());
            xst_reply(p.grid, &p, reply);
            if (!p.remote) xst_prompt_line(p.grid, &p, promptTitle);
            else if (alive && !p.interactiveSftp)
                p.sshResize.onOutput(p.grid, p.cols, p.session);
        }
        return alive;
    }
    void tick() {
        outputPending = false;
        for (size_t i = 0; i < pages.size(); i++) {
            Pane *ended = nullptr;
            visit(pages[i].root.get(), [&](Node *n) {
                // Keep the covered processes draining so a foreground job never stalls on a full PTY pipe.
                std::erase_if(n->underneath, [&](auto &under) { return !pollPane(*under, false); });
                Pane &p = *n->pane;
                bool active = pages[i].active == &p;
                auto previous = p.title;
                bool hasOutput = false;
                bool alive = pollPane(p, selecting && i == index && active, &hasOutput);
                if (hasOutput) {
                    bool longCommand = xst_take_command_duration(p.grid) >= 10 || p.longPowerShellCommand;
                    p.longPowerShellCommand = false;
                    if (longCommand && config[L"completion"] != L"off" &&
                        (i != index || GetForegroundWindow() != hwnd)) {
                        pages[i].completed = true;
                        tabText(i);
                        if (GetForegroundWindow() != hwnd) {
                            FLASHWINFO flash{sizeof(flash), hwnd, FLASHW_TRAY, 1, 0};
                            FlashWindowEx(&flash);
                        }
                        if (config[L"completion"] == L"sound") MessageBeep(MB_OK);
                    }
                    if (p.searching && !searchText.empty()) searchPending = true;
                    if (active && previous != p.title) tabText(i);
                    if (i == index) InvalidateRect(hwnd, &n->bounds, FALSE);
                }
                if (alive) return;
                if (n->underneath.empty()) {
                    ended = &p;
                    return;
                }
                if (i==index) cancelPaneMove();
                n->pane = std::move(n->underneath.back());
                n->underneath.pop_back();
                if (active) {
                    pages[i].active = n->pane.get();
                    if (i == index) {
                        selecting = false;
                        surrogate = 0;
                        focusInput();
                    }
                    tabText(i);
                }
                if (i == index) InvalidateRect(hwnd, &n->bounds, FALSE);
            });
            if (ended) {
                closePane(i, ended);
                return;
            }
        }
        if (searchPending && GetTickCount64() - searchUpdated >= 80) updateFind();
    }
    void input(const std::string &bytes) {
        if (pages.empty() || bytes.empty())
            return;
        Pane &p = *page().active;
        xst_scroll(p.grid, -1000000);
        p.head = p.anchor = 0;
        p.drainText();
        p.sshResize.cancel();
        p.session.send(bytes.data(), bytes.size());
        InvalidateRect(hwnd, nullptr, FALSE);
    }
    static void copied(void *ctx, const uint8_t *bytes, size_t len) {
        auto s = wide(reinterpret_cast<const char *>(bytes), int(len));
        HGLOBAL mem = GlobalAlloc(GMEM_MOVEABLE, (s.size() + 1) * sizeof(wchar_t));
        if (!mem)
            return;
        auto ptr = GlobalLock(mem);
        if (!ptr) {
            GlobalFree(mem);
            return;
        }
        memcpy(ptr, s.c_str(), (s.size() + 1) * sizeof(wchar_t));
        GlobalUnlock(mem);
        if (OpenClipboard(static_cast<HWND>(ctx))) {
            EmptyClipboard();
            if (SetClipboardData(CF_UNICODETEXT, mem))
                mem = nullptr;
            CloseClipboard();
        }
        if (mem)
            GlobalFree(mem);
    }
    void action(int id) {
        if (id == Window) {
            newWindow();
            return;
        }
        if (id == Tab) {
            addTab();
            return;
        }
        if (id == Settings || id == RemoteHosts) {
            showEditor(hwnd, false, id == RemoteHosts ? 4 : 0);
            return;
        }
        if (pages.empty())
            return;
        Pane &p = *page().active;
        if (id==ResourceMonitor || id==OtpCodes) { toggleTool(id);return; }
        if (id == RemoteFiles) {
            if (p.remote && !p.interactiveSftp) {
                auto host = *p.remote;
                if (!showRemoteFiles(hwnd, host, [this, host] { addTab(&host, true); },makeRemoteFileSurface))
                    showAppError(hwnd,L"远程文件",L"无法创建远程文件窗口。");
            }
            return;
        }
        if (id >= FirstTab && id <= LastTab) {
            activate(id == LastTab ? pages.size() - 1 : size_t(id - FirstTab));
            return;
        }
        switch (id) {
        case RenamePane:
            editPaneTitle();
            break;
        case PreviousPane:
        case NextPane: {
            std::vector<Pane *> leaves;
            visit(page().root.get(), [&](Node *node) { leaves.push_back(node->pane.get()); });
            size_t current = std::find(leaves.begin(), leaves.end(), &p) - leaves.begin();
            size_t step = id == NextPane ? 1 : leaves.size() - 1;
            page().active = leaves[(current + step) % leaves.size()];
            activate(index);
            break;
        }
        case PreviousTab:
            activate((index + pages.size() - 1) % pages.size());
            break;
        case FindOutput:
            showFind();
            break;
        case SaveLayout:
        case RestoreLayout:
            savedLayout(id == RestoreLayout);
            break;
        case Horizontal:
        case Vertical:
        case SplitLeft:
        case SplitUp:
            split(id == Horizontal || id == SplitLeft, id == SplitLeft || id == SplitUp);
            break;
        case Close:
            requestClose(index, &p);
            break;
        case Next:
            activate((index + 1) % pages.size());
            break;
        case Rename:
            if (!toolbar->beginRename()) showEditor(hwnd, true);
            break;
        case SelectAll:
            xst_select_all(p.grid, &p.anchor, &p.head);
            InvalidateRect(hwnd, nullptr, FALSE);
            break;
        case Copy:
            if (p.anchor != p.head)
                xst_history_selection(p.grid, p.anchor, p.head, hwnd, copied);
            break;
        case Paste:
            if (OpenClipboard(hwnd)) {
                HANDLE h = GetClipboardData(CF_UNICODETEXT);
                if (h) {
                    auto *ptr = static_cast<const wchar_t *>(GlobalLock(h));
                    if (ptr) {
                        auto s = utf8(ptr);
                        GlobalUnlock(h);
                        std::string text;
                        for (size_t j = 0; j < s.size(); j++) {
                            if (s[j] == '\r' && j + 1 < s.size() && s[j + 1] == '\n')
                                j++;
                            text += s[j] == '\n' ? '\r' : s[j];
                        }
                        uint32_t x, y;
                        if (xst_cursor(p.grid, &x, &y) & 4)
                            text = "\033[200~" + text + "\033[201~";
                        input(text);
                    }
                }
                CloseClipboard();
            }
            break;
        }
    }
    uint32_t hit(Node *n, int x, int y) {
        auto &p = *n->pane;
        return std::clamp<int>((y - n->contentTop) / ch, 0, p.rows - 1) * (p.cols + 1) +
               std::clamp<int>((x - n->bounds.left - pad) / cw, 0, p.cols);
    }
    void scrollDragSelection() {
        if (!selecting || !selectionMoved || pages.empty() || GetCapture() != hwnd) return;
        Node *n = find(page().root, page().active)->get();
        int edge = std::min<int>(ch, (n->bounds.bottom - n->bounds.top) / 4);
        int up = n->contentTop - pad + edge - dragPoint.y;
        int down = dragPoint.y - (n->bounds.bottom - edge);
        if (up <= 0 && down <= 0) return;
        auto now = GetTickCount64();
        if (now < nextSelectionScroll) return;
        nextSelectionScroll = now + 50;
        int step = std::min(8, 1 + std::max(up, down) / std::max(1, ch));
        if (xst_scroll(n->pane->grid, up > 0 ? step : -step)) {
            n->pane->head = xst_viewport_origin(n->pane->grid) + hit(n, dragPoint.x, dragPoint.y);
            InvalidateRect(hwnd, &n->bounds, FALSE);
        }
    }
    void ime() {
        if (pages.empty())
            return;
        auto n = find(page().root, page().active);
        uint32_t x, y;
        xst_cursor(page().active->grid, &x, &y);
        HIMC im = ImmGetContext(hwnd);
        if (im) {
            COMPOSITIONFORM form{
                CFS_POINT,
                {LONG((*n)->bounds.left + pad + x * cw), LONG((*n)->contentTop + y * ch)},
                {}};
            ImmSetCompositionWindow(im, &form);
            CANDIDATEFORM candidate{0, CFS_CANDIDATEPOS, {form.ptCurrentPos.x, form.ptCurrentPos.y + ch}, {}};
            ImmSetCandidateWindow(im, &candidate);
            ImmReleaseContext(hwnd, im);
        }
    }
    void positionInput() {
        if (pages.empty() || !page().active->store)
            return;
        auto n = find(page().root, page().active)->get();
        uint32_t x, y;
        xst_cursor(page().active->grid, &x, &y);
        LONG left = n->bounds.left + pad + x * cw, top = n->contentTop + y * ch;
        page().active->store->location({left, top, left + cw, top + ch});
    }
};

static void previewBackground(int percent, bool image) {
    struct Preview { int value; bool image; } preview{percent,image};
    EnumThreadWindows(GetCurrentThreadId(),[](HWND w,LPARAM data)->BOOL {
        auto [value,image] = *reinterpret_cast<Preview*>(data);
        wchar_t cls[32]{};GetClassNameW(w,cls,32);
        if(!wcscmp(cls,L"xst-terminal")) {
            auto ws=reinterpret_cast<Workspace*>(GetWindowLongPtrW(w,GWLP_USERDATA));
            if(ws && ws->toolbar) {
                if (!image) { ws->setOpacity(value); return TRUE; }
                ws->imageStrength=std::clamp(int(value),0,100)/100.f;
                InvalidateRect(w,nullptr,FALSE);
            }
        }
        return TRUE;
    },reinterpret_cast<LPARAM>(&preview));
}
void previewTerminalOpacity(int percent) { previewBackground(percent,false); }
void previewImageStrength(int percent) { previewBackground(percent,true); }

struct Editor {
    bool discardConfirmed=false;
    bool resizeRegion=false;
    HWND owner{};
    bool rename = false;
    int initialSection = 0;
    std::unique_ptr<SettingsView> view;
};
static BOOL CALLBACK refreshWindow(HWND w, LPARAM iconChanged) {
    wchar_t name[64]{};
    GetClassNameW(w, name, 64);
    if (!wcscmp(name, L"xst-terminal"))
        SendMessage(w, Refresh, 0, 0);
    else if (iconChanged && GetPropW(w,L"xst.remote.files")) SendMessageW(w,RemoteThemeChanged,0,0);
    else if (iconChanged && !wcscmp(name, L"xst-editor"))
        SendMessage(w, Refresh, 0, 0);
    return TRUE;
}
static LRESULT CALLBACK editorProc(HWND w, UINT m, WPARAM wp, LPARAM lp) {
    auto e = reinterpret_cast<Editor *>(GetWindowLongPtr(w, GWLP_USERDATA));
    if (m == WM_NCCREATE) {
        e = static_cast<Editor *>(reinterpret_cast<CREATESTRUCT *>(lp)->lpCreateParams);
        SetWindowLongPtr(w, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(e));
        return DefWindowProcW(w, m, wp, lp);
    }
    if (!e)
        return DefWindowProcW(w, m, wp, lp);
    if (m == WM_CREATE) {
        applyWindowIcons(w);
        auto ws = reinterpret_cast<Workspace *>(GetWindowLongPtr(e->owner, GWLP_USERDATA));
        auto colors = chrome(ws->dark);
        BOOL dark = ws->dark;
        DwmSetWindowAttribute(w, 20, &dark, sizeof dark);
        COLORREF border = 0xfffffffe;
        DwmSetWindowAttribute(w, 34, &border, sizeof border);
        COLORREF caption=e->rename ? colors.surface : DWMWA_COLOR_NONE;
        DwmSetWindowAttribute(w,DWMWA_CAPTION_COLOR,&caption,sizeof caption);
        DwmSetWindowAttribute(w, 36, &colors.text, sizeof colors.text);
        try {
            // A missing proxy credential can prevent the very first shell from starting.
            // Settings must still open so that the user can repair the configuration.
            std::wstring initial;
            if (e->rename && !ws->pages.empty())
                initial = ws->page().name.empty() ? ws->page().active->title : ws->page().name;
            e->view = makeSettingsView(
                w, ws->dark, e->rename, e->initialSection, initial,
                config, [ws](const RemoteHost &host) { return ws->addTab(&host); }, [e, ws](Values const &values, std::wstring const &name) -> std::wstring {
                    if (e->rename) {
                        if (!ws->pages.empty()) {
                            ws->page().name = name;
                            ws->tabText(ws->index);
                        }
                        return {};
                    }
                    auto v = config;
                    for (const auto &[key,value] : values) v[key] = value;
                    normalizeTraySettings(v);
                    if (std::any_of(values.begin(),values.end(),[](const auto &entry){ return entry.first.starts_with(L"key."); })
                        && !validShortcuts(v)) return L"快捷键无效或与其他操作重复。";
                    if (!saveSettings(v))
                        return L"无法保存设置，请检查 config.json 的格式和目录写入权限。";
                    bool themeChanged = config.at(L"appearance") != v.at(L"appearance");
                    for (auto role:{L"background",L"foreground",L"accent"})
                        themeChanged |= values.contains(std::wstring(v.at(L"appearance"))+L"-"+role);
                    bool iconChanged = config.at(L"appIcon") != v.at(L"appIcon");
                    bool trayChanged = config.at(L"tray-icon")!=v.at(L"tray-icon") ||
                                       config.at(L"close-behavior")!=v.at(L"close-behavior");
                    config = std::move(v);
                    // Sliders preview live. Proxy changes apply only to new local shells.
                    if (std::any_of(values.begin(),values.end(),[](const auto &entry) {
                        return entry.first!=L"opacity" && entry.first!=L"image-strength" &&
                            entry.first!=L"terminal-proxy" && entry.first!=L"terminal-proxy-user" &&
                            entry.first!=L"terminal-proxy-ref";
                    })) {
                        EnumThreadWindows(GetCurrentThreadId(), refreshWindow, iconChanged || themeChanged);
                    } else {
                        // Reset-to-default can also change only these settings.
                        if (values.contains(L"opacity")) previewTerminalOpacity(_wtoi(config.at(L"opacity").c_str()));
                        if (values.contains(L"image-strength")) previewImageStrength(_wtoi(config.at(L"image-strength").c_str()));
                    }
                    if (trayChanged) notifyTraySettingsChanged();
                    return {};
                });
            RECT r;
            GetClientRect(w, &r);
            e->view->resize(r.right, r.bottom);
        } catch (...) {
            return -1;
        }
        return 0;
    }
    if (m == Refresh && e->view) {
        applyWindowIcons(w);
        BOOL night = config.at(L"appearance") == L"dark";
        auto colors = chrome(night);
        DwmSetWindowAttribute(w, 20, &night, sizeof night);
        COLORREF caption=e->rename ? colors.surface : DWMWA_COLOR_NONE;
        DwmSetWindowAttribute(w,DWMWA_CAPTION_COLOR,&caption,sizeof caption);
        DwmSetWindowAttribute(w, 36, &colors.text, sizeof colors.text);
        e->view->setTheme(night);
        e->view->syncPalette(config);
        e->view->setAppIcon(config.at(L"appIcon"));
        refreshAppPanel(w,config);
        return 0;
    }
    if (m == WM_MOVE && e->view) {
        RECT r; GetClientRect(w,&r); e->view->resize(r.right,r.bottom);
    }
    if (m == WM_ENTERSIZEMOVE || m == WM_EXITSIZEMOVE)
        setResizeRegion(w, m == WM_ENTERSIZEMOVE, e->resizeRegion);
    if (m == WM_SIZE && e->view) {
        if (wp != SIZE_MINIMIZED) e->view->resize(LOWORD(lp), HIWORD(lp));
        return 0;
    }
    if (m == WM_GETMINMAXINFO && e->rename) {
        auto info = reinterpret_cast<MINMAXINFO *>(lp);
        info->ptMinTrackSize = {dip(w, 320), dip(w, 220)};
        return 0;
    }
    if (m == WM_DPICHANGED) {
        applyWindowIcons(w);
        auto r = reinterpret_cast<RECT *>(lp);
        SetWindowPos(w, nullptr, r->left, r->top, r->right - r->left, r->bottom - r->top, SWP_NOZORDER);
        return 0;
    }
    if (m == WM_CLOSE && GetPropW(w,L"xst.dialog.faded")) return DefWindowProcW(w,m,wp,lp);
    if (m == WM_CLOSE && activateAppPanel(w)) return 0;
    if (m == WM_CLOSE && !e->discardConfirmed && e->view && !e->view->flush()) {
        auto reason = e->view->saveError() + L"\n放弃尚未保存的修改并关闭设置？";
        e->view->confirm(L"放弃设置修改",reason,L"放弃并关闭",[e,w] {
            e->discardConfirmed=true;
            previewTerminalOpacity(_wtoi(config.at(L"opacity").c_str()));
            PostMessageW(w,WM_CLOSE,0,0);
        });
        return 0;
    }
    if (m == WM_CLOSE && fadeDialogOnClose(w)) return 0;
    if (m == WM_DESTROY) {
        closeAppPanel(w);
        EnableWindow(e->owner, TRUE);
        SetActiveWindow(e->owner);
        return 0;
    }
    if (m == WM_NCDESTROY) {
        delete e;
        SetWindowLongPtr(w, GWLP_USERDATA, 0);
    }
    return DefWindowProcW(w, m, wp, lp);
}
static void showEditor(HWND owner, bool rename, int initialSection) {
    if (!IsWindowEnabled(owner)) {
        auto popup=GetLastActivePopup(owner);
        if (popup!=owner) {
            if (IsIconic(popup)) ShowWindow(popup,SW_RESTORE);
            SetForegroundWindow(popup);
        }
        return;
    }
    auto *e = new Editor;
    e->owner = owner;
    e->rename = rename;
    e->initialSection = initialSection;
    RECT r;
    GetWindowRect(owner, &r);
    HWND w = CreateWindowExW(WS_EX_CONTROLPARENT, L"xst-editor",
                             rename ? L"标签名称" : L"xst 设置",
                             WS_OVERLAPPEDWINDOW & ~(rename ? WS_MAXIMIZEBOX : 0),
                             r.left + dip(owner, 24), r.top + dip(owner, 24), dip(owner, rename ? 380 : 776),
                             dip(owner, rename ? 220 : 560), owner, nullptr, instance, e);
    if (w) {
        // Install the fade subclass after WinUI's title bar so the shared
        // frame handler gets first access to WM_NCCALCSIZE.
        prepareInitialFrame(w);
        EnableWindow(owner, FALSE);
        ShowWindow(w, SW_SHOW);
        e->view->reveal();
    }
}
static void contextMenu(HWND w, POINT screen) {
    auto *ws = reinterpret_cast<Workspace *>(GetWindowLongPtrW(w, GWLP_USERDATA));
    if (!ws || ws->pages.empty()) return;
    Node *target;
    if (screen.x == -1 && screen.y == -1) {
        target = find(ws->page().root, ws->page().active)->get();
        screen = {target->bounds.left + dip(w, 10), target->bounds.top + dip(w, 10)};
        ClientToScreen(w, &screen);
    } else {
        POINT client = screen;
        ScreenToClient(w, &client);
        target = at(ws->page().root.get(), client.x, client.y);
        if (!target || !target->pane) return;
    }
    auto paneId = target->pane->id;
    bool hasRemoteFiles = target->pane->remote && !target->pane->interactiveSftp;
    ws->focusPane(paneId);
    std::wstring error;
    auto hosts=remoteHosts(error);
    ScreenToClient(w,&screen);
    ws->toolbar->showPaneMenu(screen,hasRemoteFiles,hosts,error,[w,paneId,hosts](int choice) {
        if (!IsWindow(w)) return;
        auto ws=reinterpret_cast<Workspace*>(GetWindowLongPtrW(w,GWLP_USERDATA));
        if(!ws || !ws->focusPane(paneId)) return;
        if(choice>=ActionCount && size_t(choice-ActionCount)<hosts.size()) ws->connectHere(hosts[choice-ActionCount]);
        else if(choice>=0 && choice<ActionCount) ws->action(choice);
    });
}
static HWND trayHost;
static std::vector<HWND> hiddenTerminals;
static constexpr UINT TrayCallback = WM_APP + 9;
// Each process keeps its own sessions. Only the mutex owner registers with Explorer.
static HANDLE trayElection;
static bool ownsTrayIcon;
static const std::wstring &trayGroup() {
    // UI tests run on the interactive desktop alongside the user's real tray group.
    static const auto group=[] {
        std::wstring result=L"xst.tray.group.1";
        const wchar_t *testId=_wgetenv(L"XST_TEST_TRAY_SCOPE");
        GUID id{};
        if(testId && wcslen(testId)==38 && SUCCEEDED(CLSIDFromString(testId,&id))) result+=testId;
        return result;
    }();
    return group;
}
// Retire a closing window from the group before destroying it. Two processes
// closing concurrently must agree on which one keeps the final session.
static bool keepLastTerminal(HWND window) {
    static const auto mutexName = std::wstring(L"Local\\xst.close.") + trayGroup();
    HANDLE mutex = CreateMutexW(nullptr,FALSE,mutexName.c_str());
    if (!mutex) return true;
    DWORD wait = WaitForSingleObject(mutex,INFINITE);
    bool last = true;
    if (wait == WAIT_OBJECT_0 || wait == WAIT_ABANDONED) {
        HWND other = nullptr;
        while ((other = FindWindowExW(nullptr,other,L"xst-terminal",nullptr))) {
            if (other != window && GetPropW(other,trayGroup().c_str())) {
                RemovePropW(window,trayGroup().c_str());
                last = false;
                break;
            }
        }
        ReleaseMutex(mutex);
    }
    CloseHandle(mutex);
    return last;
}
static constexpr UINT RestoreTrayGroup = WM_APP + 10, QuitTrayGroup = WM_APP + 11;
static constexpr UINT TraySettingsChanged = WM_APP + 12;
static void notifyTraySettingsChanged() {
    // Processes launched separately share the preference, including those
    // without a tray host while the icon is turned off.
    std::set<DWORD> seen{GetCurrentProcessId()};
    for (HWND w=nullptr;(w=FindWindowExW(nullptr,w,L"xst-terminal",nullptr));) {
        DWORD pid=0;
        GetWindowThreadProcessId(w,&pid);
        if (GetPropW(w,trayGroup().c_str()) && seen.insert(pid).second)
            PostMessageW(w,TraySettingsChanged,0,0);
    }
}
static NOTIFYICONDATAW trayData() {
    NOTIFYICONDATAW data{sizeof(data)};
    data.hWnd = trayHost;
    data.uID = 1;
    return data;
}
static bool createTrayIcon(HWND terminal) {
    auto data = trayData();
    data.uFlags = NIF_ICON | NIF_MESSAGE | NIF_TIP | NIF_SHOWTIP;
    data.uCallbackMessage = TrayCallback;
    data.hIcon = reinterpret_cast<HICON>(SendMessageW(terminal, WM_GETICON, ICON_SMALL, 0));
    wcscpy_s(data.szTip, L"xst · 恢复终端窗口");
    if (!Shell_NotifyIconW(NIM_ADD, &data)) return false;
    data.uVersion = NOTIFYICON_VERSION_4;
    Shell_NotifyIconW(NIM_SETVERSION, &data);
    return true;
}
static bool joinTray(HWND terminal) {
    if (ownsTrayIcon) return true;
    DWORD result = WaitForSingleObject(trayElection,0);
    if (result == WAIT_TIMEOUT) return true;
    if (result != WAIT_OBJECT_0 && result != WAIT_ABANDONED) return false;
    ownsTrayIcon = createTrayIcon(terminal);
    if (!ownsTrayIcon) ReleaseMutex(trayElection);
    return ownsTrayIcon;
}
static void notifyTrayGroup(UINT message) {
    std::vector<HWND> peers;
    HWND peer=nullptr;
    while ((peer=FindWindowExW(nullptr,peer,L"xst-tray",trayGroup().c_str())))
        if (peer!=trayHost) peers.push_back(peer);
    for (auto target:peers) PostMessageW(target,message,0,0);
    SendMessageW(trayHost,message,0,0);
}
static void clearTray() {
    if (!trayHost) return;
    KillTimer(trayHost,1);
    if (ownsTrayIcon) {
        auto data = trayData();
        Shell_NotifyIconW(NIM_DELETE, &data);
        ReleaseMutex(trayElection);
        ownsTrayIcon=false;
    }
    if (trayElection) { CloseHandle(trayElection); trayElection=nullptr; }
    auto host = trayHost;
    trayHost = nullptr;
    DestroyWindow(host);
}
static HWND trayTerminal() {
    if (!hiddenTerminals.empty()) return hiddenTerminals.back();
    HWND first=nullptr;
    EnumThreadWindows(GetCurrentThreadId(),[](HWND w,LPARAM p)->BOOL {
        wchar_t cls[32]{}; GetClassNameW(w,cls,32);
        if(wcscmp(cls,L"xst-terminal")) return TRUE;
        *reinterpret_cast<HWND*>(p)=w;
        return FALSE;
    },reinterpret_cast<LPARAM>(&first));
    return first;
}
static void restoreTerminals() {
    HWND last = nullptr;
    for (auto w : hiddenTerminals) {
        ShowWindow(w, IsIconic(w) ? SW_RESTORE : SW_SHOW);
        last = w;
    }
    hiddenTerminals.clear();
    if (last) SetForegroundWindow(last);
    else if (auto w=trayTerminal(); w && ownsTrayIcon) { if(IsIconic(w)) ShowWindow(w,SW_RESTORE); SetForegroundWindow(w); }
}
void closeTerminalWindows() {
    EnumThreadWindows(GetCurrentThreadId(), [](HWND window, LPARAM) -> BOOL {
        wchar_t cls[64]{};
        GetClassNameW(window,cls,64);
        if (!wcscmp(cls,L"xst-terminal")) PostMessageW(window,WM_CLOSE,1,0);
        return TRUE;
    },0);
}
static void requestQuit(HWND owner) {
    std::wstring programs;
    EnumThreadWindows(GetCurrentThreadId(), [](HWND w, LPARAM data) -> BOOL {
        wchar_t cls[32]{};
        GetClassNameW(w, cls, 32);
        if (!wcscmp(cls, L"xst-terminal")) {
            auto ws = reinterpret_cast<Workspace *>(GetWindowLongPtrW(w, GWLP_USERDATA));
            if (ws) *reinterpret_cast<std::wstring *>(data) += ws->runningPrograms();
        }
        return TRUE;
    }, reinterpret_cast<LPARAM>(&programs));
    if (programs.empty()) return closeTerminalWindows();
    if (!IsWindowVisible(owner)) restoreTerminals();
    auto detail = L"退出可能会中断以下程序。\n" + programs;
    confirmAppAction(owner, L"退出 xst？", detail.c_str(), L"仍然退出",
        [](bool accepted) { if (accepted) closeTerminalWindows(); });
}
static LRESULT CALLBACK trayProc(HWND w, UINT m, WPARAM wp, LPARAM lp) {
    static const UINT taskbarCreated = RegisterWindowMessageW(L"TaskbarCreated");
    if (m==RestoreTrayGroup) { restoreTerminals(); return 0; }
    if (m==QuitTrayGroup) {
        if (auto target = trayTerminal()) requestQuit(target);
        return 0;
    }
    if (m==WM_TIMER && wp==1 && !ownsTrayIcon) {
        if (auto target=trayTerminal(); target && !joinTray(target) && !hiddenTerminals.empty()) restoreTerminals();
        return 0;
    }
    if (m == taskbarCreated && ownsTrayIcon) {
        if (auto target=trayTerminal(); target && !createTrayIcon(target)) {
            ownsTrayIcon=false;
            ReleaseMutex(trayElection);
            if (!hiddenTerminals.empty()) restoreTerminals();
        }
        return 0;
    }
    if (m == TrayCallback && ownsTrayIcon) {
        UINT event = LOWORD(lp);
        if (event == NIN_SELECT || event == NIN_KEYSELECT || event == WM_LBUTTONUP) {
            notifyTrayGroup(RestoreTrayGroup);
        } else if (event == WM_CONTEXTMENU || event == WM_RBUTTONUP) {
            POINT point;
            GetCursorPos(&point);
            auto menu = CreatePopupMenu();
            AppendMenuW(menu, MF_STRING, 1, L"恢复终端窗口");
            AppendMenuW(menu, MF_STRING, 100+Tab, L"新建标签页");
            AppendMenuW(menu, MF_STRING, 100+Window, L"新建窗口");
            AppendMenuW(menu, MF_STRING, 100+Settings, L"设置");
            AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
            AppendMenuW(menu, MF_STRING, 2, L"退出 xst");
            SetForegroundWindow(w);
            auto choice = TrackPopupMenu(menu, TPM_RETURNCMD | TPM_RIGHTBUTTON, point.x, point.y, 0, w, nullptr);
            DestroyMenu(menu);
            if (choice==1) notifyTrayGroup(RestoreTrayGroup);
            if (choice==2) notifyTrayGroup(QuitTrayGroup);
            if (choice==100+Window) newWindow();
            if (choice==100+Tab || choice==100+Settings) {
                HWND target=trayTerminal();
                if (!target) return 0;
                std::erase(hiddenTerminals,target);
                ShowWindow(target,IsIconic(target)?SW_RESTORE:SW_SHOW);
                SetForegroundWindow(target);
                PostMessageW(target,WM_COMMAND,choice,0);
            }
        }
        return 0;
    }
    return DefWindowProcW(w,m,wp,lp);
}
static bool ensureTray(HWND window) {
    if (!trayHost) {
        trayHost = CreateWindowExW(WS_EX_TOOLWINDOW,L"xst-tray",trayGroup().c_str(),WS_POPUP,0,0,0,0,nullptr,nullptr,instance,nullptr);
        if (!trayHost) return false;
        trayElection=CreateMutexW(nullptr,FALSE,(std::wstring(L"Local\\xst.tray.owner.1")+trayGroup().substr(wcslen(L"xst.tray.group.1"))).c_str());
        if (!trayElection || !SetTimer(trayHost,1,500,nullptr)) { clearTray(); return false; }
    }
    // Keep the timer alive if Explorer is still starting.
    return joinTray(window);
}
static void syncTray(HWND window) {
    if (config.at(L"tray-icon")!=L"true") {
        if (!hiddenTerminals.empty()) restoreTerminals();
        clearTray();
        return;
    }
    if (ownsTrayIcon) {
        auto data=trayData();
        data.uFlags=NIF_ICON;
        data.hIcon=reinterpret_cast<HICON>(SendMessageW(window,WM_GETICON,ICON_SMALL,0));
        Shell_NotifyIconW(NIM_MODIFY,&data);
    } else ensureTray(window);
}
static bool hideTerminal(HWND window) {
    if (!ensureTray(window)) return false;
    if (std::find(hiddenTerminals.begin(),hiddenTerminals.end(),window) == hiddenTerminals.end())
        hiddenTerminals.push_back(window);
    ShowWindow(window,SW_HIDE);
    return true;
}
static int windows = 0;
static void updateDirectoryHover(HWND window, Workspace *ws, POINT point, bool ctrl) {
    if (ws->pages.empty()) return;
    visit(ws->page().root.get(), [&](Node *n) {
        int px = point.x - n->bounds.left - ws->pad, py = point.y - n->contentTop;
        bool over = ctrl && inside(n->bounds,point.x,point.y) && px >= 0 && py >= 0;
        if (xst_directory_hover(n->pane->grid, over ? py/ws->ch : -1, over ? px/ws->cw : -1))
            InvalidateRect(window,&n->bounds,FALSE);
    });
}
static const char *linkAtPoint(Workspace *ws, Node *n, POINT pt, bool &web) {
    if (!n || !n->pane) return nullptr;
    int x = pt.x - n->bounds.left - ws->pad, y = pt.y - n->contentTop;
    if (x < 0 || y < 0) return nullptr;
    auto url = xst_web_at(n->pane->grid, y/ws->ch, x/ws->cw);
    web = url != nullptr;
    return web || n->pane->remote ? url : xst_directory_at(n->pane->grid, y/ws->ch, x/ws->cw);
}
static LRESULT CALLBACK windowProc(HWND w, UINT m, WPARAM wp, LPARAM lp) {
    if (m == WM_GETMINMAXINFO) {
        auto limits = reinterpret_cast<MINMAXINFO *>(lp);
        limits->ptMinTrackSize = {dip(w,540), dip(w,320)};
        return 0;
    }
    auto ws = reinterpret_cast<Workspace *>(GetWindowLongPtr(w, GWLP_USERDATA));
    if (m == WM_NCCREATE) {
        ws = new Workspace;
        ws->hwnd = w;
        SetWindowLongPtr(w, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(ws));
        return DefWindowProcW(w, m, wp, lp);
    }
    if (!ws)
        return DefWindowProcW(w, m, wp, lp);
    int x = GET_X_LPARAM(lp), y = GET_Y_LPARAM(lp);
    switch (m) {
    case FinishPaneTitle:
        if (wp==ws->editorToken) ws->finishPaneTitle(lp!=IDCANCEL,lp!=0);
        return 0;
    case WM_DROPFILES: {
        HDROP drop = reinterpret_cast<HDROP>(wp);
        POINT point{};
        Node *target = DragQueryPoint(drop, &point) && !ws->pages.empty()
            ? at(ws->page().root.get(), point.x, point.y) : nullptr;
        if (target && target->pane) {
            const Pane &pane = *target->pane;
            bool cmd = !pane.remote && StrStrIW(pane.shell.c_str(), L"cmd.exe");
            std::wstring paths;
            UINT count = DragQueryFileW(drop, 0xFFFFFFFF, nullptr, 0);
            for (UINT i = 0; i < count; ++i) {
                UINT length = DragQueryFileW(drop, i, nullptr, 0);
                std::wstring path(length + 1, L'\0');
                if (!length || DragQueryFileW(drop, i, path.data(), length + 1) != length) { paths.clear(); break; }
                path.resize(length);
                if (std::any_of(path.begin(), path.end(), [](wchar_t c) { return c < 32 || c == 127; })) { paths.clear(); break; }
                if (!paths.empty()) paths += L' ';
                bool plain = std::all_of(path.begin(), path.end(), [&](wchar_t c) {
                    return IsCharAlphaNumericW(c) || wcschr(L"/._-:", c) ||
                           (!pane.remote && c == L'\\');
                });
                if (plain) {
                    paths += path;
                } else if (pane.remote && !pane.interactiveSftp) {
                    for (wchar_t c : path) {
                        if (c < 128 && !IsCharAlphaNumericW(c) && !wcschr(L"/._-:", c)) paths += L'\\';
                        paths += c;
                    }
                } else if (cmd || pane.interactiveSftp) {
                    if (cmd && path.find_first_of(L"%!") != path.npos) { paths.clear(); break; }
                    paths += L'\"' + path + L'\"';
                } else {
                    paths += L'\'';
                    for (wchar_t c : path) {
                        if (!pane.remote && (c == L'\'' || c == 0x2018 || c == 0x2019 || c == 0x201a || c == 0x201b)) paths += L'\'';
                        paths += c;
                    }
                    paths += L'\'';
                }
            }
            if (!paths.empty() && ws->focusPane(pane.id)) {
                uint32_t cx, cy;
                auto text = utf8(paths);
                if (xst_cursor(pane.grid, &cx, &cy) & 4) text = "\033[200~" + text + "\033[201~";
                ws->input(text);
            }
        }
        DragFinish(drop);
        return 0;
    }
    case WM_CREATE: {
        windows++;
        SetPropW(w,trayGroup().c_str(),reinterpret_cast<HANDLE>(1));
        DragAcceptFiles(w, TRUE);

        try {
            ws->toolbar = makeWindowBar(
                w, [ws](size_t i) { ws->activate(i); },
                [ws](size_t from, size_t to) {
                    auto page = std::move(ws->pages[from]);
                    ws->pages.erase(ws->pages.begin() + from);
                    ws->pages.insert(ws->pages.begin() + to, std::move(page));
                },
                [w](int action) { PostMessage(w, WM_COMMAND, 100 + action, 0); });
            ws->toolbar->renameTab = [ws](size_t i, std::wstring name) {
                if (i >= ws->pages.size()) return;
                ws->pages[i].name = std::move(name);
                ws->tabText(i);
                ws->layout();
            };
            ws->toolbar->closeTab = [ws](size_t i) { ws->requestClose(i); };
        } catch (...) {
            return -1;
        }
        ws->apply();
        auto create = reinterpret_cast<const CREATESTRUCTW *>(lp);
        ws->addTab(nullptr, false, static_cast<const wchar_t *>(create->lpCreateParams));
        SetTimer(w, 1, 24, nullptr);
        SetTimer(w, 2, 5000, nullptr);
        return 0;
    }
    case TraySettingsChanged: {
        auto updated=loadSettings();
        config[L"tray-icon"]=updated.at(L"tray-icon");
        config[L"close-behavior"]=updated.at(L"close-behavior");
        syncTray(w);
        return 0;
    }
    case Refresh:
    case WM_SETTINGCHANGE:
    case WM_THEMECHANGED:
        if (ws->toolbar) {
            ws->apply();
            ws->tabText(ws->index);
            refreshAppPanel(w,config);
            syncTray(w);
        }
        return 0;
    case WM_DPICHANGED: {
        auto r = reinterpret_cast<RECT *>(lp);
        SetWindowPos(w, nullptr, r->left, r->top, r->right - r->left, r->bottom - r->top, SWP_NOZORDER);
        ws->apply();
        return 0;
    }
    case ToolLayoutChanged:
        if (lp && (wp==ResourceMonitor || wp==OtpCodes)) {
            if (!ws->tools.contains(int(wp))) ws->toggleTool(int(wp));
            else {
                ws->arrangeTools(int(wp));
                ws->tools.at(int(wp))->reveal();
            }
        } else ws->arrangeTools(int(wp));
        return 0;
    case WM_ENTERSIZEMOVE:
        ws->sizingWindow = true;
        if (ws->glass.chain && ws->toolbar) {
            setResizeRegion(w, true, ws->resizeRegion);
            ws->layout();
            UpdateWindow(w);
        }
        break;
    case WM_EXITSIZEMOVE:
        ws->sizingWindow = false;
        if (ws->toolbar && !IsIconic(w)) {
            ws->layout();
            UpdateWindow(w);
        }
        setResizeRegion(w, false, ws->resizeRegion);
        break;
    case WM_SIZE:
        ws->cancelPaneMove();
        if (wp != SIZE_MINIMIZED && ws->toolbar) {
            ws->layout();
            if (ws->sizingWindow) UpdateWindow(w);
        }
        return 0;
    case TextStore::Committed:
        if (!ws->pages.empty()) ws->page().active->drainText();
        return 0;
    case Session::OutputReady:
        // Coalesce all panes at paint priority so continuous output cannot starve input.
        // The regular timer still drains hidden windows and handles process exit.
        if (!ws->outputPending) {
            ws->outputPending = true;
            RedrawWindow(w, nullptr, nullptr, RDW_INTERNALPAINT);
        }
        return 0;
    case WM_PAINT: {
        if (ws->outputPending) {
            ws->tick();
            ws->positionInput();
        }
        if (!GetUpdateRect(w, nullptr, FALSE)) return 0;
        PAINTSTRUCT ps;
        BeginPaint(w, &ps);
        ws->paint();
        EndPaint(w, &ps);
        return 0;
    }
    case WM_ERASEBKGND:
        return 1;
    case WM_CONTEXTMENU:
        contextMenu(w, {x, y});
        return 0;
    case WM_COMMAND:
        if (!lp && ws->findBar) {
            switch(LOWORD(wp)) {
            case FindCloseBar: ws->closeFind(); return 0;
            case FindPrev: case FindNext: ws->updateFind(LOWORD(wp)==FindPrev?-1:1); return 0;
            case FindReturn: SetFocus(w); return 0;
            }
        }
        if (!lp) {
            switch (LOWORD(wp)) {
            case MenuCloseWindow: PostMessageW(w, WM_CLOSE, 0, 0); return 0;
            case 100+CloseTab: ws->requestClose(ws->index); return 0;
            case 100+MinimizeWindow: ShowWindow(w, SW_MINIMIZE); return 0;
            case 100+QuitApp:
                requestQuit(w);
                return 0;
            case 100+NextMatch:
            case 100+PreviousMatch:
                if (ws->findBar) ws->updateFind(LOWORD(wp)==100+NextMatch ? 1 : -1);
                else ws->showFind();
                return 0;
            case MenuMaximize: ShowWindow(w, IsZoomed(w) ? SW_RESTORE : SW_MAXIMIZE); return 0;
            case 100+LargerFont:
            case 100+SmallerFont: {
                auto updated = config;
                int delta = LOWORD(wp) == 100+LargerFont ? 1 : -1;
                updated[L"size"] = std::to_wstring(std::clamp(_wtoi(config[L"size"].c_str()) + delta, 6, 72));
                if (saveSettings(updated)) {
                    config = std::move(updated);
                    EnumThreadWindows(GetCurrentThreadId(), refreshWindow, 0);
                }
                return 0;
            }
            case MenuShortcuts: showEditor(w, false, 3); return 0;
            case MenuAbout: showHelpWindow(w,false,config); return 0;
            case MenuCheckUpdate: showHelpWindow(w,true,config); return 0;
            }
        }
        if (!lp && LOWORD(wp) >= 100 && LOWORD(wp) < 100 + ActionCount)
            ws->action(LOWORD(wp) - 100);
        return 0;
    case WM_DWMCOLORIZATIONCOLORCHANGED:
        applyWindowIcons(w);
        return 0;
    case WM_TIMER: {
        if(wp==2) {
            if(config.at(L"appIcon")==L"classic") {
                auto old=SendMessageW(w,WM_GETICON,ICON_SMALL,0);
                applyWindowIcons(w);
                auto icon=SendMessageW(w,WM_GETICON,ICON_SMALL,0);
                if(old!=icon && ownsTrayIcon && trayTerminal()==w) {
                    auto data=trayData();data.uFlags=NIF_ICON;data.hIcon=reinterpret_cast<HICON>(icon);
                    Shell_NotifyIconW(NIM_MODIFY,&data);
                }
            }
            return 0;
        }
        UINT interval = GetCaretBlinkTime();
        if (ws->lift.started || ws->panePreview.started) InvalidateRect(w,nullptr,FALSE);
        bool lit = config[L"cursor-blink"] != L"true" || !interval || interval == INFINITE ||
                   !(GetTickCount64() / interval % 2);
        if (lit != ws->cursorLit) {
            ws->cursorLit = lit;
            if (GetFocus() == w)
                InvalidateRect(w, nullptr, FALSE);
        }
        ws->tick();
        ws->updateTools();
        ws->scrollDragSelection();
        ws->positionInput();
        return 0;
    }
    case WM_SETFOCUS:
        if (!ws->pages.empty() && ws->page().completed) {
            ws->page().completed = false;
            ws->tabText(ws->index);
        }
        ws->focusInput();
        InvalidateRect(w, nullptr, FALSE);
        return 0;
    case WM_KILLFOCUS:
        ws->cancelPaneMove();
        updateDirectoryHover(w, ws, {}, false);
        InvalidateRect(w, nullptr, FALSE);
        return 0;
    case WM_SETCURSOR: {
        if (LOWORD(lp) != HTCLIENT || ws->pages.empty()) break;
        POINT pt;
        if (!GetCursorPos(&pt) || !ScreenToClient(w, &pt)) break;
        updateDirectoryHover(w, ws, pt, (GetKeyState(VK_CONTROL) & 0x8000) != 0);
        auto hit = ws->divider ? ws->divider : at(ws->page().root.get(), pt.x, pt.y);
        if (ws->lift.active || inside(ws->paneGrip(hit),pt.x,pt.y)) {
            SetCursor(LoadCursorW(nullptr,IDC_SIZEALL));
            return TRUE;
        }
        bool web = false;
        if ((GetKeyState(VK_CONTROL) & 0x8000) && linkAtPoint(ws,hit,pt,web)) {
            SetCursor(LoadCursorW(nullptr, IDC_HAND));
            return TRUE;
        }
        if (!hit || hit->pane) break;
        SetCursor(LoadCursorW(nullptr, hit->side ? IDC_SIZEWE : IDC_SIZENS));
        return TRUE;
    }
    case WM_LBUTTONDOWN:
    case WM_LBUTTONDBLCLK: {
        if (ws->pages.empty())
            break;
        ws->finishPaneTitle(true,false);
        Node *n = at(ws->page().root.get(), x, y);
        if (!n)
            break;
        SetFocus(w);
        if (m == WM_LBUTTONDOWN && (wp & MK_CONTROL) && n->pane) {
            bool web = false;
            const char *link = linkAtPoint(ws,n,{x,y},web);
            if (link) {
                auto path = wide(link, static_cast<int>(strlen(link)));
                if (web) {
                    ShellExecuteW(w, L"open", path.c_str(), nullptr, nullptr, SW_SHOWNORMAL);
                    return 0;
                }
                std::error_code ec;
                if (std::filesystem::is_directory(path, ec)) {
                    ShellExecuteW(w, L"explore", path.c_str(), nullptr, nullptr, SW_SHOWNORMAL);
                    return 0;
                }
            }
        }
        SetCapture(w);
        if (!n->pane) {
            ws->divider = n;
            ws->dividerGrabOffset = n->side ? x - n->a->bounds.right : y - n->a->bounds.bottom;
            SetCursor(LoadCursorW(nullptr, n->side ? IDC_SIZEWE : IDC_SIZENS));
        } else {
            auto &p = *n->pane;
            ws->page().active = &p;
            ws->focusInput();
            ws->tabText(ws->index);
            if (inside(ws->paneGrip(n),x,y)) {
                if (m==WM_LBUTTONDBLCLK) {
                    ReleaseCapture();
                    ws->editPaneTitle();
                    return 0;
                }
                if (ws->page().root->pane) {ReleaseCapture();return 0;}
                ws->pressedPane=p.id;
                ws->lift.source=n->bounds;
                ws->lift.grab=ws->lift.pointer={x,y};
                InvalidateRect(w,nullptr,FALSE);
                return 0;
            }
            if (auto thumb = ws->scrollThumb(n); thumb && x >= n->bounds.right - ws->pad) {
                ws->scrollDragPane = p.id;
                bool onThumb = y >= thumb->top && y < thumb->top + thumb->height;
                ws->thumbGrabOffset = onThumb ? y - thumb->top : thumb->height / 2;
                if (!onThumb) ws->dragThumb(n, y);
                InvalidateRect(w, &n->bounds, FALSE);
                return 0;
            }
            uint32_t local = ws->hit(n, x, y);
            uint64_t origin = xst_viewport_origin(p.grid);
            p.head = p.anchor = origin + local;
            ws->selectionMoved = false;
            ws->dragPoint = {x, y};
            ws->selecting = true;
            if (m == WM_LBUTTONDBLCLK) {
                uint32_t start, end;
                if (xst_word_range(p.grid, local / (p.cols + 1), local % (p.cols + 1), &start, &end)) {
                    p.anchor = origin + start;
                    p.head = origin + end;
                    if (p.remote) ws->action(Copy);
                }
                ws->selecting = false;
            }
        }
        InvalidateRect(w, nullptr, FALSE);
        return 0;
    }
    case WM_MOUSELEAVE:
    case WM_MOUSEMOVE: {
        if (ws->pressedPane) {
            if (m==WM_MOUSEMOVE) ws->movePaneAt(x,y,false);
            return 0;
        }
        if (!ws->pages.empty()) {
            if (m == WM_MOUSEMOVE) {
                TRACKMOUSEEVENT track{sizeof(TRACKMOUSEEVENT), TME_LEAVE, w, 0};
                TrackMouseEvent(&track);
            }
            updateDirectoryHover(w, ws, {x,y}, m == WM_MOUSEMOVE && (wp & MK_CONTROL));
        }
        if (m == WM_MOUSELEAVE) return 0;
        if (ws->scrollDragPane && !ws->pages.empty()) {
            auto &page = ws->page();
            if (page.active->id == ws->scrollDragPane)
                ws->dragThumb(find(page.root, page.active)->get(), y);
            return 0;
        }
        if (ws->divider) {
            Node *n = ws->divider;
            RECT r = n->bounds;
            int span = n->side ? r.right - r.left : r.bottom - r.top;
            if (span > 0)
                n->ratio = std::clamp(double((n->side ? x - r.left : y - r.top) - ws->dividerGrabOffset) / span, .05, .95);
            // The window and tab strip keep their size throughout a divider drag.
            RECT content = ws->page().root->bounds;
            ws->layoutNode(ws->page().root.get(), content);
            ws->layoutFind();
            InvalidateRect(w, &content, FALSE);
            UpdateWindow(w);
        } else if (ws->selecting && !ws->pages.empty()) {
            auto n = find(ws->page().root, ws->page().active);
            ws->dragPoint = {x, y};
            ws->selectionMoved = true;
            ws->page().active->head = xst_viewport_origin(ws->page().active->grid) + ws->hit(n->get(), x, y);
            InvalidateRect(w, nullptr, FALSE);
        }
        return 0;
    }
    case WM_LBUTTONUP:
        if (ws->pressedPane) {
            ws->movePaneAt(x,y,true);
            return 0;
        }
        if (ws->selecting && !ws->pages.empty() && ws->page().active->remote)
            ws->action(Copy);
        ReleaseCapture();
        [[fallthrough]];
    case WM_CAPTURECHANGED:
        ws->cancelPaneMove();
        if (ws->scrollDragPane) InvalidateRect(w, nullptr, FALSE);
        ws->scrollDragPane = 0;
        ws->selecting = false;
        if (ws->divider) {
            ws->divider = nullptr;
            if (!ws->pages.empty()) ws->layout();
        }
        return 0;
    case WM_CANCELMODE:
        ws->cancelPaneMove();
        break;
    case WM_MOUSEWHEEL:
        if (!ws->pages.empty()) {
            POINT pt{x, y};
            ScreenToClient(w, &pt);
            auto n = at(ws->page().root.get(), pt.x, pt.y);
            if (ws->selecting) n = find(ws->page().root, ws->page().active)->get();
            if (n && n->pane && xst_scroll(n->pane->grid, GET_WHEEL_DELTA_WPARAM(wp) > 0 ? 3 : -3)) {
                if (ws->selecting) n->pane->head = xst_viewport_origin(n->pane->grid) + ws->hit(n, pt.x, pt.y);
                else n->pane->anchor = n->pane->head = 0;
                InvalidateRect(w, &n->bounds, FALSE);
            }
        }
        return 0;
    case WM_KEYDOWN:
    case WM_SYSKEYDOWN: {
        if (ws->pages.empty())
            break;
        uint32_t cx, cy;
        auto flags = xst_cursor(ws->page().active->grid, &cx, &cy);
        if (wp >= VK_F1 && wp <= VK_F12) {
            static const char *functionKeys[] = {"\033OP",   "\033OQ",   "\033OR",   "\033OS",
                                                 "\033[15~", "\033[17~", "\033[18~", "\033[19~",
                                                 "\033[20~", "\033[21~", "\033[23~", "\033[24~"};
            ws->input(functionKeys[wp - VK_F1]);
            return 0;
        }
        char arrow = wp == VK_LEFT    ? 'D'
                     : wp == VK_RIGHT ? 'C'
                     : wp == VK_UP    ? 'A'
                     : wp == VK_DOWN  ? 'B'
                     : wp == VK_HOME  ? 'H'
                     : wp == VK_END   ? 'F'
                                      : 0;
        if (arrow) {
            ws->input(std::string("\033") + (flags & 2 ? "O" : "[") + arrow);
            return 0;
        }
        switch (wp) {
        case VK_DELETE:
            ws->input("\033[3~");
            return 0;
        case VK_INSERT:
            ws->input("\033[2~");
            return 0;
        case VK_PRIOR:
            ws->input("\033[5~");
            return 0;
        case VK_NEXT:
            ws->input("\033[6~");
            return 0;
        }
        break;
    }
    case WM_IME_STARTCOMPOSITION:
        ws->ime();
        break;
    case WM_IME_CHAR:
        SendMessageW(w, WM_CHAR, wp, lp);
        return 0;
    case WM_CHAR:
    case WM_SYSCHAR: {
        if (m == WM_SYSCHAR && (wp == 't' || wp == 'T')) {
            contextMenu(w, {-1, -1});
            return 0;
        }
        wchar_t c = wchar_t(wp);
        if (c >= 0xd800 && c <= 0xdbff) {
            ws->surrogate = c;
            return 0;
        }
        std::wstring s;
        if (ws->surrogate) {
            s += ws->surrogate;
            ws->surrogate = 0;
        }
        s += c == 8 ? wchar_t(127) : c;
        ws->input((m == WM_SYSCHAR ? "\033" : "") + utf8(s));
        return 0;
    }
    case WM_QUERYENDSESSION:
        return TRUE;
    case WM_ENDSESSION:
        if (wp && (lp & ENDSESSION_CLOSEAPP)) PostMessageW(w, WM_CLOSE, 1, 0);
        return 0;
    case WM_CLOSE:
        if (!wp && !ws->pages.empty() && config.at(L"close-behavior") == L"tray" && keepLastTerminal(w)) {
            if (!hideTerminal(w)) showAppError(w,L"xst",L"无法创建托盘图标，终端仍保持打开。");
            return 0;
        }
        if (!wp && ws->warnClose(ws->runningPrograms(), [w] { PostMessageW(w, WM_CLOSE, 1, 0); })) return 0;
        break;
    case WM_DESTROY:
        ws->tools.clear();
        closeAppPanel(w);
        RemovePropW(w,trayGroup().c_str());
        std::erase(hiddenTerminals,w);
        if (windows==1) clearTray();
        if (textManager) {
            ComPtr<ITfDocumentMgr> old;
            textManager->AssociateFocus(w, nullptr, &old);
        }
        KillTimer(w, 1);
        if (--windows == 0)
            PostQuitMessage(0);
        return 0;
    case WM_NCDESTROY:
        SetWindowLongPtr(w, GWLP_USERDATA, 0);
        delete ws;
        break;
    }
    return DefWindowProcW(w, m, wp, lp);
}
static HWND newWindow(std::wstring directory) {
    HWND w = CreateWindowExW(0, L"xst-terminal", L"xst", WS_OVERLAPPEDWINDOW, CW_USEDEFAULT,
                             CW_USEDEFAULT, 960, 600, nullptr, nullptr, instance, directory.data());
    if (w) {
        ShowWindow(w, SW_SHOW);
        syncTray(w);
    }
    return w;
}
static const wchar_t *terminalType(const wchar_t *database) {
    if (database && *database) {
        const std::filesystem::path root(database);
        if (root.is_absolute()) {
            for (const wchar_t *bucket : {L"x", L"78"}) {
                std::error_code error;
                const auto path = root / bucket / L"xterm-xst";
                if (std::filesystem::is_regular_file(path, error) &&
                    std::ifstream(path, std::ios::binary).peek() != std::char_traits<char>::eof())
                    return L"xterm-xst";
            }
        }
    }
    return L"xterm-256color";
}
static std::wstring launchDirectory() {
    STARTUPINFOW startup{sizeof startup};
    GetStartupInfoW(&startup);
    int argc = 0;
    auto argv = CommandLineToArgvW(GetCommandLineW(), &argc);
    std::filesystem::path directory;
    std::error_code ec;
    // Explorer supplies the current folder. Older xst shortcuts used the install folder.
    if (argc == 1 && !(startup.dwFlags & STARTF_TITLEISLINKNAME))
        directory = std::filesystem::current_path(ec);
    else if (argc == 2 && *argv[1])
        directory = std::filesystem::absolute(argv[1], ec);
    LocalFree(argv);
    return ec ? std::wstring{} : directory.wstring();
}
int WINAPI wWinMain(HINSTANCE h, HINSTANCE, PWSTR, int) {
    if (auto auth = sftpAskpassMode()) return *auth;
    auto directory = launchDirectory();
    // Only the shell inherits the folder. Don't lock it or search it for executables.
    wchar_t system[MAX_PATH];
    auto length = GetSystemDirectoryW(system, MAX_PATH);
    if (!length || length >= MAX_PATH || !SetCurrentDirectoryW(system)) return 1;
    instance = h;
    SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    SetEnvironmentVariableW(L"TERM", terminalType(_wgetenv(L"TERMINFO")));
    SetEnvironmentVariableW(L"TERM_PROGRAM", L"xst");
    SetEnvironmentVariableW(L"COLORTERM", L"truecolor");
    if (FAILED(OleInitialize(nullptr)))
        return 1;
    INITCOMMONCONTROLSEX controls{sizeof controls, ICC_TAB_CLASSES | ICC_LISTVIEW_CLASSES};
    InitCommonControlsEx(&controls);
    if (FAILED(D2D1CreateFactory(D2D1_FACTORY_TYPE_SINGLE_THREADED, d2d.GetAddressOf())) ||
        FAILED(DWriteCreateFactory(DWRITE_FACTORY_TYPE_SHARED, __uuidof(IDWriteFactory),
                                   reinterpret_cast<IUnknown **>(dw.GetAddressOf()))))
        return 1;
    CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&wic));
    WNDCLASSW wc{};
    wc.lpfnWndProc = windowProc;
    wc.hInstance = h;
    wc.lpszClassName = L"xst-terminal";
    wc.hIcon = LoadIconW(h, MAKEINTRESOURCEW(XST_ICON_CURSOR_CAT));
    wc.style = CS_DBLCLKS;
    wc.hCursor = LoadCursor(nullptr, IDC_IBEAM);
    RegisterClassW(&wc);
    wc.lpszClassName = L"xst-tray";
    wc.lpfnWndProc = trayProc;
    RegisterClassW(&wc);
    wc.lpszClassName = L"xst-editor";
    wc.lpfnWndProc = editorProc;
    wc.hCursor = LoadCursor(nullptr, IDC_ARROW);
    wc.hbrBackground = static_cast<HBRUSH>(GetStockObject(BLACK_BRUSH));
    RegisterClassW(&wc);
    if (SUCCEEDED(CoCreateInstance(CLSID_TF_ThreadMgr, nullptr, CLSCTX_INPROC_SERVER,
                                   IID_PPV_ARGS(&textManager)))) {
        if (SUCCEEDED(textManager->Activate(&textClient)))
            textManager.As(&keyFilter);
        else
            textManager.Reset();
    }
    try {
        startWinUI();
    } catch (...) {
        showErrorDialog(nullptr,L"xst",L"需要 Windows 10 1809 或更高版本和 x64 Windows App Runtime 2.7。");
        return 1;
    }
    config = loadSettings();
    auto terminal = newWindow(std::move(directory));
    if (!terminal) return 1;
    std::error_code ec;
    auto storage = settingsPath().parent_path();
    if (!std::filesystem::exists(storage / L"ssh-hosts.json", ec) &&
        std::filesystem::is_regular_file(storage / L"ssh-hosts.txt", ec)) {
        std::wstring error;
        remoteHosts(error);
        if (!error.empty()) showAppError(terminal, L"远程主机", error.c_str());
    }
    if (!saved_layout::migrate())
        showAppError(terminal, L"布局", L"未能导入旧布局。原始 layout.txt 已保留。");
    MSG msg{};
    while (GetMessageW(&msg, nullptr, 0, 0) > 0) {
        HWND root = GetAncestor(msg.hwnd, GA_ROOT);
        wchar_t cls[64]{};
        GetClassNameW(root, cls, 64);
        if (!wcscmp(cls,L"xst-editor") && (msg.message==WM_KEYDOWN || msg.message==WM_SYSKEYDOWN)) {
            auto editor=reinterpret_cast<Editor*>(GetWindowLongPtr(root,GWLP_USERDATA));
            if (editor && editor->view && editor->view->captureShortcut(msg.wParam)) continue;
        }
        if (!wcscmp(cls,L"xst-terminal") && msg.wParam == VK_CONTROL &&
            (msg.message == WM_KEYDOWN || msg.message == WM_KEYUP)) {
            POINT pt;
            if (GetCursorPos(&pt) && WindowFromPoint(pt) == root)
                SendMessageW(root, WM_SETCURSOR, reinterpret_cast<WPARAM>(root), MAKELPARAM(HTCLIENT, WM_MOUSEMOVE));
        }
        bool terminalKey = !wcscmp(cls,L"xst-terminal") &&
                           (msg.message == WM_KEYDOWN || msg.message == WM_SYSKEYDOWN);
        auto ws = terminalKey ? reinterpret_cast<Workspace *>(GetWindowLongPtr(root,GWLP_USERDATA)) : nullptr;
        if (ws && ws->pressedPane && msg.wParam==VK_ESCAPE) {
            ws->cancelPaneMove();
            continue;
        }
        bool editingTitle = ws && (ws->paneEditor || (ws->toolbar && ws->toolbar->editingTitle())) && msg.hwnd != root;
        if (ws && !ws->pages.empty()) {
            // Resolve application bindings before the XAML island or TSF can consume punctuation.
            auto &pane=*ws->page().active;
            auto key=msg.wParam;
            if (key==VK_PROCESSKEY && GetKeyState(VK_CONTROL)<0 &&
                imeComma(ImmGetVirtualKey(msg.hwnd),msg.lParam))
                key=VK_OEM_COMMA;
            int id=shortcutAction(config,keyName(key),pane.anchor!=pane.head);
            bool inSearch=ws->findBar && ws->findBar->focused();
            // Resolve settings on the first keydown for every terminal focus
            // target, without a second, focus-dependent global hotkey path.
            if (id==Settings || (id>=0 && !editingTitle &&
                (!inSearch || id==NextMatch || id==PreviousMatch || id==FindOutput))) {
                bool once=id==Settings || id==Close || id==CloseTab || id==QuitApp ||
                          id==Tab || id==Window || id==Horizontal || id==Vertical || id==Paste;
                if (!once || !(msg.lParam & (1L << 30)))
                    SendMessageW(root,WM_COMMAND,100+id,0);
                continue;
            }
        }
        if (!wcscmp(cls,L"xst-sidebar-grip")) { DispatchMessageW(&msg); continue; }
        if (winuiMessage(msg)) continue;
        if (ws && !editingTitle && !(ws->findBar && ws->findBar->focused())) {
            if (ws && msg.wParam == VK_F6) {
                ws->toolbar->focus();
                continue;
            }
            if (ws && msg.wParam == VK_ESCAPE && msg.hwnd != root) {
                SetFocus(root);
                continue;
            }
        }
        if (keyFilter && !wcscmp(cls, L"xst-terminal") && msg.hwnd == root) {
            BOOL handled = FALSE;
            if (msg.message == WM_KEYDOWN &&
                SUCCEEDED(keyFilter->TestKeyDown(msg.wParam, msg.lParam, &handled)) && handled &&
                SUCCEEDED(keyFilter->KeyDown(msg.wParam, msg.lParam, &handled)) && handled)
                continue;
            if (msg.message == WM_KEYUP &&
                SUCCEEDED(keyFilter->TestKeyUp(msg.wParam, msg.lParam, &handled)) && handled &&
                SUCCEEDED(keyFilter->KeyUp(msg.wParam, msg.lParam, &handled)) && handled)
                continue;
        }
        TranslateMessage(&msg);
        DispatchMessageW(&msg);
    }
    keyFilter.Reset();
    if (textManager)
        textManager->Deactivate();
    textManager.Reset();
    wic.Reset();
    dw.Reset();
    d2d.Reset();
    stopWinUI();
    OleUninitialize();
    return int(msg.wParam);
}
