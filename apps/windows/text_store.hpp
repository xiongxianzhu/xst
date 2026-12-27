#pragma once

#include <msctf.h>
#include <textstor.h>
#include <wrl/client.h>
#include <algorithm>
#include <string>

// TSF owns the marked text until composition ends. Only committed text goes to the PTY.
class TextStore final : public ITextStoreACP, public ITfContextOwnerCompositionSink {
    ULONG refs = 1;
    DWORD lock = 0, pending = 0, mask = 0;
    Microsoft::WRL::ComPtr<ITextStoreACPSink> sink;
    TS_SELECTION_ACP selection{0, 0, {TS_AE_END, FALSE}};
    std::wstring text, ready;
    bool composing = false;
    HWND window;
    RECT caret{};
    bool range(LONG a, LONG b) const { return a >= 0 && a <= b && size_t(b) <= text.size(); }

  public:
    static constexpr UINT Committed = WM_APP + 3;
    explicit TextStore(HWND w) : window(w) {}
    const std::wstring &marked() const { return text; }
    std::wstring take() {
        std::wstring result;
        result.swap(ready);
        return result;
    }
    void location(RECT client) {
        MapWindowPoints(window, nullptr, reinterpret_cast<POINT *>(&client), 2);
        if (!EqualRect(&caret, &client)) {
            caret = client;
            if (sink && (mask & TS_AS_LAYOUT_CHANGE))
                sink->OnLayoutChange(TS_LC_CHANGE, 1);
        }
    }
    STDMETHODIMP QueryInterface(REFIID id, void **out) override {
        *out = nullptr;
        if (id == IID_IUnknown || id == IID_ITextStoreACP)
            *out = static_cast<ITextStoreACP *>(this);
        if (id == IID_ITfContextOwnerCompositionSink)
            *out = static_cast<ITfContextOwnerCompositionSink *>(this);
        if (!*out)
            return E_NOINTERFACE;
        AddRef();
        return S_OK;
    }
    STDMETHODIMP_(ULONG) AddRef() override { return ++refs; }
    STDMETHODIMP_(ULONG) Release() override {
        ULONG n = --refs;
        if (!n)
            delete this;
        return n;
    }
    STDMETHODIMP AdviseSink(REFIID id, IUnknown *object, DWORD flags) override {
        if (id != IID_ITextStoreACPSink)
            return E_NOINTERFACE;
        Microsoft::WRL::ComPtr<ITextStoreACPSink> next;
        HRESULT hr = object->QueryInterface(IID_PPV_ARGS(&next));
        if (FAILED(hr))
            return hr;
        if (sink && sink.Get() != next.Get())
            return CONNECT_E_ADVISELIMIT;
        sink = next;
        mask = flags;
        return S_OK;
    }
    STDMETHODIMP UnadviseSink(IUnknown *object) override {
        Microsoft::WRL::ComPtr<ITextStoreACPSink> old;
        if (!object || FAILED(object->QueryInterface(IID_PPV_ARGS(&old))) || old.Get() != sink.Get())
            return CONNECT_E_NOCONNECTION;
        sink.Reset();
        return S_OK;
    }
    STDMETHODIMP RequestLock(DWORD flags, HRESULT *result) override {
        if (!sink)
            return E_UNEXPECTED;
        if (lock) {
            if (flags & TS_LF_SYNC)
                *result = TS_E_SYNCHRONOUS;
            else {
                pending |= flags;
                *result = TS_S_ASYNC;
            }
            return S_OK;
        }
        lock = flags;
        *result = sink->OnLockGranted(flags);
        while (pending && sink) {
            lock = pending;
            pending = 0;
            sink->OnLockGranted(lock);
        }
        lock = 0;
        if (!composing && !text.empty()) {
            TS_TEXTCHANGE change{0, LONG(text.size()), 0};
            if (ready.empty()) PostMessageW(window, Committed, 0, 0);
            ready += text;
            text.clear();
            selection = {0, 0, {TS_AE_END, FALSE}};
            if (sink && (mask & TS_AS_TEXT_CHANGE))
                sink->OnTextChange(0, &change);
            if (sink && (mask & TS_AS_SEL_CHANGE))
                sink->OnSelectionChange();
        }
        InvalidateRect(window, nullptr, FALSE);
        return S_OK;
    }
    STDMETHODIMP GetStatus(TS_STATUS *s) override {
        *s = {0, TS_SS_NOHIDDENTEXT};
        return S_OK;
    }
    STDMETHODIMP QueryInsert(LONG a, LONG b, ULONG, LONG *start, LONG *end) override {
        if (!range(a, b))
            return TS_E_INVALIDPOS;
        *start = a;
        *end = b;
        return S_OK;
    }
    STDMETHODIMP GetSelection(ULONG i, ULONG count, TS_SELECTION_ACP *value, ULONG *got) override {
        if (!lock)
            return TS_E_NOLOCK;
        *got = 0;
        if (count && (i == TS_DEFAULT_SELECTION || i == 0)) {
            *value = selection;
            *got = 1;
        }
        return S_OK;
    }
    STDMETHODIMP SetSelection(ULONG n, const TS_SELECTION_ACP *value) override {
        if ((lock & TS_LF_READWRITE) != TS_LF_READWRITE)
            return TS_E_NOLOCK;
        if (n != 1 || !range(value->acpStart, value->acpEnd))
            return TS_E_INVALIDPOS;
        selection = *value;
        return S_OK;
    }
    STDMETHODIMP GetText(LONG a, LONG b, WCHAR *buf, ULONG capacity, ULONG *copied, TS_RUNINFO *runs,
                         ULONG maxRuns, ULONG *nRuns, LONG *next) override {
        if (!lock)
            return TS_E_NOLOCK;
        if (b == -1)
            b = LONG(text.size());
        if (!range(a, b))
            return TS_E_INVALIDPOS;
        ULONG n = b - a;
        if (capacity)
            n = std::min(n, capacity);
        *copied = capacity ? n : 0;
        if (*copied)
            text.copy(buf, n, a);
        *nRuns = (maxRuns && n) ? 1 : 0;
        if (*nRuns)
            runs[0] = {n, TS_RT_PLAIN};
        *next = a + n;
        return S_OK;
    }
    STDMETHODIMP SetText(DWORD, LONG a, LONG b, const WCHAR *s, ULONG n, TS_TEXTCHANGE *change) override {
        if ((lock & TS_LF_READWRITE) != TS_LF_READWRITE)
            return TS_E_NOLOCK;
        if (!range(a, b))
            return TS_E_INVALIDPOS;
        text.replace(a, b - a, s ? s : L"", n);
        selection = {a + LONG(n), a + LONG(n), {TS_AE_END, FALSE}};
        *change = {a, b, a + LONG(n)};
        return S_OK;
    }
    STDMETHODIMP InsertTextAtSelection(DWORD flags, const WCHAR *s, ULONG n, LONG *a, LONG *b,
                                       TS_TEXTCHANGE *change) override {
        if (!lock)
            return TS_E_NOLOCK;
        LONG start = selection.acpStart, end = selection.acpEnd;
        if (a)
            *a = start;
        if (b)
            *b = (flags & TS_IAS_QUERYONLY) ? end : start + LONG(n);
        if (flags & TS_IAS_QUERYONLY)
            return S_OK;
        TS_TEXTCHANGE scratch{};
        return SetText(0, start, end, s, n, change ? change : &scratch);
    }
    STDMETHODIMP GetFormattedText(LONG, LONG, IDataObject **) override { return E_NOTIMPL; }
    STDMETHODIMP GetEmbedded(LONG, REFGUID, REFIID, IUnknown **) override { return TS_E_NOOBJECT; }
    STDMETHODIMP QueryInsertEmbedded(const GUID *, const FORMATETC *, BOOL *ok) override {
        *ok = FALSE;
        return S_OK;
    }
    STDMETHODIMP InsertEmbedded(DWORD, LONG, LONG, IDataObject *, TS_TEXTCHANGE *) override {
        return TS_E_FORMAT;
    }
    STDMETHODIMP InsertEmbeddedAtSelection(DWORD, IDataObject *, LONG *, LONG *, TS_TEXTCHANGE *) override {
        return TS_E_FORMAT;
    }
    STDMETHODIMP RequestSupportedAttrs(DWORD, ULONG, const TS_ATTRID *) override { return S_OK; }
    STDMETHODIMP RequestAttrsAtPosition(LONG, ULONG, const TS_ATTRID *, DWORD) override { return S_OK; }
    STDMETHODIMP RequestAttrsTransitioningAtPosition(LONG, ULONG, const TS_ATTRID *, DWORD) override {
        return S_OK;
    }
    STDMETHODIMP FindNextAttrTransition(LONG, LONG halt, ULONG, const TS_ATTRID *, DWORD, LONG *next,
                                        BOOL *found, LONG *offset) override {
        *next = halt;
        *found = FALSE;
        *offset = 0;
        return S_OK;
    }
    STDMETHODIMP RetrieveRequestedAttrs(ULONG, TS_ATTRVAL *, ULONG *got) override {
        *got = 0;
        return S_OK;
    }
    STDMETHODIMP GetEndACP(LONG *end) override {
        if (!lock)
            return TS_E_NOLOCK;
        *end = LONG(text.size());
        return S_OK;
    }
    STDMETHODIMP GetActiveView(TsViewCookie *view) override {
        *view = 1;
        return S_OK;
    }
    STDMETHODIMP GetACPFromPoint(TsViewCookie, const POINT *, DWORD, LONG *pos) override {
        *pos = selection.acpEnd;
        return S_OK;
    }
    STDMETHODIMP GetTextExt(TsViewCookie, LONG, LONG, RECT *r, BOOL *clip) override {
        *r = caret;
        *clip = FALSE;
        return S_OK;
    }
    STDMETHODIMP GetScreenExt(TsViewCookie, RECT *r) override {
        GetClientRect(window, r);
        MapWindowPoints(window, nullptr, reinterpret_cast<POINT *>(r), 2);
        return S_OK;
    }
    STDMETHODIMP GetWnd(TsViewCookie, HWND *w) override {
        *w = window;
        return S_OK;
    }
    STDMETHODIMP OnStartComposition(ITfCompositionView *, BOOL *ok) override {
        composing = true;
        *ok = TRUE;
        return S_OK;
    }
    STDMETHODIMP OnUpdateComposition(ITfCompositionView *, ITfRange *) override { return S_OK; }
    STDMETHODIMP OnEndComposition(ITfCompositionView *) override {
        composing = false;
        return S_OK;
    }
};
