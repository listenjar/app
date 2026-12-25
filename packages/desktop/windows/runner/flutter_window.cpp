#include "flutter_window.h"

#include <flutter/standard_method_codec.h>

#include <optional>
#include <string>
#include <utility>

#include "flutter/generated_plugin_registrant.h"
#include "instance.h"
#include "notifications.h"
#include "updates.h"
#include "utils.h"

namespace {

// |arguments|' string under |key|.
std::wstring TextIn(const flutter::EncodableMap& arguments, const char* key) {
  const auto found = arguments.find(flutter::EncodableValue(key));
  const auto* text = found == arguments.end()
                         ? nullptr
                         : std::get_if<std::string>(&found->second);
  return text == nullptr ? std::wstring() : Utf16FromUtf8(*text);
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  links_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      flutter_controller_->engine()->messenger(), "listenjar/links",
      &flutter::StandardMethodCodec::GetInstance());
  // The launch's own link arrives as a main() argument: none wait here.
  links_->SetMethodCallHandler([](const auto& call, auto result) {
    if (call.method_name() == "pending") {
      result->Success(flutter::EncodableValue(flutter::EncodableList{}));
    } else {
      result->NotImplemented();
    }
  });
  StartUpdates(GetHandle());
  updates_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      flutter_controller_->engine()->messenger(), "listenjar/updates",
      &flutter::StandardMethodCodec::GetInstance());
  updates_->SetMethodCallHandler([window = GetHandle()](const auto& call, auto result) {
    const std::string& method = call.method_name();
    if (method == "restart") {
      // After this call has answered, as the window takes the engine with it.
      ::PostMessageW(window, kRestart, 0, 0);
      result->Success();
      return;
    }
    if (method == "check") {
      CheckForUpdates();
      result->Success();
      return;
    }
    if (method == "setAutomatic") {
      const auto* enabled = std::get_if<bool>(call.arguments());
      SetAutomaticUpdates(enabled == nullptr || *enabled);
    } else if (method != "state") {
      result->NotImplemented();
      return;
    }
    flutter::EncodableMap state{
        {flutter::EncodableValue("available"), flutter::EncodableValue(UpdatesAvailable())},
        // This runner has `restart`, which the ones before it don't.
        {flutter::EncodableValue("restarts"), flutter::EncodableValue(true)},
        {flutter::EncodableValue("version"), flutter::EncodableValue(std::string(AppVersion()))}};
    if (UpdatesAvailable()) {
      state[flutter::EncodableValue("canCheck")] = flutter::EncodableValue(true);
      state[flutter::EncodableValue("automatic")] = flutter::EncodableValue(AutomaticUpdates());
    }
    result->Success(flutter::EncodableValue(state));
  });
  // lib/wakelock.dart: the display stays on while a video plays full screen.
  // The state is this thread's, the platform thread's, which every method
  // call comes on and which lasts as long as the app.
  wakelock_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      flutter_controller_->engine()->messenger(), "listenjar/wakelock",
      &flutter::StandardMethodCodec::GetInstance());
  wakelock_->SetMethodCallHandler([](const auto& call, auto result) {
    if (call.method_name() != "keep") {
      result->NotImplemented();
      return;
    }
    const auto* on = std::get_if<bool>(call.arguments());
    SetThreadExecutionState(on != nullptr && *on
                                ? ES_CONTINUOUS | ES_DISPLAY_REQUIRED
                                : ES_CONTINUOUS);
    result->Success();
  });
  // lib/appearance.dart: the title bar takes the mode chosen in Settings, or
  // the system's again.
  appearance_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "listenjar/appearance",
          &flutter::StandardMethodCodec::GetInstance());
  appearance_->SetMethodCallHandler([this](const auto& call, auto result) {
    const auto* arguments =
        std::get_if<flutter::EncodableMap>(call.arguments());
    if (call.method_name() != "set" || arguments == nullptr) {
      result->NotImplemented();
      return;
    }
    const auto chosen = arguments->find(flutter::EncodableValue("appearance"));
    const auto* name = chosen == arguments->end()
                           ? nullptr
                           : std::get_if<std::string>(&chosen->second);
    if (name != nullptr && *name == "dark") {
      SetDark(true);
    } else if (name != nullptr && *name == "light") {
      SetDark(false);
    } else {
      SetDark(std::nullopt);
    }
    result->Success();
  });
  // lib/notifications.dart. Windows asks the listener nothing: it shows an
  // app's notifications until they turn them off.
  notifications_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "listenjar/notifications",
          &flutter::StandardMethodCodec::GetInstance());
  notifications_->SetMethodCallHandler([](const auto& call, auto result) {
    const std::string& method = call.method_name();
    const auto* arguments =
        std::get_if<flutter::EncodableMap>(call.arguments());
    if (method == "access") {
      result->Success(flutter::EncodableValue(
          std::string(NotificationsAllowed() ? "on" : "off")));
    } else if (method == "ask") {
      result->Success(flutter::EncodableValue(NotificationsAllowed()));
    } else if (method == "settings") {
      OpenNotificationSettings();
      result->Success();
    } else if (method == "show" && arguments != nullptr) {
      const HRESULT shown =
          ShowNotification(TextIn(*arguments, "title"),
                           TextIn(*arguments, "body"), TextIn(*arguments, "link"));
      if (SUCCEEDED(shown)) {
        result->Success();
      } else {
        result->Error("show", "Windows has no toast: " + std::to_string(shown));
      }
    } else {
      result->NotImplemented();
    }
  });
  // lib/youtube_sign_in.dart: "open" answers with the cookies, or with null
  // once the listener has closed the window.
  youtube_sign_in_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(),
          "listenjar/youtube_sign_in",
          &flutter::StandardMethodCodec::GetInstance());
  youtube_sign_in_->SetMethodCallHandler([this](const auto& call, auto result) {
    if (call.method_name() == "close") {
      CloseYouTubeSignIn();
      result->Success();
      return;
    }
    const auto* arguments =
        std::get_if<flutter::EncodableMap>(call.arguments());
    if (call.method_name() != "open" || arguments == nullptr) {
      result->NotImplemented();
      return;
    }
    CloseYouTubeSignIn();
    std::shared_ptr<flutter::MethodResult<flutter::EncodableValue>> answer =
        std::move(result);
    youtube_page_ = YouTubeSignIn::Open(
        GetHandle(), TextIn(*arguments, "url"), TextIn(*arguments, "home"),
        TextIn(*arguments, "title"),
        [answer](HRESULT failed, const std::string& cookie) {
          if (FAILED(failed)) {
            answer->Error("webview", "WebView2 failed: " +
                                         std::to_string(failed));
          } else if (cookie.empty()) {
            answer->Success();
          } else {
            answer->Success(flutter::EncodableValue(cookie));
          }
        });
  });
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::CloseYouTubeSignIn() {
  if (const auto page = std::exchange(youtube_page_, nullptr)) {
    page->Close();
  }
}

void FlutterWindow::OnDestroy() {
  StopUpdates();
  CloseYouTubeSignIn();
  youtube_sign_in_ = nullptr;
  notifications_ = nullptr;
  updates_ = nullptr;
  links_ = nullptr;
  // Dart, which would let the display sleep again, goes with the window.
  wakelock_ = nullptr;
  SetThreadExecutionState(ES_CONTINUOUS);
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case kQuitForUpdate:
      // WinSparkle has started the installer: quit, not just hide.
      Destroy();
      return 0;
    case kRestart:
      // Quit the same way; main() opens the app again once this window, which
      // a second Listenjar.exe would only bring to the front, is gone.
      restart_ = true;
      Destroy();
      return 0;
    case WM_FONTCHANGE:
      // A broadcast, which comes to a window being destroyed too.
      if (flutter_controller_) {
        flutter_controller_->engine()->ReloadSystemFonts();
      }
      break;
    case WM_COPYDATA: {
      const auto* data = reinterpret_cast<const COPYDATASTRUCT*>(lparam);
      if (data && data->lpData && data->dwData == kOpenLink && links_) {
        std::string link(static_cast<const char*>(data->lpData), data->cbData);
        links_->InvokeMethod(
            "open", std::make_unique<flutter::EncodableValue>(link));
        return TRUE;
      }
      break;
    }
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
