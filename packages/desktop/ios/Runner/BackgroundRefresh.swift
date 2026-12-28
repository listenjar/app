import BackgroundTasks
import Flutter
import UIKit

/// Refreshes the podcasts and syncs the RSS feeds while the app is suspended or
/// not running, for lib/schedule.dart, so their notifications come
/// (Notifications.swift) and new episodes go up. iOS chooses when, by how the
/// listener uses the app. Each request is for one time: running it makes the
/// next.
///
/// All of it on the main thread, as method calls are.
enum BackgroundRefresh {
  /// What iOS wakes the app for, by how long it gives. Each is in Info.plist's
  /// BGTaskSchedulerPermittedIdentifiers: iOS ends an app that registers
  /// another.
  private enum Wake: String, CaseIterable {
    /// About half a minute, now and then.
    case refresh
    /// Minutes, while the device isn't in use, at night most often: enough to
    /// bring up long episodes.
    case sync

    var identifier: String { "\(Bundle.main.bundleIdentifier!).\(rawValue)" }

    var request: BGTaskRequest {
      switch self {
      case .refresh:
        return BGAppRefreshTaskRequest(identifier: identifier)
      case .sync:
        let request = BGProcessingTaskRequest(identifier: identifier)
        request.requiresNetworkConnectivity = true
        return request
      }
    }
  }

  /// No sooner than the hourly refresh of the other platforms.
  private static let sooner: TimeInterval = 60 * 60

  private static var channel: FlutterMethodChannel?

  /// Dart answers `refresh`: before, a message to it may be lost, so the tasks
  /// iOS started the app for wait here.
  private static var answers = false
  private static var waiting: [BGTask] = []

  /// The tasks Dart is at.
  private static var running: [BGTask] = []

  /// The time iOS gives the app as the listener leaves it, while Dart syncs.
  private static var stay = UIBackgroundTaskIdentifier.invalid

  /// Takes iOS's tasks from now on, before the app has launched, as iOS asks.
  /// `run` has the app's engine running, which iOS may have started the app
  /// without.
  static func start(running run: @escaping () -> Void) {
    for wake in Wake.allCases {
      BGTaskScheduler.shared.register(forTaskWithIdentifier: wake.identifier, using: .main) { task in
        ask(for: wake)
        task.expirationHandler = {
          DispatchQueue.main.async { letGo(of: task) }
        }
        waiting.append(task)
        run()
        refresh()
      }
    }
  }

  static func register(with registrar: FlutterPluginRegistrar) {
    channel = FlutterMethodChannel(name: "listenjar/refresh", binaryMessenger: registrar.messenger())
    channel?.setMethodCallHandler { call, result in
      switch call.method {
      case "wake":
        let wanted = call.arguments as? [String] ?? []
        for wake in Wake.allCases {
          if wanted.contains(wake.rawValue) {
            ask(for: wake)
          } else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: wake.identifier)
          }
        }
        result(nil)
        answers = true
        refresh()
      case "stay":
        leave()
        stay = UIApplication.shared.beginBackgroundTask(withName: "sync") {
          stop(unless: !running.isEmpty) { leave() }
        }
        result(nil)
      case "leave":
        leave()
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  /// In place of the last request, if it still waits. Refused where the
  /// listener turned Background App Refresh off, which Settings says
  /// (Notifications.swift), and in a simulator.
  private static func ask(for wake: Wake) {
    let request = wake.request
    request.earliestBeginDate = Date(timeIntervalSinceNow: sooner)
    do {
      try BGTaskScheduler.shared.submit(request)
    } catch {
      NSLog("Background %@: %@", wake.rawValue, error.localizedDescription)
    }
  }

  /// Has Dart do what iOS gave the tasks that wait for.
  private static func refresh() {
    guard answers, let channel else { return }
    let tasks = waiting
    waiting = []
    running += tasks
    for task in tasks {
      channel.invokeMethod("refresh", arguments: nil) { answer in finish(task, !(answer is FlutterError)) }
    }
  }

  /// Once for each task: Dart may answer after iOS has taken it back.
  private static func finish(_ task: BGTask, _ success: Bool) {
    guard running.contains(where: { $0 === task }) || waiting.contains(where: { $0 === task }) else { return }
    running.removeAll { $0 === task }
    waiting.removeAll { $0 === task }
    task.setTaskCompleted(success: success)
  }

  /// iOS takes the time it gave `task` back.
  private static func letGo(of task: BGTask) {
    stop(unless: stay != .invalid || running.contains { $0 !== task }) { finish(task, false) }
  }

  private static func leave() {
    guard stay != .invalid else { return }
    let ended = stay
    stay = .invalid
    UIApplication.shared.endBackgroundTask(ended)
  }

  /// Has Dart let go of what it syncs, as iOS is about to suspend the app, then
  /// does `then`: after a second at most, as iOS ends an app that keeps it
  /// waiting. Not where the app goes on: in front, or `unless` it has time left.
  private static func stop(unless goesOn: Bool, then: @escaping () -> Void) {
    guard !goesOn, answers, let channel, UIApplication.shared.applicationState == .background else { return then() }
    var done = false
    let once = {
      if done { return }
      done = true
      then()
    }
    channel.invokeMethod("stop", arguments: nil) { _ in once() }
    DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: once)
  }
}
