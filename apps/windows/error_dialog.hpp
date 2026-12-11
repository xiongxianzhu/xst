#pragma once
#include "settings.hpp"
#include <dwmapi.h>

// This dialog also runs when the Windows App Runtime could not be initialized.
struct ErrorDialog {
    const wchar_t *title, *message;
    COLORREF surface, text, button, buttonText;
    static INT_PTR CALLBACK proc(HWND w,UINT msg,WPARAM wp,LPARAM lp) {
        auto state=reinterpret_cast<ErrorDialog*>(GetWindowLongPtrW(w,DWLP_USER));
        if (msg==WM_INITDIALOG) {
            state=reinterpret_cast<ErrorDialog*>(lp);
            SetWindowLongPtrW(w,DWLP_USER,lp);
            SetWindowTextW(w,state->title);
            SetDlgItemTextW(w,4101,state->message);
            DwmSetWindowAttribute(w,DWMWA_CAPTION_COLOR,&state->surface,sizeof(COLORREF));
            DwmSetWindowAttribute(w,DWMWA_TEXT_COLOR,&state->text,sizeof(COLORREF));
            COLORREF none=DWMWA_COLOR_NONE;
            DwmSetWindowAttribute(w,DWMWA_BORDER_COLOR,&none,sizeof(none));
            return TRUE;
        }
        if (!state) return FALSE;
        if (msg==WM_CTLCOLORDLG || msg==WM_CTLCOLORSTATIC) {
            auto dc=reinterpret_cast<HDC>(wp);
            SetTextColor(dc,state->text); SetBkColor(dc,state->surface);
            SetDCBrushColor(dc,state->surface);
            return reinterpret_cast<INT_PTR>(GetStockObject(DC_BRUSH));
        }
        if (msg==WM_DRAWITEM && wp==IDOK) {
            auto item=reinterpret_cast<DRAWITEMSTRUCT*>(lp);
            auto dc=item->hDC;
            auto bounds=item->rcItem;
            int saved=SaveDC(dc);
            SelectObject(dc,GetStockObject(DC_BRUSH));SelectObject(dc,GetStockObject(NULL_PEN));
            SetDCBrushColor(dc,state->surface);FillRect(dc,&bounds,static_cast<HBRUSH>(GetStockObject(DC_BRUSH)));
            SetDCBrushColor(dc,(item->itemState&ODS_SELECTED)?state->text:state->button);
            int radius=MulDiv(12,GetDpiForWindow(w),96);
            RoundRect(dc,bounds.left,bounds.top,bounds.right,bounds.bottom,radius,radius);
            SetBkMode(dc,TRANSPARENT);SetTextColor(dc,(item->itemState&ODS_SELECTED)?state->surface:state->buttonText);
            DrawTextW(dc,L"确定",-1,&bounds,DT_SINGLELINE|DT_CENTER|DT_VCENTER);
            RestoreDC(dc,saved);
            return TRUE;
        }
        if ((msg==WM_COMMAND && (LOWORD(wp)==IDOK || LOWORD(wp)==IDCANCEL)) || msg==WM_CLOSE) {
            EndDialog(w,IDOK);return TRUE;
        }
        return FALSE;
    }
};

inline void showErrorDialog(HWND owner,const wchar_t *title,const wchar_t *message) {
    auto config=loadSettings();
    auto prefix=config.at(L"appearance")==L"dark"?L"dark-":L"light-";
    auto color=[&](const wchar_t *role) {
        auto rgb=wcstoul(config.at(std::wstring(prefix)+role).c_str()+1,nullptr,16);
        return RGB(rgb>>16,rgb>>8,rgb);
    };
    auto accent=color(L"accent");
    auto ink=GetRValue(accent)*299+GetGValue(accent)*587+GetBValue(accent)*114>145000?RGB(20,20,24):RGB(255,255,255);
    ErrorDialog state{title,message,color(L"background"),color(L"foreground"),accent,ink};
    HIGHCONTRASTW contrast{sizeof(contrast)};
    if (SystemParametersInfoW(SPI_GETHIGHCONTRAST,sizeof(contrast),&contrast,0) && (contrast.dwFlags&HCF_HIGHCONTRASTON))
        state={title,message,GetSysColor(COLOR_WINDOW),GetSysColor(COLOR_WINDOWTEXT),GetSysColor(COLOR_HIGHLIGHT),GetSysColor(COLOR_HIGHLIGHTTEXT)};
    DialogBoxParamW(GetModuleHandleW(nullptr),MAKEINTRESOURCEW(4100),owner,ErrorDialog::proc,reinterpret_cast<LPARAM>(&state));
}
