import UIKit

/// Bugs of the frameworks this app is built on, put right from outside them:
/// the last resort, so that Flutter and Shorebird stay unpatched.
///
/// Each says the version it's for, what breaks without it, and the fix it
/// waits for. Delete it with the first version that has that fix.
enum Workarounds {
  /// For: Flutter 3.50.3, and the copy of it Shorebird builds with.
  /// Until: a Flutter with flutter/flutter#195954 fixed, and Shorebird's copy
  /// of it.
  ///
  /// Under a video in an iPhone Duo's Split View the window can be a hair off
  /// a whole number of pixels tall (1818.9999999999998). Flutter takes that for
  /// the only height a frame may have, which no frame does, and draws none:
  /// the app stands still on its last one. Here the view is a whole number of
  /// pixels, within the window.
  static func wholePixels(_ view: UIView) {
    guard let window = view.superview else { return }
    let scale = view.traitCollection.displayScale
    guard scale > 0 else { return }
    // A hair under a whole pixel is that pixel; half of one is left out.
    func whole(_ length: CGFloat) -> CGFloat { (length * scale + 0.01).rounded(.down) / scale }
    let size = CGSize(width: whole(window.bounds.width), height: whole(window.bounds.height))
    if view.frame.size != size { view.frame = CGRect(origin: window.bounds.origin, size: size) }
  }
}
