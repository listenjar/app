#ifndef RUNNER_NOTIFICATIONS_H_
#define RUNNER_NOTIFICATIONS_H_

#include <windows.h>

#include <string>

// New episodes' notifications as Windows toasts, for lib/notifications.dart.
// They're from kNotifierId (instance.h), which RegisterNotifier gives the
// app's name and icon.

// Whether Windows shows them. It does until the listener turns them off.
bool NotificationsAllowed();

// Posts one. Clicked, now or later from the notification center, Windows
// opens |link|, one of kUrlScheme, as any link opened with Listenjar.
HRESULT ShowNotification(const std::wstring& title, const std::wstring& body,
                         const std::wstring& link);

// Opens Windows' settings for notifications.
void OpenNotificationSettings();

#endif  // RUNNER_NOTIFICATIONS_H_
