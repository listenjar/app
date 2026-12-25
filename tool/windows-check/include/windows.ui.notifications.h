// Stands in for the Windows SDK's header of this name, which zig doesn't
// ship: what runner/notifications.cpp uses of it, for check.sh.
#pragma once
#include <windows.data.xml.dom.h>

inline constexpr WCHAR RuntimeClass_Windows_UI_Notifications_ToastNotification[] =
    L"Windows.UI.Notifications.ToastNotification";
inline constexpr WCHAR RuntimeClass_Windows_UI_Notifications_ToastNotificationManager[] =
    L"Windows.UI.Notifications.ToastNotificationManager";

namespace ABI::Windows::UI::Notifications {

enum NotificationSetting : int { NotificationSetting_Enabled = 0 };

struct IToastNotification : IInspectable {};

struct IToastNotifier : IInspectable {
  virtual HRESULT STDMETHODCALLTYPE Show(IToastNotification* notification) = 0;
  virtual HRESULT STDMETHODCALLTYPE get_Setting(NotificationSetting* value) = 0;
};

struct IToastNotificationFactory : IInspectable {
  virtual HRESULT STDMETHODCALLTYPE CreateToastNotification(
      Data::Xml::Dom::IXmlDocument* content, IToastNotification** value) = 0;
};

struct IToastNotificationManagerStatics : IInspectable {
  virtual HRESULT STDMETHODCALLTYPE CreateToastNotifierWithId(
      HSTRING applicationId, IToastNotifier** result) = 0;
};

}  // namespace ABI::Windows::UI::Notifications

__CRT_UUID_DECL(ABI::Windows::UI::Notifications::IToastNotificationFactory, 0x04124b20, 0x82c6, 0x4229, 0xb1, 0x09, 0xfd, 0x9e, 0xd4, 0x66, 0x2b, 0x53)
__CRT_UUID_DECL(ABI::Windows::UI::Notifications::IToastNotificationManagerStatics, 0x50ac103f, 0xd235, 0x4598, 0xbb, 0xef, 0x98, 0xfe, 0x4d, 0x1a, 0x3a, 0xd4)
