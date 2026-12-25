import Flutter
import UIKit
import UserNotifications

/// New episodes' notifications, for lib/notifications.dart: each a title, a
/// line and a link into the app, which a tap hands to SharedLinks.swift, as a
/// link opened with Listenjar.
final class Notifications: NSObject, UNUserNotificationCenterDelegate {
  // The center holds its delegate weakly.
  private static let shared = Notifications()
  private static let link = "link"

  private static var center: UNUserNotificationCenter { .current() }

  /// Before the app has launched, so the tap that launched it comes here.
  static func start() {
    center.delegate = shared
  }

  static func register(with registrar: FlutterPluginRegistrar) {
    FlutterMethodChannel(name: "listenjar/notifications", binaryMessenger: registrar.messenger())
      .setMethodCallHandler { call, result in
        switch call.method {
        case "access":
          access { access in result(access) }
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
          access { access in
            // Background App Refresh is on the app's own page.
            let page = access == "asleep"
              ? UIApplication.openSettingsURLString : UIApplication.openNotificationSettingsURLString
            if let url = URL(string: page) { UIApplication.shared.open(url) }
            result(nil)
          }
        default:
          result(FlutterMethodNotImplemented)
        }
      }
  }

  /// lib/notifications.dart's NotificationAccess, on the main thread.
  private static func access(_ then: @escaping (String) -> Void) {
    center.getNotificationSettings { settings in
      DispatchQueue.main.async {
        switch settings.authorizationStatus {
        case .notDetermined: then("unasked")
        case .denied: then("off")
        default: then(UIApplication.shared.backgroundRefreshStatus == .available ? "on" : "asleep")
        }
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
      let link = response.notification.request.content.userInfo[Self.link] as? String
    {
      SharedLinks.add(link)
    }
    completionHandler()
  }
}
