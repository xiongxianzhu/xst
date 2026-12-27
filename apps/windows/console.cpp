#define NOMINMAX
#include <windows.h>
#include <string>

// Runs only in the target SSH session's ConPTY. Check the complete region
// again: a keystroke, output or another resize may already have changed it.
int wmain(int argc, wchar_t **argv) {
    auto expected = _wgetenv(L"XST_REDRAW");
    if (argc != 5 || !expected) return 1;
    const int cols = _wtoi(argv[1]), x = _wtoi(argv[2]), y = _wtoi(argv[3]), stale = _wtoi(argv[4]);
    if (cols < 1 || cols > 1000 || x < 0 || x >= cols || y < 1 || y >= 500 || stale < 1 || stale > y)
        return 1;
    const auto count = wcslen(expected);
    if (count % cols || count > size_t(y + 1) * cols || count <= size_t(stale) * cols) return 1;
    HANDLE out = CreateFileW(L"CONOUT$", GENERIC_READ | GENERIC_WRITE,
                             FILE_SHARE_READ | FILE_SHARE_WRITE, nullptr, OPEN_EXISTING, 0, nullptr);
    if (out == INVALID_HANDLE_VALUE) return 1;
    CONSOLE_SCREEN_BUFFER_INFO info{};
    COORD start{0, SHORT(y + 1 - count / cols)};
    DWORD read = 0;
    std::wstring actual(count, L' ');
    if (!ReadConsoleOutputCharacterW(out, actual.data(), DWORD(count), start, &read) ||
        read != count || actual != expected || !GetConsoleScreenBufferInfo(out, &info) ||
        info.dwSize.X != cols || info.dwCursorPosition.X != x || info.dwCursorPosition.Y != y)
        return 0;
    SMALL_RECT source{0, SHORT(start.Y + stale), SHORT(cols - 1), SHORT(y)};
    CHAR_INFO blank{};
    blank.Char.UnicodeChar = L' ';
    blank.Attributes = info.wAttributes;
    return ScrollConsoleScreenBufferW(out, &source, nullptr, start, &blank) &&
           SetConsoleCursorPosition(out, {SHORT(x), SHORT(y - stale)}) ? 0 : 1;
}
