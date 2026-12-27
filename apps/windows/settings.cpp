#define NOMINMAX
#include "settings.hpp"
#include "json_file.hpp"
#include <cmath>

namespace json_file {
JsonObject read(const std::filesystem::path &path, bool &missing) try {
    missing = false;
    std::error_code ec;
    if (!std::filesystem::exists(path, ec)) {
        missing = !ec;
        return nullptr;
    }
    std::ifstream file(path, std::ios::binary);
    if (!file) return nullptr;
    std::string bytes((std::istreambuf_iterator<char>(file)), {});
    if (bytes.starts_with("\xef\xbb\xbf")) bytes.erase(0, 3);
    JsonObject root{nullptr};
    if (file.bad() || bytes.empty() || bytes.size() > INT_MAX ||
        !MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, bytes.data(), int(bytes.size()), nullptr, 0) ||
        !JsonObject::TryParse(winrt::to_hstring(bytes), root))
        return nullptr;
    return root;
} catch (const winrt::hresult_error &) {
    return nullptr;
}
} // namespace json_file

namespace {
using namespace winrt::Windows::Data::Json;
using String = std::wstring;

JsonObject readDocument() {
    bool missing;
    auto root = json_file::read(settingsPath(), missing);
    if (missing) return JsonObject{};
    if (!root || root.HasKey(L"terminalProxyPassword")) return nullptr;
    return root;
}

// Let the system JSON encoder escape keys and values. Keep small arrays inline.
String formatted(const JsonObject &object, const String &indent = {}) {
    String result = L"{";
    for (auto item : object) {
        if (result.size() != 1) result += L',';
        result += L"\n" + indent + L"  ";
        result += JsonValue::CreateStringValue(item.Key()).Stringify();
        result += L": ";
        auto value = item.Value();
        if (value.ValueType() == JsonValueType::Object)
            result += formatted(value.GetObject(), indent + L"  ");
        else if (value.ValueType() == JsonValueType::Array && value.GetArray().Size() &&
                 value.GetArray().GetAt(0).ValueType() == JsonValueType::Object) {
            result += L"[";
            for (auto element : value.GetArray()) {
                if (result.back() != L'[') result += L',';
                result += L"\n" + indent + L"    ";
                if (element.ValueType() == JsonValueType::Object)
                    result += formatted(element.GetObject(), indent + L"    ");
                else result += element.Stringify();
            }
            result += L"\n" + indent + L"  ]";
        } else
            result += value.Stringify();
    }
    if (result.size() != 1) result += L"\n" + indent;
    return result + L"}";
}

void transfer(const JsonObject &root, Values &v, bool writing) {
    auto section = [&](const JsonObject &parent, const wchar_t *key) {
        if (parent.HasKey(key)) return parent.GetNamedObject(key);
        JsonObject obj;
        if (writing) parent.SetNamedValue(key, obj);
        return obj;
    };
    auto text = [&](const JsonObject &obj, const wchar_t *key, String &value) {
        if (writing) obj.SetNamedValue(key, JsonValue::CreateStringValue(value));
        else if (obj.HasKey(key)) {
            String input(obj.GetNamedString(key));
            if (input.find_first_of(L"\0\r\n", 0, 3) == String::npos) value = std::move(input);
        }
    };
    auto flag = [&](const JsonObject &obj, const wchar_t *key, String &value) {
        if (writing) obj.SetNamedValue(key, JsonValue::CreateBooleanValue(value == L"true"));
        else if (obj.HasKey(key)) value = obj.GetNamedBoolean(key) ? L"true" : L"false";
    };
    auto number = [&](const JsonObject &obj, const wchar_t *key, String &value, int scale) {
        if (writing) obj.SetNamedValue(key, JsonValue::CreateNumberValue(_wtoi(value.c_str()) / double(scale)));
        else if (obj.HasKey(key)) {
            double input = obj.GetNamedNumber(key) * scale;
            if (std::isfinite(input) && input >= 0 && input <= 100) value = std::to_wstring(std::lround(input));
        }
    };

    auto windows = section(root, L"windows");
    text(windows, L"shell", v[L"shell"]);
    text(windows, L"backgroundImagePath", v[L"image"]);
    text(windows, L"closeBehavior", v[L"close-behavior"]);
    flag(windows, L"trayIcon", v[L"tray-icon"]);
    flag(windows, L"promptFontFollow", v[L"prompt-font-follow"]);
    auto shortcuts = section(windows, L"shortcuts");
    auto less = [](const String &a, const String &b) { return _wcsicmp(a.c_str(), b.c_str()) < 0; };
    std::set<String, decltype(less)> assigned;
    for (const auto &a : actions) {
        auto &value = v[String(L"key.") + a.id];
        if (!writing && !shortcuts.HasKey(a.id)) continue;
        text(shortcuts, a.id, value);
        if (!writing) assigned.insert(value);
    }
    if (!writing) {
        // Explicit bindings take precedence over conflicting platform defaults.
        for (const auto &a : actions) {
            auto &value = v[String(L"key.") + a.id];
            if (!shortcuts.HasKey(a.id) && assigned.contains(value)) value.clear();
        }
    }

    if (writing && !root.HasKey(L"shell")) root.SetNamedValue(L"shell", JsonValue::CreateStringValue(L""));
    if (!writing || v[L"appearance"] != L"dark" || root.GetNamedString(L"appearance", L"") != L"system")
        text(root, L"appearance", v[L"appearance"]);
    text(root, L"appIcon", v[L"appIcon"]);
    number(root, L"opacity", v[L"opacity"], 100);
    number(root, L"backgroundImageOpacity", v[L"image-strength"], 100);
    flag(root, L"confirmRunningPrograms", v[L"confirm-running"]);
    String completion = v[L"completion"] == L"silent" ? L"visual" : v[L"completion"];
    text(root, L"commandCompletionAlert", completion);
    if (!writing) v[L"completion"] = completion == L"visual" ? L"silent" : completion;
    text(root, L"terminalProxy", v[L"terminal-proxy"]);
    text(root, L"terminalProxyUser", v[L"terminal-proxy-user"]);
    text(root, L"terminalProxyRef", v[L"terminal-proxy-ref"]);
    auto font = section(root, L"font");
    text(font, L"family", v[L"font"]);
    // macOS accepts 9–36 pt. Preserve the wider Windows range separately when needed.
    if (writing) {
        int size = _wtoi(v[L"size"].c_str());
        font.SetNamedValue(L"size", JsonValue::CreateNumberValue(std::clamp(size, 9, 36)));
        if (size < 9 || size > 36) windows.SetNamedValue(L"fontSize", JsonValue::CreateNumberValue(size));
        else if (windows.HasKey(L"fontSize")) windows.Remove(L"fontSize");
    } else {
        number(font, L"size", v[L"size"], 1);
        number(windows, L"fontSize", v[L"size"], 1);
    }
    auto cursor = section(root, L"cursor");
    text(cursor, L"shape", v[L"cursor"]);
    flag(cursor, L"blink", v[L"cursor-blink"]);
    String color = v[L"cursor-accent"] == L"true" ? L"accent" : v[L"cursor-color"];
    text(cursor, L"color", color);
    if (!writing) v[L"cursor-accent"] = color == L"accent" ? L"true" : L"false";
    if (color == L"accent") text(windows, L"cursorColor", v[L"cursor-color"]);
    else if (!writing) v[L"cursor-color"] = color;

    for (auto mode : {L"dark", L"light"}) {
        auto theme = section(root, mode);
        String prefix = String(mode) + L"-";
        for (auto key : {L"background", L"foreground", L"accent"}) text(theme, key, v[prefix + key]);
        auto &colors = v[prefix + L"ansi"];
        if (writing) {
            JsonArray ansi;
            std::wistringstream stream(colors);
            for (String rgb; stream >> rgb;) ansi.Append(JsonValue::CreateStringValue(L"#" + rgb));
            theme.SetNamedValue(L"ansi", ansi);
        } else if (theme.HasKey(L"ansi")) {
            String joined;
            for (auto item : theme.GetNamedArray(L"ansi")) {
                String rgb(item.GetString());
                if (!joined.empty()) joined += L' ';
                joined += rgb.starts_with(L'#') ? rgb.substr(1) : rgb;
            }
            colors = std::move(joined);
        }
    }
}
} // namespace

bool json_file::write(const std::filesystem::path &path, const JsonObject &root, bool replaceExisting) try {
    return writeAtomic(path, utf8(formatted(root) + L"\n"), replaceExisting);
} catch (const winrt::hresult_error &) {
    return false;
}

Values loadSettings() {
    Values defaults;
    for (const auto &o : options()) defaults[o.key] = o.value;
    auto values = defaults;
    try {
        auto root = readDocument();
        if (!root) return defaults;
        transfer(root, values, false);
    } catch (const winrt::hresult_error &) {
        return defaults;
    }
    for (auto &[key, value] : values)
        if (!settingProblem(key, value).empty()) value = defaults.at(key);
    if (!validShortcuts(values))
        for (auto &[key, value] : values)
            if (key.starts_with(L"key.")) value = defaults.at(key);
    normalizeTraySettings(values);
    auto &proxy = values[L"terminal-proxy"];
    if (!validTerminalProxy(proxy)) proxy.clear();
    if (proxy.empty() || proxy == L"off") {
        values[L"terminal-proxy-user"].clear();
        values[L"terminal-proxy-ref"].clear();
    }
    return values;
}

bool saveSettings(const Values &values, bool replaceExisting) {
    try {
        // Merge into the existing object so fields owned by another platform survive.
        auto root = readDocument();
        if (!root) return false;
        // A wrong JSON type can make loading fall back to defaults. Never write those
        // over the original file until all known fields can be decoded.
        auto current = values;
        if (root.Size()) {
            transfer(root, current, false);
            current = values;
        }
        transfer(root, current, true);
        return json_file::write(settingsPath(), root, replaceExisting);
    } catch (const winrt::hresult_error &) {
        return false;
    }
}
