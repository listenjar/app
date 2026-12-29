import Cocoa
import FlutterMacOS
import IOKit.pwr_mgt
import Sparkle
import passkeys_darwin

@main
class AppDelegate: FlutterAppDelegate {
  // No super: Swift sees NSApplicationDelegate's optional method on
  // FlutterAppDelegate, but FlutterAppDelegate.mm doesn't implement it, so
  // calling it throws "unrecognized selector" in the middle of launching.
  override func applicationDidFinishLaunching(_ notification: Notification) {
    Updates.shared?.addMenuItem()
  }

  // lib/tray.dart: closing the window only hides it, so syncing goes on; the
  // Dock icon stays, unless the listener chose otherwise in Settings.
  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return false
  }

  // Opening the app again (Finder, Spotlight, the Dock) while it runs hidden
  // brings the window back.
  override func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    if !flag { showWindow() }
    return true
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }

  // The sign-in page in the browser opens $(LISTENJAR_URL_SCHEME)://sign-in
  // (Info.plist). LaunchServices activates the app; bring the window back
  // too, even from the Dock. A $(LISTENJAR_URL_SCHEME)://open?url=… link,
  // which the Share menu sends (ShareExtension/), goes on to
  // lib/shared_links.dart.
  //
  // The link comes from the browser or the Share menu, which is in front and
  // never yields to us, so NSApp.activate()'s cooperative activation (macOS
  // 14 on) leaves the window behind it: the listener sent it here, so take
  // the front.
  override func application(_ application: NSApplication, open urls: [URL]) {
    super.application(application, open: urls)
    // A $(LISTENJAR_URL_SCHEME)://open?url=… link, or one of the app's
    // addresses (lib/links.dart); sign-in's only brings the window.
    urls.filter { $0.host != "sign-in" }.forEach { SharedLinks.shared?.open($0.absoluteString) }
    showWindow(takeFront: true)
  }

  /// Settings… in the app menu (MainMenu.xib), which reaches the app
  /// delegate along the responder chain: the window, back if hidden, opens
  /// Settings (lib/shell.dart).
  @objc func openSettings(_ sender: Any?) {
    showWindow()
    AppMenu.shared?.openSettings()
  }

  /// Email Support in the Help menu, which Dart answers as Settings' own
  /// (lib/support.dart): the window, back if hidden, says so if no mail app
  /// opens.
  @objc func contactSupport(_ sender: Any?) {
    showWindow()
    AppMenu.shared?.contactSupport()
  }

  private func showWindow(takeFront: Bool = false) {
    let wasHidden = NSApp.activationPolicy() != .regular
    NSApp.setActivationPolicy(.regular)
    if let window = mainFlutterWindow {
      window.deminiaturize(nil)
      window.makeKeyAndOrderFront(nil)
    }
    let activate = {
      if !takeFront, #available(macOS 14, *) {
        NSApp.activate()
      } else {
        NSApp.activate(ignoringOtherApps: true)
      }
    }
    activate()
    // Back from the menu bar only (lib/tray.dart), the Dock icon's return
    // lands on the next turn of the run loop, and activating before it
    // leaves the window unfocused: activate again then.
    if wasHidden { DispatchQueue.main.async(execute: activate) }
  }
}

/// The menus' items that Dart answers, for lib/shell.dart.
final class AppMenu {
  /// Made with the window (MainFlutterWindow.swift).
  static var shared: AppMenu?

  private let channel: FlutterMethodChannel

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "listenjar/menu", binaryMessenger: messenger)
  }

  func openSettings() {
    channel.invokeMethod("settings", arguments: nil)
  }

  func contactSupport() {
    channel.invokeMethod("support", arguments: nil)
  }
}

/// Links opened with Listenjar, for lib/shared_links.dart. One that arrives
/// before Dart listens waits until Dart asks for `pending`.
final class SharedLinks {
  /// Made with the window (MainFlutterWindow.swift).
  static var shared: SharedLinks?

  private let channel: FlutterMethodChannel
  private var pending: [String] = []

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "listenjar/links", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard call.method == "pending", let self else { return result(FlutterMethodNotImplemented) }
      result(self.pending)
      self.pending.removeAll()
    }
  }

  func open(_ link: String) {
    channel.invokeMethod("open", arguments: link) { [weak self] result in
      let missed = result is FlutterError || (result as? NSObject) === FlutterMethodNotImplemented
      if missed { self?.pending.append(link) }
    }
  }
}

/// Keeps the display on while a video plays full screen, for
/// lib/wakelock.dart: a power assertion, which `pmset -g assertions` lists
/// as "Playing video". One at most, however often Dart asks; the system
/// lets it go as the app quits.
final class Wakelock {
  /// Made with the window (MainFlutterWindow.swift).
  static var shared: Wakelock?

  private var assertion: IOPMAssertionID?

  init(messenger: FlutterBinaryMessenger) {
    FlutterMethodChannel(name: "listenjar/wakelock", binaryMessenger: messenger)
      .setMethodCallHandler { [weak self] call, result in
        guard call.method == "keep", let self else { return result(FlutterMethodNotImplemented) }
        self.keep(call.arguments as? Bool ?? false)
        result(nil)
      }
  }

  private func keep(_ on: Bool) {
    if on, assertion == nil {
      var id = IOPMAssertionID(0)
      let made = IOPMAssertionCreateWithName(
        kIOPMAssertPreventUserIdleDisplaySleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
        "Playing video" as CFString, &id)
      if made == kIOReturnSuccess { assertion = id }
    } else if !on, let id = assertion {
      IOPMAssertionRelease(id)
      assertion = nil
    }
  }
}

/// In-app updates with Sparkle, for lib/updates.dart: the appcast at
/// Info.plist's SUFeedURL, whose archives are signed with the Ed25519 key
/// in SUPublicEDKey. Only release packaging sets that key
/// (tool/package-macos.sh), so debug and local builds have no updater, and
/// say so. Sparkle keeps its own preferences in the app's defaults.
///
/// A version Sparkle downloaded by itself installs when the app quits. The app
/// says so (`ready`, the version) and offers the restart: `restart` installs
/// it and opens the app again, or with none waiting just opens the app again,
/// which is how a waiting patch starts to run (lib/patch_notice.dart).
final class Updates: NSObject, SPUUpdaterDelegate {
  /// Made with the window (MainFlutterWindow.swift).
  static var shared: Updates?

  private var controller: SPUStandardUpdaterController?
  private let channel: FlutterMethodChannel
  private var observations: [NSKeyValueObservation] = []

  /// The version that waits for the app to quit, and Sparkle's way to install
  /// it now and open the app again.
  private var ready: String?
  private var installNow: (() -> Void)?

  init(messenger: FlutterBinaryMessenger) {
    let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String ?? ""
    channel = FlutterMethodChannel(name: "listenjar/updates", binaryMessenger: messenger)
    super.init()
    controller = key.isEmpty
      ? nil
      : SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: nil)
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else { return result(FlutterMethodNotImplemented) }
      let updater = self.controller?.updater
      switch call.method {
      case "state":
        result(self.state())
      case "check":
        self.controller?.checkForUpdates(nil)
        result(nil)
      case "setAutomatic":
        updater?.automaticallyChecksForUpdates = call.arguments as? Bool ?? true
        result(self.state())
      case "setAutomaticDownloads":
        updater?.automaticallyDownloadsUpdates = call.arguments as? Bool ?? true
        result(self.state())
      case "restart":
        result(nil)
        self.restart()
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    // Sparkle's own alert can change these too ("Automatically download and
    // install updates in the future").
    if let updater = controller?.updater {
      observations = [
        updater.observe(\.canCheckForUpdates) { [weak self] _, _ in self?.changed() },
        updater.observe(\.automaticallyChecksForUpdates) { [weak self] _, _ in self?.changed() },
        updater.observe(\.automaticallyDownloadsUpdates) { [weak self] _, _ in self?.changed() },
      ]
    }
  }

  private func changed() {
    channel.invokeMethod("changed", arguments: state())
  }

  /// Sparkle downloaded a version by itself and will install it when the app
  /// quits, which it does whatever this answers. Taking it (true) keeps
  /// Sparkle's own prompt away: the app's notice offers the restart instead.
  func updater(
    _ updater: SPUUpdater,
    willInstallUpdateOnQuit item: SUAppcastItem,
    immediateInstallationBlock immediateInstallHandler: @escaping () -> Void
  ) -> Bool {
    ready = item.displayVersionString
    installNow = immediateInstallHandler
    changed()
    return true
  }

  /// Reports Sparkle failures (signature, validation, unarchiving, install…) to
  /// Dart so they reach kaput; ignores up-to-date, user-cancelled, disk-image
  /// and transient network aborts.
  func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
    let ns = error as NSError
    if ns.domain == "NSURLErrorDomain" { return }
    if ns.domain == SUSparkleErrorDomain {
      // 1001 no update, 1003/1005 disk image/translocated, 4007/4008 cancelled/later.
      if [1001, 1003, 1005, 4007, 4008].contains(ns.code) { return }
      // 1002 appcast / 2001 download backed by a transient network error.
      if (ns.code == 1002 || ns.code == 2001),
         let cause = ns.userInfo[NSUnderlyingErrorKey] as? NSError,
         cause.domain == "NSURLErrorDomain" { return }
    }
    DispatchQueue.main.async { [weak self] in
      self?.channel.invokeMethod("failed", arguments: [
        "domain": ns.domain,
        "code": ns.code,
        "message": ns.localizedDescription,
      ])
    }
  }

  /// Installs the version that waits and opens the app again; with none, opens
  /// a new instance of the app and quits this one.
  private func restart() {
    if let installNow {
      installNow()
      return
    }
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.createsNewApplicationInstance = true
    NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { _, error in
      // Still open if the new one didn't start.
      guard error == nil else { return }
      DispatchQueue.main.async { NSApp.terminate(nil) }
    }
  }

  private func state() -> [String: Any] {
    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    // `restarts`: this runner has `restart`, which the ones before it don't.
    guard let updater = controller?.updater else { return ["available": false, "version": version, "restarts": true] }
    var state: [String: Any] = [
      "available": true,
      "restarts": true,
      "version": version,
      "canCheck": updater.canCheckForUpdates,
      "automatic": updater.automaticallyChecksForUpdates,
      "automaticDownloads": updater.automaticallyDownloadsUpdates,
    ]
    if let ready { state["ready"] = ready }
    return state
  }

  /// "Check for Updates…" under About in the app menu, as Mac apps have it.
  /// Sparkle's controller enables it only while a check can start; a build
  /// without an updater shows it disabled.
  func addMenuItem() {
    guard let menu = NSApp.mainMenu?.items.first?.submenu else { return }
    // SPUStandardUpdaterController's checkForUpdates(_:), by name, which
    // tool/swift-check can follow on Linux, where #selector can't.
    let item = NSMenuItem(title: "Check for Updates…", action: controller == nil ? nil : NSSelectorFromString("checkForUpdates:"), keyEquivalent: "")
    item.target = controller
    menu.insertItem(item, at: min(1, menu.numberOfItems))
  }
}

/// The passkeys plugin for GeneratedPluginRegistrant.swift, which Flutter
/// writes with no version check: in this module the name is this one's, not
/// the import's. The real one needs macOS 13.5; below it nothing is
/// registered, and lib/signin.dart's passkeysAvailable offers no passkey.
enum PasskeysPlugin {
  static func register(with registrar: FlutterPluginRegistrar) {
    if #available(macOS 13.5, *) {
      passkeys_darwin.PasskeysPlugin.register(with: registrar)
    }
  }
}
