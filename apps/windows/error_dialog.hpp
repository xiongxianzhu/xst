#pragma once
#include "settings.hpp"
#include <dwmapi.h>

// This dialog also runs when the Windows App Runtime could not be initialized.
struct AppDialog {
    const wchar_t *title, *message;
    COLORREF surface, text, button, buttonText;
    static INT_PTR CALLBACK proc(HWND w,UINT msg,WPARAM wp,LPARAM lp) {
        auto state=reinterpret_cast<AppDialog*>(GetWindowLongPtrW(w,DWLP_USER));
        if (msg==WM_INITDIALOG) {
            state=reinterpret_cast<AppDialog*>(lp);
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
            bool pressed=(item->itemState&ODS_SELECTED)!=0;
            auto fill=state->button,ink=state->buttonText;
            SetDCBrushColor(dc,pressed?state->text:fill);
            int radius=MulDiv(12,GetDpiForWindow(w),96);
            RoundRect(dc,bounds.left,bounds.top,bounds.right,bounds.bottom,radius,radius);
            SetBkMode(dc,TRANSPARENT);SetTextColor(dc,pressed?state->surface:ink);
            wchar_t label[64]{};
            GetWindowTextW(item->hwndItem,label,64);
            DrawTextW(dc,label,-1,&bounds,DT_SINGLELINE|DT_CENTER|DT_VCENTER);
            RestoreDC(dc,saved);
            return TRUE;
        }
        if ((msg==WM_COMMAND && (LOWORD(wp)==IDOK || LOWORD(wp)==IDCANCEL)) || msg==WM_CLOSE) {
            EndDialog(w,IDCANCEL);return TRUE;
        }
        return FALSE;
    }
};

inline AppDialog appDialogColors(const wchar_t *title,const wchar_t *message) {
    auto config=loadSettings();
    auto prefix=config.at(L"appearance")==L"dark"?L"dark-":L"light-";
    auto color=[&](const wchar_t *role) {
        auto rgb=wcstoul(config.at(std::wstring(prefix)+role).c_str()+1,nullptr,16);
        return RGB(rgb>>16,rgb>>8,rgb);
    };
    auto accent=color(L"accent");
    auto ink=GetRValue(accent)*299+GetGValue(accent)*587+GetBValue(accent)*114>145000?RGB(20,20,24):RGB(255,255,255);
    AppDialog state{title,message,color(L"background"),color(L"foreground"),accent,ink};
    HIGHCONTRASTW contrast{sizeof(contrast)};
    if (SystemParametersInfoW(SPI_GETHIGHCONTRAST,sizeof(contrast),&contrast,0) && (contrast.dwFlags&HCF_HIGHCONTRASTON))
        state={title,message,GetSysColor(COLOR_WINDOW),GetSysColor(COLOR_WINDOWTEXT),GetSysColor(COLOR_HIGHLIGHT),GetSysColor(COLOR_HIGHLIGHTTEXT)};
    return state;
}

inline void showErrorDialog(HWND owner,const wchar_t *title,const wchar_t *message) {
    auto state=appDialogColors(title,message);
    DialogBoxParamW(GetModuleHandleW(nullptr),MAKEINTRESOURCEW(4100),owner,AppDialog::proc,reinterpret_cast<LPARAM>(&state));
}
