#ifndef RUNNER_YOUTUBE_SIGN_IN_H_
#define RUNNER_YOUTUBE_SIGN_IN_H_

#include <windows.h>

#include <functional>
#include <memory>
#include <string>

// How signing in ended: with |failed|, that there's no WebView2 to sign in
// with, or with the cookies in |cookie|, UTF-8, which is empty when the
// listener closed the window.
using YouTubeSignInDone =
    std::function<void(HRESULT failed, const std::string& cookie)>;

// YouTube's sign-in page in a window of its own, for lib/youtube_sign_in.dart:
// Microsoft Edge WebView2, whose cookies the app can read. Everything here is
// the platform thread's.
class YouTubeSignIn {
 public:
  // Opens |url| in a window titled |title| over |owner|. Once the page comes
  // back to |home| signed in, it closes the window and hands |done| the
  // cookies |home| is sent.
  static std::shared_ptr<YouTubeSignIn> Open(HWND owner, std::wstring url,
                                             std::wstring home,
                                             std::wstring title,
                                             YouTubeSignInDone done);

  virtual ~YouTubeSignIn() = default;

  // Closes the window, as the listener would.
  virtual void Close() = 0;
};

#endif  // RUNNER_YOUTUBE_SIGN_IN_H_
