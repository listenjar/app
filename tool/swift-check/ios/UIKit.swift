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

open class UIViewController: UIResponder {
  open var view: UIView! = UIView()
  open func viewWillLayoutSubviews() {}
  open func viewDidLayoutSubviews() {}
}

open class UIView: UIResponder {
  open var frame: CGRect = .zero
  open var bounds: CGRect { .zero }
  open var superview: UIView? { nil }
  open var traitCollection: UITraitCollection { UITraitCollection() }
  open var effectiveUserInterfaceLayoutDirection: UIUserInterfaceLayoutDirection { .leftToRight }
  public func edgeInsets(for region: LayoutRegion) -> UIEdgeInsets { UIEdgeInsets() }
  public func reservedRegions(kind: ReservedRegion.Kind, options: ReservedRegion.QueryOptions = []) -> [ReservedRegion] { [] }

  public struct LayoutRegion {
    public static func bar(onEdge edge: UIRectEdge, extent: CGFloat) -> LayoutRegion { LayoutRegion() }
  }

  public struct ReservedRegion {
    public enum Kind { case division }
    public struct QueryOptions: OptionSet {
      public let rawValue: Int
      public init(rawValue: Int) { self.rawValue = rawValue }
      public static let includeInactive = QueryOptions(rawValue: 1)
    }
    public var frame: CGRect { .zero }
    public var isActive: Bool { false }
  }
}

open class UITraitCollection: NSObject {
  public enum VerticalBarEdge { case unspecified, leading, trailing }
  public var verticalBarEdge: VerticalBarEdge { .unspecified }
  public var displayScale: CGFloat { 3 }
}

public enum UIUserInterfaceLayoutDirection { case leftToRight, rightToLeft }

public struct UIRectEdge: OptionSet {
  public let rawValue: UInt
  public init(rawValue: UInt) { self.rawValue = rawValue }
  public static let left = UIRectEdge(rawValue: 2)
  public static let right = UIRectEdge(rawValue: 8)
}

public struct UIEdgeInsets {}

extension CGRect {
  public func inset(by insets: UIEdgeInsets) -> CGRect { self }
}

open class UIWindow: UIResponder {
  public init(windowScene: UIWindowScene) {}
  open var rootViewController: UIViewController?
  open var overrideUserInterfaceStyle: UIUserInterfaceStyle = .unspecified
  open func makeKeyAndVisible() {}
}
