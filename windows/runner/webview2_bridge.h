#ifndef RUNNER_WEBVIEW2_BRIDGE_H_
#define RUNNER_WEBVIEW2_BRIDGE_H_

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <windows.h>

#include <memory>
#include <string>
#include <vector>

#include <wrl.h>
#include <WebView2.h>

// Windows-only platform channel providing:
// - `getWebViewCookies`: reads full WebView2 cookies (including HttpOnly) via
//   ICoreWebView2CookieManager::GetCookies sharing the portable userDataPath.
// - `clearWebViewCookies`: deletes cookies scoped to exactly the requested
//   domains (or their subdomains) via DeleteCookie; parent-domain cookies
//   are retained so other sources sharing a parent are not logged out.
// - `getSystemHttpProxy`: read-only query via WinHTTP (never writes registry).
class WindowsWebView2Bridge {
 public:
  explicit WindowsWebView2Bridge(flutter::BinaryMessenger* messenger,
                                 HWND parent_hwnd);
  ~WindowsWebView2Bridge();

 private:
  enum class CookieRequestKind { kRead, kClear };

  struct PendingCookieRequest {
    CookieRequestKind kind = CookieRequestKind::kRead;
    std::string url;
    std::vector<std::string> domains;
    std::string user_data_path;
    std::string additional_args;
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result;
  };

  struct CookieClearState {
    Microsoft::WRL::ComPtr<ICoreWebView2CookieManager> cookie_manager;
    std::vector<std::wstring> domains;
    size_t index = 0;
    bool ok = true;
    std::shared_ptr<flutter::MethodResult<flutter::EncodableValue>> result;
  };

  void HandleMethodCall(
      const flutter::MethodCall<flutter::EncodableValue>& method_call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  void HandleGetWebViewCookies(
      const flutter::MethodCall<flutter::EncodableValue>& method_call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);
  void HandleClearWebViewCookies(
      const flutter::MethodCall<flutter::EncodableValue>& method_call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  void EnsureInitializedAndDrain(const std::string& user_data_path,
                                 const std::string& additional_args);
  void DrainPendingRequests(bool initialized_ok);
  void ExecuteCookieQuery(PendingCookieRequest request);
  void ExecuteCookieClear(PendingCookieRequest request);
  static void ClearNextDomain(const std::shared_ptr<CookieClearState>& state);
  static void CompleteBool(
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result,
      bool ok);
  void CompleteEmpty(
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);
  static std::string QuerySystemHttpProxy();
  static std::wstring Utf8ToWide(const std::string& input);
  static std::string WideToUtf8(const std::wstring& input);
  static std::string ExtractHttpProxyFromWinHttpString(const std::wstring& raw);

  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
  HWND parent_hwnd_;
  HWND message_hwnd_ = nullptr;
  bool alive_ = true;
  bool initializing_ = false;
  bool init_attempted_ = false;
  std::wstring initialized_user_data_path_;
  std::wstring initialized_additional_args_;
  Microsoft::WRL::ComPtr<ICoreWebView2Environment> environment_;
  Microsoft::WRL::ComPtr<ICoreWebView2Controller> controller_;
  Microsoft::WRL::ComPtr<ICoreWebView2_2> webview2_;
  std::vector<PendingCookieRequest> pending_;
};

#endif  // RUNNER_WEBVIEW2_BRIDGE_H_
