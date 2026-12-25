#include "youtube_sign_in.h"

#include <WebView2.h>
#include <objbase.h>
#include <shlobj.h>
#include <wrl/client.h>

#include <algorithm>
#include <atomic>
#include <cstring>
#include <cwchar>
#include <utility>

#include "resource.h"
#include "utils.h"

namespace {

using Microsoft::WRL::ComPtr;

constexpr wchar_t kWindowClass[] = L"LISTENJAR_YOUTUBE_SIGN_IN";

// The page's size, before the display's scale.
constexpr int kWidth = 480;
constexpr int kHeight = 720;

// Asks the window to end: WebView2 isn't closed from inside its own callback.
constexpr UINT kEnd = WM_APP + 1;

// The oldest WebView2 with InPrivate windows; Windows keeps it up to date.
constexpr wchar_t kOldestBrowser[] = L"104.0.1293.44";

// Edge would tie the Google session to itself (device-bound session
// credentials): the cookies alone would stop working within hours.
constexpr wchar_t kBrowserArguments[] =
    L"--disable-features=DeviceBoundSessions,EnableBoundSessionCredentials";

// A string the caller frees, as COM hands them over.
HRESULT CopyString(const wchar_t* text, LPWSTR* copy) {
  if (copy == nullptr) {
    return E_POINTER;
  }
  const size_t bytes = (wcslen(text) + 1) * sizeof(wchar_t);
  *copy = static_cast<LPWSTR>(::CoTaskMemAlloc(bytes));
  if (*copy == nullptr) {
    return E_OUTOFMEMORY;
  }
  memcpy(*copy, text, bytes);
  return S_OK;
}

// Reads a string property of WebView2's: Read(cookie, &ICoreWebView2Cookie::get_Name).
template <typename Object>
std::wstring Read(Object* object, HRESULT (STDMETHODCALLTYPE Object::*get)(LPWSTR*)) {
  LPWSTR text = nullptr;
  if (FAILED((object->*get)(&text)) || text == nullptr) {
    return std::wstring();
  }
  std::wstring value(text);
  ::CoTaskMemFree(text);
  return value;
}

// IUnknown for an object with one interface, |T|.
template <typename T>
class Counted : public T {
 public:
  using Interface = T;

  ULONG STDMETHODCALLTYPE AddRef() override { return ++references_; }
  ULONG STDMETHODCALLTYPE Release() override {
    const ULONG left = --references_;
    if (left == 0) {
      delete this;
    }
    return left;
  }
  HRESULT STDMETHODCALLTYPE QueryInterface(REFIID id, void** object) override {
    if (object == nullptr) {
      return E_POINTER;
    }
    if (id != __uuidof(IUnknown) && id != __uuidof(Interface)) {
      *object = nullptr;
      return E_NOINTERFACE;
    }
    *object = static_cast<Interface*>(this);
    AddRef();
    return S_OK;
  }

 protected:
  virtual ~Counted() = default;

 private:
  std::atomic<ULONG> references_{0};
};

// One of WebView2's callback interfaces, over a function.
template <typename Handler, typename... Arguments>
class Callback final : public Counted<Handler> {
 public:
  explicit Callback(std::function<void(Arguments...)> run)
      : run_(std::move(run)) {}
  HRESULT STDMETHODCALLTYPE Invoke(Arguments... arguments) override {
    run_(arguments...);
    return S_OK;
  }

 private:
  std::function<void(Arguments...)> run_;
};

// A |Listener|, one of these, that runs |run|.
template <typename Listener, typename Run>
ComPtr<typename Listener::Interface> On(Run run) {
  return ComPtr<typename Listener::Interface>(new Listener(std::move(run)));
}

using EnvironmentCreated =
    Callback<ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler,
             HRESULT, ICoreWebView2Environment*>;
using ControllerCreated =
    Callback<ICoreWebView2CreateCoreWebView2ControllerCompletedHandler,
             HRESULT, ICoreWebView2Controller*>;
using SourceChanged =
    Callback<ICoreWebView2SourceChangedEventHandler, ICoreWebView2*,
             ICoreWebView2SourceChangedEventArgs*>;
using NavigationCompleted =
    Callback<ICoreWebView2NavigationCompletedEventHandler, ICoreWebView2*,
             ICoreWebView2NavigationCompletedEventArgs*>;
using CookiesRead = Callback<ICoreWebView2GetCookiesCompletedHandler, HRESULT,
                             ICoreWebView2CookieList*>;

// The SDK's own (WebView2EnvironmentOptions.h) takes all of WRL.
class BrowserOptions final : public Counted<ICoreWebView2EnvironmentOptions> {
 public:
  HRESULT STDMETHODCALLTYPE
  get_AdditionalBrowserArguments(LPWSTR* value) override {
    return CopyString(kBrowserArguments, value);
  }
  HRESULT STDMETHODCALLTYPE get_Language(LPWSTR* value) override {
    return CopyString(L"", value);
  }
  HRESULT STDMETHODCALLTYPE
  get_TargetCompatibleBrowserVersion(LPWSTR* value) override {
    return CopyString(kOldestBrowser, value);
  }
  HRESULT STDMETHODCALLTYPE
  get_AllowSingleSignOnUsingOSPrimaryAccount(BOOL* allow) override {
    if (allow == nullptr) {
      return E_POINTER;
    }
    *allow = FALSE;
    return S_OK;
  }
  HRESULT STDMETHODCALLTYPE put_AdditionalBrowserArguments(LPCWSTR) override {
    return E_NOTIMPL;
  }
  HRESULT STDMETHODCALLTYPE put_Language(LPCWSTR) override {
    return E_NOTIMPL;
  }
  HRESULT STDMETHODCALLTYPE
  put_TargetCompatibleBrowserVersion(LPCWSTR) override {
    return E_NOTIMPL;
  }
  HRESULT STDMETHODCALLTYPE
  put_AllowSingleSignOnUsingOSPrimaryAccount(BOOL) override {
    return E_NOTIMPL;
  }
};

// Where WebView2 keeps its browser's files, none of them the account's: the
// window is InPrivate, whose cookies never reach the disk.
std::wstring BrowserFolder() {
  PWSTR local = nullptr;
  std::wstring folder;
  if (SUCCEEDED(::SHGetKnownFolderPath(FOLDERID_LocalAppData, 0, nullptr,
                                       &local))) {
    folder = std::wstring(local) + L"\\com.listenjar.desktop\\WebView2";
  }
  ::CoTaskMemFree(local);
  return folder;
}

// "https://accounts.google.com/…" is at accounts.google.com.
std::wstring HostOf(const std::wstring& url) {
  const size_t scheme = url.find(L"://");
  if (scheme == std::wstring::npos) {
    return std::wstring();
  }
  const size_t start = scheme + 3;
  return url.substr(start, url.find_first_of(L"/?#", start) - start);
}

class SignInWindow final : public YouTubeSignIn,
                           public std::enable_shared_from_this<SignInWindow> {
 public:
  SignInWindow(std::wstring url, std::wstring home, std::wstring title,
               YouTubeSignInDone done)
      : url_(std::move(url)),
        home_(std::move(home)),
        title_(std::move(title)),
        done_(std::move(done)) {}
  ~SignInWindow() override {
    done_ = nullptr;
    End();
  }

  void Show(HWND owner) {
    if (!CreateOver(owner)) {
      failed_ = HRESULT_FROM_WIN32(::GetLastError());
      return End();
    }
    const HRESULT asked = ::CreateCoreWebView2EnvironmentWithOptions(
        nullptr, BrowserFolder().c_str(),
        ComPtr<ICoreWebView2EnvironmentOptions>(new BrowserOptions()).Get(),
        On<EnvironmentCreated>([weak = weak_from_this()](
                                   HRESULT failed,
                                   ICoreWebView2Environment* made) {
          if (auto self = weak.lock()) {
            self->CreatePage(failed, made);
          }
        }).Get());
    if (FAILED(asked)) {
      Fail(asked);
    }
  }

  void Close() override { End(); }

 private:
  bool CreateOver(HWND owner) {
    const HINSTANCE module = ::GetModuleHandle(nullptr);
    WNDCLASSW window_class{};
    window_class.lpfnWndProc = &SignInWindow::WindowProc;
    window_class.hInstance = module;
    window_class.lpszClassName = kWindowClass;
    window_class.hCursor = ::LoadCursor(nullptr, IDC_ARROW);
    window_class.hIcon = ::LoadIcon(module, MAKEINTRESOURCE(IDI_APP_ICON));
    window_class.hbrBackground = reinterpret_cast<HBRUSH>(COLOR_WINDOW + 1);
    // Registered already, the second time.
    ::RegisterClassW(&window_class);

    constexpr DWORD kStyle =
        WS_OVERLAPPED | WS_CAPTION | WS_SYSMENU | WS_THICKFRAME;
    const UINT dpi = ::GetDpiForWindow(owner);
    RECT frame{0, 0, ::MulDiv(kWidth, dpi, USER_DEFAULT_SCREEN_DPI),
               ::MulDiv(kHeight, dpi, USER_DEFAULT_SCREEN_DPI)};
    ::AdjustWindowRectExForDpi(&frame, kStyle, FALSE, 0, dpi);

    // In the middle of the app, on its display, and no larger than that.
    RECT app{};
    ::GetWindowRect(owner, &app);
    MONITORINFO display{};
    display.cbSize = sizeof(display);
    ::GetMonitorInfoW(::MonitorFromWindow(owner, MONITOR_DEFAULTTONEAREST),
                      &display);
    const RECT& work = display.rcWork;
    const int width = static_cast<int>(
        std::min(frame.right - frame.left, work.right - work.left));
    const int height = static_cast<int>(
        std::min(frame.bottom - frame.top, work.bottom - work.top));
    const int x = std::clamp(static_cast<int>(app.left + app.right - width) / 2,
                             static_cast<int>(work.left),
                             static_cast<int>(work.right) - width);
    const int y =
        std::clamp(static_cast<int>(app.top + app.bottom - height) / 2,
                   static_cast<int>(work.top),
                   static_cast<int>(work.bottom) - height);

    ::CreateWindowExW(0, kWindowClass, title_.c_str(), kStyle, x, y, width,
                      height, owner, nullptr, module, this);
    if (window_ == nullptr) {
      return false;
    }
    ::ShowWindow(window_, SW_SHOW);
    return true;
  }

  void CreatePage(HRESULT failed, ICoreWebView2Environment* made) {
    if (window_ == nullptr) {
      return;
    }
    if (FAILED(failed) || made == nullptr) {
      return Fail(FAILED(failed) ? failed : E_FAIL);
    }
    ComPtr<ICoreWebView2Environment10> environment;
    ComPtr<ICoreWebView2ControllerOptions> options;
    HRESULT asked = made->QueryInterface(
        __uuidof(ICoreWebView2Environment10),
        reinterpret_cast<void**>(environment.GetAddressOf()));
    if (SUCCEEDED(asked)) {
      asked = environment->CreateCoreWebView2ControllerOptions(
          options.GetAddressOf());
    }
    if (SUCCEEDED(asked)) {
      asked = options->put_IsInPrivateModeEnabled(TRUE);
    }
    if (SUCCEEDED(asked)) {
      asked = environment->CreateCoreWebView2ControllerWithOptions(
          window_, options.Get(),
          On<ControllerCreated>([weak = weak_from_this()](
                                    HRESULT refused,
                                    ICoreWebView2Controller* page) {
            auto self = weak.lock();
            if (self != nullptr && self->window_ != nullptr) {
              self->Load(refused, page);
            } else if (page != nullptr) {
              page->Close();
            }
          }).Get());
    }
    if (FAILED(asked)) {
      Fail(asked);
    }
  }

  void Load(HRESULT failed, ICoreWebView2Controller* page) {
    if (FAILED(failed) || page == nullptr) {
      return Fail(FAILED(failed) ? failed : E_FAIL);
    }
    controller_ = page;
    ComPtr<ICoreWebView2> view;
    HRESULT asked = controller_->get_CoreWebView2(view.GetAddressOf());
    if (SUCCEEDED(asked)) {
      asked = view->QueryInterface(
          __uuidof(ICoreWebView2_2),
          reinterpret_cast<void**>(view_.GetAddressOf()));
    }
    if (FAILED(asked)) {
      return Fail(asked);
    }
    Fit();
    // Gone with the page, which End closes.
    EventRegistrationToken token{};
    view_->add_SourceChanged(
        On<SourceChanged>([weak = weak_from_this()](
                              ICoreWebView2*,
                              ICoreWebView2SourceChangedEventArgs*) {
          if (auto self = weak.lock()) {
            self->NameSite();
          }
        }).Get(),
        &token);
    view_->add_NavigationCompleted(
        On<NavigationCompleted>([weak = weak_from_this()](
                                    ICoreWebView2*,
                                    ICoreWebView2NavigationCompletedEventArgs*) {
          if (auto self = weak.lock()) {
            self->CameBack();
          }
        }).Get(),
        &token);
    asked = view_->Navigate(url_.c_str());
    if (FAILED(asked)) {
      return Fail(asked);
    }
    controller_->MoveFocus(COREWEBVIEW2_MOVE_FOCUS_REASON_PROGRAMMATIC);
  }

  std::wstring Url() const {
    return view_ == nullptr
               ? std::wstring()
               : Read<ICoreWebView2>(view_.Get(), &ICoreWebView2::get_Source);
  }

  // Whose page the password goes into, in the title.
  void NameSite() {
    const std::wstring host = HostOf(Url());
    if (window_ != nullptr) {
      ::SetWindowTextW(
          window_,
          (host.empty() ? title_ : title_ + L" \u2013 " + host).c_str());
    }
  }

  void CameBack() {
    if (view_ == nullptr || Url().rfind(home_, 0) != 0) {
      return;
    }
    ComPtr<ICoreWebView2CookieManager> cookies;
    if (FAILED(view_->get_CookieManager(cookies.GetAddressOf()))) {
      return;
    }
    cookies->GetCookies(
        home_.c_str(),
        On<CookiesRead>([weak = weak_from_this()](
                            HRESULT failed, ICoreWebView2CookieList* list) {
          auto self = weak.lock();
          if (self != nullptr && SUCCEEDED(failed) && list != nullptr) {
            self->Take(list);
          }
        }).Get());
  }

  // The cookies are the listener's sign-in once SAPISID, which requests are
  // signed with, is among them; until then the listener goes on.
  void Take(ICoreWebView2CookieList* list) {
    UINT count = 0;
    list->get_Count(&count);
    std::wstring header;
    bool signed_in = false;
    for (UINT i = 0; i < count; i++) {
      ComPtr<ICoreWebView2Cookie> cookie;
      if (FAILED(list->GetValueAtIndex(i, cookie.GetAddressOf()))) {
        continue;
      }
      const std::wstring name =
          Read(cookie.Get(), &ICoreWebView2Cookie::get_Name);
      const std::wstring value =
          Read(cookie.Get(), &ICoreWebView2Cookie::get_Value);
      signed_in = signed_in || (name == L"SAPISID" && !value.empty());
      header += (header.empty() ? L"" : L"; ") + name + L"=" + value;
    }
    if (signed_in && window_ != nullptr) {
      cookie_ = Utf8FromUtf16(header.c_str());
      ::PostMessageW(window_, kEnd, 0, 0);
    }
  }

  void Fail(HRESULT failed) {
    failed_ = failed;
    ::PostMessageW(window_, kEnd, 0, 0);
  }

  // Closes the page and the window, and says how it went, once.
  void End() {
    if (controller_ != nullptr) {
      controller_->Close();
      controller_ = nullptr;
    }
    view_ = nullptr;
    if (const HWND window = std::exchange(window_, nullptr)) {
      ::SetWindowLongPtrW(window, GWLP_USERDATA, 0);
      ::DestroyWindow(window);
    }
    if (const YouTubeSignInDone done = std::exchange(done_, nullptr)) {
      done(failed_, cookie_);
    }
  }

  // The page fills the window.
  void Fit() {
    if (controller_ != nullptr) {
      RECT inside{};
      ::GetClientRect(window_, &inside);
      controller_->put_Bounds(inside);
    }
  }

  LRESULT Handle(UINT message, WPARAM wparam, LPARAM lparam) {
    switch (message) {
      case WM_SIZE:
        Fit();
        return 0;
      case WM_MOVE:
        if (controller_ != nullptr) {
          controller_->NotifyParentWindowPositionChanged();
        }
        return 0;
      case WM_SETFOCUS:
        if (controller_ != nullptr) {
          controller_->MoveFocus(COREWEBVIEW2_MOVE_FOCUS_REASON_PROGRAMMATIC);
        }
        return 0;
      case WM_DPICHANGED: {
        const RECT* place = reinterpret_cast<const RECT*>(lparam);
        ::SetWindowPos(window_, nullptr, place->left, place->top,
                       place->right - place->left, place->bottom - place->top,
                       SWP_NOZORDER | SWP_NOACTIVATE);
        return 0;
      }
      case WM_CLOSE:
      case WM_DESTROY:
      case kEnd: {
        // |done| may let go of this.
        const std::shared_ptr<SignInWindow> self = shared_from_this();
        if (message == WM_DESTROY) {
          // The app's window is closing, and takes this one with it.
          ::SetWindowLongPtrW(window_, GWLP_USERDATA, 0);
          window_ = nullptr;
        }
        End();
        return 0;
      }
    }
    return ::DefWindowProcW(window_, message, wparam, lparam);
  }

  static LRESULT CALLBACK WindowProc(HWND window, UINT message, WPARAM wparam,
                                     LPARAM lparam) {
    if (message == WM_NCCREATE) {
      auto* self = static_cast<SignInWindow*>(
          reinterpret_cast<const CREATESTRUCTW*>(lparam)->lpCreateParams);
      self->window_ = window;
      ::SetWindowLongPtrW(window, GWLP_USERDATA,
                          reinterpret_cast<LONG_PTR>(self));
    } else if (auto* self = reinterpret_cast<SignInWindow*>(
                   ::GetWindowLongPtrW(window, GWLP_USERDATA))) {
      return self->Handle(message, wparam, lparam);
    }
    return ::DefWindowProcW(window, message, wparam, lparam);
  }

  const std::wstring url_;
  const std::wstring home_;
  const std::wstring title_;
  YouTubeSignInDone done_;
  HWND window_ = nullptr;
  ComPtr<ICoreWebView2Controller> controller_;
  ComPtr<ICoreWebView2_2> view_;
  HRESULT failed_ = S_OK;
  std::string cookie_;
};

}  // namespace

std::shared_ptr<YouTubeSignIn> YouTubeSignIn::Open(HWND owner,
                                                   std::wstring url,
                                                   std::wstring home,
                                                   std::wstring title,
                                                   YouTubeSignInDone done) {
  auto window =
      std::make_shared<SignInWindow>(std::move(url), std::move(home),
                                     std::move(title), std::move(done));
  window->Show(owner);
  return window;
}
