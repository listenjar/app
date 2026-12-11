// Stub: the UIKit the iOS runner uses, as Swift imports it.
@_exported import Foundation

open class UIResponder: NSObject {}

open class UIApplication: UIResponder {
  public struct LaunchOptionsKey: Hashable { public let rawValue: String }
  open class var shared: UIApplication { UIApplication() }
  open var isIdleTimerDisabled = false
}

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

open class UIWindowScene: UIScene {}

open class UIViewController: UIResponder {}

open class UIWindow: UIResponder {
  public init(windowScene: UIWindowScene) {}
  open var rootViewController: UIViewController?
  open func makeKeyAndVisible() {}
}
