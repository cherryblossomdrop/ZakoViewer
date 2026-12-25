#include "webview2_bridge.h"

#include <flutter/standard_method_codec.h>
#include <objbase.h>
#include <winhttp.h>
#include <wrl/event.h>
#include <WebView2EnvironmentOptions.h>

#include <algorithm>
#include <cwctype>
#include <utility>

namespace {

constexpr auto kChannelName = "moe.zako.viewer/windows_capabilities";
constexpr auto kMethodGetWebViewCookies = "getWebViewCookies";
constexpr auto kMethodClearWebViewCookies = "clearWebViewCookies";
constexpr auto kMethodGetSystemHttpProxy = "getSystemHttpProxy";

std::string GetOptionalString(const flutter::EncodableMap& map,
                              const char* key) {
  const auto it = map.find(flutter::EncodableValue(key));
  if (it == map.end()) return "";
  if (const auto* val = std::get_if<std::string>(&it->second)) {
    return *val;
  }
  return "";
}

std::vector<std::string> GetOptionalStringList(
    const flutter::EncodableMap& map, const char* key) {
  std::vector<std::string> out;
  const auto it = map.find(flutter::EncodableValue(key));
  if (it == map.end()) return out;
  if (const auto* list = std::get_if<flutter::EncodableList>(&it->second)) {
    for (const auto& entry : *list) {
      if (const auto* val = std::get_if<std::string>(&entry)) {
        out.push_back(*val);
      }
    }
  }
  return out;
}

std::string TrimAscii(const std::string& input) {
  size_t start = 0;
  while (start < input.size() &&
         static_cast<unsigned char>(input[start]) <= ' ') {
    ++start;
  }
  size_t end = input.size();
  while (end > start && static_cast<unsigned char>(input[end - 1]) <= ' ') {
    --end;
  }
  return input.substr(start, end - start);
}

}  // namespace

WindowsWebView2Bridge::WindowsWebView2Bridge(
    flutter::BinaryMessenger* messenger, HWND parent_hwnd)
    : parent_hwnd_(parent_hwnd) {
  channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          messenger, kChannelName,
          &flutter::StandardMethodCodec::GetInstance());
  channel_->SetMethodCallHandler(
      [this](const auto& call, auto result) {
        HandleMethodCall(call, std::move(result));
      });
}

WindowsWebView2Bridge::~WindowsWebView2Bridge() {
  alive_ = false;
  if (controller_) {
    controller_->Close();
    controller_.Reset();
  }
  webview2_.Reset();
  environment_.Reset();
  if (message_hwnd_ != nullptr) {
    DestroyWindow(message_hwnd_);
    message_hwnd_ = nullptr;
  }
  for (auto& req : pending_) {
    if (req.kind == CookieRequestKind::kClear) {
      CompleteBool(std::move(req.result), false);
    } else {
      CompleteEmpty(std::move(req.result));
    }
  }
  pending_.clear();
}

void WindowsWebView2Bridge::HandleMethodCall(
    const flutter::MethodCall<flutter::EncodableValue>& method_call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  const auto& name = method_call.method_name();
  if (name == kMethodGetSystemHttpProxy) {
    result->Success(flutter::EncodableValue(QuerySystemHttpProxy()));
    return;
  }
  if (name == kMethodGetWebViewCookies) {
    HandleGetWebViewCookies(method_call, std::move(result));
    return;
  }
  if (name == kMethodClearWebViewCookies) {
    HandleClearWebViewCookies(method_call, std::move(result));
    return;
  }
  result->NotImplemented();
}

void WindowsWebView2Bridge::HandleGetWebViewCookies(
    const flutter::MethodCall<flutter::EncodableValue>& method_call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  const auto* map = std::get_if<flutter::EncodableMap>(method_call.arguments());
  if (!map) {
    CompleteEmpty(std::move(result));
    return;
  }
  const std::string url = TrimAscii(GetOptionalString(*map, "url"));
  const std::string user_data_path =
      TrimAscii(GetOptionalString(*map, "userDataPath"));
  const std::string additional_args =
      TrimAscii(GetOptionalString(*map, "additionalArguments"));
  if (url.empty() || user_data_path.empty()) {
    CompleteEmpty(std::move(result));
    return;
  }

  PendingCookieRequest req;
  req.kind = CookieRequestKind::kRead;
  req.url = url;
  req.user_data_path = user_data_path;
  req.additional_args = additional_args;
  req.result = std::move(result);
  if (webview2_) {
    ExecuteCookieQuery(std::move(req));
    return;
  }

  pending_.push_back(std::move(req));
  if (!initializing_) {
    EnsureInitializedAndDrain(user_data_path, additional_args);
  }
}

void WindowsWebView2Bridge::HandleClearWebViewCookies(
    const flutter::MethodCall<flutter::EncodableValue>& method_call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  const auto* map = std::get_if<flutter::EncodableMap>(method_call.arguments());
  if (!map) {
    CompleteBool(std::move(result), false);
    return;
  }
  std::vector<std::string> domains;
  for (const auto& raw : GetOptionalStringList(*map, "domains")) {
    std::string domain = TrimAscii(raw);
    std::transform(domain.begin(), domain.end(), domain.begin(),
                   [](unsigned char ch) {
                     return static_cast<char>(
                         ch >= 'A' && ch <= 'Z' ? ch + 32 : ch);
                   });
    if (domain.rfind("*.", 0) == 0) domain = domain.substr(2);
    if (!domain.empty() && domain.front() == '.') domain = domain.substr(1);
    if (!domain.empty() &&
        std::find(domains.begin(), domains.end(), domain) == domains.end()) {
      domains.push_back(domain);
    }
  }
  if (domains.empty()) {
    CompleteBool(std::move(result), true);
    return;
  }
  const std::string user_data_path =
      TrimAscii(GetOptionalString(*map, "userDataPath"));
  const std::string additional_args =
      TrimAscii(GetOptionalString(*map, "additionalArguments"));
  if (user_data_path.empty()) {
    CompleteBool(std::move(result), false);
    return;
  }
  PendingCookieRequest req;
  req.kind = CookieRequestKind::kClear;
  req.domains = domains;
  req.user_data_path = user_data_path;
  req.additional_args = additional_args;
  req.result = std::move(result);
  if (webview2_) {
    ExecuteCookieClear(std::move(req));
    return;
  }
  pending_.push_back(std::move(req));
  if (!initializing_) {
    EnsureInitializedAndDrain(user_data_path, additional_args);
  }
}

void WindowsWebView2Bridge::EnsureInitializedAndDrain(
    const std::string& user_data_path, const std::string& additional_args) {
  if (initializing_) return;
  if (init_attempted_ && !webview2_) {
    DrainPendingRequests(false);
    return;
  }

  initializing_ = true;
  init_attempted_ = true;
  initialized_user_data_path_ = Utf8ToWide(user_data_path);
  initialized_additional_args_ = Utf8ToWide(additional_args);

  if (message_hwnd_ == nullptr) {
    message_hwnd_ = CreateWindowExW(
        0, L"STATIC", L"ZakoWebView2CookieHost", WS_POPUP, 0, 0, 0, 0,
        parent_hwnd_, nullptr, GetModuleHandleW(nullptr), nullptr);
  }
  if (message_hwnd_ == nullptr) {
    initializing_ = false;
    DrainPendingRequests(false);
    return;
  }

  Microsoft::WRL::ComPtr<CoreWebView2EnvironmentOptions> options;
  if (!initialized_additional_args_.empty()) {
    options = Microsoft::WRL::Make<CoreWebView2EnvironmentOptions>();
    if (options) {
      options->put_AdditionalBrowserArguments(
          initialized_additional_args_.c_str());
    }
  }

  const HRESULT hr = CreateCoreWebView2EnvironmentWithOptions(
      nullptr, initialized_user_data_path_.c_str(), options.Get(),
      Microsoft::WRL::Callback<
          ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler>(
          [this](HRESULT env_hr,
                 ICoreWebView2Environment* env) -> HRESULT {
            if (!alive_) return S_OK;
            if (FAILED(env_hr) || env == nullptr) {
              initializing_ = false;
              DrainPendingRequests(false);
              return S_OK;
            }
            environment_ = env;
            const HRESULT ctrl_hr = env->CreateCoreWebView2Controller(
                message_hwnd_,
                Microsoft::WRL::Callback<
                    ICoreWebView2CreateCoreWebView2ControllerCompletedHandler>(
                    [this](HRESULT c_hr,
                           ICoreWebView2Controller* controller) -> HRESULT {
                      if (!alive_) return S_OK;
                      initializing_ = false;
                      if (FAILED(c_hr) || controller == nullptr) {
                        DrainPendingRequests(false);
                        return S_OK;
                      }
                      controller_ = controller;
                      controller_->put_IsVisible(FALSE);
                      Microsoft::WRL::ComPtr<ICoreWebView2> core;
                      if (FAILED(controller_->get_CoreWebView2(&core)) ||
                          !core) {
                        DrainPendingRequests(false);
                        return S_OK;
                      }
                      if (FAILED(core.As(&webview2_)) || !webview2_) {
                        DrainPendingRequests(false);
                        return S_OK;
                      }
                      DrainPendingRequests(true);
                      return S_OK;
                    })
                    .Get());
            if (FAILED(ctrl_hr)) {
              initializing_ = false;
              DrainPendingRequests(false);
            }
            return S_OK;
          })
          .Get());

  if (FAILED(hr)) {
    initializing_ = false;
    DrainPendingRequests(false);
  }
}

void WindowsWebView2Bridge::DrainPendingRequests(bool initialized_ok) {
  std::vector<PendingCookieRequest> queue;
  queue.swap(pending_);
  for (auto& req : queue) {
    if (initialized_ok && webview2_) {
      if (req.kind == CookieRequestKind::kClear) {
        ExecuteCookieClear(std::move(req));
      } else {
        ExecuteCookieQuery(std::move(req));
      }
    } else if (req.kind == CookieRequestKind::kClear) {
      CompleteBool(std::move(req.result), false);
    } else {
      CompleteEmpty(std::move(req.result));
    }
  }
}

void WindowsWebView2Bridge::ExecuteCookieQuery(PendingCookieRequest request) {
  if (!webview2_) {
    CompleteEmpty(std::move(request.result));
    return;
  }

  Microsoft::WRL::ComPtr<ICoreWebView2CookieManager> cookie_manager;
  if (FAILED(webview2_->get_CookieManager(&cookie_manager)) ||
      !cookie_manager) {
    CompleteEmpty(std::move(request.result));
    return;
  }

  std::string default_ua;
  Microsoft::WRL::ComPtr<ICoreWebView2Settings> settings;
  if (SUCCEEDED(webview2_->get_Settings(&settings)) && settings) {
    Microsoft::WRL::ComPtr<ICoreWebView2Settings2> settings2;
    if (SUCCEEDED(settings.As(&settings2)) && settings2) {
      LPWSTR ua_raw = nullptr;
      if (SUCCEEDED(settings2->get_UserAgent(&ua_raw)) && ua_raw != nullptr) {
        default_ua = WideToUtf8(ua_raw);
        CoTaskMemFree(ua_raw);
      }
    }
  }

  auto shared_result = std::shared_ptr<
      flutter::MethodResult<flutter::EncodableValue>>(
      std::move(request.result));
  const std::wstring wide_url = Utf8ToWide(request.url);
  const HRESULT hr = cookie_manager->GetCookies(
      wide_url.c_str(),
      Microsoft::WRL::Callback<ICoreWebView2GetCookiesCompletedHandler>(
          [shared_result, default_ua](
              HRESULT q_hr, ICoreWebView2CookieList* list) -> HRESULT {
            std::string cookie_header;
            if (SUCCEEDED(q_hr) && list != nullptr) {
              UINT count = 0;
              if (SUCCEEDED(list->get_Count(&count))) {
                for (UINT i = 0; i < count; ++i) {
                  Microsoft::WRL::ComPtr<ICoreWebView2Cookie> cookie;
                  if (FAILED(list->GetValueAtIndex(i, &cookie)) || !cookie) {
                    continue;
                  }
                  LPWSTR name_raw = nullptr;
                  LPWSTR val_raw = nullptr;
                  if (SUCCEEDED(cookie->get_Name(&name_raw)) &&
                      SUCCEEDED(cookie->get_Value(&val_raw)) &&
                      name_raw != nullptr && val_raw != nullptr) {
                    const std::string name = WideToUtf8(name_raw);
                    const std::string val = WideToUtf8(val_raw);
                    if (!name.empty()) {
                      if (!cookie_header.empty()) {
                        cookie_header.append("; ");
                      }
                      cookie_header.append(name);
                      cookie_header.push_back('=');
                      cookie_header.append(val);
                    }
                  }
                  if (name_raw != nullptr) CoTaskMemFree(name_raw);
                  if (val_raw != nullptr) CoTaskMemFree(val_raw);
                }
              }
            }
            flutter::EncodableMap payload;
            payload[flutter::EncodableValue("cookie")] =
                flutter::EncodableValue(cookie_header);
            payload[flutter::EncodableValue("userAgent")] =
                flutter::EncodableValue(default_ua);
            shared_result->Success(flutter::EncodableValue(payload));
            return S_OK;
          })
          .Get());

  if (FAILED(hr)) {
    flutter::EncodableMap empty;
    empty[flutter::EncodableValue("cookie")] = flutter::EncodableValue("");
    empty[flutter::EncodableValue("userAgent")] =
        flutter::EncodableValue(default_ua);
    shared_result->Success(flutter::EncodableValue(empty));
  }
}

void WindowsWebView2Bridge::ExecuteCookieClear(PendingCookieRequest request) {
  if (!webview2_) {
    CompleteBool(std::move(request.result), false);
    return;
  }
  Microsoft::WRL::ComPtr<ICoreWebView2CookieManager> cookie_manager;
  if (FAILED(webview2_->get_CookieManager(&cookie_manager)) ||
      !cookie_manager) {
    CompleteBool(std::move(request.result), false);
    return;
  }
  auto state = std::make_shared<CookieClearState>();
  state->cookie_manager = cookie_manager;
  for (const auto& domain : request.domains) {
    state->domains.push_back(Utf8ToWide(domain));
  }
  state->result = std::shared_ptr<flutter::MethodResult<flutter::EncodableValue>>(
      std::move(request.result));
  ClearNextDomain(state);
}

// static
void WindowsWebView2Bridge::ClearNextDomain(
    const std::shared_ptr<CookieClearState>& state) {
  if (state->index >= state->domains.size()) {
    state->result->Success(flutter::EncodableValue(state->ok));
    return;
  }
  const std::wstring target = state->domains[state->index];
  const std::wstring url = L"https://" + target + L"/";
  const HRESULT hr = state->cookie_manager->GetCookies(
      url.c_str(),
      Microsoft::WRL::Callback<ICoreWebView2GetCookiesCompletedHandler>(
          [state, target](HRESULT q_hr,
                          ICoreWebView2CookieList* list) -> HRESULT {
            if (FAILED(q_hr) || list == nullptr) {
              state->ok = false;
            } else {
              UINT count = 0;
              if (FAILED(list->get_Count(&count))) state->ok = false;
              for (UINT i = 0; i < count; ++i) {
                Microsoft::WRL::ComPtr<ICoreWebView2Cookie> cookie;
                if (FAILED(list->GetValueAtIndex(i, &cookie)) || !cookie) {
                  state->ok = false;
                  continue;
                }
                LPWSTR domain_raw = nullptr;
                std::wstring cookie_domain;
                if (SUCCEEDED(cookie->get_Domain(&domain_raw)) &&
                    domain_raw != nullptr) {
                  cookie_domain = domain_raw;
                }
                if (domain_raw != nullptr) CoTaskMemFree(domain_raw);
                std::transform(cookie_domain.begin(), cookie_domain.end(),
                               cookie_domain.begin(),
                               [](wchar_t ch) { return std::towlower(ch); });
                if (!cookie_domain.empty() && cookie_domain.front() == L'.') {
                  cookie_domain = cookie_domain.substr(1);
                }
                const bool scoped_to_target =
                    cookie_domain == target ||
                    (cookie_domain.size() > target.size() &&
                     cookie_domain.compare(cookie_domain.size() - target.size(),
                                           target.size(), target) == 0 &&
                     cookie_domain[cookie_domain.size() - target.size() - 1] ==
                         L'.');
                if (scoped_to_target &&
                    FAILED(state->cookie_manager->DeleteCookie(cookie.Get()))) {
                  state->ok = false;
                }
              }
            }
            state->index += 1;
            ClearNextDomain(state);
            return S_OK;
          })
          .Get());
  if (FAILED(hr)) {
    state->ok = false;
    state->index += 1;
    ClearNextDomain(state);
  }
}

// static
void WindowsWebView2Bridge::CompleteBool(
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result,
    bool ok) {
  if (!result) return;
  result->Success(flutter::EncodableValue(ok));
}

void WindowsWebView2Bridge::CompleteEmpty(
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  if (!result) return;
  flutter::EncodableMap empty;
  empty[flutter::EncodableValue("cookie")] = flutter::EncodableValue("");
  empty[flutter::EncodableValue("userAgent")] = flutter::EncodableValue("");
  result->Success(flutter::EncodableValue(empty));
}

// static
std::string WindowsWebView2Bridge::QuerySystemHttpProxy() {
  WINHTTP_CURRENT_USER_IE_PROXY_CONFIG config = {};
  if (!WinHttpGetIEProxyConfigForCurrentUser(&config)) {
    return "";
  }
  std::string resolved;
  if (config.lpszProxy != nullptr) {
    resolved = ExtractHttpProxyFromWinHttpString(config.lpszProxy);
  }
  if (config.lpszAutoConfigUrl != nullptr) {
    GlobalFree(config.lpszAutoConfigUrl);
  }
  if (config.lpszProxy != nullptr) {
    GlobalFree(config.lpszProxy);
  }
  if (config.lpszProxyBypass != nullptr) {
    GlobalFree(config.lpszProxyBypass);
  }
  return resolved;
}

// static
std::string WindowsWebView2Bridge::ExtractHttpProxyFromWinHttpString(
    const std::wstring& raw) {
  const std::string utf8 = TrimAscii(WideToUtf8(raw));
  if (utf8.empty()) return "";
  if (utf8.find('=') == std::string::npos) {
    return utf8;
  }
  std::string fallback;
  size_t pos = 0;
  while (pos < utf8.size()) {
    size_t semi = utf8.find(';', pos);
    if (semi == std::string::npos) semi = utf8.size();
    const std::string entry = TrimAscii(utf8.substr(pos, semi - pos));
    pos = semi + 1;
    const size_t eq = entry.find('=');
    if (eq == std::string::npos) continue;
    std::string scheme = TrimAscii(entry.substr(0, eq));
    std::transform(scheme.begin(), scheme.end(), scheme.begin(),
                   [](unsigned char ch) {
                     return static_cast<char>(
                         ch >= 'A' && ch <= 'Z' ? ch + 32 : ch);
                   });
    const std::string addr = TrimAscii(entry.substr(eq + 1));
    if (addr.empty()) continue;
    if (scheme == "http") return addr;
    if (scheme == "https" && fallback.empty()) fallback = addr;
  }
  return fallback;
}

// static
std::wstring WindowsWebView2Bridge::Utf8ToWide(const std::string& input) {
  if (input.empty()) return L"";
  const int needed = MultiByteToWideChar(
      CP_UTF8, 0, input.data(), static_cast<int>(input.size()), nullptr, 0);
  if (needed <= 0) return L"";
  std::wstring out(static_cast<size_t>(needed), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, input.data(), static_cast<int>(input.size()),
                      out.data(), needed);
  return out;
}

// static
std::string WindowsWebView2Bridge::WideToUtf8(const std::wstring& input) {
  if (input.empty()) return "";
  const int needed = WideCharToMultiByte(
      CP_UTF8, 0, input.data(), static_cast<int>(input.size()), nullptr, 0,
      nullptr, nullptr);
  if (needed <= 0) return "";
  std::string out(static_cast<size_t>(needed), '\0');
  WideCharToMultiByte(CP_UTF8, 0, input.data(), static_cast<int>(input.size()),
                      out.data(), needed, nullptr, nullptr);
  return out;
}
