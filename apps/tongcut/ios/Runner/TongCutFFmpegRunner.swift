import Foundation

/// In-process runner for the bundled LGPL FFmpeg (K1).
///
/// iOS cannot spawn a bundled executable, so the FFmpeg/ffprobe
/// command-line front-ends are linked into the embedded
/// `TongCutFFmpeg.framework` (see native/ffmpeg/scripts/stage-ios.sh
/// and docs/IOS_FFMPEG.md) with their `main` symbols renamed to
/// `tongcut_ffmpeg_main` / `tongcut_ffprobe_main`. This runner
/// dlopens that framework — deliberately no link-time dependency,
/// so a UI-only build made without staging the XCFrameworks still
/// builds and fails media calls honestly instead of not linking.
///
/// The front-ends keep global state and are not re-entrant: every
/// run is serialised on one queue. Stdout/stderr are captured by
/// redirecting fds 1/2 to pipes for the duration of the run;
/// `-progress pipe:1` lines are parsed and forwarded. Cancel sends
/// SIGINT, which FFmpeg's own signal handler turns into a clean
/// stop (exit 255); the staged build resets its signal counter at
/// the start of each run so a cancel cannot poison the next export.
///
/// Slice E hang hardening: cancel raises SIGINT at most ONCE per
/// run — a second SIGINT makes FFmpeg's handler call exit(),
/// which in-process would kill the whole app (the Dart watchdog
/// and the user cancel can race). Captured stdout/stderr are
/// bounded (progress is parsed streaming; only a tail is kept),
/// so a chatty complex graph cannot grow memory without limit
/// while it runs.
final class TongCutFFmpegRunner {
  static let shared = TongCutFFmpegRunner()

  struct Result {
    let exitCode: Int32
    let stdout: Data
    let stderr: String
  }

  enum RunnerError: Error, CustomStringConvertible {
    case frameworkMissing(String)
    case symbolMissing(String)

    var description: String {
      switch self {
      case .frameworkMissing(let path):
        return "Bundled FFmpeg framework is not embedded in this "
          + "build (looked for \(path)). Stage it with "
          + "native/ffmpeg/scripts/stage-ios.sh; see docs/IOS_FFMPEG.md."
      case .symbolMissing(let symbol):
        return "Bundled FFmpeg framework does not export \(symbol); "
          + "the staged frameworks are stale or corrupt."
      }
    }
  }

  private typealias MainFunction = @convention(c) (
    Int32, UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
  ) -> Int32

  private let queue = DispatchQueue(label: "au.parmtech.tongcut.ffmpeg")
  private let stateLock = NSLock()
  private var handle: UnsafeMutableRawPointer?
  private var runningId: String?
  private var cancelSentForId: String?

  /// True when TongCutFFmpeg.framework is embedded in the bundle.
  var isBundled: Bool {
    FileManager.default.fileExists(atPath: frameworkBinaryPath)
  }

  private var frameworkBinaryPath: String {
    let frameworks = Bundle.main.privateFrameworksPath
      ?? Bundle.main.bundlePath + "/Frameworks"
    return frameworks + "/TongCutFFmpeg.framework/TongCutFFmpeg"
  }

  private func loadMain(ffprobe: Bool) throws -> MainFunction {
    if handle == nil {
      let path = frameworkBinaryPath
      guard FileManager.default.fileExists(atPath: path) else {
        throw RunnerError.frameworkMissing(path)
      }
      // RTLD_NOW so a missing LGPL library dependency fails here,
      // with dlerror text, not mid-export.
      handle = dlopen(path, RTLD_NOW | RTLD_LOCAL)
      if handle == nil {
        let detail = dlerror().map { String(cString: $0) } ?? "unknown"
        throw RunnerError.frameworkMissing("\(path) (\(detail))")
      }
    }
    let symbol = ffprobe ? "tongcut_ffprobe_main" : "tongcut_ffmpeg_main"
    guard let pointer = dlsym(handle, symbol) else {
      throw RunnerError.symbolMissing(symbol)
    }
    return unsafeBitCast(pointer, to: MainFunction.self)
  }

  /// Runs FFmpeg (or ffprobe) with [args] excluding the program
  /// name. Completion is called on a background queue.
  func run(
    id: String,
    args: [String],
    ffprobe: Bool,
    onProgressUs: ((Int64) -> Void)?,
    completion: @escaping (Swift.Result<Result, Error>) -> Void
  ) {
    queue.async { [self] in
      do {
        let main = try loadMain(ffprobe: ffprobe)
        stateLock.lock()
        runningId = id
        cancelSentForId = nil
        stateLock.unlock()
        defer {
          stateLock.lock()
          if runningId == id { runningId = nil }
          if cancelSentForId == id { cancelSentForId = nil }
          stateLock.unlock()
        }
        let result = execute(
          main: main,
          program: ffprobe ? "ffprobe" : "ffmpeg",
          args: args,
          onProgressUs: onProgressUs
        )
        completion(.success(result))
      } catch {
        completion(.failure(error))
      }
    }
  }

  /// Interrupts the run with [id] if it is currently executing.
  /// A queued (not yet started) run is cancelled Dart-side before
  /// it reaches here; cancelling an unknown/finished id is a no-op
  /// so a stray SIGINT can never poison a later run.
  func cancel(id: String) {
    stateLock.lock()
    // Exactly one SIGINT per run (see class doc): repeat cancels
    // for the same id are no-ops, never an app-killing second
    // signal.
    let shouldSignal = runningId == id && cancelSentForId != id
    if shouldSignal { cancelSentForId = id }
    stateLock.unlock()
    if shouldSignal {
      raise(SIGINT)
    }
  }

  private func execute(
    main: MainFunction,
    program: String,
    args: [String],
    onProgressUs: ((Int64) -> Void)?
  ) -> Result {
    // Capture stdout/stderr through pipes. Reader threads drain
    // both pipes concurrently so a chatty encode cannot deadlock
    // on a full pipe buffer.
    var outPipe: [Int32] = [0, 0]
    var errPipe: [Int32] = [0, 0]
    pipe(&outPipe)
    pipe(&errPipe)
    let savedOut = dup(STDOUT_FILENO)
    let savedErr = dup(STDERR_FILENO)
    fflush(stdout)
    fflush(stderr)
    dup2(outPipe[1], STDOUT_FILENO)
    dup2(errPipe[1], STDERR_FILENO)
    close(outPipe[1])
    close(errPipe[1])

    let stdoutBox = DataBox()
    let stderrBox = DataBox()
    let group = DispatchGroup()
    readPipe(
      fd: outPipe[0], into: stdoutBox, group: group,
      onProgressUs: onProgressUs
    )
    readPipe(fd: errPipe[0], into: stderrBox, group: group, onProgressUs: nil)

    var argv: [UnsafeMutablePointer<CChar>?] =
      ([program] + args).map { strdup($0) }
    argv.append(nil)
    let exitCode = main(Int32(argv.count - 1), &argv)
    for pointer in argv { free(pointer) }

    fflush(stdout)
    fflush(stderr)
    // Restore the real fds; closing our pipe write ends (the dup2
    // targets) gives the readers EOF.
    dup2(savedOut, STDOUT_FILENO)
    dup2(savedErr, STDERR_FILENO)
    close(savedOut)
    close(savedErr)
    group.wait()

    let stderrText = String(
      data: stderrBox.data.suffix(64 * 1024), encoding: .utf8
    ) ?? ""
    return Result(
      exitCode: exitCode, stdout: stdoutBox.data, stderr: stderrText
    )
  }

  private final class DataBox {
    // Bounded capture (slice E): keep at most the last 4 MiB.
    // Frame-extract PNGs and ffprobe JSON are far below this;
    // -progress output is parsed streaming and only its tail is
    // retained, so a long/complex encode cannot accumulate an
    // unbounded stdout buffer in memory.
    private static let maxBytes = 4 * 1024 * 1024
    var data = Data()
    let lock = NSLock()
    func append(_ chunk: Data) {
      lock.lock()
      data.append(chunk)
      if data.count > Self.maxBytes {
        data = data.suffix(Self.maxBytes)
      }
      lock.unlock()
    }
  }

  private func readPipe(
    fd: Int32,
    into box: DataBox,
    group: DispatchGroup,
    onProgressUs: ((Int64) -> Void)?
  ) {
    group.enter()
    DispatchQueue.global(qos: .userInitiated).async {
      defer {
        close(fd)
        group.leave()
      }
      var buffer = [UInt8](repeating: 0, count: 8192)
      var pendingLine = ""
      while true {
        let count = read(fd, &buffer, buffer.count)
        if count <= 0 { break }
        let chunk = Data(buffer[0..<count])
        box.append(chunk)
        if let onProgressUs,
          let text = String(data: chunk, encoding: .utf8)
        {
          // -progress emits key=value lines; out_time_ms is
          // microseconds despite the name.
          pendingLine += text
          while let newline = pendingLine.firstIndex(of: "\n") {
            let line = String(pendingLine[..<newline])
            pendingLine = String(pendingLine[pendingLine.index(after: newline)...])
            if line.hasPrefix("out_time_ms="),
              let value = Int64(line.dropFirst("out_time_ms=".count))
            {
              onProgressUs(value)
            }
          }
        }
      }
    }
  }
}
