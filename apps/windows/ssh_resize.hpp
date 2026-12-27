#pragma once
#include <windows.h>
#include <string>
#include "settings.hpp"
#include "session.hpp"
#include "xst_core.h"

// ConPTY reflows the prompt before Readline's remote CR + erase-line arrives.
// When it wraps, the redraw can leave one or more whole rows of the old line
// above the new one. Subsequent resizes replay those rows from ConPTY itself.
class SshResize {
    std::wstring line;
    int stale = 0;
    bool atMargin = false;
    ULONGLONG expires = 0;

    static std::wstring text(Grid *grid, int cols, int first, int last) {
        std::wstring result;
        xst_selection(grid, first * (cols + 1), last * (cols + 1) + cols, &result,
            [](void *ctx, const uint8_t *data, size_t size) {
                *static_cast<std::wstring *>(ctx) = wide(reinterpret_cast<const char *>(data), int(size));
            });
        return result;
    }

public:
    void begin(Grid *grid, int oldCols, int cols) {
        cancel();
        uint32_t x, y;
        auto flags = xst_cursor(grid, &x, &y);
        if ((flags & (XST_ALT_SCREEN | XST_APP_KEYS | XST_CURSOR_VISIBLE)) != XST_CURSOR_VISIBLE) return;
        auto current = text(grid, oldCols, (std::max)(0, int(y) - 1000 / oldCols), y);
        if (x == 1 && current.ends_with(L'\n')) current.pop_back();
        current.erase(0, current.rfind(L'\n') + 1);
        if (current.empty()) return;
        // ConPTY may pad out the last row or use cursor-forward for a space.
        // Only consider a caret at the end of a line, never a mid-line edit.
        auto end = current.find_last_not_of(L' ') + 1;
        if (!end) return;
        auto cursor = (end - 1) / oldCols * oldCols + x;
        if (cursor < end && end % oldCols == 0 && x <= 1) cursor += oldCols;
        if (cursor > end + 1 || (cursor < end && x != oldCols - 1)) return;
        // At the right margin the caret can still be on the last cell.
        const bool margin = x == oldCols - 1 && current.size() == cursor + 1;
        current.resize(cursor + margin, L' ');
        if (current.size() < cols || current.size() > 1000) return;
        if (!(flags & XST_BRACKETED_PASTE) && !current.ends_with(L"# ") &&
            !current.ends_with(L"$ ") && !current.ends_with(L"> ")) return;
        if (cursor < cols) return;
        stale = cursor / cols;
        line = std::move(current);
        expires = GetTickCount64() + 2000;
    }

    void cancel() {
        line.clear();
        atMargin = false;
    }

    void onOutput(Grid *grid, int cols, Session &session) {
        if (line.empty()) return;
        uint32_t x, y;
        auto flags = xst_cursor(grid, &x, &y);
        if (GetTickCount64() > expires || (flags & (XST_ALT_SCREEN | XST_APP_KEYS))) return cancel();
        if (!(flags & XST_CURSOR_VISIBLE)) return;
        const int wrapped = int(line.size() - 1) / cols;
        const int first = int(y) - wrapped - stale;
        const int tail = int(line.size()) % cols;
        // When only a trailing space crosses the margin ConPTY may emit
        // CRLF instead of a soft wrap. Only accept that break if seen before
        // the redraw, never merge ordinary identical lines of output.
        if (x <= 1 && y >= stale && line.find_last_not_of(L' ') < stale * cols &&
            text(grid, cols, y - stale, y) == line.substr(0, stale * cols) + L"\n")
            atMargin = true;
        if (first < 0 || x != (tail ? tail : cols - 1)) return;
        auto expected = line.substr(0, stale * cols) + line;
        auto visible = text(grid, cols, first, y);
        if (atMargin && visible.size() > stale * cols && visible[stale * cols] == L'\n')
            visible.erase(stale * cols, 1);
        if (visible.size() > expected.size() && visible.find_first_not_of(L' ', expected.size()) == visible.npos)
            visible.resize(expected.size());
        if (visible != expected && visible + L' ' != expected) return;
        cancel();

        // Only coordinates go on the command line. Never send input to the host.
        wchar_t self[32768];
        const auto len = GetModuleFileNameW(nullptr, self, DWORD(std::size(self)));
        if (!len || len >= std::size(self)) return;
        auto helper = std::filesystem::path(self).replace_filename(L"xst-console.exe");
        expected.resize((stale + wrapped + 1) * cols, L' ');
        auto environment = L"XST_REDRAW=" + expected;
        environment.push_back(0);
        auto command = L"xst-console.exe " + std::to_wstring(cols) + L" " + std::to_wstring(x) +
                       L" " + std::to_wstring(y) + L" " + std::to_wstring(stale);
        session.repairPrompt(helper.c_str(), std::move(command), environment.data());
    }
};
