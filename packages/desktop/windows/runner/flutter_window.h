#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/encodable_value.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>

#include <memory>

#include "win32_window.h"
#include "youtube_sign_in.h"

// A window that does nothing but host a Flutter view.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject& project);
  virtual ~FlutterWindow();

  // Whether the window closed for the app to start again (kRestart in
  // updates.h): main() does, once it's gone.
  bool restart() const { return restart_; }

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  void CloseYouTubeSignIn();

  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;

  // Links a second Listenjar.exe hands over (instance.h), for
  // lib/shared_links.dart.
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> links_;

  bool restart_ = false;

  // In-app updates (updates.h), for lib/updates.dart.
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> updates_;

  // Keeps the display on while a video plays full screen, for
  // lib/wakelock.dart.
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> wakelock_;

  // The title bar's mode, for lib/appearance.dart.
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> appearance_;

  // New episodes' notifications (notifications.h), for
  // lib/notifications.dart.
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      notifications_;

  // YouTube's sign-in page, for lib/youtube_sign_in.dart, while it's open.
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      youtube_sign_in_;
  std::shared_ptr<YouTubeSignIn> youtube_page_;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
