import AuthenticationServices
import UIKit

/// Google's sign-in page over the app, for lib/sign_in_page.dart, which calls
/// this through the FFIgen bindings in lib/runner_ios.g.dart
/// (tool/ffigen.dart regenerates them from this file). The system's own
/// sign-in browser: it has Safari's cookies, and, unlike Safari, leaves the
/// app in front, where iOS doesn't suspend it.
///
/// Main thread only, as UIKit is, and Dart, whose UI thread is the main thread:
/// nothing happens on another.
@objc(LJSignInPage) public final class SignInPage: NSObject {
  private static var session: ASWebAuthenticationSession?
  private static let window = Window()

  /// Opens `url`, until a page there opens a `scheme` link or `close` is
  /// called. `onCancelled` hears of the listener closing it, as a block, which
  /// does nothing once its Dart is gone (SharedLinks.swift). False when it
  /// couldn't open.
  @objc public static func open(_ url: String, scheme: String, onCancelled: @escaping () -> Void) -> Bool {
    guard Thread.isMainThread, let url = URL(string: url) else { return false }
    close()
    var opened: ASWebAuthenticationSession?
    opened = ASWebAuthenticationSession(url: url, callback: .customScheme(scheme)) { link, _ in
      // One that was closed, or never opened, has no one to tell.
      guard let current = session, current === opened else { return }
      session = nil
      if link == nil { onCancelled() }
    }
    opened?.presentationContextProvider = window
    session = opened
    if opened?.start() == true { return true }
    session = nil
    return false
  }

  @objc public static func close() {
    guard Thread.isMainThread else { return }
    let closing = session
    session = nil
    closing?.cancel()
  }

  private final class Window: NSObject, ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
      let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
      return scenes.compactMap(\.keyWindow).first ?? ASPresentationAnchor()
    }
  }
}
