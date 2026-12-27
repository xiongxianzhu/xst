#pragma once
#include <windows.h>
#include <dxgi1_2.h>
#include <d2d1_1.h>
#undef GetCurrentTime
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.UI.h>
#include <winrt/Windows.UI.Composition.Desktop.h>

// The UI thread shares one compositor. Each top-level window owns its target.
winrt::Windows::UI::Composition::Compositor glassCompositor();
void stopGlass();
bool enableHostBackdrop(HWND window);
void setResizeRegion(HWND window, bool resizing, bool &active);

struct WindowGlass {
    static constexpr UINT reserve = 256;
    WindowGlass() = default;
    WindowGlass(const WindowGlass &) = delete;
    WindowGlass &operator=(const WindowGlass &) = delete;
    ~WindowGlass() { reset(); }
    winrt::Windows::UI::Composition::Desktop::DesktopWindowTarget target{nullptr};
    winrt::Windows::UI::Composition::CompositionColorBrush tint{nullptr};
    bool attach(HWND window, IDXGISwapChain1 *foreground = nullptr, bool useBackdrop = true);
    bool setTint(HWND window, winrt::Windows::UI::Color color);
    void reset() noexcept;
};

// Only the swap-chain target bitmap changes when the terminal is resized.
struct TerminalGlass {
    WindowGlass backdrop;
    winrt::com_ptr<IDXGISwapChain1> chain;
    winrt::com_ptr<ID2D1DeviceContext> context;
    bool create(HWND window, ID2D1Factory1 *factory, UINT width, UINT height, bool useBackdrop);
    bool resize(UINT width, UINT height, bool live = false);
    void reset();
};
