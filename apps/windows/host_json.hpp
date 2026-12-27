#pragma once
#include "remote.hpp"
#include <winrt/Windows.Data.Json.h>

winrt::Windows::Data::Json::JsonObject hostJson(const RemoteHost &host);
std::optional<RemoteHost> hostFromJson(const winrt::Windows::Data::Json::JsonObject &object);
