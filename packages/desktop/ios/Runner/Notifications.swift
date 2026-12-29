import Flutter
import UIKit
import UserNotifications

/// New episodes' notifications, for lib/notifications.dart: each a title, a
/// line and a link into the app, which a tap hands to SharedLinks.swift, as a
/// link opened with Listenjar. Our server's come here too (Pushes.swift): a tap
/// on one also has the RSS feeds it names sync first.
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

  /// Lets notifications into Notification Center, with no sound or banner,
  /// where the listener hasn't been asked: that asks them nothing, and they may
  /// still be, by `ask`. Then does `then`, on the main thread.
  static func allowQuietly(then: @escaping () -> Void) {
    center.getNotificationSettings { settings in
      guard settings.authorizationStatus == .notDetermined else { return DispatchQueue.main.async(execute: then) }
      center.requestAuthorization(options: [.alert, .sound, .provisional]) { _, _ in
        DispatchQueue.main.async(execute: then)
      }
    }
  }

  /// lib/notifications.dart's NotificationAccess, on the main thread.
  private static func access(_ then: @escaping (String) -> Void) {
    center.getNotificationSettings { settings in
      DispatchQueue.main.async {
        switch settings.authorizationStatus {
        case .notDetermined, .provisional: then("unasked")
        case .denied: then("off")
        default: then(UIApplication.shared.backgroundRefreshStatus == .available ? "on" : "asleep")
        }
      }
    }
  }

  // Dart posts none while the app is in front; one that lands as it comes
  // there shows all the same. Our server's has nothing to say there: the app
  // brings what it's about.
  func userNotificationCenter(
    _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    if let feeds = Pushes.feeds(in: notification.request.content.userInfo) {
      BackgroundRefresh.bring(feeds)
      return completionHandler([])
    }
    completionHandler([.banner, .list, .sound])
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    let about = response.notification.request.content.userInfo
    if response.actionIdentifier == UNNotificationDefaultActionIdentifier, let link = about[Self.link] as? String {
      SharedLinks.add(link)
      if let feeds = Pushes.feeds(in: about) { BackgroundRefresh.bring(feeds) }
    }
    completionHandler()
  }
}
