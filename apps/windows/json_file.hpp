#pragma once
#include <filesystem>
#include <winrt/Windows.Data.Json.h>
#include <winrt/Windows.Foundation.Collections.h>

namespace json_file {
using winrt::Windows::Data::Json::JsonObject;
// A missing file may be initialized. A malformed or unreadable file must not be replaced.
JsonObject read(const std::filesystem::path &path, bool &missing);
bool write(const std::filesystem::path &path, const JsonObject &root, bool replaceExisting = true);
}
