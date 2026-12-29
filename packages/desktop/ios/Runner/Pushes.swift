import Flutter
import UIKit
import UserNotifications

/// Our server's pushes, for lib/pushes.dart: once it sees a new video of a show
/// in the listener's Cloud, one that shows nothing has iOS wake the app to bring
/// it, and when that didn't do for hours, a notification says so
/// (Notifications.swift). Each names the RSS `feeds` to sync first.
///
/// All of it on the main thread, as method calls and the app delegate's are.
enum Pushes {
  /// Who waits for the device's address: iOS gives it to the app delegate.
  private static var asking: [FlutterResult] = []

  static func register(with registrar: FlutterPluginRegistrar) {
    FlutterMethodChannel(name: "listenjar/pushes", binaryMessenger: registrar.messenger())
      .setMethodCallHandler { call, result in
        switch call.method {
        case "address":
          asking.append(result)
          Notifications.allowQuietly { UIApplication.shared.registerForRemoteNotifications() }
        case "forget":
          UIApplication.shared.unregisterForRemoteNotifications()
          result(nil)
        default:
          result(FlutterMethodNotImplemented)
        }
      }
  }

  /// iOS's answer: the device's address at Apple's push service, or why not.
  static func answer(_ address: Data) {
    answer(address.map { String(format: "%02x", $0) }.joined())
  }

  static func answer(_ error: Error) {
    answer(FlutterError(code: "address", message: error.localizedDescription, details: nil))
  }

  private static func answer(_ value: Any) {
    let all = asking
    asking = []
    all.forEach { $0(value) }
  }

  /// The feeds a push names, in what came with it.
  static func feeds(in push: [AnyHashable: Any]) -> [String]? {
    push["feeds"] as? [String]
  }
}
