import Flutter
import WebKit
import webview_flutter_wkwebview

/// Google's sign-in page in the app's web view (lib/youtube_sign_in.dart),
/// told that this browser has no passkeys. It has none that work: iOS keeps
/// them for browsers and for a site's own app, so Google, which asks for one
/// first where it can, got no further than an error. Now it asks for the
/// password, as it does in any browser without them.
enum YouTubeSignIn {
  static func register(with registrar: FlutterPluginRegistrar) {
    FlutterMethodChannel(name: "listenjar/youtube_sign_in", binaryMessenger: registrar.messenger())
      .setMethodCallHandler { call, result in
        guard call.method == "hidePasskeys", let id = call.arguments as? Int64 else {
          return result(FlutterMethodNotImplemented)
        }
        guard let page = FWFWebViewFlutterWKWebViewExternalAPI.webView(
          forIdentifier: id, withPluginRegistrar: registrar)
        else { return result(FlutterError(code: "webview", message: "No web view \(id)", details: nil)) }
        page.configuration.userContentController.addUserScript(
          // Before the page's own scripts, which look for them.
          WKUserScript(
            source: "delete window.PublicKeyCredential", injectionTime: .atDocumentStart, forMainFrameOnly: false))
        result(nil)
      }
  }
}
