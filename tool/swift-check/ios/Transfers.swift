// Stub: Transfers.swift, for the files that call it. Foundation on Linux has no
// background URLSession, so Xcode alone checks that one.
import Flutter

enum Transfers {
  static func start() {}
  static func woke(for identifier: String, then done: @escaping () -> Void) -> Bool { false }
  static func wakeAgain(by address: String, then: @escaping () -> Void) {}
  static func startOver() {}
  static func register(with registrar: FlutterPluginRegistrar) {}
}
