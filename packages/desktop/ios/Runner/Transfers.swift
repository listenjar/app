import Flutter
import UIKit

/// Downloads and uploads that iOS goes on with while the app is suspended or
/// isn't running, for lib/system_transfers.dart: the audio on its way to the
/// listener's RSS feeds. iOS wakes the app, or starts it, once all it has of a
/// kind is done; Dart then goes on from there.
///
/// Dart names each transfer and asks what's still under way as it starts, so
/// nothing is kept here for it: a download that's done is a file in its place.
///
/// All of it on the main thread, as method calls are.
final class Transfers: NSObject, URLSessionDownloadDelegate {
  private static let shared = Transfers()

  /// Downloads and uploads, apart: iOS wakes the app when all of a session's
  /// are done, and an upload that takes its time shouldn't hold back the
  /// episodes that are down.
  private enum Kind: String, CaseIterable {
    case down, up
    var identifier: String { "\(Bundle.main.bundleIdentifier!).transfers.\(rawValue)" }
  }

  /// What iOS keeps of a transfer across launches: Dart's name for it, and where
  /// a download goes. From the app's own folder, which moves with each update.
  private struct Label: Codable {
    let id: String
    var to: String?

    init(id: String, to: String?) {
      self.id = id
      self.to = to
    }

    init?(_ task: URLSessionTask) {
      guard let said = task.taskDescription?.data(using: .utf8),
        let label = try? JSONDecoder().decode(Label.self, from: said)
      else { return nil }
      self = label
    }

    var text: String? { (try? JSONEncoder().encode(self)).flatMap { String(data: $0, encoding: .utf8) } }
  }

  private static var channel: FlutterMethodChannel?

  /// iOS waits for these once it woke the app for a session.
  private static var woken: [String: () -> Void] = [:]

  private static var sessions: [Kind: URLSession] = [:]

  /// Bytes through, not told to Dart yet.
  private static var moved: [String: Int64] = [:]

  /// Before the app has launched, so what ended meanwhile comes here.
  static func start() {
    for kind in Kind.allCases {
      let configuration = URLSessionConfiguration.background(withIdentifier: kind.identifier)
      configuration.sessionSendsLaunchEvents = true
      // Asked for in front, it starts at once, whatever iOS makes of it later.
      configuration.isDiscretionary = false
      configuration.httpMaximumConnectionsPerHost = 4
      // YouTube's addresses work for some hours, ours for two days.
      configuration.timeoutIntervalForResource = 48 * 60 * 60
      configuration.httpCookieStorage = nil
      configuration.urlCache = nil
      sessions[kind] = URLSession(configuration: configuration, delegate: shared, delegateQueue: .main)
    }
  }

  /// iOS woke the app, or started it, as a session was done: false if it isn't
  /// one of these.
  static func woke(for identifier: String, then done: @escaping () -> Void) -> Bool {
    guard Kind.allCases.contains(where: { $0.identifier == identifier }) else { return false }
    woken[identifier] = done
    owed = nil
    return true
  }

  static func register(with registrar: FlutterPluginRegistrar) {
    channel = FlutterMethodChannel(name: "listenjar/transfers", binaryMessenger: registrar.messenger())
    channel?.setMethodCallHandler { call, result in
      switch call.method {
      case "running":
        tasks { tasks in
          var running: [String: Int64] = [:]
          for (label, task) in tasks {
            running[label.id] = max(task.countOfBytesReceived, task.countOfBytesSent)
          }
          result(running)
        }
      case "begin":
        for asked in call.arguments as? [[String: Any]] ?? [] {
          guard begin(asked) else {
            return result(FlutterError(code: "begin", message: "Not a transfer", details: asked["id"]))
          }
        }
        result(nil)
      case "cancel":
        let ids = Set(call.arguments as? [String] ?? [])
        tasks { tasks in
          for (label, task) in tasks where ids.contains(label.id) { task.cancel() }
          result(nil)
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private static func begin(_ asked: [String: Any]) -> Bool {
    guard let id = asked["id"] as? String, let address = asked["url"] as? String, let url = URL(string: address),
      let bytes = asked["bytes"] as? Int64
    else { return false }
    var request = URLRequest(url: url)
    request.httpMethod = asked["method"] as? String
    for (name, value) in asked["headers"] as? [String: String] ?? [:] {
      request.setValue(value, forHTTPHeaderField: name)
    }
    let task: URLSessionTask?
    if let from = asked["from"] as? String {
      task = sessions[.up]?.uploadTask(with: request, fromFile: URL(fileURLWithPath: from))
      task?.countOfBytesClientExpectsToSend = bytes
      task?.taskDescription = Label(id: id, to: nil).text
    } else if let to = asked["to"] as? String {
      task = sessions[.down]?.downloadTask(with: request)
      task?.countOfBytesClientExpectsToReceive = bytes
      let home = NSHomeDirectory()
      task?.taskDescription = Label(id: id, to: to.hasPrefix(home) ? String(to.dropFirst(home.count)) : to).text
    } else {
      return false
    }
    task?.resume()
    return task != nil
  }

  /// Has iOS wake the app again, for what it couldn't finish in the time it had:
  /// once iOS has fetched `address`, a few bytes, a minute or two from now. An
  /// episode that was just down, and not on its way up yet, would wait for the
  /// next refresh otherwise, an hour or more. While iOS transfers anything, it
  /// wakes the app for that, unless the last of it ends before the app sleeps.
  static func wakeAgain(by address: String, then: @escaping () -> Void) {
    tasks { tasks in
      owed = tasks.isEmpty ? nil : address
      let times = UserDefaults.standard.integer(forKey: again)
      if tasks.isEmpty, times < 3, let url = URL(string: address), let task = sessions[.down]?.downloadTask(with: url) {
        UserDefaults.standard.set(times + 1, forKey: again)
        // iOS wakes no app that's still awake as this ends.
        task.earliestBeginDate = Date(timeIntervalSinceNow: 30)
        task.taskDescription = Label(id: "again#", to: nil).text
        task.resume()
      }
      then()
    }
  }

  /// How often in a row `wakeAgain` did, kept as iOS may end the app in between:
  /// something may keep it from ever being done.
  private static let again = "wokenAgain"

  /// What `wakeAgain` was given while iOS still had transfers.
  private static var owed: String?

  /// iOS, our server or the listener has the app sync, not `wakeAgain`.
  static func startOver() {
    owed = nil
    UserDefaults.standard.removeObject(forKey: again)
  }

  private static func tasks(_ then: @escaping ([(Label, URLSessionTask)]) -> Void) {
    var all: [(Label, URLSessionTask)] = []
    let group = DispatchGroup()
    for session in sessions.values {
      group.enter()
      session.getAllTasks { tasks in
        DispatchQueue.main.async {
          all += tasks.filter { $0.state == .running || $0.state == .suspended }
            .compactMap { task in Label(task).map { ($0, task) } }
          group.leave()
        }
      }
    }
    group.notify(queue: .main) { then(all) }
  }

  /// Tells Dart how far each is, four times a second at most.
  private static func moved(_ id: String, _ bytes: Int64) {
    let waits = !moved.isEmpty
    moved[id] = bytes
    if waits { return }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
      let said = moved
      moved = [:]
      channel?.invokeMethod("moved", arguments: said)
    }
  }

  func urlSession(
    _ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64
  ) {
    if let label = Label(downloadTask) { Self.moved(label.id, totalBytesWritten) }
  }

  func urlSession(
    _ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64,
    totalBytesExpectedToSend: Int64
  ) {
    if let label = Label(task) { Self.moved(label.id, totalBytesSent) }
  }

  /// The file is iOS's until this returns.
  func urlSession(
    _ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL
  ) {
    guard let to = Label(downloadTask)?.to, let status = (downloadTask.response as? HTTPURLResponse)?.statusCode,
      status / 100 == 2
    else { return }
    let file = URL(fileURLWithPath: NSHomeDirectory() + to)
    let files = FileManager.default
    do {
      // iOS may have emptied the caches it's in.
      try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      if files.fileExists(atPath: file.path) { try files.removeItem(at: file) }
      try files.moveItem(at: location, to: file)
    } catch {
      // Dart finds no file, and asks for it again.
      NSLog("Transfers: %@", error.localizedDescription)
    }
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    // Dart dropped it, or the listener swiped the app away.
    if let error = error as? URLError, error.code == .cancelled { return }
    guard let label = Label(task) else { return }
    Self.moved[label.id] = nil
    var said: [String: Any] = ["id": label.id]
    if let error { said["error"] = error.localizedDescription }
    if error == nil, let status = (task.response as? HTTPURLResponse)?.statusCode { said["status"] = status }
    // Lost while Dart isn't up: it looks for itself as it starts.
    Self.channel?.invokeMethod("ended", arguments: said)
    if let address = Self.owed { Self.wakeAgain(by: address) {} }
  }

  func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
    let done = session.configuration.identifier.flatMap { Self.woken.removeValue(forKey: $0) }
    BackgroundRefresh.transferred { done?() }
  }
}
