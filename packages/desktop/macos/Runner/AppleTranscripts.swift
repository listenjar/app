import AVFoundation
import AudioToolbox
import FlutterMacOS
import Foundation
import ShazamKit

/// Apple Podcasts' transcripts, for Dart: the media token Apple's catalog
/// API takes, and where moments of an episode's audio are in the Shazam
/// signature Apple publishes beside each transcript (`ttmlAssetUrls.signature`),
/// whose timeline the transcript's times are on. The audio a listener gets
/// can differ from Apple's copy (dynamic ads), so Dart probes the audio here
/// and lines the transcript up itself; nothing here knows of segments.
///
/// One method channel, `listenjar/apple_transcripts`, answered on the main
/// thread, once per call; all the work is on other queues:
/// - `token` → `{token, expires}` (the JWT's `exp`, in ms; 0 if unknown).
///   Errors: `unavailable`.
/// - `alignOpen {signature: path, audio: path or http(s) URL, userAgent?}` →
///   `{id, duration?, signatureDuration?}`. Errors: `signature`, `audio`, `unsupported`.
/// - `alignProbe {id, at: [seconds], length: seconds = 6}` → one
///   `{at, reference?, exact}` per time, in order: where the decoded audio
///   starts on the player's clock, where that is in the signature (null if
///   nowhere), and whether `at` is only an estimate (a VBR MP3 streamed).
///   Errors: `audio` (a slice couldn't be fetched or decoded, or bad
///   times), `unsupported` (Core Audio would read too much of an MP4; a VBR
///   MP3 of unknown length), `closed`. Send `at` as a plain List<double>.
/// - `alignClose {id}` → null.
///
/// Probes of one session run one at a time; a session past the newest
/// `sessionLimit` is closed, so ones Dart forgot (a hot restart) don't pile up.
final class AppleTranscripts: NSObject {
  private static var shared: AppleTranscripts?
  private static let sessionLimit = 8

  /// Made with the window (MainFlutterWindow.swift).
  static func register(with messenger: FlutterBinaryMessenger) {
    shared?.closeAll()
    shared = AppleTranscripts(messenger: messenger)
  }

  private let channel: FlutterMethodChannel
  // Main thread only.
  private var sessions: [Int: Session] = [:]
  private var opened: [Int] = []
  private var nextId = 1

  private init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "listenjar/apple_transcripts", binaryMessenger: messenger)
    super.init()
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else { return result(FlutterMethodNotImplemented) }
      self.handle(call, result)
    }
  }

  private func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "token":
      DispatchQueue.global(qos: .userInitiated).async {
        let answer: Any
        do {
          let token = try Token.fetch()
          answer = ["token": token, "expires": Token.expiry(token)]
        } catch {
          answer = FlutterError(code: "unavailable", message: "\(error)", details: nil)
        }
        DispatchQueue.main.async { result(answer) }
      }
    case "alignOpen":
      guard let signature = args["signature"] as? String else {
        return result(FlutterError(code: "signature", message: "no signature", details: nil))
      }
      guard let audio = args["audio"] as? String else {
        return result(FlutterError(code: "audio", message: "no audio", details: nil))
      }
      let session = Session(userAgent: args["userAgent"] as? String)
      session.open(signature: signature, audio: audio) { [weak self] error in
        guard let self, error == nil else {
          session.close()
          return result(error.map(Self.flutterError) ?? FlutterError(code: "closed", message: nil, details: nil))
        }
        let id = self.nextId
        self.nextId += 1
        self.sessions[id] = session
        self.opened.append(id)
        while self.opened.count > Self.sessionLimit, let oldest = self.opened.first {
          self.opened.removeFirst()
          self.sessions.removeValue(forKey: oldest)?.close()
        }
        result([
          "id": id,
          "duration": session.duration.map { $0 as Any } ?? NSNull(),
          "signatureDuration": session.signatureDuration.map { $0 as Any } ?? NSNull(),
        ])
      }
    case "alignProbe":
      guard let id = (args["id"] as? NSNumber)?.intValue, let session = sessions[id] else {
        return result(FlutterError(code: "closed", message: "no session", details: nil))
      }
      let times = (args["at"] as? [Any] ?? []).compactMap { ($0 as? NSNumber)?.doubleValue }
      let length = (args["length"] as? NSNumber)?.doubleValue ?? 6
      guard times.allSatisfy({ $0.isFinite && $0 >= 0 && $0 < 1e7 }), length.isFinite else {
        return result(FlutterError(code: "audio", message: "bad times", details: nil))
      }
      session.probe(times, length: length) { answer in
        switch answer {
        case .success(let entries): result(entries)
        case .failure(let error): result(Self.flutterError(error))
        }
      }
    case "alignClose":
      if let id = (args["id"] as? NSNumber)?.intValue {
        opened.removeAll { $0 == id }
        sessions.removeValue(forKey: id)?.close()
      }
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func closeAll() {
    sessions.values.forEach { $0.close() }
    sessions.removeAll()
    opened.removeAll()
  }

  private static func flutterError(_ error: AlignError) -> FlutterError {
    FlutterError(code: error.code.rawValue, message: error.message, details: nil)
  }
}

// MARK: Token

extension AppleTranscripts {
  /// The media token Apple Podcasts sends its catalog API, from the private
  /// AppleMediaServices framework, as Podcasts gets it: an ES256 JWT good for
  /// 30 days, for any app, sandboxed too. Blocks up to 45 s.
  enum Token {
    struct Unavailable: Error, CustomStringConvertible {
      let description: String
    }

    static func fetch() throws -> String {
      let path = "/System/Library/PrivateFrameworks/AppleMediaServices.framework/AppleMediaServices"
      guard dlopen(path, RTLD_NOW | RTLD_LOCAL) != nil else { throw Unavailable(description: "no AppleMediaServices") }
      let bagSelector = NSSelectorFromString("createBagForSubProfile")
      let initSelector = NSSelectorFromString("initWithClientIdentifier:bag:")
      let fetchSelector = NSSelectorFromString("fetchMediaToken")
      let resultSelector = NSSelectorFromString("resultWithTimeout:error:")
      let stringSelector = NSSelectorFromString("tokenString")
      // An unknown selector would throw an NSException: check each first.
      guard let service = NSClassFromString("AMSMediaTokenService") as? NSObject.Type,
        service.responds(to: bagSelector), service.instancesRespond(to: initSelector),
        service.instancesRespond(to: fetchSelector)
      else { throw Unavailable(description: "no AMSMediaTokenService") }
      return try autoreleasepool {
        guard let bag = service.perform(bagSelector)?.takeUnretainedValue() else {
          throw Unavailable(description: "no bag")
        }
        // alloc's +1 is init's to consume; init returns its own +1.
        guard let allocated = service.perform(NSSelectorFromString("alloc"))?.takeUnretainedValue() as? NSObject,
          let instance = allocated.perform(initSelector, with: "com.apple.podcasts", with: bag)?
            .takeRetainedValue() as? NSObject,
          let promise = instance.perform(fetchSelector)?.takeUnretainedValue() as? NSObject,
          promise.responds(to: resultSelector)
        else { throw Unavailable(description: "AMSMediaTokenService changed") }
        typealias Result = @convention(c) (AnyObject, Selector, Double, AutoreleasingUnsafeMutablePointer<NSError?>?)
          -> Unmanaged<AnyObject>?
        let wait = unsafeBitCast(promise.method(for: resultSelector), to: Result.self)
        var error: NSError?
        guard let token = wait(promise, resultSelector, 45, &error)?.takeUnretainedValue() as? NSObject else {
          throw Unavailable(description: error?.localizedDescription ?? "no token")
        }
        guard token.responds(to: stringSelector),
          let string = token.perform(stringSelector)?.takeUnretainedValue() as? String, !string.isEmpty
        else { throw Unavailable(description: "no token string") }
        return string
      }
    }

    /// The JWT's `exp` in milliseconds since 1970, or 0.
    static func expiry(_ jwt: String) -> Int {
      let parts = jwt.split(separator: ".")
      guard parts.count == 3 else { return 0 }
      var base64 = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
      while base64.count % 4 != 0 { base64 += "=" }
      guard let data = Data(base64Encoded: base64),
        let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        let exp = (payload["exp"] as? NSNumber)?.doubleValue, exp.isFinite, exp > 0, exp < 1e11
      else { return 0 }
      return Int(exp * 1000)
    }
  }
}

// MARK: Sessions

extension AppleTranscripts {
  struct AlignError: Error {
    enum Code: String { case signature, audio, unsupported, closed }
    let code: Code
    let message: String
    init(_ code: Code, _ message: String) {
      self.code = code
      self.message = message
    }
  }

  /// A signature and an episode's audio, probed on a queue of its own.
  final class Session {
    private let queue = DispatchQueue(label: "com.listenjar.apple-transcripts", qos: .userInitiated)
    private let userAgent: String?
    private let lock = NSLock()
    private var closed = false
    private var openBytes: Bytes?
    private var activeMatcher: Matcher?
    // On `queue` only, after open.
    private var matcher: Matcher?
    private var source: Source?
    private(set) var duration: Double?
    private(set) var signatureDuration: Double?

    init(userAgent: String?) { self.userAgent = userAgent }

    /// Calls `done` on the main thread.
    func open(signature: String, audio: String, done: @escaping (AlignError?) -> Void) {
      queue.async {
        var failure: AlignError?
        var openedDuration: Double?
        var openedSignatureDuration: Double?
        do {
          guard !self.isClosed else { throw AlignError(.closed, "closed") }
          let matcher = try Matcher(signature: signature)
          self.lock.lock()
          if self.closed {
            self.lock.unlock()
            throw AlignError(.closed, "closed")
          }
          self.activeMatcher = matcher
          self.lock.unlock()
          self.matcher = matcher

          let source = try AppleTranscripts.openSource(
            audio,
            userAgent: self.userAgent,
            onBytes: { bytes in
              self.lock.lock()
              let alreadyClosed = self.closed
              if !alreadyClosed { self.openBytes = bytes }
              self.lock.unlock()
              if alreadyClosed { bytes.close() }
            }
          )
          if self.isClosed {
            source.close()
            throw AlignError(.closed, "closed")
          }
          self.source = source
          openedDuration = source.duration
          openedSignatureDuration = matcher.duration
        } catch let error as AlignError {
          failure = error
        } catch {
          failure = AlignError(.audio, "\(error)")
        }
        DispatchQueue.main.async {
          if failure == nil {
            self.duration = openedDuration
            self.signatureDuration = openedSignatureDuration
          }
          done(failure)
        }
      }
    }

    /// Calls `done` on the main thread.
    func probe(_ times: [Double], length: Double, done: @escaping (Result<[[String: Any]], AlignError>) -> Void) {
      queue.async {
        let answer: Result<[[String: Any]], AlignError>
        do {
          guard !self.isClosed, let matcher = self.matcher, let source = self.source else {
            throw AlignError(.closed, "closed")
          }
          let seconds = min(max(length, matcher.minimum), matcher.maximum)
          var entries: [[String: Any]] = []
          if source.concurrent && times.count > 1 {
            // Fetch and decode up to four clips in flight at once, then match in order.
            let limit = DispatchSemaphore(value: 4)
            let group = DispatchGroup()
            let resultLock = NSLock()
            var clips = [Result<Clip, AlignError>?](repeating: nil, count: times.count)
            let fetchQueue = DispatchQueue.global(qos: .userInitiated)
            for (i, time) in times.enumerated() {
              group.enter()
              fetchQueue.async {
                limit.wait()
                defer {
                  limit.signal()
                  group.leave()
                }
                let result: Result<Clip, AlignError>
                if self.isClosed {
                  result = .failure(AlignError(.closed, "closed"))
                } else {
                  do {
                    result = .success(try source.clip(at: time, seconds: seconds))
                  } catch let error as AlignError {
                    result = .failure(error)
                  } catch {
                    result = .failure(AlignError(.audio, "\(error)"))
                  }
                }
                resultLock.lock()
                clips[i] = result
                resultLock.unlock()
              }
            }
            group.wait()
            for item in clips {
              guard !self.isClosed else { throw AlignError(.closed, "closed") }
              guard let item else { throw AlignError(.audio, "missing clip") }
              let clip = try item.get()
              entries.append([
                "at": clip.at,
                "reference": matcher.match(clip.pcm).map { $0 as Any } ?? NSNull(),
                "exact": clip.exact,
              ])
            }
          } else {
            for time in times {
              guard !self.isClosed else { throw AlignError(.closed, "closed") }
              let clip = try source.clip(at: time, seconds: seconds)
              entries.append([
                "at": clip.at,
                "reference": matcher.match(clip.pcm).map { $0 as Any } ?? NSNull(),
                "exact": clip.exact,
              ])
            }
          }
          answer = .success(entries)
        } catch let error as AlignError {
          answer = .failure(error)
        } catch {
          answer = .failure(AlignError(.audio, "\(error)"))
        }
        DispatchQueue.main.async { done(answer) }
      }
    }

    /// Stops what's queued; the network and any match in flight are cut at once,
    /// the rest goes once the probe unwinds.
    func close() {
      lock.lock()
      closed = true
      let bytes = openBytes
      let matcher = activeMatcher
      openBytes = nil
      activeMatcher = nil
      lock.unlock()
      bytes?.close()
      matcher?.cancel()
      queue.async {
        self.source?.close()
        self.source = nil
        self.matcher = nil
      }
    }

    private var isClosed: Bool {
      lock.lock()
      defer { lock.unlock() }
      return closed
    }
  }
}

// MARK: Bytes

extension AppleTranscripts {
  /// Random access to an audio file's bytes.
  protocol Bytes: AnyObject {
    /// The file's length in bytes, known after the first read.
    var length: Int64 { get }
    /// Bytes `range`, clamped to the file.
    func read(_ range: Range<Int64>) throws -> Data
    func close()
  }

  /// An audio file at an http(s) URL, read in Range requests with the
  /// player's User-Agent: a dynamic-ad host stitches a file per listener
  /// (address and User-Agent), and the slices must come from the one the
  /// player plays. Redirects are followed at the first request, and later
  /// ones go where they led; if that stops answering (a signed URL expiring),
  /// the original is resolved again, and a file of another length is an error.
  final class HttpBytes: NSObject, Bytes, URLSessionDataDelegate {
    private let original: URL
    private let userAgent: String?
    private var current: URL
    private var _length: Int64 = -1
    var length: Int64 {
      lock.lock()
      defer { lock.unlock() }
      return _length
    }

    private let lock = NSLock()
    private var transfers: [Int: Transfer] = [:]
    private var session: URLSession?

    private final class Transfer {
      let limit: Int
      var data = Data()
      var response: HTTPURLResponse?
      var failure: AlignError?
      let done = DispatchSemaphore(value: 0)
      init(limit: Int) { self.limit = limit }
    }

    init(url: URL, userAgent: String?) {
      original = url
      current = url
      self.userAgent = userAgent
      super.init()
      let configuration = URLSessionConfiguration.ephemeral
      configuration.urlCache = nil
      configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
      configuration.timeoutIntervalForRequest = 20
      configuration.timeoutIntervalForResource = 30
      let queue = OperationQueue()
      queue.maxConcurrentOperationCount = 1
      // The session keeps its delegate until close() invalidates it.
      session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
    }

    func close() {
      lock.lock()
      let session = self.session
      self.session = nil
      lock.unlock()
      session?.invalidateAndCancel()
    }

    func read(_ range: Range<Int64>) throws -> Data {
      lock.lock()
      let known = _length
      let url = current
      lock.unlock()
      let range = known >= 0 ? range.clamped(to: 0..<known) : range
      guard !range.isEmpty else { return Data() }
      do {
        return try fetch(range, from: url)
      } catch let error as AlignError where error.code != .closed && url != original {
        lock.lock()
        if current == url { current = original }
        lock.unlock()
        return try fetch(range, from: original)
      }
    }

    private func fetch(_ range: Range<Int64>, from url: URL) throws -> Data {
      var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
      request.setValue("bytes=\(range.lowerBound)-\(range.upperBound - 1)", forHTTPHeaderField: "Range")
      request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
      if let userAgent { request.setValue(userAgent, forHTTPHeaderField: "User-Agent") }
      // A server that ignores Range sends the whole file: only a small one is taken.
      let transfer = Transfer(limit: range.count + 65536)
      lock.lock()
      guard let session else {
        lock.unlock()
        throw AlignError(.closed, "closed")
      }
      let task = session.dataTask(with: request)
      transfers[task.taskIdentifier] = transfer
      lock.unlock()
      task.resume()
      if transfer.done.wait(timeout: .now() + 35) == .timedOut {
        task.cancel()
        throw AlignError(.audio, "\(url.host ?? "the server") took too long")
      }
      if let failure = transfer.failure { throw failure }
      guard let response = transfer.response else { throw AlignError(.audio, "no response") }
      let total: Int64
      if response.statusCode == 206 {
        // Content-Range: bytes 0-65535/105772221
        let header = response.value(forHTTPHeaderField: "Content-Range") ?? ""
        guard let slash = header.lastIndex(of: "/"), let value = Int64(header[header.index(after: slash)...]),
          Int64(header.drop { !$0.isNumber }.prefix { $0.isNumber }) == range.lowerBound
        else { throw AlignError(.audio, "bad Content-Range: \(header)") }
        total = value
      } else {
        total = Int64(transfer.data.count)
      }
      lock.lock()
      if _length < 0 {
        _length = total
      } else if total != _length {
        let old = _length
        lock.unlock()
        throw AlignError(.audio, "the file changed from \(old) bytes to \(total)")
      }
      if let resolved = response.url { current = resolved }
      lock.unlock()
      if response.statusCode == 206 { return transfer.data }
      let slice = range.clamped(to: 0..<total)
      return transfer.data.subdata(in: Int(slice.lowerBound)..<Int(slice.upperBound))
    }

    private func transfer(_ task: URLSessionTask) -> Transfer? {
      lock.lock()
      defer { lock.unlock() }
      return transfers[task.taskIdentifier]
    }

    func urlSession(
      _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
      newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
      var next = request
      for field in ["Range", "User-Agent", "Accept-Encoding"] {
        if let value = task.originalRequest?.value(forHTTPHeaderField: field) {
          next.setValue(value, forHTTPHeaderField: field)
        }
      }
      completionHandler(next)
    }

    func urlSession(
      _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
      completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
      guard let transfer = transfer(dataTask), let http = response as? HTTPURLResponse else {
        return completionHandler(.cancel)
      }
      transfer.response = http
      switch http.statusCode {
      case 206:
        completionHandler(.allow)
      case 200 where http.expectedContentLength >= 0 && http.expectedContentLength <= Int64(transfer.limit):
        completionHandler(.allow)
      case 200:
        transfer.failure = AlignError(.unsupported, "the server doesn't take Range requests")
        completionHandler(.cancel)
      default:
        transfer.failure = AlignError(.audio, "HTTP \(http.statusCode)")
        completionHandler(.cancel)
      }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
      guard let transfer = transfer(dataTask) else { return }
      transfer.data.append(data)
      if transfer.data.count > transfer.limit {
        transfer.failure = AlignError(.unsupported, "the server sent more than asked")
        dataTask.cancel()
      }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
      lock.lock()
      let transfer = transfers.removeValue(forKey: task.taskIdentifier)
      let closed = self.session == nil
      lock.unlock()
      guard let transfer else { return }
      if closed {
        transfer.failure = AlignError(.closed, "closed")
      } else if let error, transfer.failure == nil {
        transfer.failure = AlignError(.audio, error.localizedDescription)
      }
      transfer.done.signal()
    }
  }
}

// MARK: Decoding

extension AppleTranscripts {
  /// What ShazamKit hears: 16 kHz mono 16-bit PCM.
  static let pcmRate = 16000.0

  /// Decoded audio of one probe.
  struct Clip {
    /// The player's time at the first sample, in seconds.
    let at: Double
    /// False when `at` is an estimate.
    let exact: Bool
    let pcm: [Int16]
  }

  /// An ExtAudioFile decoding to `pcmRate` mono.
  final class Decoder {
    private let file: ExtAudioFileRef
    private let audioFile: AudioFileID?
    /// The file's own sample rate, which seeking counts in.
    let rate: Double
    /// What the player's clock is ahead of Core Audio's: ffmpeg (libmpv)
    /// keeps the MP3 decoder's 529-sample delay when no LAME tag says to
    /// skip it, and Core Audio always drops it.
    let lead: Double

    /// Owns `audioFile` (wrapped by `file`) when given.
    private init(file: ExtAudioFileRef, audioFile: AudioFileID?) throws {
      self.file = file
      self.audioFile = audioFile
      var format = AudioStreamBasicDescription()
      var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
      var status = ExtAudioFileGetProperty(file, kExtAudioFileProperty_FileDataFormat, &size, &format)
      guard status == noErr, format.mSampleRate > 0 else {
        Decoder.dispose(file, audioFile)
        throw AlignError(.audio, "no audio format (\(status))")
      }
      rate = format.mSampleRate
      var client = AudioStreamBasicDescription(
        mSampleRate: AppleTranscripts.pcmRate, mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
        mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16,
        mReserved: 0)
      status = ExtAudioFileSetProperty(file, kExtAudioFileProperty_ClientDataFormat, size, &client)
      guard status == noErr else {
        Decoder.dispose(file, audioFile)
        throw AlignError(.unsupported, "can't decode (\(status))")
      }
      var lead = 0.0
      var inner: AudioFileID?
      var innerSize = UInt32(MemoryLayout<AudioFileID?>.size)
      if format.mFormatID == kAudioFormatMPEGLayer3,
        ExtAudioFileGetProperty(file, kExtAudioFileProperty_AudioFile, &innerSize, &inner) == noErr, let inner
      {
        var table = AudioFilePacketTableInfo()
        var tableSize = UInt32(MemoryLayout<AudioFilePacketTableInfo>.size)
        if AudioFileGetProperty(inner, kAudioFilePropertyPacketTableInfo, &tableSize, &table) != noErr {
          lead = 529 / rate
        }
      }
      self.lead = lead
    }

    static func open(url: URL) throws -> Decoder {
      var file: ExtAudioFileRef?
      let status = ExtAudioFileOpenURL(url as CFURL, &file)
      guard status == noErr, let file else { throw AlignError(.audio, "can't open \(url.lastPathComponent) (\(status))") }
      return try Decoder(file: file, audioFile: nil)
    }

    static func open(audioFile: AudioFileID) throws -> Decoder {
      var file: ExtAudioFileRef?
      let status = ExtAudioFileWrapAudioFileID(audioFile, false, &file)
      guard status == noErr, let file else {
        AudioFileClose(audioFile)
        throw AlignError(.audio, "can't read (\(status))")
      }
      return try Decoder(file: file, audioFile: audioFile)
    }

    deinit { Decoder.dispose(file, audioFile) }

    private static func dispose(_ file: ExtAudioFileRef, _ audioFile: AudioFileID?) {
      ExtAudioFileDispose(file)
      if let audioFile { AudioFileClose(audioFile) }
    }

    /// Seconds of audio, if the file says.
    var duration: Double? {
      var frames: Int64 = 0
      var size = UInt32(MemoryLayout<Int64>.size)
      guard ExtAudioFileGetProperty(file, kExtAudioFileProperty_FileLengthFrames, &size, &frames) == noErr, frames > 0
      else { return nil }
      return Double(frames) / rate + lead
    }

    /// Goes to player time `seconds` (or the start), and says where it went.
    func seek(to seconds: Double) throws -> Double {
      let frame = max(0, ((seconds - lead) * rate).rounded())
      let status = ExtAudioFileSeek(file, Int64(frame))
      guard status == noErr else { throw AlignError(.audio, "can't seek (\(status))") }
      return frame / rate + lead
    }

    /// Up to `seconds` of PCM from where it is.
    func read(seconds: Double) throws -> [Int16] {
      let want = Int(seconds * AppleTranscripts.pcmRate)
      var pcm = [Int16](repeating: 0, count: want)
      var got = 0
      while got < want {
        var frames = UInt32(min(want - got, 16384))
        let status: OSStatus = pcm.withUnsafeMutableBufferPointer { buffer in
          guard let base = buffer.baseAddress else { return kAudio_ParamError }
          var list = AudioBufferList(
            mNumberBuffers: 1,
            mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: frames * 2, mData: base + got))
          return ExtAudioFileRead(file, &frames, &list)
        }
        guard status == noErr else { throw AlignError(.audio, "can't decode (\(status))") }
        if frames == 0 { break }
        got += Int(frames)
      }
      return Array(pcm.prefix(got))
    }
  }

  /// An AudioFileID reading through `Bytes`, a few blocks kept: Core Audio
  /// opens an MP4 from its moov (a megabyte for two hours) and seeks it by its
  /// sample table, so a probe fetches only what it decodes.
  final class BytesAudioFile {
    private let bytes: Bytes
    private let block: Int64 = 64 << 10
    /// Each request reads at least this far ahead, a probe's worth at 256
    /// kbps, so that Core Audio's packet-by-packet reads cost one round trip.
    private let ahead: Int64 = 192 << 10
    private let keep = 64
    private var blocks: [Int64: Data] = [:]
    private var recent: [Int64] = []
    /// What reads may still fetch, so a file Core Audio wants whole fails
    /// instead; set before each probe.
    var budget: Int64 = 16 << 20
    private(set) var failure: AlignError?

    init(bytes: Bytes, head: Data? = nil) {
      self.bytes = bytes
      if let head, !head.isEmpty, Int64(head.count) == min(block, bytes.length) {
        blocks[0] = head
        recent.append(0)
      }
    }

    /// The AudioFileID calls back into self while it's used: keep self.
    func open(hint: AudioFileTypeID) throws -> AudioFileID {
      var id: AudioFileID?
      let status = AudioFileOpenWithCallbacks(
        Unmanaged.passUnretained(self).toOpaque(),
        { client, position, count, buffer, actual in
          Unmanaged<BytesAudioFile>.fromOpaque(client).takeUnretainedValue().read(position, Int(count), buffer, actual)
        },
        nil,
        { client in Unmanaged<BytesAudioFile>.fromOpaque(client).takeUnretainedValue().bytes.length },
        nil, hint, &id)
      guard status == noErr, let id else {
        throw failure ?? AlignError(.unsupported, "Core Audio can't read it (\(status))")
      }
      return id
    }

    private func read(
      _ position: Int64, _ count: Int, _ buffer: UnsafeMutableRawPointer, _ actual: UnsafeMutablePointer<UInt32>
    ) -> OSStatus {
      actual.pointee = 0
      let end = min(position + Int64(count), bytes.length)
      guard position >= 0, position < end else { return position >= bytes.length ? kAudioFileEndOfFileError : noErr }
      var cursor = position
      while cursor < end {
        let index = cursor / block
        guard let data = fetch(index, upTo: end) else { return kAudioFileUnspecifiedError }
        let start = Int(cursor - index * block)
        let take = min(Int(end - cursor), data.count - start)
        guard take > 0 else { break }
        data.withUnsafeBytes { source in
          if let base = source.baseAddress {
            (buffer + Int(cursor - position)).copyMemory(from: base + start, byteCount: take)
          }
        }
        cursor += Int64(take)
      }
      actual.pointee = UInt32(cursor - position)
      return noErr
    }

    /// Block `index`, fetched with the missing ones after it up to `end`,
    /// or `ahead`.
    private func fetch(_ index: Int64, upTo end: Int64) -> Data? {
      if let data = blocks[index] {
        recent.removeAll { $0 == index }
        recent.append(index)
        return data
      }
      let until = min(max(end, index * block + ahead), bytes.length)
      var last = index
      while (last + 1) * block < until && blocks[last + 1] == nil { last += 1 }
      let range = (index * block)..<min((last + 1) * block, bytes.length)
      guard Int64(range.count) <= budget else {
        failure = AlignError(.unsupported, "Core Audio would read too much of the file")
        return nil
      }
      budget -= Int64(range.count)
      let data: Data
      do {
        data = try bytes.read(range)
      } catch {
        failure = error as? AlignError ?? AlignError(.audio, "\(error)")
        return nil
      }
      for i in index...last {
        let from = Int((i - index) * block)
        guard from < data.count else { break }
        blocks[i] = data.subdata(in: from..<min(from + Int(block), data.count))
        recent.append(i)
      }
      while recent.count > keep, let oldest = recent.first {
        recent.removeFirst()
        if !recent.contains(oldest) { blocks[oldest] = nil }
      }
      return blocks[index]
    }

    /// Takes a failure a read had, if any.
    func takeFailure() -> AlignError? {
      defer { failure = nil }
      return failure
    }
  }

  /// An AudioFileID over bytes in memory: one slice of an MP3.
  final class MemoryAudioFile {
    private let data: Data
    init(_ data: Data) { self.data = data }

    /// The decoder calls back into self while it's used: keep self.
    func decoder(hint: AudioFileTypeID) throws -> Decoder {
      var id: AudioFileID?
      let status = AudioFileOpenWithCallbacks(
        Unmanaged.passUnretained(self).toOpaque(),
        { client, position, count, buffer, actual in
          let data = Unmanaged<MemoryAudioFile>.fromOpaque(client).takeUnretainedValue().data
          let start = Int(position)
          let end = min(start + Int(count), data.count)
          guard start >= 0, start < end else {
            actual.pointee = 0
            return start >= data.count ? kAudioFileEndOfFileError : noErr
          }
          data.copyBytes(to: buffer.assumingMemoryBound(to: UInt8.self), from: start..<end)
          actual.pointee = UInt32(end - start)
          return noErr
        },
        nil,
        { client in Int64(Unmanaged<MemoryAudioFile>.fromOpaque(client).takeUnretainedValue().data.count) },
        nil, hint, &id)
      guard status == noErr, let id else { throw AlignError(.audio, "can't read the slice (\(status))") }
      return try Decoder.open(audioFile: id)
    }
  }
}

// MARK: Sources

extension AppleTranscripts {
  protocol Source: AnyObject {
    var duration: Double? { get }
    /// Whether `clip` can be called from several threads at once.
    var concurrent: Bool { get }
    /// `seconds` of audio from about player time `at`.
    func clip(at: Double, seconds: Double) throws -> Clip
    func close()
  }

  /// Opens a path, or an http(s) URL to an MP3 or an MP4.
  static func openSource(
    _ audio: String,
    userAgent: String?,
    bytes: ((URL) -> Bytes)? = nil,
    onBytes: ((Bytes) -> Void)? = nil
  ) throws -> Source {
    if audio.hasPrefix("/") {
      guard FileManager.default.isReadableFile(atPath: audio) else { throw AlignError(.audio, "no file at \(audio)") }
      return try SeekableSource(url: URL(fileURLWithPath: audio))
    }
    guard let url = URL(string: audio), let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http"
    else { throw AlignError(.unsupported, "neither a path nor an http(s) URL") }
    if url.pathExtension.lowercased() == "m3u8" { throw AlignError(.unsupported, "HLS") }
    let bytes = bytes?(url) ?? HttpBytes(url: url, userAgent: userAgent)
    onBytes?(bytes)
    do {
      let head = try bytes.read(0..<65536)
      guard head.count >= 12 else { throw AlignError(.audio, "empty file") }
      if head.subdata(in: 4..<8) == Data("ftyp".utf8) {
        return try SeekableSource(bytes: bytes, hint: kAudioFileM4AType, head: head)
      }
      if head.prefix(3) == Data("ID3".utf8) || (head[head.startIndex] == 0xFF && head[head.startIndex + 1] & 0xE0 == 0xE0) {
        return try Mp3Source(bytes: bytes, head: head)
      }
      if head.prefix(7) == Data("#EXTM3U".utf8) { throw AlignError(.unsupported, "HLS") }
      throw AlignError(.unsupported, "neither MP3 nor MP4")
    } catch {
      bytes.close()
      throw error
    }
  }

  /// What Core Audio seeks exactly: a local file, or an MP4 over HTTP.
  final class SeekableSource: Source {
    private let decoder: Decoder
    private let file: BytesAudioFile?
    private let bytes: Bytes?
    let duration: Double?
    var concurrent: Bool { false }

    init(url: URL) throws {
      decoder = try Decoder.open(url: url)
      file = nil
      bytes = nil
      duration = decoder.duration
    }

    init(bytes: Bytes, hint: AudioFileTypeID, head: Data? = nil) throws {
      let file = BytesAudioFile(bytes: bytes, head: head)
      decoder = try Decoder.open(audioFile: try file.open(hint: hint))
      self.file = file
      self.bytes = bytes
      duration = decoder.duration
    }

    func clip(at time: Double, seconds: Double) throws -> Clip {
      if let duration, time >= duration { return Clip(at: time, exact: true, pcm: []) }
      file?.budget = 8 << 20
      do {
        let at = try decoder.seek(to: time)
        return Clip(at: at, exact: true, pcm: try decoder.read(seconds: seconds))
      } catch {
        throw file?.takeFailure() ?? error
      }
    }

    func close() { bytes?.close() }
  }

  /// An MPEG audio frame's header.
  struct MpegFrame {
    let version: Int  // 1, 2, or 25 for 2.5
    let layer: Int
    let bitrate: Int  // bits per second
    let sampleRate: Int
    let mono: Bool
    let samples: Int  // per frame
    let size: Int  // bytes, padding included

    init?(_ b: UnsafeRawBufferPointer, _ i: Int) {
      guard i >= 0, i + 4 <= b.count, b[i] == 0xFF, b[i + 1] & 0xE0 == 0xE0 else { return nil }
      let versionBits = (b[i + 1] >> 3) & 3
      let layerBits = (b[i + 1] >> 1) & 3
      let bitrateIndex = Int(b[i + 2] >> 4)
      let rateIndex = Int((b[i + 2] >> 2) & 3)
      guard versionBits != 1, layerBits != 0, bitrateIndex != 0, bitrateIndex != 15, rateIndex != 3 else { return nil }
      version = versionBits == 3 ? 1 : versionBits == 2 ? 2 : 25
      layer = 4 - Int(layerBits)
      let kbps: [Int]
      switch (version, layer) {
      case (1, 1): kbps = [32, 64, 96, 128, 160, 192, 224, 256, 288, 320, 352, 384, 416, 448]
      case (1, 2): kbps = [32, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 384]
      case (1, _): kbps = [32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320]
      case (_, 1): kbps = [32, 48, 56, 64, 80, 96, 112, 128, 144, 160, 176, 192, 224, 256]
      default: kbps = [8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160]
      }
      bitrate = kbps[bitrateIndex - 1] * 1000
      sampleRate = [44100, 48000, 32000][rateIndex] / (version == 1 ? 1 : version == 2 ? 2 : 4)
      mono = b[i + 3] >> 6 == 3
      let padding = Int((b[i + 2] >> 1) & 1)
      switch layer {
      case 1:
        samples = 384
        size = (12 * bitrate / sampleRate + padding) * 4
      case 2:
        samples = 1152
        size = 144 * bitrate / sampleRate + padding
      default:
        samples = version == 1 ? 1152 : 576
        size = (version == 1 ? 144 : 72) * bitrate / sampleRate + padding
      }
    }

    /// A frame's size on average, padding spread.
    var meanSize: Double { Double(samples) / 8 * Double(bitrate) / Double(sampleRate) }
    var seconds: Double { Double(samples) / Double(sampleRate) }

    func sameStream(_ other: MpegFrame) -> Bool {
      version == other.version && layer == other.layer && sampleRate == other.sampleRate
    }

    /// The first frame at or after `from` that two more of the same stream
    /// follow (or the end of `data` does), so a stray 0xFF isn't taken.
    static func find(in data: Data, from: Int, like: MpegFrame? = nil) -> (offset: Int, frame: MpegFrame)? {
      data.withUnsafeBytes { b in
        var i = max(0, from)
        while i + 4 <= b.count {
          if let frame = MpegFrame(b, i), like.map(frame.sameStream) ?? true {
            var next = i + frame.size
            var ok = true
            for _ in 0..<2 where next + 4 <= b.count {
              guard let following = MpegFrame(b, next), following.sameStream(frame) else {
                ok = false
                break
              }
              next += following.size
            }
            if ok { return (i, frame) }
          }
          i += 1
        }
        return nil
      }
    }
  }

  /// An MP3 over HTTP, which Core Audio seeks only after reading it all:
  /// each probe is one Range request for a few seconds of frames where the
  /// time falls, decoded on its own. Constant bitrate puts each frame's time
  /// at its byte; variable bitrate has only the Xing frame's table of
  /// contents, a percent of the time to a 256th of the bytes, so its times
  /// are estimates.
  final class Mp3Source: Source {
    private let bytes: Bytes
    /// Where the first audio frame starts, after a Xing/Info frame.
    private let first: Int64
    private let frame: MpegFrame
    private let cbr: Bool
    private let toc: [Double]?
    /// The Xing frame's start, and the bytes its table counts from there.
    private let tocStart: Int64
    private let tocBytes: Int64
    /// The player's time at the first frame's first sample: a LAME tag's
    /// encoder delay is skipped (libmpv, as ffmpeg, skips it and the
    /// decoder's 529 samples, which Core Audio drops anyway); without one,
    /// the player keeps the decoder's delay.
    private let lead: Double
    let duration: Double?
    var concurrent: Bool { true }

    init(bytes: Bytes, head initial: Data? = nil) throws {
      self.bytes = bytes
      var head = try initial ?? bytes.read(0..<65536)
      var base: Int64 = 0
      // ID3v2: "ID3", a version, flags, and a 28-bit size.
      if head.count >= 10, head.prefix(3) == Data("ID3".utf8) {
        let size = head.subdata(in: 6..<10).reduce(Int64(0)) { $0 << 7 | Int64($1 & 0x7F) }
        base = 10 + size + (head[head.startIndex + 5] & 0x10 != 0 ? 10 : 0)
        head = base + 16384 > Int64(head.count) ? try bytes.read(base..<(base + 65536)) : head.subdata(in: Int(base)..<head.count)
      }
      guard let (offset, frame) = MpegFrame.find(in: head, from: 0) else {
        throw AlignError(.unsupported, "no MPEG audio frames")
      }
      self.frame = frame
      let frameStart = base + Int64(offset)
      // A Xing or Info frame comes first, its tag after the side information.
      let tag = offset + 4 + (frame.version == 1 ? (frame.mono ? 17 : 32) : (frame.mono ? 9 : 17))
      let name = tag + 8 <= head.count ? String(decoding: head.subdata(in: tag..<(tag + 4)), as: UTF8.self) : ""
      var frames: Int?
      var xingBytes: Int?
      var toc: [Double]?
      var lead = 529 / Double(frame.sampleRate)
      if name == "Xing" || name == "Info" {
        let flags = head.subdata(in: (tag + 4)..<(tag + 8)).reduce(0) { $0 << 8 | Int($1) }
        var p = tag + 8
        func int32() -> Int? {
          guard p + 4 <= head.count else { return nil }
          defer { p += 4 }
          return head.subdata(in: p..<(p + 4)).reduce(0) { $0 << 8 | Int($1) }
        }
        frames = flags & 1 != 0 ? int32() : nil
        xingBytes = flags & 2 != 0 ? int32() : nil
        if flags & 4 != 0, p + 100 <= head.count {
          toc = head.subdata(in: p..<(p + 100)).map(Double.init)
          p += 100
        }
        if flags & 8 != 0 { p += 4 }
        // A LAME (or Lavc) tag: the encoder's delay, 12 bits 21 bytes in.
        if p + 24 <= head.count, head.subdata(in: p..<(p + 4)).allSatisfy({ (0x41...0x7A).contains($0) }) {
          let delay = Int(head[head.startIndex + p + 21]) << 4 | Int(head[head.startIndex + p + 22]) >> 4
          lead = -Double(delay) / Double(frame.sampleRate)
        }
      }
      self.lead = lead
      first = name == "Xing" || name == "Info" ? frameStart + Int64(frame.size) : frameStart
      tocStart = frameStart
      tocBytes = Int64(xingBytes ?? 0) > 0 ? Int64(xingBytes ?? 0) : bytes.length - frameStart
      self.toc = toc?.count == 100 ? toc : nil

      // Without a Xing frame, the frames at hand say whether the bitrate is constant.
      var constant = name == "Info"
      if name != "Xing" && name != "Info" {
        constant = true
        var next = offset
        var seen = 0
        head.withUnsafeBytes { b in
          while seen < 64, let f = MpegFrame(b, next), f.sameStream(frame) {
            if f.bitrate != frame.bitrate { constant = false }
            next += f.size
            seen += 1
          }
        }
      }
      cbr = constant
      let audioBytes = Double(max(0, bytes.length - first))
      if constant {
        duration = audioBytes / (Double(frame.bitrate) / 8) + lead
      } else if let frames, frames > 0 {
        duration = Double(frames) * frame.seconds + lead
      } else {
        duration = nil
      }
    }

    func clip(at time: Double, seconds: Double) throws -> Clip {
      guard let duration, duration > 0 else { throw AlignError(.unsupported, "a VBR MP3 of unknown length") }
      // The stream's own time, from its first frame.
      let t = min(max(0, time), duration) - lead
      let position: Int64
      let span: Int64
      if cbr {
        position = first + Int64(max(0, (t / frame.seconds).rounded(.down)) * frame.meanSize)
        span = Int64((seconds + 3 * frame.seconds) * Double(frame.bitrate) / 8)
      } else {
        let fraction = max(0, t) / duration
        position = toc.map { tocStart + Int64(Self.bytes(at: fraction, in: $0) / 256 * Double(tocBytes)) }
          ?? first + Int64(fraction * Double(bytes.length - first))
        // Twice the average bitrate, as a stretch may run well above it.
        span = Int64((seconds + 1) * Double(tocBytes) / duration * 2)
      }
      // From a frame early, for the bit reservoir the next may draw on.
      let start = max(first, position - Int64(frame.size) - 4)
      let data = try bytes.read(start..<(start + span + 2 * Int64(frame.size)))
      guard let (offset, found) = MpegFrame.find(in: data, from: 0, like: frame) else {
        return Clip(at: time, exact: false, pcm: [])
      }
      let byte = start + Int64(offset)
      var exact = cbr && found.bitrate == frame.bitrate
      let at: Double
      if cbr {
        let index = (Double(byte - first) / frame.meanSize).rounded()
        // Encoders' padding drifts a few bytes from the mean over hours; a
        // frame far off the grid has frames of another bitrate before it.
        if abs(Double(byte - first) - index * frame.meanSize) > Double(frame.size) / 8 { exact = false }
        at = index * frame.seconds + lead
      } else if let toc {
        at = Self.time(at: Double(byte - tocStart) / Double(tocBytes) * 256, in: toc) * duration + lead
      } else {
        at = Double(byte - first) / Double(max(1, bytes.length - first)) * duration + lead
      }
      let slice = MemoryAudioFile(data.subdata(in: offset..<data.count))
      let pcm = try withExtendedLifetime(slice) { try slice.decoder(hint: kAudioFileMP3Type).read(seconds: seconds) }
      return Clip(at: at, exact: exact, pcm: pcm)
    }

    /// The Xing table at `fraction` of the time: 0...256 of the bytes.
    private static func bytes(at fraction: Double, in toc: [Double]) -> Double {
      let percent = min(max(fraction * 100, 0), 99.999)
      let i = Int(percent)
      let a = toc[i]
      let b = i + 1 < toc.count ? toc[i + 1] : 256
      return a + (b - a) * (percent - Double(i))
    }

    /// The fraction of the time at `value` (0...256) of the bytes.
    private static func time(at value: Double, in toc: [Double]) -> Double {
      for i in toc.indices {
        let a = toc[i]
        let b = i + 1 < toc.count ? toc[i + 1] : 256
        if value < b || i == toc.count - 1 {
          return (Double(i) + (b > a ? min(max((value - a) / (b - a), 0), 1) : 0)) / 100
        }
      }
      return 1
    }

    func close() { bytes.close() }
  }
}

// MARK: Matching

extension AppleTranscripts {
  /// A Shazam signature cut into pieces ShazamKit can match: a custom
  /// catalog finds nothing more than 2^18 of its 8 ms steps (2097 s) into a
  /// reference, and `SHSignature.slices` needs macOS 15. The layout, as
  /// SongRec reads it: a 48-byte header (0xCAFE2580, a CRC-32 of the rest,
  /// the size, …, the sample count at 40), then a block (0x40000000) of
  /// frequency bands (0x60030040 + n), each a run of peaks: a byte of steps
  /// since the last (or 0xFF and the step as 4 bytes), and 4 bytes of the
  /// peak's magnitude and frequency.
  enum SignatureSlices {
    /// Pieces of `length` seconds every `stride`, with their starts; nil if
    /// the data isn't laid out as expected.
    static func cut(_ data: Data, length: Double = 1800, stride: Double = 1680) -> [(start: Double, data: Data)]? {
      var bytes = [UInt8](data)
      // A newer wrapper: 0x25802580, a version, and its own length.
      if bytes.count >= 12, u32(bytes, 0) == 0x2580_2580 {
        let skip = Int(u32(bytes, 8))
        guard skip >= 12, skip < bytes.count else { return nil }
        bytes = Array(bytes[skip...])
      }
      // 16 kHz, whose steps are 128 samples.
      guard bytes.count >= 56, u32(bytes, 0) == 0xCAFE_2580, u32(bytes, 48) == 0x4000_0000, u32(bytes, 28) >> 27 == 3
      else { return nil }
      var bands: [(tag: UInt32, peaks: [(step: UInt32, value: ArraySlice<UInt8>)])] = []
      var p = 56
      while p + 8 <= bytes.count {
        let tag = u32(bytes, p)
        let size = Int(u32(bytes, p + 4))
        p += 8
        guard tag & 0xFFFF_FFF0 == 0x6003_0040, size <= bytes.count - p else { return nil }
        var peaks: [(UInt32, ArraySlice<UInt8>)] = []
        var q = p
        var step: UInt32 = 0
        while q + 5 <= p + size {
          if bytes[q] == 0xFF {
            let jump = u32(bytes, q + 1)
            guard jump >= step else { return nil }
            step = jump
          } else {
            step &+= UInt32(bytes[q])
            peaks.append((step, bytes[(q + 1)..<(q + 5)]))
          }
          q += 5
        }
        bands.append((tag, peaks))
        p += size + (4 - size % 4) % 4
      }
      let steps = UInt32(length / 0.008)
      let every = UInt32(stride / 0.008)
      let last = bands.compactMap { $0.peaks.last?.step }.max() ?? 0
      guard last < UInt32.max - steps else { return nil }
      var slices: [(Double, Data)] = []
      var from: UInt32 = 0
      repeat {
        let to = from + steps
        var body: [UInt8] = []
        for band in bands {
          var peaks: [UInt8] = []
          var previous: UInt32 = 0
          for peak in band.peaks where peak.step >= from && peak.step < to {
            let step = peak.step - from
            if step - previous >= 255 {
              peaks.append(0xFF)
              append(&peaks, step)
              previous = step
            }
            peaks.append(UInt8(step - previous))
            peaks += peak.value
            previous = step
          }
          append(&body, band.tag)
          append(&body, UInt32(peaks.count))
          body += peaks
          body += [UInt8](repeating: 0, count: (4 - peaks.count % 4) % 4)
        }
        var piece = Array(bytes[0..<48])
        append(&piece, 0x4000_0000)
        append(&piece, UInt32(body.count + 8))
        piece += body
        put(&piece, 8, UInt32(piece.count - 48))
        put(&piece, 40, (min(to, last + 1) - from) * 128 + 3840)
        put(&piece, 4, crc32(piece[8...]))
        slices.append((Double(from) * 0.008, Data(piece)))
        from += every
      } while from + (steps - every) <= last
      return slices
    }

    private static func u32(_ b: [UInt8], _ i: Int) -> UInt32 {
      guard i >= 0, i + 4 <= b.count else { return 0 }
      return UInt32(b[i]) | UInt32(b[i + 1]) << 8 | UInt32(b[i + 2]) << 16 | UInt32(b[i + 3]) << 24
    }

    private static func append(_ b: inout [UInt8], _ v: UInt32) {
      b += [UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 24)]
    }

    private static func put(_ b: inout [UInt8], _ i: Int, _ v: UInt32) {
      guard i + 4 <= b.count else { return }
      for k in 0..<4 { b[i + k] = UInt8(v >> (8 * UInt32(k)) & 0xFF) }
    }

    private static let table: [UInt32] = (0..<256).map { n in
      (0..<8).reduce(UInt32(n)) { c, _ in c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
    }

    private static func crc32(_ bytes: ArraySlice<UInt8>) -> UInt32 {
      ~bytes.reduce(~UInt32(0)) { c, b in table[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
    }
  }

  /// Finds where a few seconds of audio are in a reference signature, one
  /// match at a time. ShazamKit's delegate API: `result(from:)` is macOS 14.
  final class Matcher: NSObject, SHSessionDelegate {
    private static let start = SHMediaItemProperty("listenjar.start")
    private let session: SHSession
    private let lock = NSLock()
    private var query: SHSignature?
    private var offset: Double?
    private var done: DispatchSemaphore?
    /// The query lengths the catalog takes, in seconds (1 and 12).
    let minimum: Double
    let maximum: Double
    let duration: Double

    init(signature path: String) throws {
      guard let data = FileManager.default.contents(atPath: path) else {
        throw AlignError(.signature, "can't read \(path)")
      }
      let catalog = SHCustomCatalog()
      do {
        let whole = try SHSignature(dataRepresentation: data)
        duration = whole.duration
        if whole.duration > 2000, let slices = SignatureSlices.cut(data), slices.count > 1 {
          for slice in slices {
            try catalog.addReferenceSignature(
              try SHSignature(dataRepresentation: slice.data),
              representing: [SHMediaItem(properties: [Matcher.start: NSNumber(value: slice.start)])])
          }
        } else {
          try catalog.addReferenceSignature(
            whole, representing: [SHMediaItem(properties: [Matcher.start: NSNumber(value: 0)])])
        }
      } catch {
        throw AlignError(.signature, error.localizedDescription)
      }
      minimum = catalog.minimumQuerySignatureDuration
      maximum = catalog.maximumQuerySignatureDuration
      session = SHSession(catalog: catalog)
      super.init()
      session.delegate = self
    }

    /// Where in the reference `pcm` starts, or nil.
    func match(_ pcm: [Int16]) -> Double? {
      guard Double(pcm.count) / AppleTranscripts.pcmRate >= minimum,
        let format = AVAudioFormat(
          commonFormat: .pcmFormatInt16, sampleRate: AppleTranscripts.pcmRate, channels: 1, interleaved: true),
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(pcm.count)),
        let channel = buffer.int16ChannelData?.pointee
      else { return nil }
      buffer.frameLength = AVAudioFrameCount(pcm.count)
      pcm.withUnsafeBufferPointer { source in
        if let base = source.baseAddress { channel.update(from: base, count: pcm.count) }
      }
      let generator = SHSignatureGenerator()
      guard (try? generator.append(buffer, at: nil)) != nil else { return nil }
      let signature = generator.signature()
      let done = DispatchSemaphore(value: 0)
      lock.lock()
      query = signature
      offset = nil
      self.done = done
      lock.unlock()
      session.match(signature)
      let answered = done.wait(timeout: .now() + 10) == .success
      lock.lock()
      defer { lock.unlock() }
      query = nil
      self.done = nil
      return answered ? offset : nil
    }

    func cancel() {
      lock.lock()
      let done = self.done
      query = nil
      self.done = nil
      lock.unlock()
      done?.signal()
    }

    private func finish(_ signature: SHSignature, _ offset: Double?) {
      lock.lock()
      defer { lock.unlock() }
      guard signature === query, let done else { return }
      self.offset = offset
      query = nil
      done.signal()
    }

    func session(_ session: SHSession, didFind match: SHMatch) {
      let item = match.mediaItems.first
      let start = (item?[Matcher.start] as? NSNumber)?.doubleValue ?? 0
      finish(match.querySignature, item.map { start + $0.matchOffset })
    }

    func session(_ session: SHSession, didNotFindMatchFor signature: SHSignature, error: Error?) {
      finish(signature, nil)
    }
  }
}
