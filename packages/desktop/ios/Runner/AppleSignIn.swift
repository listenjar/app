import AuthenticationServices
import UIKit

/// Sign in with Apple's own sheet, for lib/apple_sheet.dart, which calls this
/// through the FFIgen bindings in lib/runner_ios.g.dart (tool/ffigen.dart
/// regenerates them from this file). It asks for the person's name and email
/// with the SHA-256 of a nonce the app keeps, and hands Dart the identity
/// token and authorization code that the API trades for a session.
///
/// Main thread only, as UIKit is, and Dart, whose UI thread is the main thread:
/// nothing happens on another.
@objc(LJAppleSignIn) public final class AppleSignIn: NSObject {
  private static var request: Request?

  /// Opens the sheet. `onAnswer` hears, once, the identity token, the
  /// authorization code and the person's name (only the first time they sign
  /// in to the app), or none of them and why: `cancelled` when they closed
  /// the sheet. A block, which does nothing once its Dart is gone
  /// (SharedLinks.swift). False when it couldn't open.
  @objc public static func open(
    nonce: String,
    onAnswer: @escaping (String?, String?, String?, Bool) -> Void
  ) -> Bool {
    guard Thread.isMainThread else { return false }
    close()
    let asked = ASAuthorizationAppleIDProvider().createRequest()
    asked.requestedScopes = [.fullName, .email]
    asked.nonce = nonce
    let controller = ASAuthorizationController(authorizationRequests: [asked])
    let opened = Request(controller: controller, onAnswer: onAnswer)
    request = opened
    controller.delegate = opened
    controller.presentationContextProvider = opened
    controller.performRequests()
    return true
  }

  /// Takes the sheet away, if it is up: it answers nothing after.
  @objc public static func close() {
    guard Thread.isMainThread else { return }
    let closing = request
    request = nil
    closing?.controller.cancel()
  }

  private final class Request: NSObject, ASAuthorizationControllerDelegate,
    ASAuthorizationControllerPresentationContextProviding
  {
    let controller: ASAuthorizationController
    let onAnswer: (String?, String?, String?, Bool) -> Void

    init(controller: ASAuthorizationController, onAnswer: @escaping (String?, String?, String?, Bool) -> Void) {
      self.controller = controller
      self.onAnswer = onAnswer
    }

    /// Answers once, and only while this is the sheet the app waits for.
    private func answer(_ token: String?, _ code: String?, _ name: String?, cancelled: Bool) {
      guard AppleSignIn.request === self else { return }
      AppleSignIn.request = nil
      onAnswer(token, code, name, cancelled)
    }

    func authorizationController(
      controller: ASAuthorizationController,
      didCompleteWithAuthorization authorization: ASAuthorization
    ) {
      guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
        let token = credential.identityToken.flatMap({ String(data: $0, encoding: .utf8) }),
        let code = credential.authorizationCode.flatMap({ String(data: $0, encoding: .utf8) })
      else {
        answer(nil, nil, nil, cancelled: false)
        return
      }
      let name = credential.fullName.map {
        PersonNameComponentsFormatter.localizedString(from: $0, style: .default)
      }
      answer(token, code, name?.isEmpty == false ? name : nil, cancelled: false)
    }

    /// Closing the sheet is a cancel, and so is `.unknown`: it's what comes
    /// when the device has no Apple Account and the person closes the system's
    /// own alert, which already told them to sign in to one in Settings.
    func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
      let code = (error as? ASAuthorizationError)?.code
      answer(nil, nil, nil, cancelled: code == .canceled || code == .unknown)
    }

    func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
      let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
      return scenes.compactMap(\.keyWindow).first ?? ASPresentationAnchor()
    }
  }
}
