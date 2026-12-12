#pragma once
#include "settings.hpp"
#include <dwmapi.h>

// This dialog also runs when the Windows App Runtime could not be initialized.
struct AppDialog {
    const wchar_t *title, *message;
    COLORREF surface, text, button, buttonText;
    const wchar_t *action=nullptr, *family=nullptr;
    HFONT heading=nullptr, body=nullptr;
    bool contrast=false;
    COLORREF blend(COLORREF color,int amount) const {
        auto channel=[amount](int a,int b){return (a*(100-amount)+b*amount)/100;};
        return RGB(channel(GetRValue(surface),GetRValue(color)),channel(GetGValue(surface),GetGValue(color)),
                   channel(GetBValue(surface),GetBValue(color)));
    }
    void setupConfirmation(HWND w) {
        SetDlgItemTextW(w,4103,title);
        SetDlgItemTextW(w,IDYES,action);
        auto dpi=GetDpiForWindow(w);
        auto font=[&](int size,int weight) {
            return CreateFontW(-MulDiv(size,dpi,96),0,0,0,weight,FALSE,FALSE,FALSE,DEFAULT_CHARSET,
                OUT_DEFAULT_PRECIS,CLIP_DEFAULT_PRECIS,CLEARTYPE_QUALITY,DEFAULT_PITCH,family);
        };
        heading=font(18,FW_SEMIBOLD);body=font(14,FW_NORMAL);
        for (int id : {4103,4101,IDYES,IDCANCEL})
            SendDlgItemMessageW(w,id,WM_SETFONT,reinterpret_cast<WPARAM>(id==4103?heading:body),FALSE);
        DWM_WINDOW_CORNER_PREFERENCE curve=DWMWCP_ROUND;
        DwmSetWindowAttribute(w,DWMWA_WINDOW_CORNER_PREFERENCE,&curve,sizeof curve);
        RECT parent{},bounds{};
        auto owner=GetWindow(w,GW_OWNER);
        if (GetWindowRect(owner,&parent) && GetWindowRect(w,&bounds)) {
            int width=bounds.right-bounds.left,height=bounds.bottom-bounds.top;
            int x=(parent.left+parent.right-width)/2,y=(parent.top+parent.bottom-height)/2;
            MONITORINFO monitor{sizeof(monitor)};
            if (GetMonitorInfoW(MonitorFromWindow(owner,MONITOR_DEFAULTTONEAREST),&monitor)) {
                auto work=monitor.rcWork;
                x=std::max<LONG>(work.left,std::min<LONG>(x,work.right-width));
                y=std::max<LONG>(work.top,std::min<LONG>(y,work.bottom-height));
            }
            SetWindowPos(w,nullptr,x,y,0,0,SWP_NOZORDER|SWP_NOSIZE|SWP_NOACTIVATE);
        }
        SendMessageW(w,DM_SETDEFID,IDCANCEL,0);
        SetFocus(GetDlgItem(w,IDCANCEL));
    }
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
            if (state->action) {state->setupConfirmation(w);return FALSE;}
            return TRUE;
        }
        if (!state) return FALSE;
        if (msg==WM_CTLCOLORDLG || msg==WM_CTLCOLORSTATIC) {
            auto dc=reinterpret_cast<HDC>(wp);
            SetTextColor(dc,state->text); SetBkColor(dc,state->surface);
            SetDCBrushColor(dc,state->surface);
            return reinterpret_cast<INT_PTR>(GetStockObject(DC_BRUSH));
        }
        if (msg==WM_DRAWITEM && (wp==IDOK || wp==IDYES || wp==IDCANCEL)) {
            auto item=reinterpret_cast<DRAWITEMSTRUCT*>(lp);
            auto dc=item->hDC;
            auto bounds=item->rcItem;
            int saved=SaveDC(dc);
            SelectObject(dc,GetStockObject(DC_BRUSH));SelectObject(dc,GetStockObject(NULL_PEN));
            SetDCBrushColor(dc,state->surface);FillRect(dc,&bounds,static_cast<HBRUSH>(GetStockObject(DC_BRUSH)));
            bool pressed=(item->itemState&ODS_SELECTED)!=0;
            bool focused=(item->itemState&ODS_FOCUS)!=0 || GetFocus()==item->hwndItem;
            bool highlight=!state->action || focused;
            auto fill=highlight?state->button:state->blend(state->text,10);
            auto ink=highlight?state->buttonText:state->text;
            if(state->contrast && !highlight) fill=state->surface;
            SetDCBrushColor(dc,pressed?state->text:fill);
            int radius=MulDiv(12,GetDpiForWindow(w),96);
            RoundRect(dc,bounds.left,bounds.top,bounds.right,bounds.bottom,radius,radius);
            SetBkMode(dc,TRANSPARENT);SetTextColor(dc,pressed?state->surface:ink);
            if(state->body) SelectObject(dc,state->body);
            wchar_t label[64]{};
            GetWindowTextW(item->hwndItem,label,64);
            DrawTextW(dc,label,-1,&bounds,DT_SINGLELINE|DT_CENTER|DT_VCENTER);
            RestoreDC(dc,saved);
            return TRUE;
        }
        if (msg==WM_COMMAND && LOWORD(wp)==IDYES && state->action && HIWORD(wp)==BN_CLICKED) {
            EndDialog(w,IDYES);return TRUE;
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
    state.contrast=(contrast.dwFlags&HCF_HIGHCONTRASTON)!=0;
    return state;
}

inline void showErrorDialog(HWND owner,const wchar_t *title,const wchar_t *message) {
    auto state=appDialogColors(title,message);
    DialogBoxParamW(GetModuleHandleW(nullptr),MAKEINTRESOURCEW(4100),owner,AppDialog::proc,reinterpret_cast<LPARAM>(&state));
}

inline bool confirmAction(HWND owner,const wchar_t *title,const wchar_t *message,const wchar_t *action,const wchar_t *family) {
    auto state=appDialogColors(title,message);
    state.action=action;
    state.family=family;
    auto result=DialogBoxParamW(GetModuleHandleW(nullptr),MAKEINTRESOURCEW(4102),owner,AppDialog::proc,reinterpret_cast<LPARAM>(&state));
    if(state.heading) DeleteObject(state.heading);
    if(state.body) DeleteObject(state.body);
    return result==IDYES;
}
