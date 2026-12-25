#ifndef RUNNER_INSTANCE_H_
#define RUNNER_INSTANCE_H_

// One Listenjar window per build. The sign-in page in the browser opens
// <kUrlScheme>://sign-in (appScheme in lib/config.dart); Windows starts a
// second process for it, which focuses the running window and exits. So does
// a <kUrlScheme>://open?url=… link, one of the app's addresses
// (<kUrlScheme>://podcasts/…, lib/links.dart), or Listenjar.exe with a link,
// which the second process hands to the window first (lib/shared_links.dart).
// Debug builds use their own scheme and window class, so a dev build and an
// installed release don't take each other's links or windows.
#ifdef _DEBUG
inline constexpr wchar_t kUrlScheme[] = L"listenjar-dev";
inline constexpr wchar_t kWindowClassName[] = L"ListenjarDevWindow";
inline constexpr wchar_t kAppMutex[] = L"Local\\ListenjarDev";
inline constexpr wchar_t kNotifierId[] = L"com.listenjar.desktop.dev";
#else
inline constexpr wchar_t kUrlScheme[] = L"listenjar";
inline constexpr wchar_t kWindowClassName[] = L"ListenjarWindow";
// Held while the app runs: the installer (tool/windows-installer.iss) waits
// for it to go before replacing the app.
inline constexpr wchar_t kAppMutex[] = L"Local\\Listenjar";
// Whom Windows knows the app's notifications as from (notifications.h).
inline constexpr wchar_t kNotifierId[] = L"com.listenjar.desktop";
#endif

#include <windows.h>

#include <string>
#include <vector>

// WM_COPYDATA's dwData for a link handed to the running window: UTF-8.
inline constexpr ULONG_PTR kOpenLink = 0x4C4A4C4B;  // "LJLK"

// Hands [links] to the running window and brings it to the front, back from
// the tray if its closing hid it (lib/tray.dart). Returns false when there is
// none.
bool FocusRunningInstance(const std::vector<std::string>& links);

// Starts this executable again, with no arguments, for an app that is on its
// way out. False if Windows wouldn't.
bool StartAgain();

// Points kUrlScheme at this executable for the current user
// (HKCU\Software\Classes), so the link works however the app was installed.
void RegisterUrlScheme();

// Gives kNotifierId's notifications the app's name and icon, for the current
// user: Windows takes both from there, as the app is no package.
void RegisterNotifier();

#endif  // RUNNER_INSTANCE_H_
