#pragma once
#include <d2d1.h>
#include <winrt/base.h>

// Keep the background visible, but omit foreground content behind a glass overlay.
inline HRESULT glassCutout(ID2D1Factory *factory,D2D1_RECT_F bounds,D2D1_ROUNDED_RECT hole,
                            ID2D1GeometryGroup **out) {
    winrt::com_ptr<ID2D1RectangleGeometry> outer;
    winrt::com_ptr<ID2D1RoundedRectangleGeometry> inner;
    auto hr=factory->CreateRectangleGeometry(bounds,outer.put());
    if (FAILED(hr)) return hr;
    hr=factory->CreateRoundedRectangleGeometry(hole,inner.put());
    if (FAILED(hr)) return hr;
    ID2D1Geometry *parts[]={outer.get(),inner.get()};
    return factory->CreateGeometryGroup(D2D1_FILL_MODE_ALTERNATE,parts,2,out);
}
