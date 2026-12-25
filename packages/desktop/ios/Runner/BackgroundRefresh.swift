import BackgroundTasks
import Flutter
import UIKit

/// Refreshes the podcasts while the app is suspended or not running, for
/// lib/schedule.dart, so their notifications come (Notifications.swift). iOS
/// chooses when, by how the listener uses the app, and gives each about half
/// a minute. Each request is for one: running it makes the next.
///
/// All of it on the main thread, as method calls are.
enum BackgroundRefresh {
  /// Info.plist's BGTaskSchedulerPermittedIdentifiers.
  private static let identifier = "\(Bundle.main.bundleIdentifier!).refresh"

  /// No sooner than the hourly refresh of the other platforms.
  private static let sooner: TimeInterval = 60 * 60

  private static var channel: FlutterMethodChannel?

  /// Dart answers `refresh`: before, a message to it may be lost, so the task
  /// iOS started the app for waits here.
  private static var answers = false
  private static var waiting: BGTask?

  /// Takes iOS's tasks from now on, before the app has launched, as iOS asks.
  /// `run` has the app's engine running, which iOS may have started the app
  /// without.
  static func start(running run: @escaping () -> Void) {
    BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
      ask()
      task.expirationHandler = { DispatchQueue.main.async { finish(task, false) } }
      waiting = task
      run()
      refresh()
    }
  }

  static func register(with registrar: FlutterPluginRegistrar) {
    channel = FlutterMethodChannel(name: "listenjar/refresh", binaryMessenger: registrar.messenger())
    channel?.setMethodCallHandler { call, result in
      guard call.method == "wake", let wanted = call.arguments as? Bool else {
        return result(FlutterMethodNotImplemented)
      }
      if wanted {
        ask()
      } else {
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
      }
      result(nil)
      answers = true
      refresh()
    }
  }

  /// In place of the last request, if it still waits. Refused where the
  /// listener turned Background App Refresh off, which Settings says
  /// (Notifications.swift), and in a simulator.
  private static func ask() {
    let request = BGAppRefreshTaskRequest(identifier: identifier)
    request.earliestBeginDate = Date(timeIntervalSinceNow: sooner)
    do {
      try BGTaskScheduler.shared.submit(request)
    } catch {
      NSLog("Background refresh: %@", error.localizedDescription)
    }
  }

  /// Has Dart do what iOS gave the task that waits for.
  private static func refresh() {
    guard answers, let task = waiting, let channel else { return }
    running = task
    waiting = nil
    channel.invokeMethod("refresh", arguments: nil) { answer in finish(task, !(answer is FlutterError)) }
  }

  /// The task Dart is at.
  private static var running: BGTask?

  /// Once for each task: Dart may answer after iOS has taken it back.
  private static func finish(_ task: BGTask, _ success: Bool) {
    guard task === running || task === waiting else { return }
    if task === running { running = nil } else { waiting = nil }
    task.setTaskCompleted(success: success)
  }
}
