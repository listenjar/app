// Stub: the UserNotifications API the iOS runner uses, as Swift imports it.
import Foundation

public struct UNAuthorizationOptions: OptionSet {
  public let rawValue: UInt
  public init(rawValue: UInt) { self.rawValue = rawValue }
  public static let sound = UNAuthorizationOptions(rawValue: 2)
  public static let alert = UNAuthorizationOptions(rawValue: 4)
  public static let provisional = UNAuthorizationOptions(rawValue: 64)
}

public struct UNNotificationPresentationOptions: OptionSet {
  public let rawValue: UInt
  public init(rawValue: UInt) { self.rawValue = rawValue }
  public static let sound = UNNotificationPresentationOptions(rawValue: 2)
  public static let list = UNNotificationPresentationOptions(rawValue: 8)
  public static let banner = UNNotificationPresentationOptions(rawValue: 16)
}

public enum UNAuthorizationStatus { case notDetermined, denied, authorized, provisional, ephemeral }

open class UNNotificationSettings: NSObject {
  open var authorizationStatus: UNAuthorizationStatus { .authorized }
}

open class UNNotificationSound: NSObject {
  open class var `default`: UNNotificationSound { UNNotificationSound() }
}

open class UNNotificationContent: NSObject {
  open var userInfo: [AnyHashable: Any] { get { [:] } set {} }
}

open class UNMutableNotificationContent: UNNotificationContent {
  open var title = ""
  open var body = ""
  open var sound: UNNotificationSound?
}

open class UNNotificationTrigger: NSObject {}

open class UNNotificationRequest: NSObject {
  public let content: UNNotificationContent
  public init(identifier: String, content: UNNotificationContent, trigger: UNNotificationTrigger?) { self.content = content }
}

open class UNNotification: NSObject {
  public let request: UNNotificationRequest
  init(request: UNNotificationRequest) { self.request = request }
}

public let UNNotificationDefaultActionIdentifier = "com.apple.UNNotificationDefaultActionIdentifier"

open class UNNotificationResponse: NSObject {
  public let notification: UNNotification
  open var actionIdentifier: String { "" }
  init(notification: UNNotification) { self.notification = notification }
}

public protocol UNUserNotificationCenterDelegate: AnyObject {
  func userNotificationCenter(
    _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void)
  func userNotificationCenter(
    _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void)
}

open class UNUserNotificationCenter: NSObject {
  open class func current() -> UNUserNotificationCenter { UNUserNotificationCenter() }
  open weak var delegate: UNUserNotificationCenterDelegate?
  open func getNotificationSettings(completionHandler: @escaping (UNNotificationSettings) -> Void) {}
  open func requestAuthorization(options: UNAuthorizationOptions, completionHandler: @escaping (Bool, Error?) -> Void) {}
  open func add(_ request: UNNotificationRequest, withCompletionHandler completionHandler: ((Error?) -> Void)? = nil) {}
}
