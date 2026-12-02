import Cocoa

/// Bugs of the frameworks this app is built on, put right from outside them:
/// the last resort, so that Flutter and Shorebird stay unpatched.
///
/// Each says the version it's for, what breaks without it, and the fix it
/// waits for. Delete it with the first version that has that fix.
enum Workarounds {
  /// For: Flutter 3.50.1, and the copy of it Shorebird builds with.
  /// Until: a Flutter with cf75578ba9 (master, 2026-11-23; flutter/flutter
  /// #185394), and Shorebird's copy of it.
  ///
  /// FlutterBackBufferCache can hold two sizes while the window resizes (a
  /// frame of the old size may be presented after the first of the new), and
  /// gives either for the size asked. Impeller then has nothing to draw on, and
  /// the app crashes in Canvas::SetupRenderPass, going full screen most of all.
  /// Whatever isn't of the size asked is dropped here, and Flutter makes one
  /// that is. Flutter without this class or method is left as it is.
  ///
  /// Runs once: touch it before the first frame.
  static let backBufferSizes: Void = {
    typealias Remove = @convention(c) (AnyObject, Selector, CGSize) -> AnyObject?
    let selector = NSSelectorFromString("removeSurfaceForSize:")
    guard let cache = NSClassFromString("FlutterBackBufferCache"),
      let method = class_getInstanceMethod(cache, selector)
    else { return }
    let remove = unsafeBitCast(method_getImplementation(method), to: Remove.self)
    // Each call takes what it gives out of the cache, so this ends.
    let sized: @convention(block) (AnyObject, CGSize) -> AnyObject? = { cache, size in
      while let surface = remove(cache, selector, size) {
        if (surface.value(forKey: "size") as? NSValue)?.sizeValue == size { return surface }
      }
      return nil
    }
    method_setImplementation(method, imp_implementationWithBlock(sized))
  }()
}
