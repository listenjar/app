// Stub: the WebKit API the runner uses.
import Foundation

public enum WKUserScriptInjectionTime { case atDocumentStart, atDocumentEnd }

open class WKUserScript: NSObject {
  public init(source: String, injectionTime: WKUserScriptInjectionTime, forMainFrameOnly: Bool) {}
}

open class WKUserContentController: NSObject {
  open func addUserScript(_ userScript: WKUserScript) {}
}

open class WKWebViewConfiguration: NSObject {
  open var userContentController = WKUserContentController()
}

open class WKWebView: NSObject {
  open var configuration: WKWebViewConfiguration { WKWebViewConfiguration() }
}
