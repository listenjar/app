// Stub: the UIKit the iOS runner uses, as Swift imports it.
@_exported import Foundation

open class UIResponder: NSObject {}

open class UIApplication: UIResponder {
  public struct LaunchOptionsKey: Hashable { public let rawValue: String }
  open class var shared: UIApplication { UIApplication() }
  open var isIdleTimerDisabled = false
  open var connectedScenes: Set<UIScene> { [] }
  open var backgroundRefreshStatus: UIBackgroundRefreshStatus { .available }
  open var applicationState: State { .active }
  public enum State { case active, inactive, background }
  open func beginBackgroundTask(
    withName taskName: String?, expirationHandler handler: (() -> Void)? = nil
  ) -> UIBackgroundTaskIdentifier { .invalid }
  open func endBackgroundTask(_ identifier: UIBackgroundTaskIdentifier) {}
  open func open(_ url: URL) {}
  open func registerForRemoteNotifications() {}
  open func unregisterForRemoteNotifications() {}
  public static let openSettingsURLString = ""
  public static let openNotificationSettingsURLString = ""
}

public struct UIBackgroundTaskIdentifier: Equatable {
  public static let invalid = UIBackgroundTaskIdentifier()
}

public enum UIBackgroundFetchResult { case newData, noData, failed }

/// What Swift on Linux has none of, with no Objective-C.
public struct Selector: Equatable { let name: String }
public func NSSelectorFromString(_ name: String) -> Selector { Selector(name: name) }

public enum UIUserInterfaceStyle { case unspecified, light, dark }
public enum UIBackgroundRefreshStatus { case restricted, denied, available }

open class UISceneSession: NSObject {}

open class UIOpenURLContext: NSObject {
  public let url: URL
  init(url: URL) { self.url = url }
}

public let NSUserActivityTypeBrowsingWeb = "NSUserActivityTypeBrowsingWeb"

open class NSUserActivity: NSObject {
  public var activityType: String { "" }
  public var webpageURL: URL? { nil }
}

open class UIScene: UIResponder {
  open class ConnectionOptions: NSObject {
    public var urlContexts: Set<UIOpenURLContext> { [] }
    public var userActivities: Set<NSUserActivity> { [] }
  }
}

open class UIWindowScene: UIScene {
  open var windows: [UIWindow] { [] }
}

open class UIViewController: UIResponder {}

open class UIWindow: UIResponder {
  public init(windowScene: UIWindowScene) {}
  open var rootViewController: UIViewController?
  open var overrideUserInterfaceStyle: UIUserInterfaceStyle = .unspecified
  open func makeKeyAndVisible() {}
}
