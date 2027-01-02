import Flutter
import UIKit

/// What an iPhone Duo's window has that Flutter doesn't say yet, for
/// lib/duo.dart: the side iOS puts an app's bars down, with the room there is
/// for them, and the fold. Every other window has neither.
///
/// Until Flutter says both: flutter/flutter#193025 (the fold) and #197207 (the
/// side).
enum Duo {
  private static var channel: FlutterMethodChannel?
  private static var shape: [String: AnyHashable] = [:]

  /// How wide the app's bar is (lib/shell.dart), which iOS centres under the
  /// camera.
  private static let bar: CGFloat = 56

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(name: "listenjar/duo", binaryMessenger: registrar.messenger())
    channel.setMethodCallHandler { call, result in
      guard call.method == "shape" else { return result(FlutterMethodNotImplemented) }
      result(shape)
    }
    self.channel = channel
  }

  /// Tells Dart of [view]'s shape, if it's new. From the view's layout: UIKit
  /// lays it out again when what's read here changes.
  ///
  /// A closed phone has a side for its bars however it's held, and no fold.
  /// With neither, it's being opened: iOS takes the side away half a second
  /// before the window has its next size, and the app would only be seen
  /// moving its tabs on a screen that's going. So it stays as it was, unless
  /// it's still so a second later ([settled]).
  static func look(at view: UIView, settled: Bool = false) {
    guard #available(iOS 27.1, *) else { return }
    var seen: [String: AnyHashable] = [:]
    let rightToLeft = view.effectiveUserInterfaceLayoutDirection == .rightToLeft
    let left: Bool? =
      switch view.traitCollection.verticalBarEdge {
      case .leading: !rightToLeft
      case .trailing: rightToLeft
      default: nil
      }
    let fold = view.reservedRegions(kind: .division, options: .includeInactive).first
    if left == nil, fold == nil, !shape.isEmpty, !settled {
      DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak view] in
        if let view { look(at: view, settled: true) }
      }
      return
    }
    if let left {
      let insets = view.edgeInsets(for: .bar(onEdge: left ? .left : .right, extent: bar))
      seen[left ? "left" : "right"] = numbers(view.bounds.inset(by: insets))
    }
    // Lying flat it's there too, and not active: where the window would part.
    if let fold {
      seen["fold"] = numbers(fold.frame)
      seen["bent"] = fold.isActive
    }
    guard seen != shape else { return }
    shape = seen
    channel?.invokeMethod("shape", arguments: seen)
  }

  private static func numbers(_ rect: CGRect) -> [Double] {
    [rect.minX, rect.minY, rect.width, rect.height].map(Double.init)
  }
}

/// Flutter's view controller, which says what shape its view takes.
final class AppViewController: FlutterViewController {
  override func viewWillLayoutSubviews() {
    Workarounds.wholePixels(view)
    super.viewWillLayoutSubviews()
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    Duo.look(at: view)
  }
}
