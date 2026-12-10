
#define NOMINMAX
#include "winui.hpp"
#include <windows.h>
#include <windowsx.h>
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
#include "icon_resources.h"
#include <tuple>
#include <type_traits>
#include "session.hpp"
#include "chrome.hpp"
#include "xst_core.h"
#include "../common/colors.h"
using Microsoft::WRL::ComPtr;
static ComPtr<ID2D1Factory> d2d;
static ComPtr<IDWriteFactory> dw;
static ComPtr<IWICImagingFactory> wic;
static ComPtr<ITfThreadMgr> textManager;
static ComPtr<ITfKeystrokeMgr> keyFilter;
static TfClientId textClient;
static Values config;
static HINSTANCE instance;
constexpr UINT Refresh = WM_APP + 1;
static HWND newWindow();
static void showEditor(HWND owner, bool rename, bool remotePage = false);

static void applyWindowIcons(HWND window) {
    struct DestroyLoadedIcon {
        void operator()(HICON icon) const { DestroyIcon(icon); }
    };
    // Each window borrows these handles. Release them after the last window closes.
    using Icon = std::unique_ptr<std::remove_pointer_t<HICON>, DestroyLoadedIcon>;
    static std::map<std::tuple<int, int, int>, Icon> icons;
    const int resource = config.at(L"appIcon") == L"cursor-cat" ? XST_ICON_CURSOR_CAT : XST_ICON_CLASSIC;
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

struct Pane {
    static inline uint64_t nextId = 0;
    const uint64_t id = ++nextId;
    Session session;
    std::wstring shell, directory;
    std::optional<RemoteHost> remote;
    bool interactiveSftp = false;
    bool searching = false;
    Grid *grid = xst_new(80, 24);
    int cols = 80, rows = 24;
    uint64_t anchor = 0, head = 0;
    std::wstring title = L"PowerShell";
    enum { Text, Escape, Osc, OscEscape } stream = Text;
    std::string osc;
    bool truncated = false;
    void receiveTitle(const std::string &bytes) {
        if (remote) return;
        for (unsigned char c : bytes) {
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
                        if (shellLocation) name.erase(0, 8);
                        if (prefix == 4 || shellLocation) {
                            if (name.size() > 2 && name.front() == L'"' && name.back() == L'"')
                                name = name.substr(1, name.size() - 2);
                            if (std::filesystem::path(name).is_absolute()) directory = name;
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
            xst_scroll(grid, -1000000);
            anchor = head = 0;
            session.send(bytes.data(), bytes.size());
        }
    }
};
struct Node {
    RECT bounds{};
    std::unique_ptr<Pane> pane;
    std::vector<std::unique_ptr<Pane>> underneath;
    std::unique_ptr<Node> a, b;
    bool side = true;
    double ratio = .5;
};
struct Page {
    std::unique_ptr<Node> root;
    Pane *active = nullptr;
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
struct Workspace {
    HWND hwnd{};
    std::unique_ptr<WindowBar> toolbar;
    std::vector<Page> pages;
    size_t index = 0;
    ComPtr<ID2D1HwndRenderTarget> canvas;
    ComPtr<ID2D1SolidColorBrush> brush;
    ComPtr<ID2D1Bitmap> wallpaper;
    float imageStrength = .22f;
    unsigned cursorColor = 0x339cff;
    bool cursorLit = true;
    ComPtr<IDWriteTextFormat> regular, bold, symbols;
    int cw = 10, ch = 20, bar = 32, pad = 6;
    float em = 18;
    bool dark = true, selecting = false, selectionMoved = false;
    POINT dragPoint{};
    ULONGLONG nextSelectionScroll = 0;
    Node *divider = nullptr;
    wchar_t surrogate = 0;
    uint32_t ansi[16]{};

    enum { SearchEdit = 201, SearchCount, SearchUp, SearchDown, SearchClose };
    HWND searchEdit{}, searchCount{}, searchUp{}, searchDown{}, searchClose{};
    std::wstring searchText;
    bool searchPending = false;
    ULONGLONG searchUpdated = 0;
    Page &page() { return pages[index]; }
    bool startPane(Pane &pane) {
        auto &shell = pane.shell;
        auto &directory = pane.directory;
        std::error_code ec;
        if (directory.empty() || !std::filesystem::is_directory(directory, ec))
            directory = std::filesystem::current_path(ec).wstring();
        std::wstring program, command = shell;
        if (pane.remote) {
            if (!validRemoteHost(*pane.remote)) return false;
            program = sshProgram(pane.interactiveSftp);
            if (program.empty() || GetFileAttributesW(program.c_str()) == INVALID_FILE_ATTRIBUTES) {
                MessageBoxW(hwnd, L"请在 Windows 设置的可选功能中安装 OpenSSH 客户端。", L"远程主机", MB_ICONERROR);
                return false;
            }
            command = sshCommand(*pane.remote, pane.interactiveSftp);
        }
        if (!_wcsicmp(command.c_str(), L"powershell.exe -NoLogo")) {
            command +=
                LR"( -NoExit -Command "$global:__xstPrompt=$function:prompt; function global:prompt { $rendered=& $global:__xstPrompt; $loc=Get-Location; if ($loc.Provider.Name -eq 'FileSystem') { $Host.UI.RawUI.WindowTitle='xst-cwd:'+$loc.ProviderPath }; $rendered }")";
        }
        HRESULT hr = pane.session.start(command, {80, 24}, directory.empty() ? nullptr : directory.c_str(),
                                        program.empty() ? nullptr : program.c_str());
        if (FAILED(hr)) {
            wchar_t msg[128];
            swprintf_s(msg, L"Shell 启动失败 (0x%08lx)", hr);
            MessageBoxW(hwnd, msg, L"xst", MB_ICONERROR);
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
    std::unique_ptr<Node> makePane(const RemoteHost *host = nullptr, bool sftp = false) {
        auto node = std::make_unique<Node>();
        node->pane = std::make_unique<Pane>();
        node->pane->shell = host ? (sftp ? L"sftp" : L"ssh") : config[L"shell"];
        if (host) node->pane->remote = *host;
        node->pane->interactiveSftp = sftp;
        if (!pages.empty()) node->pane->directory = page().active->directory;
        if (!startPane(*node->pane)) return {};
        return node;
    }
    void layoutFind() {
        if (!searchEdit) return;
        RECT r;
        GetClientRect(hwnd, &r);
        int margin = dip(hwnd, 4), height = dip(hwnd, 28);
        int width = std::min<int>(dip(hwnd, 340), std::max(1L, r.right - 2 * margin));
        int x = r.right - margin - width, y = bar + margin;
        int button = std::min(dip(hwnd, 26), width / 7);
        int count = std::min(dip(hwnd, 100), width / 3);
        auto place = [&](HWND control, int size) {
            SetWindowPos(control, HWND_TOP, x, y, size, height, SWP_NOACTIVATE);
            x += size;
        };
        place(searchEdit, std::max(1, width - count - 3 * button));
        place(searchCount, count);
        for (HWND control : {searchUp, searchDown, searchClose}) place(control, button);
    }
    void updateFind(int step = 0) {
        if (!searchEdit || pages.empty()) return;
        Pane &p = *page().active;
        p.searching = true;
        auto text = utf8(searchText);
        uint32_t current = 0;
        auto total = xst_search(p.grid, reinterpret_cast<const uint8_t *>(text.data()), text.size(), step, &current);
        auto label = std::to_wstring(current) + L"/" + std::to_wstring(total);
        SetWindowTextW(searchCount, label.c_str());
        EnableWindow(searchUp, total != 0);
        EnableWindow(searchDown, total != 0);
        searchUpdated = GetTickCount64();
        searchPending = false;
        InvalidateRect(hwnd, nullptr, FALSE);
    }
    void bindFind() {
        if (!searchEdit || pages.empty()) return;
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
        if (!searchEdit) {
            auto create = [&](int id, LPCWSTR cls, LPCWSTR title, DWORD style) {
                HWND control = CreateWindowExW(0, cls, title, WS_VISIBLE | WS_CHILD | style,
                    0, 0, 0, 0, hwnd, reinterpret_cast<HMENU>(static_cast<INT_PTR>(id)), instance, nullptr);
                SendMessageW(control, WM_SETFONT, reinterpret_cast<WPARAM>(GetStockObject(DEFAULT_GUI_FONT)), TRUE);
                return control;
            };
            searchEdit = create(SearchEdit, L"EDIT", searchText.c_str(), ES_AUTOHSCROLL | WS_TABSTOP);
            SendMessageW(searchEdit, EM_SETCUEBANNER, TRUE, reinterpret_cast<LPARAM>(L"搜索输出"));
            searchCount = create(SearchCount, L"STATIC", L"", SS_CENTER | SS_CENTERIMAGE);
            searchUp = create(SearchUp, L"BUTTON", L"↑", BS_FLAT | WS_TABSTOP);
            searchDown = create(SearchDown, L"BUTTON", L"↓", BS_FLAT | WS_TABSTOP);
            searchClose = create(SearchClose, L"BUTTON", L"×", BS_FLAT | WS_TABSTOP);
            layoutFind();
            updateFind();
        }
        SetFocus(searchEdit);
        SendMessageW(searchEdit, EM_SETSEL, 0, -1);
    }
    void closeFind() {
        if (!searchEdit) return;
        if (!pages.empty()) {
            uint32_t current;
            xst_search(page().active->grid, nullptr, 0, 0, &current);
            page().active->searching = false;
        }
        for (HWND control : {searchEdit, searchCount, searchUp, searchDown, searchClose}) DestroyWindow(control);
        searchEdit = searchCount = searchUp = searchDown = searchClose = nullptr;
        searchPending = false;
        SetFocus(hwnd);
        InvalidateRect(hwnd, nullptr, FALSE);
    }
    bool searchKey(const MSG &msg) {
        if (!searchEdit || msg.message != WM_KEYDOWN || msg.hwnd == hwnd) return false;
        bool field = msg.hwnd == searchEdit;
        if (!field && msg.hwnd != searchUp && msg.hwnd != searchDown && msg.hwnd != searchClose) return false;
        if (field) {
            HIMC ime = ImmGetContext(searchEdit);
            bool composing = ime && ImmGetCompositionStringW(ime, GCS_COMPSTR, nullptr, 0) > 0;
            if (ime) ImmReleaseContext(searchEdit, ime);
            if (composing) return false;
        }
        if (msg.wParam == VK_ESCAPE) closeFind();
        else if (field && (msg.wParam == VK_UP || msg.wParam == VK_DOWN))
            updateFind(msg.wParam == VK_UP ? -1 : 1);
        else if (msg.wParam == VK_TAB || (field && msg.wParam == VK_RETURN)) {
            // A single Tab returns to the command line. Arrow keys navigate inside the field.
            SetFocus(hwnd);
        } else return false;
        return true;
    }
    void writePane(std::ostream &out, const Pane &p) {
        if (p.remote) {
            const auto &h = *p.remote;
            out << "remote " << (&p == page().active) << ' ' << p.interactiveSftp << ' ' << h.port
                << ' ' << std::quoted(utf8(h.name)) << ' ' << std::quoted(utf8(h.host))
                << ' ' << std::quoted(utf8(h.user)) << ' ' << std::quoted(utf8(h.identity)) << '\n';
        } else {
            out << "pane " << (&p == page().active) << ' ' << std::quoted(utf8(p.shell))
                << ' ' << std::quoted(utf8(p.directory)) << '\n';
        }
    }
    void writeNode(std::ostream &out, const Node &node) {
        if (node.pane) {
            if (!node.underneath.empty()) {
                out << "layers " << node.underneath.size() << '\n';
                for (const auto &under : node.underneath) writePane(out, *under);
            }
            writePane(out, *node.pane);
        } else {
            out << (node.side ? "right " : "down ") << node.ratio << '\n';
            writeNode(out, *node.a);
            writeNode(out, *node.b);
        }
    }
    std::unique_ptr<Pane> readPane(std::istream &in, const std::string &kind, bool &active) {
        auto pane = std::make_unique<Pane>();
        if (kind == "remote") {
            bool sftp;
            unsigned port;
            std::string name, host, user, key;
            if (!(in >> active >> sftp >> port >> std::quoted(name) >> std::quoted(host) >> std::quoted(user)
                    >> std::quoted(key)) || port > 65535) return {};
            RemoteHost h{wide(name.data(), int(name.size())), wide(host.data(), int(host.size())),
                         wide(user.data(), int(user.size())), wide(key.data(), int(key.size())), uint16_t(port)};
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
    std::unique_ptr<Node> readNode(std::istream &in, Page &tab, int depth, size_t &count) {
        std::string kind;
        if (depth > 64 || ++count > 511 || !(in >> kind)) return {};
        if (kind == "pane" || kind == "remote" || kind == "layers") {
            auto node = std::make_unique<Node>();
            bool active = false;
            if (kind == "layers") {
                size_t covered;
                if (!(in >> covered) || covered > 511 - count) return {};
                count += covered;
                for (size_t i = 0; i < covered; ++i) {
                    if (!(in >> kind)) return {};
                    auto under = readPane(in, kind, active);
                    if (!under || active) return {};
                    node->underneath.push_back(std::move(under));
                }
                if (!(in >> kind)) return {};
            }
            node->pane = readPane(in, kind, active);
            if (!node->pane) return {};
            if (active || !tab.active) tab.active = node->pane.get();
            return node;
        }
        auto node = std::make_unique<Node>();
        node->side = kind == "right";
        if ((!node->side && kind != "down") || !(in >> node->ratio) ||
            !(node->ratio >= 0 && node->ratio <= 1)) return {};
        node->a = readNode(in, tab, depth + 1, count);
        if (!node->a) return {};
        node->b = readNode(in, tab, depth + 1, count);
        if (!node->b) return {};
        return node;
    }
    void savedLayout(bool restore) {
        auto path = settingsPath().parent_path() / L"layout.txt";
        if (!restore) {
            std::ostringstream out;
            out << "xst-layout-1 " << std::quoted(utf8(page().name)) << '\n';
            writeNode(out, *page().root);
            if (!writeAtomic(path, out.str())) MessageBoxW(hwnd, L"无法保存布局。", L"xst", MB_ICONERROR);
            return;
        }
        std::error_code ec;
        auto length = std::filesystem::file_size(path, ec);
        std::ifstream in(path, std::ios::binary);
        std::string version, name;
        Page tab;
        size_t count = 0;
        if (!ec && length <= 4 * 1024 * 1024 && in >> version >> std::quoted(name) && version == "xst-layout-1")
            tab.root = readNode(in, tab, 0, count);
        if (!tab.root || !(in >> std::ws).eof()) {
            MessageBoxW(hwnd, L"无法读取已存布局。", L"xst", MB_ICONWARNING);
            return;
        }
        bool started = true;
        visit(tab.root.get(), [&](Node *node) {
            for (auto &under : node->underneath)
                if (started) started = startPane(*under);
            if (started) started = startPane(*node->pane);
        });
        if (!started) return;
        tab.name = wide(name.data(), int(name.size()));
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
    void layoutNode(Node *n, RECT r) {
        n->bounds = r;
        if (n->pane) {
            Pane &p = *n->pane;
            int cols = std::clamp<int>((r.right - r.left - 2 * pad) / cw, 1, 1000);
            int rows = std::clamp<int>((r.bottom - r.top - 2 * pad) / ch, 1, 500);
            auto fit = [&](Pane &pane) {
                if (cols == pane.cols && rows == pane.rows) return;
                pane.cols = cols;
                pane.rows = rows;
                pane.anchor = pane.head = 0;
                xst_resize(pane.grid, cols, rows);
                pane.session.resize({SHORT(cols), SHORT(rows)});
            };
            fit(p);
            for (auto &under : n->underneath) fit(*under);
            return;
        }
        RECT a = r, b = r;
        if (n->side) {
            a.right = r.left + LONG((r.right - r.left) * n->ratio);
            b.left = std::min(r.right, a.right + 4);
        } else {
            a.bottom = r.top + LONG((r.bottom - r.top) * n->ratio);
            b.top = std::min(r.bottom, a.bottom + 4);
        }
        layoutNode(n->a.get(), a);
        layoutNode(n->b.get(), b);
    }
    void layout() {
        RECT r;
        GetClientRect(hwnd, &r);
        bar = dip(hwnd, pages.size() == 1 && page().name.empty() ? 36 : 42);
        if (toolbar)
            toolbar->resize(r.right, bar);
        if (canvas && r.right > 0 && r.bottom > 0)
            canvas->Resize(D2D1::SizeU(r.right, r.bottom));
        r.top = std::min<LONG>(bar, r.bottom);
        if (!pages.empty())
            layoutNode(page().root.get(), r);
        layoutFind();
        if (searchEdit) updateFind();
        InvalidateRect(hwnd, nullptr, FALSE);
    }
    void tabText(size_t i) {
        if (!toolbar || pages.empty())
            return;
        std::vector<std::wstring> titles;
        for (auto &p : pages)
            titles.push_back(p.name.empty() ? p.active->title : p.name);
        toolbar->update(titles, index, dark, pages.size() == 1 && page().name.empty(),
                        page().active->remote.has_value() && !page().active->interactiveSftp);
    }
    void activate(size_t i) {
        if (i >= pages.size())
            return;
        index = i;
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
    bool addTab(const RemoteHost *host = nullptr, bool sftp = false) {
        auto n = makePane(host, sftp);
        if (!n) return false;
        Page p;
        p.active = n->pane.get();
        p.root = std::move(n);
        insertTabAfterCurrent(std::move(p));
        return true;
    }
    void connectHere(const RemoteHost &host) {
        auto pane = makePane(&host);
        if (!pane) return;
        auto &leaf = *find(page().root, page().active);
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
    void split(bool side, bool before = false) {
        auto child = makePane();
        if (!child)
            return;
        auto leaf = find(page().root, page().active);
        auto tree = std::make_unique<Node>();
        tree->side = side;
        tree->a = std::move(*leaf);
        tree->b = std::move(child);
        page().active = tree->b->pane.get();
        if (before) std::swap(tree->a, tree->b);
        *leaf = std::move(tree);
        tabText(index);
        layout();
        SetFocus(hwnd);
        focusInput();
    }
    Pane *prune(std::unique_ptr<Node> &root, Pane *p) {
        if (root->pane)
            return nullptr;
        if (root->a->pane.get() == p || root->b->pane.get() == p) {
            auto survivor = root->a->pane.get() == p ? std::move(root->b) : std::move(root->a);
            root = std::move(survivor);
            Node *nearest = root.get();
            while (!nearest->pane)
                nearest = nearest->a.get();
            return nearest->pane.get();
        }
        if (auto next = prune(root->a, p))
            return next;
        return prune(root->b, p);
    }
    void removeTab(size_t i) {
        if (i >= pages.size())
            return;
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
        applyWindowIcons(hwnd);
        UINT dpi = GetDpiForWindow(hwnd);
        em = std::clamp(_wtof(config[L"size"].c_str()), 6., 72.) * dpi / 72.;
        bar = dip(hwnd, 48);
        pad = MulDiv(10, dpi, 96);
        DWORD light = 1, bytes = sizeof light;
        RegGetValueW(HKEY_CURRENT_USER, L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize",
                     L"AppsUseLightTheme", RRF_RT_REG_DWORD, nullptr, &light, &bytes);
        dark = config[L"appearance"] == L"dark" || (config[L"appearance"] == L"system" && !light);
        BOOL darkTitle = dark;
        DwmSetWindowAttribute(hwnd, 20, &darkTitle, sizeof darkTitle);
        auto frameColors = chrome(dark);
        DwmSetWindowAttribute(hwnd, 35, &frameColors.bar, sizeof frameColors.bar);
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
                 {L"Symbols Nerd Font Mono", L"MesloLGM Nerd Font Mono", L"CaskaydiaCove Nerd Font Mono"}) {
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
        if (regular && SUCCEEDED(dw->CreateTextLayout(L"M", 1, regular.Get(), 500, 500, &sample))) {
            DWRITE_TEXT_METRICS m{};
            sample->GetMetrics(&m);
            cw = std::max(1, int(ceil(m.width)));
            ch = std::max(1, int(ceil(m.height)));
        }
        auto opacity = std::clamp(_wtoi(config[L"opacity"].c_str()), 20, 100);
        auto flags = GetWindowLongPtr(hwnd, GWL_EXSTYLE);
        SetWindowLongPtr(hwnd, GWL_EXSTYLE, opacity < 100 ? flags | WS_EX_LAYERED : flags & ~WS_EX_LAYERED);
        if (opacity < 100)
            SetLayeredWindowAttributes(hwnd, 0, BYTE(opacity * 255 / 100), LWA_ALPHA);
        imageStrength = std::clamp(_wtoi(config[L"image-strength"].c_str()), 0, 100) / 100.f;
        const auto &hex = config[L"cursor-color"];
        cursorColor = hex.size() == 7 ? wcstoul(hex.c_str() + 1, nullptr, 16) : 0x339cff;
        if (config[L"cursor-accent"] == L"true") {
            DWORD color;
            BOOL opaque;
            if (SUCCEEDED(DwmGetColorizationColor(&color, &opaque)))
                cursorColor = color & 0xffffff;
        }
        wallpaper.Reset();
        brush.Reset();
        canvas.Reset();
        layout();
    }
    void resources() {
        if (canvas)
            return;
        RECT r;
        GetClientRect(hwnd, &r);
        auto props = D2D1::RenderTargetProperties();
        props.dpiX = props.dpiY = 96;
        if (FAILED(d2d->CreateHwndRenderTarget(
                props, D2D1::HwndRenderTargetProperties(hwnd, D2D1::SizeU(r.right, r.bottom)), &canvas)))
            return;
        canvas->CreateSolidColorBrush(D2D1::ColorF(0u), &brush);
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
    void fill(float x, float y, float w, float h, unsigned rgb) {
        brush->SetColor(D2D1::ColorF(rgb));
        canvas->FillRectangle(D2D1::RectF(x, y, x + w, y + h), brush.Get());
    }
    struct Paint {
        Workspace *ws;
        Node *n;
        int row;
        uint64_t origin;
    };
    static void cell(void *ctx, uint32_t col, const uint8_t *bytes, size_t len, uint8_t width, XStyle style) {
        auto &d = *static_cast<Paint *>(ctx);
        Workspace &w = *d.ws;
        Pane &p = *d.n->pane;
        uint64_t pos = d.origin + d.row * (p.cols + 1) + col;
        bool sel = pos < std::max(p.head, p.anchor) && pos + width > std::min(p.head, p.anchor);
        bool highlighted = style.flags & (XST_SEARCH_MATCH | XST_SEARCH_CURRENT);
        if (!len && !sel && !highlighted && style.bg == UINT32_MAX && !(style.flags & 6))
            return;
        unsigned fg = xst_rgb(style.fg, w.dark ? 0xffffff : 0x1a1c1f, w.ansi),
                 bg = xst_rgb(style.bg, w.dark ? 0x181818 : 0xffffff, w.ansi);
        if (style.flags & 4)
            std::swap(fg, bg);
        if (sel) {
            fg = 0xffffff;
            bg = 0x346999;
        } else if (highlighted) {
            fg = 0x171717;
            bg = style.flags & XST_SEARCH_CURRENT ? 0xffa033 : 0xffda57;
        }
        float x = d.n->bounds.left + w.pad + col * w.cw, y = d.n->bounds.top + w.pad + d.row * w.ch;
        if (sel || highlighted || style.bg != UINT32_MAX || (style.flags & 4))
            w.fill(x, y, width * w.cw, w.ch, bg);
        if (!len)
            return;
        auto str = wide(reinterpret_cast<const char *>(bytes), int(len));
        w.brush->SetColor(D2D1::ColorF(fg));
        auto fmt = style.flags & 1 ? w.bold.Get() : w.regular.Get();
        if (w.symbols && !str.empty() && str.front() >= 0xe000 && str.front() <= 0xf8ff)
            fmt = w.symbols.Get();
        if (fmt)
            w.canvas->DrawTextW(str.data(), UINT32(str.size()), fmt,
                                D2D1::RectF(x, y, x + width * w.cw, y + w.ch), w.brush.Get(),
                                D2D1_DRAW_TEXT_OPTIONS_CLIP);
        if (style.flags & 2)
            w.fill(x, y + w.ch - 2, width * w.cw, 1, fg);
    }
    void paint() {
        resources();
        if (!canvas || !brush)
            return;
        canvas->BeginDraw();
        auto size = canvas->GetSize();
        canvas->Clear(D2D1::ColorF(dark ? 0x181818 : 0xffffff));
        if (wallpaper) {
            auto image = wallpaper->GetSize();
            float scale = std::max(size.width / image.width, size.height / image.height);
            float width = image.width * scale, height = image.height * scale;
            float left = (size.width - width) / 2, top = (size.height - height) / 2;
            canvas->DrawBitmap(wallpaper.Get(), D2D1::RectF(left, top, left + width, top + height),
                               imageStrength);
        }
        if (!pages.empty())
            visit(page().root.get(), [&](Node *n) {
                RECT r = n->bounds;
                auto rect = D2D1::RectF(r.left, r.top, r.right, r.bottom);
                brush->SetColor(D2D1::ColorF(dark ? 0xffffff : 0x000000, .18f));
                if (r.left > 0)
                    canvas->FillRectangle(D2D1::RectF(r.left - 2, r.top, r.left - 1, r.bottom), brush.Get());
                if (r.top > bar)
                    canvas->FillRectangle(D2D1::RectF(r.left, r.top - 2, r.right, r.top - 1), brush.Get());
                canvas->PushAxisAlignedClip(rect, D2D1_ANTIALIAS_MODE_ALIASED);
                Pane &p = *n->pane;
                Paint state{this, n, 0, xst_viewport_origin(p.grid)};
                for (; state.row < p.rows; state.row++)
                    xst_row(p.grid, state.row, true, &state, cell);
                uint32_t x, y;
                bool hasMarkedText = p.store && !p.store->marked().empty();
                if (cursorLit && !hasMarkedText && page().active == &p && (GetFocus() == hwnd) &&
                    (xst_cursor(p.grid, &x, &y) & 1)) {
                    auto &shape = config[L"cursor"];
                    float left = r.left + pad + x * cw, top = r.top + pad + y * ch;
                    if (shape == L"block") {
                        brush->SetColor(D2D1::ColorF(cursorColor));
                        canvas->DrawRectangle(D2D1::RectF(left, top, left + cw, top + ch), brush.Get());
                    } else if (shape == L"underline")
                        fill(left, top + ch - 2, cw, 2, cursorColor);
                    else
                        fill(left, top, 2, ch, cursorColor);
                }
                if (page().active == &p && hasMarkedText) {
                    uint32_t cx, cy;
                    xst_cursor(p.grid, &cx, &cy);
                    auto &marked = p.store->marked();
                    float left = r.left + pad + cx * cw, top = r.top + pad + cy * ch;
                    brush->SetColor(D2D1::ColorF(dark ? 0xffffff : 0x1a1c1f));
                    canvas->DrawTextW(marked.data(), UINT32(marked.size()), regular.Get(),
                                      D2D1::RectF(left, top, r.right, top + ch), brush.Get());
                }
                canvas->PopAxisAlignedClip();
            });
        if (FAILED(canvas->EndDraw())) {
            wallpaper.Reset();
            brush.Reset();
            canvas.Reset();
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
            if (xst_feed(p.grid, reinterpret_cast<const uint8_t *>(bytes.data()), bytes.size()) && !preserveSelection)
                p.head = p.anchor = 0;
            xst_reply(p.grid, &p, reply);
            p.receiveTitle(bytes);
            if (!p.remote) xst_prompt_line(p.grid, &p, promptTitle);
        }
        return alive;
    }
    void tick() {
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
                    if (p.searching && !searchText.empty()) searchPending = true;
                    if (active && previous != p.title) tabText(i);
                    if (i == index) InvalidateRect(hwnd, &n->bounds, FALSE);
                }
                if (alive) return;
                if (n->underneath.empty()) {
                    ended = &p;
                    return;
                }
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
            showEditor(hwnd, false, id == RemoteHosts);
            return;
        }
        if (pages.empty())
            return;
        Pane &p = *page().active;
        if (id == RemoteFiles) {
            if (p.remote && !p.interactiveSftp) {
                auto host = *p.remote;
                showRemoteFiles(hwnd, host, [this, host] { addTab(&host, true); });
            }
            return;
        }
        switch (id) {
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
            closePane(index, &p);
            break;
        case Next:
            activate((index + 1) % pages.size());
            break;
        case Rename:
            showEditor(hwnd, true);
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
        return std::clamp<int>((y - n->bounds.top - pad) / ch, 0, p.rows - 1) * (p.cols + 1) +
               std::clamp<int>((x - n->bounds.left - pad) / cw, 0, p.cols);
    }
    void scrollDragSelection() {
        if (!selecting || !selectionMoved || pages.empty() || GetCapture() != hwnd) return;
        Node *n = find(page().root, page().active)->get();
        int edge = std::min<int>(ch, (n->bounds.bottom - n->bounds.top) / 4);
        int up = n->bounds.top + edge - dragPoint.y;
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
                {LONG((*n)->bounds.left + pad + x * cw), LONG((*n)->bounds.top + pad + y * ch)},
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
        LONG left = n->bounds.left + pad + x * cw, top = n->bounds.top + pad + y * ch;
        page().active->store->location({left, top, left + cw, top + ch});
    }
};

struct Editor {
    HWND owner{};
    bool rename = false, remotePage = false;
    std::unique_ptr<SettingsView> view;
};
static BOOL CALLBACK refreshWindow(HWND w, LPARAM iconChanged) {
    wchar_t name[64]{};
    GetClassNameW(w, name, 64);
    if (!wcscmp(name, L"xst-terminal"))
        SendMessage(w, Refresh, 0, 0);
    else if (iconChanged && !wcscmp(name, L"xst-editor"))
        SendMessage(w, Refresh, 0, 0);
    return TRUE;
}
static LRESULT CALLBACK editorProc(HWND w, UINT m, WPARAM wp, LPARAM lp) {
    auto e = reinterpret_cast<Editor *>(GetWindowLongPtr(w, GWLP_USERDATA));
    if (m == WM_NCCREATE) {
        e = static_cast<Editor *>(reinterpret_cast<CREATESTRUCT *>(lp)->lpCreateParams);
        SetWindowLongPtr(w, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(e));
        return TRUE;
    }
    if (!e)
        return DefWindowProcW(w, m, wp, lp);
    if (m == WM_CREATE) {
        applyWindowIcons(w);
        auto ws = reinterpret_cast<Workspace *>(GetWindowLongPtr(e->owner, GWLP_USERDATA));
        auto colors = chrome(ws->dark);
        BOOL dark = ws->dark;
        DwmSetWindowAttribute(w, 20, &dark, sizeof dark);
        DwmSetWindowAttribute(w, 35, &colors.surface, sizeof colors.surface);
        DwmSetWindowAttribute(w, 36, &colors.text, sizeof colors.text);
        try {
            e->view = makeSettingsView(
                w, ws->dark, e->rename, e->remotePage, ws->page().name.empty() ? ws->page().active->title : ws->page().name,
                config, [ws](const RemoteHost &host) { return ws->addTab(&host); }, [e, ws](Values const &values, std::wstring const &name) -> std::wstring {
                    if (e->rename) {
                        if (!ws->pages.empty()) {
                            ws->page().name = name;
                            ws->tabText(ws->index);
                        }
                        return {};
                    }
                    auto v = values;
                    if (v[L"appIcon"] != L"classic" && v[L"appIcon"] != L"cursor-cat")
                        return L"请选择有效的应用图标。";
                    bool valid =
                        (v[L"appearance"] == L"system" || v[L"appearance"] == L"light" ||
                         v[L"appearance"] == L"dark") &&
                        !v[L"font"].empty() && !v[L"shell"].empty() && _wtoi(v[L"size"].c_str()) >= 6 &&
                        _wtoi(v[L"size"].c_str()) <= 72 && _wtoi(v[L"opacity"].c_str()) >= 20 &&
                        _wtoi(v[L"opacity"].c_str()) <= 100 &&
                        (v[L"cursor"] == L"bar" || v[L"cursor"] == L"block" || v[L"cursor"] == L"underline");
                    for (auto key : {L"dark-ansi", L"light-ansi"}) {
                        std::wistringstream stream(v[key]);
                        std::wstring word;
                        int count = 0;
                        while (stream >> word) {
                            valid &= word.size() == 6 &&
                                     word.find_first_not_of(L"0123456789abcdefABCDEF") == word.npos;
                            count++;
                        }
                        valid &= count == 16;
                    }
                    valid = valid && v[L"cursor-color"].size() == 7 && v[L"cursor-color"][0] == L'#' &&
                            v[L"cursor-color"].find_first_not_of(L"0123456789abcdefABCDEF", 1) ==
                                std::wstring::npos;
                    if (!validShortcuts(v))
                        return L"请检查重复或无效的快捷键。";
                    if (!valid)
                        return L"请检查字号、不透明度、Shell 和调色板。";
                    if (!saveSettings(v))
                        return L"无法写入配置目录。";
                    bool iconChanged = config.at(L"appIcon") != v.at(L"appIcon");
                    config = std::move(v);
                    EnumThreadWindows(GetCurrentThreadId(), refreshWindow, iconChanged);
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
        e->view->setAppIcon(config.at(L"appIcon"));
        return 0;
    }
    if (m == WM_SIZE && e->view) {
        e->view->resize(LOWORD(lp), HIWORD(lp));
        return 0;
    }
    if (m == WM_GETMINMAXINFO) {
        auto info = reinterpret_cast<MINMAXINFO *>(lp);
        info->ptMinTrackSize = {dip(w, e->rename ? 320 : 500), dip(w, e->rename ? 220 : 360)};
        return 0;
    }
    if (m == WM_DPICHANGED) {
        applyWindowIcons(w);
        auto r = reinterpret_cast<RECT *>(lp);
        SetWindowPos(w, nullptr, r->left, r->top, r->right - r->left, r->bottom - r->top, SWP_NOZORDER);
        return 0;
    }
    if (m == WM_CLOSE && e->view && !e->view->flush())
        return 0;
    if (m == WM_DESTROY) {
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
static void showEditor(HWND owner, bool rename, bool remotePage) {
    auto *e = new Editor;
    e->owner = owner;
    e->rename = rename;
    e->remotePage = remotePage;
    RECT r;
    GetWindowRect(owner, &r);
    HWND w = CreateWindowExW(WS_EX_DLGMODALFRAME | WS_EX_CONTROLPARENT, L"xst-editor",
                             rename ? L"标签名称" : L"xst 设置", WS_CAPTION | WS_SYSMENU | WS_THICKFRAME,
                             r.left + dip(owner, 24), r.top + dip(owner, 24), dip(owner, rename ? 380 : 776),
                             dip(owner, rename ? 220 : 560), owner, nullptr, instance, e);
    if (w) {
        EnableWindow(owner, FALSE);
        ShowWindow(w, SW_SHOW);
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
    HMENU menu = CreatePopupMenu();
    auto action = [&](int id, const wchar_t *label = nullptr) {
        auto key = config.at(std::wstring(L"key.") + actions[id].id);
        std::wstring caption = label ? label : actions[id].label;
        if (!key.empty()) caption += L"\t" + key;
        AppendMenuW(menu, MF_STRING, 100 + id, caption.c_str());
    };
    action(SplitLeft);
    action(Horizontal, L"向右分屏");
    action(SplitUp);
    action(Vertical, L"向下分屏");
    HMENU connect = CreatePopupMenu();
    std::wstring error;
    auto hosts = remoteHosts(error);
    constexpr UINT FirstHost = 1000;
    if (!error.empty()) AppendMenuW(connect, MF_STRING | MF_GRAYED, 0, error.c_str());
    for (size_t i = 0; i < hosts.size(); ++i) {
        std::wstring label;
        for (wchar_t c : hosts[i].name) {
            if (c == L'&') label += L'&';
            label += c;
        }
        AppendMenuW(connect, MF_STRING, FirstHost + i, label.c_str());
    }
    if (!hosts.empty()) AppendMenuW(connect, MF_SEPARATOR, 0, nullptr);
    AppendMenuW(connect, MF_STRING, 100 + RemoteHosts, L"管理远程主机…");
    AppendMenuW(menu, MF_POPUP, reinterpret_cast<UINT_PTR>(connect), L"连接远程主机");
    if (hasRemoteFiles) action(RemoteFiles);
    action(Close, L"关闭当前终端");
    AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
    for (int id : {Copy, Paste, FindOutput, Tab, Window, Rename, Next, SaveLayout, RestoreLayout, Settings})
        action(id);
    UINT choice = TrackPopupMenu(menu, TPM_RETURNCMD | TPM_RIGHTBUTTON, screen.x, screen.y, 0, w, nullptr);
    DestroyMenu(menu);
    // While the menu tracks the mouse, timers may close the shell or change the active tab.
    ws = reinterpret_cast<Workspace *>(GetWindowLongPtrW(w, GWLP_USERDATA));
    if (!choice || !ws || !ws->focusPane(paneId)) return;
    if (choice >= FirstHost && choice - FirstHost < hosts.size()) ws->connectHere(hosts[choice - FirstHost]);
    else if (choice >= 100 && choice < 100 + ActionCount) ws->action(choice - 100);
}
static int windows = 0;
static LRESULT CALLBACK windowProc(HWND w, UINT m, WPARAM wp, LPARAM lp) {
    auto ws = reinterpret_cast<Workspace *>(GetWindowLongPtr(w, GWLP_USERDATA));
    if (m == WM_NCCREATE) {
        ws = new Workspace;
        ws->hwnd = w;
        SetWindowLongPtr(w, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(ws));
        return TRUE;
    }
    if (!ws)
        return DefWindowProcW(w, m, wp, lp);
    int x = GET_X_LPARAM(lp), y = GET_Y_LPARAM(lp);
    switch (m) {
    case WM_CREATE: {
        windows++;

        try {
            ws->toolbar = makeWindowBar(
                w, [ws](size_t i) { ws->activate(i); },
                [ws](size_t from, size_t to) {
                    auto page = std::move(ws->pages[from]);
                    ws->pages.erase(ws->pages.begin() + from);
                    ws->pages.insert(ws->pages.begin() + to, std::move(page));
                },
                [w](int action) { PostMessage(w, WM_COMMAND, 100 + action, 0); });
            ws->toolbar->closeTab = [ws](size_t i) { ws->removeTab(i); };
        } catch (...) {
            return -1;
        }
        ws->apply();
        ws->addTab();
        SetTimer(w, 1, 24, nullptr);
        return 0;
    }
    case Refresh:
    case WM_SETTINGCHANGE:
    case WM_THEMECHANGED:
        if (ws->toolbar) {
            ws->apply();
            ws->tabText(ws->index);
        }
        return 0;
    case WM_DPICHANGED: {
        auto r = reinterpret_cast<RECT *>(lp);
        SetWindowPos(w, nullptr, r->left, r->top, r->right - r->left, r->bottom - r->top, SWP_NOZORDER);
        ws->apply();
        return 0;
    }
    case WM_SIZE:
        if (wp != SIZE_MINIMIZED && ws->toolbar)
            ws->layout();
        return 0;
    case WM_PAINT: {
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
    case WM_CTLCOLOREDIT:
    case WM_CTLCOLORSTATIC:
        if (ws->searchEdit && (reinterpret_cast<HWND>(lp) == ws->searchEdit ||
                               reinterpret_cast<HWND>(lp) == ws->searchCount)) {
            HDC dc = reinterpret_cast<HDC>(wp);
            SetTextColor(dc, ws->dark ? RGB(245,245,245) : RGB(20,20,20));
            SetBkColor(dc, ws->dark ? RGB(40,40,40) : RGB(255,255,255));
            SetDCBrushColor(dc, GetBkColor(dc));
            return reinterpret_cast<LRESULT>(GetStockObject(DC_BRUSH));
        }
        break;
    case WM_COMMAND:
        if (lp && ws->searchEdit) {
            if (LOWORD(wp) == Workspace::SearchEdit && HIWORD(wp) == EN_CHANGE) {
                int length = GetWindowTextLengthW(ws->searchEdit);
                std::wstring text(length + 1, L'\0');
                text.resize(GetWindowTextW(ws->searchEdit, text.data(), length + 1));
                ws->searchText = std::move(text);
                ws->updateFind();
            } else if (HIWORD(wp) == BN_CLICKED) {
                if (LOWORD(wp) == Workspace::SearchClose) ws->closeFind();
                if (LOWORD(wp) == Workspace::SearchUp || LOWORD(wp) == Workspace::SearchDown) {
                    ws->updateFind(LOWORD(wp) == Workspace::SearchUp ? -1 : 1);
                    SetFocus(w);
                }
            }
        }
        if (!lp && LOWORD(wp) >= 100 && LOWORD(wp) < 100 + ActionCount)
            ws->action(LOWORD(wp) - 100);
        return 0;
    case WM_TIMER: {
        UINT interval = GetCaretBlinkTime();
        bool lit = config[L"cursor-blink"] != L"true" || !interval || interval == INFINITE ||
                   !(GetTickCount64() / interval % 2);
        if (lit != ws->cursorLit) {
            ws->cursorLit = lit;
            if (GetFocus() == w)
                InvalidateRect(w, nullptr, FALSE);
        }
        ws->tick();
        ws->scrollDragSelection();
        ws->positionInput();
        return 0;
    }
    case WM_SETFOCUS:
        ws->focusInput();
        [[fallthrough]];
    case WM_KILLFOCUS:
        InvalidateRect(w, nullptr, FALSE);
        return 0;
    case WM_LBUTTONDOWN:
    case WM_LBUTTONDBLCLK: {
        if (ws->pages.empty())
            break;
        Node *n = at(ws->page().root.get(), x, y);
        if (!n)
            break;
        SetFocus(w);
        SetCapture(w);
        if (!n->pane)
            ws->divider = n;
        else {
            auto &p = *n->pane;
            ws->page().active = &p;
            ws->focusInput();
            ws->tabText(ws->index);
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
                }
                ws->selecting = false;
            }
        }
        InvalidateRect(w, nullptr, FALSE);
        return 0;
    }
    case WM_MOUSEMOVE:
        if (ws->divider) {
            Node *n = ws->divider;
            RECT r = n->bounds;
            int span = n->side ? r.right - r.left : r.bottom - r.top;
            if (span > 0)
                n->ratio = std::clamp(double(n->side ? x - r.left : y - r.top) / span, .05, .95);
            ws->layout();
        } else if (ws->selecting && !ws->pages.empty()) {
            auto n = find(ws->page().root, ws->page().active);
            ws->dragPoint = {x, y};
            ws->selectionMoved = true;
            ws->page().active->head = xst_viewport_origin(ws->page().active->grid) + ws->hit(n->get(), x, y);
            InvalidateRect(w, nullptr, FALSE);
        }
        return 0;
    case WM_LBUTTONUP:
        ReleaseCapture();
        [[fallthrough]];
    case WM_CAPTURECHANGED:
        ws->selecting = false;
        ws->divider = nullptr;
        return 0;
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
    case WM_DESTROY:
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
static HWND newWindow() {
    HWND w = CreateWindowExW(0, L"xst-terminal", L"xst", WS_OVERLAPPEDWINDOW | WS_CLIPCHILDREN, CW_USEDEFAULT,
                             CW_USEDEFAULT, 960, 600, nullptr, nullptr, instance, nullptr);
    if (w)
        ShowWindow(w, SW_SHOW);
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
int WINAPI wWinMain(HINSTANCE h, HINSTANCE, PWSTR, int) {
    if (auto auth = sftpAskpassMode()) return *auth;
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
    wc.lpszClassName = L"xst-editor";
    wc.lpfnWndProc = editorProc;
    wc.hCursor = LoadCursor(nullptr, IDC_ARROW);
    wc.hbrBackground = reinterpret_cast<HBRUSH>(COLOR_BTNFACE + 1);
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
        MessageBoxW(nullptr, L"需要 Windows 11 和 x64 Windows App Runtime 2.7。", L"xst", MB_ICONERROR);
        return 1;
    }
    config = loadSettings();
    if (!newWindow())
        return 1;
    MSG msg{};
    while (GetMessageW(&msg, nullptr, 0, 0) > 0) {
        HWND root = GetAncestor(msg.hwnd, GA_ROOT);
        wchar_t cls[64]{};
        GetClassNameW(root, cls, 64);
        if (!wcscmp(cls, L"xst-terminal")) {
            auto workspace = reinterpret_cast<Workspace *>(GetWindowLongPtr(root, GWLP_USERDATA));
            if (workspace && workspace->searchKey(msg)) continue;
            // The edit control owns typing, clipboard accelerators and IME candidate keys.
            if (workspace && msg.hwnd == workspace->searchEdit) {
                TranslateMessage(&msg);
                DispatchMessageW(&msg);
                continue;
            }
        }
        if (remoteFileMessage(msg) || winuiMessage(msg))
            continue;
        if (!wcscmp(cls, L"xst-terminal") && (msg.message == WM_KEYDOWN || msg.message == WM_SYSKEYDOWN)) {
            auto name = keyName(msg.wParam);
            bool handled = false;
            if (!name.empty())
                for (int i = 0; i < ActionCount; i++)
                    if (!_wcsicmp(name.c_str(), config[std::wstring(L"key.") + actions[i].id].c_str())) {
                        SendMessage(root, WM_COMMAND, 100 + i, 0);
                        handled = true;
                        break;
                    }
            if (handled)
                continue;
            auto ws = reinterpret_cast<Workspace *>(GetWindowLongPtr(root, GWLP_USERDATA));
            if (ws && msg.wParam == VK_F6) {
                if (ws->pages.size() == 1 && ws->page().name.empty())
                    contextMenu(root, {-1, -1});
                else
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
