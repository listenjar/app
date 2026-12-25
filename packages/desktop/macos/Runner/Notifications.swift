import Cocoa
import FlutterMacOS
import UserNotifications

/// New episodes' notifications, for lib/notifications.dart: each a title, a
/// line and a link into the app, which a tap opens as any link opened with
/// Listenjar (AppDelegate.swift), bringing the window back.
final class Notifications: NSObject, UNUserNotificationCenterDelegate {
  // The center holds its delegate weakly.
  private static let shared = Notifications()
  private static let link = "link"

  private static var center: UNUserNotificationCenter { .current() }

  /// As the window is made (MainFlutterWindow.swift), before the app has
  /// launched, so the tap that launched it comes here.
  static func register(with messenger: FlutterBinaryMessenger) {
    center.delegate = shared
    FlutterMethodChannel(name: "listenjar/notifications", binaryMessenger: messenger)
      .setMethodCallHandler { call, result in
        switch call.method {
        case "access":
          center.getNotificationSettings { settings in
            let access: String
            switch settings.authorizationStatus {
            case .notDetermined: access = "unasked"
            case .denied: access = "off"
            default: access = "on"
            }
            DispatchQueue.main.async { result(access) }
          }
        case "ask":
          center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            DispatchQueue.main.async { result(granted) }
          }
        case "show":
          guard let arguments = call.arguments as? [String: String], let link = arguments[Self.link] else {
            return result(FlutterMethodNotImplemented)
          }
          let content = UNMutableNotificationContent()
          content.title = arguments["title"] ?? ""
          content.body = arguments["body"] ?? ""
          content.sound = .default
          content.userInfo = [Self.link: link]
          // The same link again takes the place of the one there.
          center.add(UNNotificationRequest(identifier: link, content: content, trigger: nil)) { error in
            DispatchQueue.main.async {
              result(error.map { FlutterError(code: "show", message: $0.localizedDescription, details: nil) })
            }
          }
        case "settings":
          let app = Bundle.main.bundleIdentifier ?? ""
          if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(app)") {
            NSWorkspace.shared.open(url)
          }
          result(nil)
        default:
          result(FlutterMethodNotImplemented)
        }
      }
  }

  // Dart posts none while the app is in front; one that lands as it comes
  // there shows all the same.
  func userNotificationCenter(
    _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    completionHandler([.banner, .list, .sound])
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    if response.actionIdentifier == UNNotificationDefaultActionIdentifier,
      let link = response.notification.request.content.userInfo[Self.link] as? String,
      let url = URL(string: link)
    {
      DispatchQueue.main.async { NSApp.delegate?.application?(NSApp, open: [url]) }
    }
    completionHandler()
  }
}
