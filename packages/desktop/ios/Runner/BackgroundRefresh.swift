import BackgroundTasks
import Flutter
import UIKit

/// Refreshes the podcasts and syncs the RSS feeds while the app is suspended or
/// not running, for lib/schedule.dart, so their notifications come
/// (Notifications.swift) and new episodes go up. iOS chooses when, by how the
/// listener uses the app. Each request is for one time: running it makes the
/// next. And has Dart go on as iOS's transfers end (Transfers.swift), and bring
/// what our server says is new (Pushes.swift).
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

  /// Something iOS or our server wants of Dart: all that's due, or the RSS feeds
  /// named, first. `end` says it's over, to iOS.
  private final class Job {
    let feeds: [String]?
    let end: (Bool) -> Void
    init(feeds: [String]?, end: @escaping (Bool) -> Void) {
      self.feeds = feeds
      self.end = end
    }
  }

  private static var channel: FlutterMethodChannel?

  /// Dart answers `refresh`: before, a message to it may be lost, so the jobs
  /// iOS started the app for wait here.
  private static var answers = false
  private static var waiting: [Job] = []

  /// The jobs Dart is at.
  private static var running: [Job] = []

  /// The time iOS gives the app as the listener leaves it, while Dart syncs.
  private static var stay = UIBackgroundTaskIdentifier.invalid

  /// The time iOS gives the app as its transfers end (Transfers.swift), while
  /// Dart goes on from them: what's to do once Dart is done, or iOS takes it
  /// back.
  private static var carrying = UIBackgroundTaskIdentifier.invalid
  private static var carried: [() -> Void] = []
  private static var carries = false

  /// Takes iOS's tasks from now on, before the app has launched, as iOS asks.
  /// `run` has the app's engine running, which iOS may have started the app
  /// without.
  static func start(running run: @escaping () -> Void) {
    for wake in Wake.allCases {
      BGTaskScheduler.shared.register(forTaskWithIdentifier: wake.identifier, using: .main) { task in
        ask(for: wake)
        Transfers.startOver()
        let job = Job(feeds: nil) { task.setTaskCompleted(success: $0) }
        task.expirationHandler = {
          DispatchQueue.main.async { letGo(of: job) }
        }
        waiting.append(job)
        run()
        refresh()
      }
    }
  }

  /// Has Dart bring the RSS `feeds` up to date first, then does `then`: with the
  /// half a minute iOS gives an app it woke, or that the listener leaves.
  static func bring(_ feeds: [String], then: @escaping () -> Void = {}) {
    Transfers.startOver()
    var time = UIBackgroundTaskIdentifier.invalid
    let job = Job(feeds: feeds) { _ in
      then()
      if time != .invalid { UIApplication.shared.endBackgroundTask(time) }
    }
    time = UIApplication.shared.beginBackgroundTask(withName: "news") { letGo(of: job) }
    waiting.append(job)
    refresh()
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
        carryOn()
      case "stay":
        leave()
        Transfers.startOver()
        stay = UIApplication.shared.beginBackgroundTask(withName: "sync") {
          stop(unless: !running.isEmpty || carrying != .invalid) { leave() }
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

  /// Has Dart go on from what iOS transferred, then does `then`.
  static func transferred(then: @escaping () -> Void) {
    carried.append(then)
    if carrying == .invalid {
      carrying = UIApplication.shared.beginBackgroundTask(withName: "transfers") {
        stop(unless: !running.isEmpty) { letGoOfTransfers() }
      }
    }
    carryOn()
  }

  private static func carryOn() {
    guard answers, !carries, !carried.isEmpty, let channel else { return }
    carries = true
    let these = carried.count
    channel.invokeMethod("transferred", arguments: nil) { _ in
      carries = false
      // More ended meanwhile: Dart may not have seen it.
      if carried.count > these { return carryOn() }
      letGoOfTransfers()
    }
  }

  private static func letGoOfTransfers() {
    let all = carried
    carried = []
    all.forEach { $0() }
    guard carrying != .invalid else { return }
    let ended = carrying
    carrying = .invalid
    UIApplication.shared.endBackgroundTask(ended)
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

  /// Has Dart do the jobs that wait.
  private static func refresh() {
    guard answers, let channel else { return }
    let jobs = waiting
    waiting = []
    running += jobs
    for job in jobs {
      channel.invokeMethod("refresh", arguments: job.feeds) { answer in finish(job, !(answer is FlutterError)) }
    }
  }

  /// Once for each job: Dart may answer after iOS has taken its time back.
  private static func finish(_ job: Job, _ success: Bool) {
    guard running.contains(where: { $0 === job }) || waiting.contains(where: { $0 === job }) else { return }
    running.removeAll { $0 === job }
    waiting.removeAll { $0 === job }
    job.end(success)
  }

  /// iOS takes the time it gave `job` back.
  private static func letGo(of job: Job) {
    stop(unless: stay != .invalid || carrying != .invalid || running.contains { $0 !== job }) { finish(job, false) }
  }

  private static func leave() {
    guard stay != .invalid else { return }
    let ended = stay
    stay = .invalid
    UIApplication.shared.endBackgroundTask(ended)
  }

  /// Has Dart let go of what it syncs, as iOS is about to suspend the app, then
  /// does `then`: after a second at most, as iOS ends an app that keeps it
  /// waiting. Dart answers with an address if it wasn't done, for iOS to wake the
  /// app again (Transfers.wakeAgain). Not where the app goes on: in front, or `unless` it has time left.
  private static func stop(unless goesOn: Bool, then: @escaping () -> Void) {
    guard !goesOn, answers, let channel, UIApplication.shared.applicationState == .background else { return then() }
    var done = false
    let once = {
      if done { return }
      done = true
      then()
    }
    channel.invokeMethod("stop", arguments: nil) { answer in
      guard let address = answer as? String else { return once() }
      Transfers.wakeAgain(by: address, then: once)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: once)
  }
}
