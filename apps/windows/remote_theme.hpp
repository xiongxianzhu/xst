#pragma once
#include "settings.hpp"
#include <commctrl.h>
#include <dwmapi.h>
#include <uxtheme.h>
#include <windowsx.h>

// Shared by the file browser and the separate OpenSSH askpass process.
inline constexpr UINT RemoteThemeChanged = WM_APP + 76;
inline LRESULT CALLBACK remoteListProc(HWND list,UINT m,WPARAM wp,LPARAM lp,UINT_PTR,DWORD_PTR) {
    if(m==WM_NOTIFY && reinterpret_cast<NMHDR*>(lp)->hwndFrom==ListView_GetHeader(list) &&
       reinterpret_cast<NMHDR*>(lp)->code==NM_CUSTOMDRAW)
        return SendMessageW(GetParent(list),m,wp,lp);
    if(m==WM_NCDESTROY) RemoveWindowSubclass(list,remoteListProc,1);
    return DefSubclassProc(list,m,wp,lp);
}
struct RemoteSurface {
    bool dark = false, glass = false;
    COLORREF base{}, panel{}, ink{}, muted{}, hover{};
    HBRUSH background{}, field{};
    ~RemoteSurface() { DeleteObject(background); DeleteObject(field); }
    void apply(HWND w) {
        dark = loadSettings().at(L"appearance") == L"dark";
        base = dark ? RGB(33,38,45) : RGB(234,240,245);
        panel = dark ? RGB(43,48,56) : RGB(249,251,253);
        ink = dark ? RGB(240,243,247) : RGB(32,38,44);
        muted = dark ? RGB(172,181,192) : RGB(82,93,105);
        hover = dark ? RGB(65,73,83) : RGB(215,226,235);
        DeleteObject(background); DeleteObject(field);
        background=CreateSolidBrush(base); field=CreateSolidBrush(panel);
        BOOL night=dark;
        DwmSetWindowAttribute(w,20,&night,sizeof night);
        DwmSetWindowAttribute(w,36,&ink,sizeof ink);
        DwmSetWindowAttribute(w,35,&base,sizeof base);
        COLORREF noFrame=0xfffffffe;
        DwmSetWindowAttribute(w,34,&noFrame,sizeof noFrame);
        int backdrop=3;
        MARGINS extend{-1,-1,-1,-1};
        glass=SUCCEEDED(DwmSetWindowAttribute(w,38,&backdrop,sizeof backdrop)) &&
              SUCCEEDED(DwmExtendFrameIntoClientArea(w,&extend));
        for (HWND child=GetWindow(w,GW_CHILD);child;child=GetWindow(child,GW_HWNDNEXT)) {
            wchar_t cls[64]{}; GetClassNameW(child,cls,64);
            if (!_wcsicmp(cls,L"Button")) SendMessageW(child,BM_SETSTYLE,BS_OWNERDRAW,TRUE);
            if (!_wcsicmp(cls,L"Edit") || !_wcsicmp(cls,WC_LISTVIEWW)) {
                SetWindowLongPtrW(child,GWL_EXSTYLE,GetWindowLongPtrW(child,GWL_EXSTYLE)&~WS_EX_CLIENTEDGE);
                SetWindowLongPtrW(child,GWL_STYLE,GetWindowLongPtrW(child,GWL_STYLE)&~WS_BORDER);
                SetWindowPos(child,nullptr,0,0,0,0,SWP_NOMOVE|SWP_NOSIZE|SWP_NOZORDER|SWP_NOACTIVATE|SWP_FRAMECHANGED);
                SetWindowTheme(child,dark?L"DarkMode_Explorer":L"Explorer",nullptr);
            }
            if (!_wcsicmp(cls,WC_LISTVIEWW)) {
                SetWindowSubclass(child,remoteListProc,1,0);
                ListView_SetBkColor(child,panel); ListView_SetTextBkColor(child,panel); ListView_SetTextColor(child,ink);
            }
        }
        RedrawWindow(w,nullptr,nullptr,RDW_ERASE|RDW_INVALIDATE|RDW_ALLCHILDREN);
    }
};
inline INT_PTR remoteSurfaceMessage(HWND w,UINT msg,WPARAM wp,LPARAM lp) {
    constexpr auto property=L"xst.remote.surface";
    auto surface=reinterpret_cast<RemoteSurface*>(GetPropW(w,property));
    if(msg==WM_INITDIALOG) {
        surface=new RemoteSurface;
        if (!SetPropW(w,property,surface)) { delete surface; return FALSE; }
        surface->apply(w); return FALSE;
    }
    if (!surface) return FALSE;
    switch(msg) {
    case RemoteThemeChanged: surface->apply(w); return TRUE;
    case WM_NCDESTROY: RemovePropW(w,property); delete surface; return FALSE;
    case WM_ERASEBKGND: {
        RECT r; GetClientRect(w,&r);
        FillRect(reinterpret_cast<HDC>(wp),&r,surface->glass?static_cast<HBRUSH>(GetStockObject(BLACK_BRUSH)):surface->background);
        return TRUE;
    }
    case WM_CTLCOLORSTATIC:
    case WM_CTLCOLOREDIT: {
        auto dc=reinterpret_cast<HDC>(wp);
        wchar_t cls[32]{}; GetClassNameW(reinterpret_cast<HWND>(lp),cls,32);
        bool edit=!_wcsicmp(cls,L"Edit");
        SetTextColor(dc,surface->ink); SetBkColor(dc,edit?surface->panel:surface->base);
        if (!edit) { SetBkMode(dc,TRANSPARENT); return reinterpret_cast<INT_PTR>(GetStockObject(NULL_BRUSH)); }
        return reinterpret_cast<INT_PTR>(edit?surface->field:surface->background);
    }
    case WM_DRAWITEM: {
        auto item=reinterpret_cast<DRAWITEMSTRUCT*>(lp);
        if (!item || item->CtlType!=ODT_BUTTON) break;
        auto dc=item->hDC; auto r=item->rcItem;
        bool active=item->itemState&(ODS_SELECTED|ODS_FOCUS|ODS_HOTLIGHT);
        auto fill=CreateSolidBrush(active?surface->hover:surface->panel);
        auto brush=SelectObject(dc,fill); auto pen=SelectObject(dc,GetStockObject(NULL_PEN));
        RoundRect(dc,r.left,r.top,r.right,r.bottom,10,10);
        SelectObject(dc,pen);SelectObject(dc,brush);DeleteObject(fill);
        SetBkMode(dc,TRANSPARENT);SetTextColor(dc,(item->itemState&ODS_DISABLED)?surface->muted:surface->ink);
        wchar_t label[128]{};GetWindowTextW(item->hwndItem,label,128);
        DrawTextW(dc,label,-1,&r,DT_SINGLELINE|DT_CENTER|DT_VCENTER);
        return TRUE;
    }
    case WM_NOTIFY: {
        auto hdr=reinterpret_cast<NMHDR*>(lp);
        if(!hdr || hdr->code!=NM_CUSTOMDRAW) break;
        wchar_t cls[48]{};GetClassNameW(hdr->hwndFrom,cls,48);
        if(_wcsicmp(cls,WC_HEADERW)) break;
        auto draw=reinterpret_cast<NMCUSTOMDRAW*>(lp);
        if(draw->dwDrawStage==CDDS_PREPAINT) SetWindowLongPtrW(w,DWLP_MSGRESULT,CDRF_NOTIFYITEMDRAW);
        else if(draw->dwDrawStage==CDDS_ITEMPREPAINT) {
            wchar_t text[128]{}; HDITEMW col{}; col.mask=HDI_TEXT; col.pszText=text; col.cchTextMax=128;
            Header_GetItem(hdr->hwndFrom,int(draw->dwItemSpec),&col);
            auto r=draw->rc;FillRect(draw->hdc,&r,surface->background);r.left+=6;
            SetTextColor(draw->hdc,surface->muted);SetBkMode(draw->hdc,TRANSPARENT);
            DrawTextW(draw->hdc,text,-1,&r,DT_SINGLELINE|DT_VCENTER|DT_END_ELLIPSIS);
            SetWindowLongPtrW(w,DWLP_MSGRESULT,CDRF_SKIPDEFAULT);
        } else break;
        return TRUE;
    }
    }
    return FALSE;
}
