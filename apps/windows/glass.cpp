#define NOMINMAX
#include "glass.hpp"
#include <DispatcherQueue.h>
#pragma comment(lib,"CoreMessaging.lib")
#include <d3d11.h>
#include <dwmapi.h>
#include <windows.ui.composition.interop.h>
#include <winrt/Windows.System.h>

using namespace winrt;
namespace Comp = winrt::Windows::UI::Composition;
namespace Interop = ABI::Windows::UI::Composition;

static winrt::Windows::System::DispatcherQueueController queue{nullptr};
static Comp::Compositor compositor{nullptr};
static com_ptr<ID3D11Device> device;

Comp::Compositor glassCompositor() {
    if (!compositor) {
        if (!winrt::Windows::System::DispatcherQueue::GetForCurrentThread()) {
            DispatcherQueueOptions options{sizeof(options),DQTYPE_THREAD_CURRENT,DQTAT_COM_STA};
            check_hresult(CreateDispatcherQueueController(options,
                reinterpret_cast<PDISPATCHERQUEUECONTROLLER*>(put_abi(queue))));
        }
        compositor=Comp::Compositor();
    }
    return compositor;
}

void stopGlass() {
    device=nullptr;
    compositor=nullptr;
    queue=nullptr;
}

bool enableHostBackdrop(HWND window) {
    BOOL enable=TRUE;
    return SUCCEEDED(DwmSetWindowAttribute(window,DWMWA_USE_HOSTBACKDROPBRUSH,&enable,sizeof enable));
}

void setResizeRegion(HWND window, bool resizing, bool &active) {
    if (active == resizing) return;
    if (!resizing) {
        active = false;
        SetWindowRgn(window, nullptr, TRUE);
    } else if (!IsZoomed(window)) {
        // Keep the previous frame's client region from clipping the prepainted margin.
        auto region = CreateRectRgn(0, 0, GetSystemMetrics(SM_CXMAXTRACK), GetSystemMetrics(SM_CYMAXTRACK));
        if (!region) return;
        active = SetWindowRgn(window, region, TRUE) != 0;
        if (!active) DeleteObject(region);
    }
}

void WindowGlass::reset() noexcept {
    tint=nullptr;
    if (target) {
        try { target.Close(); }
        catch (hresult_error const &error) { OutputDebugStringW(error.message().c_str()); }
        target=nullptr;
    }
}

bool WindowGlass::attach(HWND window, IDXGISwapChain1 *foreground, bool useBackdrop) {
    if (target) return true;
    if (!foreground && !enableHostBackdrop(window)) return false;
    try {
        auto c=glassCompositor();
        auto root=c.CreateSpriteVisual();
        root.RelativeSizeAdjustment({1,1});
        // Keep both the live backdrop and its tint ahead of changes to the HWND.
        root.Size({float(reserve),float(reserve)});
        if (useBackdrop) root.Brush(c.CreateHostBackdropBrush());
        // DirectComposition sits above HWND drawing. Put the terminal's
        // premultiplied pixels above the live backdrop, below the XAML islands.
        if (foreground) {
            Comp::ICompositionSurface surface{nullptr};
            check_hresult(c.as<Interop::ICompositorInterop>()->CreateCompositionSurfaceForSwapChain(
                foreground,reinterpret_cast<Interop::ICompositionSurface**>(put_abi(surface))));
            auto content=c.CreateSpriteVisual();
            content.RelativeSizeAdjustment({1,1});
            auto image=c.CreateSurfaceBrush(surface);
            image.Stretch(Comp::CompositionStretch::None);
            image.HorizontalAlignmentRatio(0);
            image.VerticalAlignmentRatio(0);
            content.Brush(image);
            root.Children().InsertAtTop(content);
        }
        check_hresult(c.as<Interop::Desktop::ICompositorDesktopInterop>()->CreateDesktopWindowTarget(
            window,FALSE,reinterpret_cast<Interop::Desktop::IDesktopWindowTarget**>(put_abi(target))));
        target.Root(root);
        return true;
    } catch (hresult_error const &) {
        reset();
        return false;
    }
}

bool WindowGlass::setTint(HWND window, Windows::UI::Color color) {
    if (!attach(window)) return false;
    try {
        if (!tint) {
            auto c=glassCompositor();
            tint=c.CreateColorBrush(color);
            auto fill=c.CreateSpriteVisual();
            fill.RelativeSizeAdjustment({1,1});
            fill.Brush(tint);
            target.Root().as<Comp::SpriteVisual>().Children().InsertAtTop(fill);
        } else tint.Color(color);
        return true;
    } catch (hresult_error const &) {
        reset();
        return false;
    }
}

void TerminalGlass::reset() {
    backdrop.reset();
    context=nullptr;
    chain=nullptr;
}

bool TerminalGlass::create(HWND window, ID2D1Factory1 *d2d, UINT width, UINT height, bool useBackdrop) {
    if (context) return resize(width,height);
    if (useBackdrop && !enableHostBackdrop(window)) return false;
    if (device && FAILED(device->GetDeviceRemovedReason())) device=nullptr;
    if (!device && FAILED(D3D11CreateDevice(nullptr,D3D_DRIVER_TYPE_HARDWARE,nullptr,D3D11_CREATE_DEVICE_BGRA_SUPPORT,
                                            nullptr,0,D3D11_SDK_VERSION,device.put(),nullptr,nullptr))) return false;
    com_ptr<IDXGIDevice> dxgi;
    com_ptr<IDXGIAdapter> adapter;
    com_ptr<IDXGIFactory2> factory;
    com_ptr<ID2D1Device> renderer;
    if (!device.try_as(dxgi) || FAILED(dxgi->GetAdapter(adapter.put())) ||
        FAILED(adapter->GetParent(IID_PPV_ARGS(factory.put()))) ||
        FAILED(d2d->CreateDevice(dxgi.get(),renderer.put())) ||
        FAILED(renderer->CreateDeviceContext(D2D1_DEVICE_CONTEXT_OPTIONS_NONE,context.put()))) return false;
    context->SetDpi(96,96);
    DXGI_SWAP_CHAIN_DESC1 desc{};
    desc.Width=width;
    desc.Height=height;
    desc.Format=DXGI_FORMAT_B8G8R8A8_UNORM;
    desc.SampleDesc.Count=1;
    desc.BufferUsage=DXGI_USAGE_RENDER_TARGET_OUTPUT;
    desc.BufferCount=2;
    desc.SwapEffect=DXGI_SWAP_EFFECT_FLIP_SEQUENTIAL;
    desc.AlphaMode=DXGI_ALPHA_MODE_PREMULTIPLIED;
    return SUCCEEDED(factory->CreateSwapChainForComposition(device.get(),&desc,nullptr,chain.put())) &&
           resize(width,height) && backdrop.attach(window,chain.get(),useBackdrop);
}

bool TerminalGlass::resize(UINT width, UINT height, bool live) {
    auto size=context->GetPixelSize();
    constexpr auto reserve = WindowGlass::reserve;
    if (live && size.width >= width+reserve/2 && size.height >= height+reserve/2) return true;
    if (live) {
        width+=reserve;
        height+=reserve;
    }
    if (size.width==width && size.height==height) return true;
    if (size.width || size.height) {
        context->SetTarget(nullptr);
        if (FAILED(chain->ResizeBuffers(0,width,height,DXGI_FORMAT_UNKNOWN,0))) return false;
    }
    com_ptr<IDXGISurface> surface;
    com_ptr<ID2D1Bitmap1> bitmap;
    auto props=D2D1::BitmapProperties1(D2D1_BITMAP_OPTIONS_TARGET | D2D1_BITMAP_OPTIONS_CANNOT_DRAW,
        D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM,D2D1_ALPHA_MODE_PREMULTIPLIED));
    if (FAILED(chain->GetBuffer(0,IID_PPV_ARGS(surface.put()))) ||
        FAILED(context->CreateBitmapFromDxgiSurface(surface.get(),&props,bitmap.put()))) return false;
    context->SetTarget(bitmap.get());
    return true;
}
