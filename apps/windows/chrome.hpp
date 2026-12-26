#pragma once
#include <windows.h>
#include <cmath>

inline double relativeLuminance(COLORREF rgb) {
    auto linear=[](BYTE v) { double s=v/255.; return s<=.04045?s/12.92:std::pow((s+.055)/1.055,2.4); };
    return .2126*linear(GetRValue(rgb))+.7152*linear(GetGValue(rgb))+.0722*linear(GetBValue(rgb));
}

struct Chrome {
    COLORREF bar, surface, active, text, muted, accent, onAccent;
};
// Shared by WinUI content dialogs and the terminal behind a modal help window.
inline constexpr BYTE modalShadeAlpha=40;
inline constexpr COLORREF modalShade=RGB(8,9,20);
inline Chrome chrome(bool dark) {
    HIGHCONTRASTW hc{sizeof hc};
    if (SystemParametersInfoW(SPI_GETHIGHCONTRAST, sizeof hc, &hc, 0) && (hc.dwFlags & HCF_HIGHCONTRASTON))
        return {GetSysColor(COLOR_BTNFACE),      GetSysColor(COLOR_WINDOW),  GetSysColor(COLOR_BTNFACE),
                GetSysColor(COLOR_WINDOWTEXT),   GetSysColor(COLOR_BTNTEXT), GetSysColor(COLOR_HIGHLIGHT),
                GetSysColor(COLOR_HIGHLIGHTTEXT)};
    if (dark)
        return {RGB(32, 34, 37),    RGB(24, 25, 27),    RGB(54, 58, 63), RGB(242, 244, 245),
                RGB(185, 190, 197), RGB(146, 196, 245), RGB(21, 34, 47)};
    return {RGB(237, 240, 243), RGB(250, 251, 252), RGB(255, 255, 255), RGB(28, 33, 40),
            RGB(77, 85, 96),    RGB(27, 92, 153),   RGB(255, 255, 255)};
}
inline int dip(HWND w, int value) { return MulDiv(value, GetDpiForWindow(w), 96); }
