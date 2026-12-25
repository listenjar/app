#include "notifications.h"

#include <roapi.h>
#include <shellapi.h>
#include <windows.data.xml.dom.h>
#include <windows.ui.notifications.h>
#include <winstring.h>
#include <wrl/client.h>

#include "instance.h"

namespace {

using Microsoft::WRL::ComPtr;
namespace toasts = ABI::Windows::UI::Notifications;
namespace dom = ABI::Windows::Data::Xml::Dom;

// A string as WinRT takes them. With no memory for one it's null, which is
// WinRT's empty string.
class Text {
 public:
  explicit Text(const std::wstring& text) {
    if (FAILED(::WindowsCreateString(
            text.data(), static_cast<UINT32>(text.size()), &text_))) {
      text_ = nullptr;
    }
  }
  ~Text() { ::WindowsDeleteString(text_); }
  Text(const Text&) = delete;
  Text& operator=(const Text&) = delete;

  HSTRING get() const { return text_; }

 private:
  HSTRING text_ = nullptr;
};

// |text| inside an XML element or attribute, without the control characters
// XML has no way to write.
std::wstring Escaped(const std::wstring& text) {
  std::wstring escaped;
  for (const wchar_t c : text) {
    switch (c) {
      case L'&':
        escaped += L"&amp;";
        break;
      case L'<':
        escaped += L"&lt;";
        break;
      case L'>':
        escaped += L"&gt;";
        break;
      case L'"':
        escaped += L"&quot;";
        break;
      default:
        escaped += c < L' ' ? L' ' : c;
    }
  }
  return escaped;
}

HRESULT Notifier(ComPtr<toasts::IToastNotifier>* notifier) {
  ComPtr<toasts::IToastNotificationManagerStatics> manager;
  const HRESULT result = ::RoGetActivationFactory(
      Text(RuntimeClass_Windows_UI_Notifications_ToastNotificationManager)
          .get(),
      IID_PPV_ARGS(manager.GetAddressOf()));
  if (FAILED(result)) {
    return result;
  }
  return manager->CreateToastNotifierWithId(Text(kNotifierId).get(),
                                            notifier->GetAddressOf());
}

}  // namespace

bool NotificationsAllowed() {
  ComPtr<toasts::IToastNotifier> notifier;
  toasts::NotificationSetting setting = toasts::NotificationSetting_Enabled;
  // Windows has no setting to say before it has shown one.
  if (FAILED(Notifier(&notifier)) || FAILED(notifier->get_Setting(&setting))) {
    return true;
  }
  return setting == toasts::NotificationSetting_Enabled;
}

HRESULT ShowNotification(const std::wstring& title, const std::wstring& body,
                         const std::wstring& link) {
  ComPtr<toasts::IToastNotifier> notifier;
  HRESULT result = Notifier(&notifier);
  if (FAILED(result)) {
    return result;
  }
  ComPtr<IInspectable> document;
  result = ::RoActivateInstance(
      Text(RuntimeClass_Windows_Data_Xml_Dom_XmlDocument).get(),
      document.GetAddressOf());
  if (FAILED(result)) {
    return result;
  }
  ComPtr<dom::IXmlDocumentIO> io;
  ComPtr<dom::IXmlDocument> content;
  if (FAILED(result = document.As(&io)) ||
      FAILED(result = document.As(&content))) {
    return result;
  }
  result = io->LoadXml(
      Text(L"<toast activationType=\"protocol\" launch=\"" + Escaped(link) +
           L"\"><visual><binding template=\"ToastGeneric\"><text>" +
           Escaped(title) + L"</text><text>" + Escaped(body) +
           L"</text></binding></visual></toast>")
          .get());
  if (FAILED(result)) {
    return result;
  }
  ComPtr<toasts::IToastNotificationFactory> factory;
  result = ::RoGetActivationFactory(
      Text(RuntimeClass_Windows_UI_Notifications_ToastNotification).get(),
      IID_PPV_ARGS(factory.GetAddressOf()));
  if (FAILED(result)) {
    return result;
  }
  ComPtr<toasts::IToastNotification> toast;
  result = factory->CreateToastNotification(content.Get(), toast.GetAddressOf());
  if (FAILED(result)) {
    return result;
  }
  return notifier->Show(toast.Get());
}

void OpenNotificationSettings() {
  ::ShellExecuteW(nullptr, L"open", L"ms-settings:notifications", nullptr,
                  nullptr, SW_SHOWNORMAL);
}
