import Foundation

/// Links opened with Listenjar, for lib/shared_links.dart, which calls this
/// through the FFIgen bindings in lib/runner_ios.g.dart (tool/ffigen.dart
/// regenerates them from this file). AppDelegate.swift's LinkScenes hands over
/// each link; the links wait here, even from before Dart runs, until Dart
/// takes them, which a ping tells it to do.
///
/// Foundation only, so swiftc can write its Objective-C header on its own.
@objc(LJSharedLinks) public final class SharedLinks: NSObject {
  private static let lock = NSLock()
  private static var waiting: [String] = []
  private static var arrived: (() -> Void)?

  /// Pings `onArrived` for every link from now on, and once now if any wait.
  /// A block, which FFIgen's `listener` makes: it outlives the Dart that
  /// listens, as the app ends or hot restarts, and then does nothing, where a
  /// C function of Dart's would end the process.
  @objc public static func listen(_ onArrived: @escaping () -> Void) {
    let any = lock.withLock {
      arrived = onArrived
      return !waiting.isEmpty
    }
    if any { onArrived() }
  }

  /// The links waiting, oldest first, which no longer wait.
  @objc public static func take() -> [String] {
    lock.withLock {
      defer { waiting.removeAll() }
      return waiting
    }
  }

  static func add(_ link: String) {
    let ping = lock.withLock {
      waiting.append(link)
      return arrived
    }
    ping?()
  }
}
