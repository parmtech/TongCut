import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:tongcut_export/tongcut_export.dart';

/// Platform media execution layer (I1 integration, J2 Android,
/// N2 desktop bundling).
///
/// The pure-Dart packages own the models (probe parsing, validation,
/// render graph, export presets/queue); this gateway is the only place
/// that actually runs FFmpeg/ffprobe processes. On desktop
/// (Linux/Windows/macOS) it resolves the bundled pinned LGPL FFmpeg
/// shipped inside the app bundle first (see [resolveDesktopFfmpeg]
/// and docs/DESKTOP_FFMPEG.md); a system `ffmpeg`/`ffprobe` on PATH
/// is only a development fallback when no bundle is present. On
/// Android it runs the
/// bundled LGPL FFmpeg executables shipped in jniLibs as
/// `libffmpeg.so`/`libffprobe.so` (see android_media.dart and
/// docs/ANDROID_FFMPEG.md) — never a system ffmpeg, which Android
/// does not provide. On iOS it runs the bundled LGPL FFmpeg
/// in-process from embedded frameworks (see ios_media.dart and
/// docs/IOS_FFMPEG.md), since iOS cannot spawn a bundled
/// executable.
/// How a RUNNING export pauses on a platform (slice B: every
/// platform now has a real, honestly-labelled mechanism).
enum ExportPauseMode {
  /// Encoder child process really suspended and continued
  /// (SIGSTOP/SIGCONT: Linux/macOS/Android). Resume continues
  /// the same encode at the same progress.
  suspendProcess,

  /// Encoder child process threads really suspended and
  /// resumed (Windows runner: Toolhelp thread enumeration +
  /// SuspendThread/ResumeThread on the FFmpeg pid). Resume
  /// continues the same encode.
  suspendThreads,

  /// Encoder cannot be suspended in place (iOS runs FFmpeg
  /// in-process; suspending the app's own threads would freeze
  /// the UI / risk watchdog kill, and the scheduler threads
  /// would keep encoding behind a blocked report loop). Pause
  /// therefore stops the encoder cleanly, deletes the partial,
  /// and holds the job; resume re-encodes from the start.
  /// The UI labels this restart explicitly — progress is
  /// never claimed to continue.
  checkpointRestart,

  /// No running-pause mechanism (test fakes / unknown).
  unsupported,
}

abstract class MediaGateway {
  /// True when this platform's FFmpeg has the `drawtext` filter
  /// (libfreetype). The iOS bundled build has no external deps
  /// and therefore no drawtext/subtitles/ass at all; the export
  /// planner must pre-render text as overlay PNGs there instead
  /// (slice E, TextBurnInMode.prerenderedOverlay). Planning a
  /// drawtext graph for a gateway that returns false fails the
  /// export outright on device.
  bool get supportsDrawtext => true;

  /// Pause mechanism for a running export on this gateway.
  ExportPauseMode get exportPauseMode => exportPauseSupported
      ? ExportPauseMode.suspendProcess
      : ExportPauseMode.unsupported;

  /// True when a running export can be paused by *some* real
  /// mechanism ([exportPauseMode] says which, and whether
  /// resume continues or restarts the encode). Queued jobs can
  /// be held on every platform regardless.
  bool get exportPauseSupported => false;

  /// Exact FFmpeg video encoder name this platform must use instead of
  /// the preset's LGPL software fallback (e.g. `h264_mediacodec` on
  /// Android, whose bundled build has no libopenh264), or null to use
  /// the preset's encoder. The capability probe must agree with this.
  String? get exportVideoEncoder => null;

  /// Raw `ffprobe -show_format -show_streams -of json` output for
  /// [path], ready for `FfprobeParser` (tongcut_media).
  Future<String> probeJson(String path);

  /// One preview frame (PNG bytes) from [path] at source time [at],
  /// scaled to [maxWidth] wide. Null when no frame could be read.
  Future<Uint8List?> extractFrame(
    String path, {
    required Duration at,
    int maxWidth = 480,
  });

  /// One preview frame (PNG bytes) rendered by FFmpeg from a full
  /// argument list (inputs + `-filter_complex` + map + image2 pipe
  /// tail) built by the caller from the export render graph.
  /// Used when the GPU shader cannot honour the graph (canvas
  /// blur/image background, canvas+transform) so preview still
  /// shows the identical graph export encodes, labelled as an
  /// FFmpeg graph still. Null when no frame could be read.
  Future<Uint8List?> extractGraphFrame(List<String> args) async => null;

  /// Generates a synthetic sample clip (test pattern + tone) at
  /// [outputPath] so the full import→edit→export flow can be tried
  /// and tested without user media. Returns the path written.
  Future<String> generateSampleClip(
    String outputPath, {
    Duration duration = const Duration(seconds: 6),
    int width = 320,
    int height = 240,
    int fps = 30,
  });

  /// Which encoders the local FFmpeg actually has, for the honest
  /// capability check in tongcut_export. Unknown when probing fails.
  Future<EncoderProbeResult> probeEncoders();

  /// Best available H.264 encoder name for this FFmpeg, LGPL /
  /// hardware first (libopenh264, VideoToolbox, MediaCodec, VAAPI,
  /// MediaFoundation), GPL libx264 only as a distro-system last
  /// resort. Export must use a probed encoder: the pinned LGPL
  /// build has no libx264 and distro FFmpeg may have no
  /// libopenh264 (J1).
  Future<String> pickH264Encoder();

  /// Best available encoder for [codec]. Default: the platform
  /// family mapping (MediaCodec on Android, VideoToolbox on iOS,
  /// LGPL software names otherwise). Process gateways override to
  /// trial-encode candidates (listed != working), and the Android
  /// gateway delegates to its bundled-FFmpeg process gateway so a
  /// listed-but-broken hardware encoder (emulator MediaCodec)
  /// falls back to the bundled LGPL software encoder instead of
  /// failing every sample/export.
  Future<String> pickVideoEncoderForCodec(VideoCodec codec) async {
    if (codec == VideoCodec.h264) {
      return exportVideoEncoder ?? pickH264Encoder();
    }
    return switch ((exportVideoEncoder, codec)) {
      ('h264_mediacodec', VideoCodec.h265) => 'hevc_mediacodec',
      ('h264_mediacodec', VideoCodec.vp9) => 'vp9_mediacodec',
      ('h264_mediacodec', VideoCodec.av1) => 'av1_mediacodec',
      ('h264_videotoolbox', VideoCodec.h265) => 'hevc_videotoolbox',
      _ => codec.softwareEncoder,
    };
  }

  /// Runs FFmpeg with [args] (excluding the binary name), reporting
  /// 0..1 progress against [totalDuration]. The returned handle can
  /// cancel the process; [ExportRun.done] completes with the exit
  /// code, or throws [MediaGatewayException] if FFmpeg cannot start.
  ExportRun runExport(
    List<String> args, {
    required Duration totalDuration,
    void Function(double progress)? onProgress,
  });

  /// Runs FFmpeg with [args] and captures stderr (loudnorm
  /// measurement JSON is printed there). Default: honest refusal —
  /// platform gateways override with their bundled FFmpeg.
  Future<({int exitCode, String stderr})> runFfmpegCapture(
    List<String> args,
  ) async => throw MediaGatewayException(
    'FFmpeg capture is not available on this platform gateway.',
  );
}

/// A running export process.
class ExportRun {
  ExportRun(
    this.done,
    this._cancel, {
    bool Function()? pause,
    bool Function()? resume,
    Future<bool> Function()? pauseAsync,
    Future<bool> Function()? resumeAsync,
    bool? pauseSupported,
  }) : _pause = pause,
       _resume = resume,
       _pauseAsync = pauseAsync,
       _resumeAsync = resumeAsync,
       pauseSupported =
           pauseSupported ??
           ((pause != null && resume != null) ||
               (pauseAsync != null && resumeAsync != null));

  /// Exit code of the FFmpeg process (0 = success).
  final Future<int> done;
  final void Function() _cancel;
  final bool Function()? _pause;
  final bool Function()? _resume;
  final Future<bool> Function()? _pauseAsync;
  final Future<bool> Function()? _resumeAsync;

  /// True when this run's encoder can really be suspended and
  /// continued in place (SIGSTOP/SIGCONT on POSIX/Android, or
  /// thread suspension on Windows). False for the iOS
  /// checkpoint-restart mechanism, where pause is handled at
  /// job level by the controller instead of on this handle.
  final bool pauseSupported;

  /// Kills the process. [done] then completes with a non-zero code.
  void cancel() => _cancel();

  /// Suspends the encoder synchronously (POSIX signal path).
  /// Returns false when unsupported/refused; on Windows use
  /// [pauseAsync] (the runner channel is asynchronous).
  bool pause() => _pause?.call() ?? false;

  /// Resumes a suspended encoder synchronously.
  bool resume() => _resume?.call() ?? false;

  /// Suspends the encoder on any platform: async callback when
  /// provided (Windows thread suspension via the runner),
  /// otherwise the synchronous signal path.
  Future<bool> pauseAsync() async =>
      _pauseAsync != null ? _pauseAsync() : pause();

  /// Resumes on any platform; see [pauseAsync].
  Future<bool> resumeAsync() async =>
      _resumeAsync != null ? _resumeAsync() : resume();
}

/// FFmpeg/ffprobe could not be run, or ran and failed.
class MediaGatewayException implements Exception {
  MediaGatewayException(this.message, [this.detail]);

  final String message;
  final String? detail;

  @override
  String toString() => detail == null ? message : '$message ($detail)';
}

/// Resolved FFmpeg/ffprobe pair: where the binaries come from and
/// the extra child-process environment they need (bundled library
/// path on Linux/macOS).
class DesktopFfmpegResolution {
  const DesktopFfmpegResolution({
    required this.ffmpeg,
    required this.ffprobe,
    required this.sourceLabel,
    this.environment,
    this.bundledDir,
  });

  final String ffmpeg;
  final String ffprobe;

  /// Human-readable origin, for probe reports.
  final String sourceLabel;

  /// Extra environment for child processes, or null to inherit.
  final Map<String, String>? environment;

  /// The in-bundle `ffmpeg/` directory when the bundled build was
  /// selected, else null.
  final String? bundledDir;

  bool get isBundled => bundledDir != null;
}

String _joinPath(List<String> parts) =>
    parts.where((part) => part.isNotEmpty).join('/');

String _dirname(String path) {
  final trimmed = path.replaceAll('\\', '/');
  final index = trimmed.lastIndexOf('/');
  return index <= 0 ? trimmed : trimmed.substring(0, index);
}

/// Resolves the desktop FFmpeg/ffprobe pair (N2). Order, first hit
/// wins:
///
/// 1. Explicit [ffmpeg]/[ffprobe] arguments (Android's bundled
///    jniLibs delegate passes these; never overridden).
/// 2. The bundled pinned LGPL build inside the app bundle, relative
///    to the running executable: `<exeDir>/ffmpeg/` (Linux bundle,
///    Windows install dir), `<exeDir>/../Resources/ffmpeg/` and
///    `<exeDir>/../Helpers/ffmpeg/` (macOS .app). If either bundled
///    binary exists the pair is taken from the bundle as-is, so a
///    corrupt/partial bundle fails honestly instead of silently
///    falling back to a different FFmpeg.
/// 3. `TONGCUT_FFMPEG`/`TONGCUT_FFPROBE` environment overrides
///    (development/CI, e.g. `flutter run` with no staged bundle).
/// 4. `ffmpeg`/`ffprobe` on PATH (development fallback only; a
///    shipped desktop build stages the bundle, see
///    docs/DESKTOP_FFMPEG.md).
///
/// The parameters exist so unit tests can exercise every branch
/// without touching the real filesystem or platform.
DesktopFfmpegResolution resolveDesktopFfmpeg({
  String? ffmpeg,
  String? ffprobe,
  Map<String, String>? environment,
  Map<String, String>? platformEnvironment,
  String? executablePath,
  bool Function(String path)? fileExists,
  bool? isWindows,
  bool? isMacOS,
}) {
  final env = platformEnvironment ?? Platform.environment;
  final windows = isWindows ?? Platform.isWindows;
  final macos = isMacOS ?? Platform.isMacOS;
  final exists = fileExists ?? ((path) => File(path).existsSync());
  final exeName = windows ? 'ffmpeg.exe' : 'ffmpeg';
  final probeName = windows ? 'ffprobe.exe' : 'ffprobe';

  if (ffmpeg != null || ffprobe != null) {
    return DesktopFfmpegResolution(
      ffmpeg: ffmpeg ?? env['TONGCUT_FFMPEG'] ?? exeName,
      ffprobe: ffprobe ?? env['TONGCUT_FFPROBE'] ?? probeName,
      sourceLabel: 'explicit FFmpeg',
      environment: environment,
    );
  }

  final exeDir = _dirname(executablePath ?? Platform.resolvedExecutable);
  final candidates = <String>[
    _joinPath([exeDir, 'ffmpeg']),
    if (macos) _joinPath([exeDir, '..', 'Resources', 'ffmpeg']),
    if (macos) _joinPath([exeDir, '..', 'Helpers', 'ffmpeg']),
  ];
  for (final dir in candidates) {
    final bundledFfmpeg = _joinPath([dir, exeName]);
    final bundledFfprobe = _joinPath([dir, probeName]);
    if (exists(bundledFfmpeg) || exists(bundledFfprobe)) {
      // Bundled shared libraries live in ffmpeg/lib (Linux/macOS;
      // Windows DLLs sit beside the executables). The staging
      // script also sets rpath/@loader_path, so this environment
      // entry is belt-and-braces, merged under any explicit env.
      final childEnv = <String, String>{};
      if (!windows) {
        final libDir = _joinPath([dir, 'lib']);
        final key = macos ? 'DYLD_LIBRARY_PATH' : 'LD_LIBRARY_PATH';
        final existing = env[key];
        childEnv[key] = (existing == null || existing.isEmpty)
            ? libDir
            : '$libDir:$existing';
      }
      if (environment != null) childEnv.addAll(environment);
      return DesktopFfmpegResolution(
        ffmpeg: bundledFfmpeg,
        ffprobe: bundledFfprobe,
        sourceLabel: 'bundled LGPL FFmpeg (desktop app bundle)',
        environment: childEnv.isEmpty ? null : childEnv,
        bundledDir: dir,
      );
    }
  }

  if (env.containsKey('TONGCUT_FFMPEG') || env.containsKey('TONGCUT_FFPROBE')) {
    return DesktopFfmpegResolution(
      ffmpeg: env['TONGCUT_FFMPEG'] ?? exeName,
      ffprobe: env['TONGCUT_FFPROBE'] ?? probeName,
      sourceLabel: 'pinned FFmpeg (TONGCUT_FFMPEG)',
      environment: environment,
    );
  }
  return DesktopFfmpegResolution(
    ffmpeg: exeName,
    ffprobe: probeName,
    sourceLabel: 'system FFmpeg',
    environment: environment,
  );
}

/// [MediaGateway] backed by FFmpeg/ffprobe processes.
///
/// Desktop: the bundled pinned LGPL FFmpeg inside the app bundle
/// first (see [resolveDesktopFfmpeg]). Android: the bundled
/// executables in the app's native library directory, passed
/// explicitly with [environment] carrying `LD_LIBRARY_PATH` so the
/// bundled LGPL shared libraries are the ones loaded.
class ProcessMediaGateway extends MediaGateway {
  @override
  bool get exportPauseSupported => true;

  @override
  ExportPauseMode get exportPauseMode => Platform.isWindows
      ? ExportPauseMode.suspendThreads
      : ExportPauseMode.suspendProcess;

  /// Windows runner channel that suspends/resumes every thread
  /// of a pid (windows/runner/process_control_windows.cpp).
  /// Injectable in tests.
  static const MethodChannel processControlChannel = MethodChannel(
    'au.parmtech.tongcut/process_control',
  );

  ProcessMediaGateway({
    String? ffmpeg,
    String? ffprobe,
    Map<String, String>? environment,
    this.exportVideoEncoder,
    String? sourceLabel,
    this.trialTimeout = const Duration(seconds: 45),
    this.processTimeout = const Duration(seconds: 180),
  }) : _resolution = resolveDesktopFfmpeg(
         ffmpeg: ffmpeg,
         ffprobe: ffprobe,
         environment: environment,
       ),
       _sourceLabelOverride = sourceLabel;

  final DesktopFfmpegResolution _resolution;
  final String? _sourceLabelOverride;

  /// Hard cap for one encoder trial encode. A listed-but-broken
  /// hardware encoder (h264_mediacodec on the CI emulator) can
  /// hang instead of failing; without a cap one trial hangs the
  /// whole import/export flow (PR #156 emulator job cancelled at
  /// the 60-minute job timeout, stage e2e, 2027-01-01).
  final Duration trialTimeout;

  /// Hard cap for one short FFmpeg/ffprobe process (probe,
  /// sample generation attempt, frame extract, capture run).
  /// Exports are NOT capped here: runExport is user-cancellable
  /// and legitimately long.
  final Duration processTimeout;

  String get ffmpeg => _resolution.ffmpeg;
  String get ffprobe => _resolution.ffprobe;

  /// Extra environment for child processes (merged over the parent
  /// environment by dart:io when [Process.run]/[Process.start] get it
  /// together with includeParentEnvironment).
  Map<String, String>? get environment => _resolution.environment;

  @override
  final String? exportVideoEncoder;

  /// Human-readable origin of the FFmpeg being run, for probe reports.
  String get sourceLabel => _sourceLabelOverride ?? _resolution.sourceLabel;

  /// True when the in-bundle desktop FFmpeg was selected.
  bool get usesBundledFfmpeg => _resolution.isBundled;

  /// Runs [exe] with a hard [timeout]: on expiry the child is
  /// SIGKILLed and the result reports exit -9 with the timeout
  /// in stderr, so every caller's existing failure/fallback path
  /// runs instead of the flow hanging forever on a stuck
  /// encoder process. [binaryStdout] keeps stdout as bytes
  /// (frame extraction); otherwise stdout/stderr are strings,
  /// exactly like Process.run's defaults.
  Future<ProcessResult> _runTimed(
    String exe,
    List<String> args, {
    required Duration timeout,
    bool binaryStdout = false,
  }) async {
    final process = await Process.start(exe, args, environment: environment);
    final outBytes = <int>[];
    final errBytes = <int>[];
    // Done-completers registered at listen time: calling
    // subscription.asFuture() after exit can miss the done
    // event and burn the full grace wait on every call
    // (exact CI evidence: proxy_media real-FFmpeg test timed
    // out at 30s on 4b6a6753).
    final outDone = Completer<void>();
    final errDone = Completer<void>();
    final outSub = process.stdout.listen(
      outBytes.addAll,
      onDone: () {
        if (!outDone.isCompleted) outDone.complete();
      },
      onError: (Object _) {
        if (!outDone.isCompleted) outDone.complete();
      },
    );
    final errSub = process.stderr.listen(
      errBytes.addAll,
      onDone: () {
        if (!errDone.isCompleted) errDone.complete();
      },
      onError: (Object _) {
        if (!errDone.isCompleted) errDone.complete();
      },
    );
    var timedOut = false;
    // Root-zone timer: a real process cap must run on real
    // time, and a fake-async widget test that merely opens a
    // dialog (probeEncoders in flight) must not fail its
    // timersPending invariant for our 180s cap (exact CI
    // evidence analyze-test widget_test, PR #156).
    final timer = Zone.root.run(
      () => Timer(timeout, () {
        timedOut = true;
        process.kill(ProcessSignal.sigkill);
      }),
    );
    final code = await process.exitCode;
    timer.cancel();
    // Pipe EOF can lag process exit indefinitely when a killed
    // child's own children inherit stdout/stderr (exact CI
    // evidence: fake-encoder sleep held the pipes for its full
    // 30s after the shell was SIGKILLed). Grace-wait, then move
    // on with what was captured.
    try {
      await Future.wait([outSub.asFuture<void>(), errSub.asFuture<void>()])
          .timeout(const Duration(seconds: 2));
    } on TimeoutException {
      await outSub.cancel();
      await errSub.cancel();
    }
    final stderrText = utf8.decode(errBytes, allowMalformed: true);
    return ProcessResult(
      process.pid,
      timedOut ? -9 : code,
      binaryStdout ? outBytes : utf8.decode(outBytes, allowMalformed: true),
      timedOut
          ? '$stderrText\nTongCut: $exe timed out after '
                '${timeout.inSeconds}s and was killed.'
          : stderrText,
    );
  }

  Future<ProcessResult> _run(
    String exe,
    List<String> args, {
    Duration? timeout,
  }) async {
    try {
      return await _runTimed(exe, args, timeout: timeout ?? processTimeout);
    } on ProcessException catch (e) {
      throw MediaGatewayException(
        'Could not run $exe ($sourceLabel). TongCut needs its FFmpeg '
        'available on this device.',
        e.message,
      );
    }
  }

  @override
  Future<String> probeJson(String path) async {
    final result = await _run(ffprobe, [
      '-v',
      'error',
      '-show_format',
      '-show_streams',
      '-of',
      'json',
      path,
    ]);
    if (result.exitCode != 0) {
      throw MediaGatewayException(
        'ffprobe could not read "$path".',
        (result.stderr as String).trim(),
      );
    }
    return result.stdout as String;
  }

  @override
  Future<Uint8List?> extractFrame(
    String path, {
    required Duration at,
    int maxWidth = 480,
  }) async {
    final seconds = at.inMicroseconds / 1e6;
    try {
      final result = await _runTimed(
        ffmpeg,
        [
          '-v',
          'error',
          '-ss',
          seconds.toStringAsFixed(3),
          '-i',
          path,
          '-frames:v',
          '1',
          '-vf',
          'scale=$maxWidth:-2',
          // image2, not image2pipe: the pinned LGPL build's muxer
          // allowlist has image2 only, and image2 to a pipe works
          // on system FFmpeg too.
          '-f',
          'image2',
          '-vcodec',
          'png',
          '-',
        ],
        timeout: processTimeout,
        binaryStdout: true,
      );
      if (result.exitCode != 0) return null;
      final bytes = result.stdout as List<int>;
      return bytes.isEmpty ? null : Uint8List.fromList(bytes);
    } on ProcessException {
      return null;
    }
  }

  @override
  Future<Uint8List?> extractGraphFrame(List<String> args) async {
    try {
      final result = await _runTimed(
        ffmpeg,
        args,
        timeout: processTimeout,
        binaryStdout: true,
      );
      if (result.exitCode != 0) return null;
      final bytes = result.stdout as List<int>;
      return bytes.isEmpty ? null : Uint8List.fromList(bytes);
    } on ProcessException {
      return null;
    }
  }

  @override
  Future<String> generateSampleClip(
    String outputPath, {
    Duration duration = const Duration(seconds: 6),
    int width = 320,
    int height = 240,
    int fps = 30,
  }) async {
    final seconds = duration.inMicroseconds / 1e6;
    // LGPL-clean encoder first (J1): the pinned build has
    // libopenh264 / hardware encoders, never GPL libx264. libx264
    // is only a last-resort pick on a distro system FFmpeg.
    // Try the platform export encoder first, then the
    // trial-proven pick: a listed-but-broken hardware encoder
    // (h264_mediacodec on the CI emulator, where sample
    // generation failed while the job stayed green) must fall
    // back to the bundled LGPL software encoder, not fail the
    // whole import flow. Every attempt's stderr is kept so a
    // total failure reports the exact FFmpeg error.
    final picked = await pickH264Encoder();
    // Trial-proven pick FIRST: trying the platform encoder
    // before the pick re-runs a full sample encode on an
    // encoder the trial already proved broken/hanging on this
    // device (emulator MediaCodec). The platform encoder is
    // still tried if the pick itself fails here.
    final candidates = <String>{
      picked,
      if (exportVideoEncoder != null) exportVideoEncoder!,
      'libopenh264',
    };
    final failures = <String>[];
    for (final encoder in candidates) {
      final result = await _run(ffmpeg, [
        '-y',
        '-v',
        'error',
        '-f',
        'lavfi',
        '-i',
        'testsrc2=size=${width}x$height:rate=$fps:duration=$seconds',
        '-f',
        'lavfi',
        '-i',
        'sine=frequency=440:sample_rate=48000:duration=$seconds',
        '-c:v',
        encoder,
        '-pix_fmt',
        'yuv420p',
        '-c:a',
        'aac',
        '-shortest',
        outputPath,
      ]);
      if (result.exitCode == 0 && await _hasVideoStream(outputPath)) {
        return outputPath;
      }
      failures.add(
        '$encoder: exit ${result.exitCode}, '
        '${(result.stderr as String).trim()}'
        '${result.exitCode == 0 ? ' (no video stream in output)' : ''}',
      );
    }
    throw MediaGatewayException(
      'Could not generate the sample clip. ${failures.join(' | ')}',
      failures.join(' | '),
    );
  }

  String? _pickedEncoder;

  /// True when [path] probes with at least one video stream.
  /// Exit code alone is not proof: h264_mediacodec on the CI
  /// emulator exits 0 while writing an audio-only MP4 (exact
  /// smoke evidence 2027-01-01: 3,275-byte sample, AAC only).
  Future<bool> _hasVideoStream(String path) async {
    try {
      final decoded = jsonDecode(await probeJson(path));
      if (decoded is! Map) return false;
      final streams = decoded['streams'];
      if (streams is! List) return false;
      return streams.any(
        (stream) => stream is Map && stream['codec_type'] == 'video',
      );
    } on Exception {
      return false;
    }
  }

  /// Trial-encode 1s of 320x240 with [name] to a temp MP4 and
  /// require a probed video stream in the output (listed !=
  /// working, and exit 0 != working either: see _hasVideoStream).
  /// Trial results shared across gateway instances for the same
  /// FFmpeg binary: the editor creates a fresh gateway per
  /// controller, and re-trialing a hanging hardware encoder on
  /// every import/export multiplied the PR #156 emulator hang.
  static final Map<String, bool> _trialCache = {};

  Future<bool> _trialEncoder(String name) async {
    final cacheKey = '$ffmpeg|$name';
    final cached = _trialCache[cacheKey];
    if (cached != null) return cached;
    final dir = Directory.systemTemp.createTempSync('tongcut-trial-');
    try {
      final trialPath = '${dir.path}/trial.mp4';
      final trial = await _runTimed(
        ffmpeg,
        [
          '-y',
          '-v',
          'error',
          '-f',
          'lavfi',
          '-i',
          'color=c=black:s=320x240:r=15:d=1',
          '-c:v',
          name,
          '-pix_fmt',
          'yuv420p',
          trialPath,
        ],
        timeout: trialTimeout,
        binaryStdout: true,
      );
      final ok = trial.exitCode == 0 && await _hasVideoStream(trialPath);
      _trialCache[cacheKey] = ok;
      return ok;
    } on ProcessException {
      _trialCache[cacheKey] = false;
      return false;
    } finally {
      try {
        dir.deleteSync(recursive: true);
      } on FileSystemException {
        // Temp cleanup only; never fail the pick for it.
      }
    }
  }

  @override
  Future<String> pickH264Encoder() async {
    if (_pickedEncoder != null) return _pickedEncoder!;
    try {
      final result = await _run(ffmpeg, ['-hide_banner', '-encoders']);
      final out = result.stdout as String;
      for (final name in [
        'libopenh264',
        'h264_videotoolbox',
        'h264_mediacodec',
        'h264_vaapi',
        'h264_mf',
        'libx264',
      ]) {
        if (!RegExp(
          '^\\s*[A-Z.]{6}\\s+$name\\s',
          multiLine: true,
        ).hasMatch(out)) {
          continue;
        }
        // Listed != working (encoder-matrix rule): trial-encode
        // and probe the output. Hardware encoders listed on a
        // host with no GPU (e.g. h264_vaapi in CI) fail here and
        // fall through instead of failing the export.
        if (await _trialEncoder(name)) {
          return _pickedEncoder = name;
        }
      }
    } on MediaGatewayException {
      // Fall through to the LGPL name; generation will fail honestly.
    } on ProcessException {
      // Same honest fallthrough.
    }
    return _pickedEncoder = 'libopenh264';
  }

  final _pickedByCodec = <VideoCodec, String>{};

  /// Best available encoder for [codec] in this FFmpeg, LGPL /
  /// hardware first, trial-encoded like [pickH264Encoder] (listed
  /// != working: VAAPI/MF/NVENC names on a GPU-less host fail the
  /// trial and fall through). GPL libx265 is a distro-system last
  /// resort only; the bundled LGPL build never contains it.
  /// Returns the codec's software fallback name when nothing
  /// trials clean, so the export fails honestly at encode time
  /// (the capability check should have refused it first).
  @override
  Future<String> pickVideoEncoderForCodec(VideoCodec codec) async {
    if (codec == VideoCodec.h264) {
      // Trial-encode the platform export encoder first (listed
      // != working: h264_mediacodec is listed on the CI emulator
      // but sample generation with it fails there), then the
      // LGPL software/hardware candidates. First clean trial
      // wins; if nothing trials clean, keep the platform name so
      // the export fails honestly at encode time.
      final cached = _pickedByCodec[codec];
      if (cached != null) return cached;
      final candidates = <String>{
        if (exportVideoEncoder != null) exportVideoEncoder!,
        'libopenh264',
        'h264_videotoolbox',
        'h264_mediacodec',
        'h264_vaapi',
        'h264_mf',
        'libx264',
      };
      try {
        final result = await _run(ffmpeg, ['-hide_banner', '-encoders']);
        final out = result.stdout as String;
        for (final name in candidates) {
          if (!RegExp(
            '^\\s*[A-Z.]{6}\\s+$name\\s',
            multiLine: true,
          ).hasMatch(out)) {
            continue;
          }
          if (await _trialEncoder(name)) {
            return _pickedByCodec[codec] = name;
          }
        }
      } on MediaGatewayException {
        // Fall through to the platform name below.
      } on ProcessException {
        // Same honest fallthrough.
      }
      return _pickedByCodec[codec] = exportVideoEncoder ?? 'libopenh264';
    }
    final cached = _pickedByCodec[codec];
    if (cached != null) return cached;
    final candidates = switch (codec) {
      VideoCodec.h265 => const [
        'libkvazaar',
        'hevc_videotoolbox',
        'hevc_mediacodec',
        'hevc_vaapi',
        'hevc_mf',
        'libx265',
      ],
      VideoCodec.vp9 => const [
        'libvpx-vp9',
        'vp9_mediacodec',
        'vp9_vaapi',
        'vp9_qsv',
      ],
      VideoCodec.av1 => const [
        'libsvtav1',
        'av1_mediacodec',
        'av1_vaapi',
        'av1_qsv',
        'av1_mf',
        'libaom-av1',
      ],
      _ => const <String>[],
    };
    try {
      final result = await _run(ffmpeg, ['-hide_banner', '-encoders']);
      final out = result.stdout as String;
      for (final name in candidates) {
        if (!RegExp(
          '^\\s*[A-Z.]{6}\\s+$name\\s',
          multiLine: true,
        ).hasMatch(out)) {
          continue;
        }
        if (await _trialEncoder(name)) {
          return _pickedByCodec[codec] = name;
        }
      }
    } on MediaGatewayException {
      // Fall through to the LGPL name; export will fail honestly.
    } on ProcessException {
      // Same honest fallthrough.
    }
    return _pickedByCodec[codec] = codec.softwareEncoder;
  }

  @override
  Future<EncoderProbeResult> probeEncoders() async {
    try {
      final result = await _run(ffmpeg, ['-hide_banner', '-encoders']);
      if (result.exitCode != 0) return const EncoderProbeResult.unknown();
      return parseEncoderProbe(
        result.stdout as String,
        source: 'ffmpeg -encoders ($sourceLabel)',
      );
    } on MediaGatewayException {
      return const EncoderProbeResult.unknown();
    }
  }

  @override
  Future<({int exitCode, String stderr})> runFfmpegCapture(
    List<String> args,
  ) async {
    final result = await _run(ffmpeg, args);
    return (exitCode: result.exitCode, stderr: result.stderr as String);
  }

  @override
  ExportRun runExport(
    List<String> args, {
    required Duration totalDuration,
    void Function(double progress)? onProgress,
  }) {
    final completer = Completer<int>();
    Process? process;
    var cancelled = false;
    var paused = false;
    // Pause can be requested before the child has spawned (the
    // queue starts the job, then the user taps pause): remember
    // it and apply SIGSTOP the moment the process exists.
    var pausePending = false;
    () async {
      try {
        process = await Process.start(ffmpeg, [
          '-hide_banner',
          '-nostats',
          '-progress',
          'pipe:1',
          ...args,
        ], environment: environment);
        if (pausePending && !cancelled && !Platform.isWindows) {
          paused = process!.kill(ProcessSignal.sigstop);
        }
        // Windows pause-before-spawn: pausePending stays set;
        // the controller's pauseAsync already returned true and
        // the runner suspend is applied by the next pause call
        // once the pid exists. To not leave the encoder running
        // unpaused in that window, apply it here directly.
        if (pausePending && !cancelled && Platform.isWindows) {
          unawaited(
            processControlChannel
                .invokeMethod<bool>('suspendProcess', {'pid': process!.pid})
                .then((ok) {
                  if (ok == true) paused = true;
                })
                .catchError((Object _) {}),
          );
        }
      } on ProcessException catch (e) {
        completer.completeError(
          MediaGatewayException(
            'Could not run $ffmpeg ($sourceLabel). TongCut needs its '
            'FFmpeg available on this device.',
            e.message,
          ),
        );
        return;
      }
      final stderrTail = StringBuffer();
      process!.stderr.transform(utf8.decoder).listen((chunk) {
        stderrTail.write(chunk);
        if (stderrTail.length > 4000) {
          final text = stderrTail.toString();
          stderrTail.clear();
          stderrTail.write(text.substring(text.length - 4000));
        }
      });
      process!.stdout.transform(utf8.decoder).listen((chunk) {
        if (onProgress == null || totalDuration <= Duration.zero) return;
        for (final match in RegExp(r'out_time_ms=(\d+)').allMatches(chunk)) {
          final micros = int.parse(match.group(1)!);
          final fraction = micros / totalDuration.inMicroseconds;
          onProgress(fraction.clamp(0.0, 1.0));
        }
      });
      final code = await process!.exitCode;
      if (cancelled) {
        completer.complete(code == 0 ? -1 : code);
      } else if (code != 0) {
        completer.completeError(
          MediaGatewayException(
            'FFmpeg export failed (exit $code).',
            stderrTail.toString().trim(),
          ),
        );
      } else {
        onProgress?.call(1.0);
        completer.complete(code);
      }
    }();
    Future<bool> windowsSuspend(bool suspend) async {
      // Real thread suspension in the Windows runner: every
      // thread of the FFmpeg pid is SuspendThread'ed once and
      // ResumeThread'ed once (the runner tracks what it
      // suspended, so counts cannot drift). Pause-before-spawn
      // is remembered and applied the moment the pid exists,
      // exactly like the POSIX path.
      if (cancelled) return false;
      if (process == null) {
        pausePending = suspend;
        return true;
      }
      if (suspend == paused) return true;
      try {
        final ok = await processControlChannel.invokeMethod<bool>(
          suspend ? 'suspendProcess' : 'resumeProcess',
          {'pid': process!.pid},
        );
        if (ok == true) paused = suspend;
        return ok == true;
      } on MissingPluginException {
        return false;
      } on PlatformException {
        return false;
      }
    }

    return ExportRun(
      completer.future,
      () {
        cancelled = true;
        // A stopped process must be continued before/with the
        // kill so it can actually terminate on every POSIX.
        // On Windows a thread-suspended process can still be
        // terminated by TerminateProcess (Dart kill), and the
        // runner forgets the pid on resume/cancel bookkeeping.
        if (paused && !Platform.isWindows) {
          process?.kill(ProcessSignal.sigcont);
        }
        if (paused && Platform.isWindows) {
          unawaited(windowsSuspend(false));
        }
        process?.kill(ProcessSignal.sigkill);
      },
      pauseSupported: true,
      pause: () {
        if (Platform.isWindows || cancelled) return false;
        if (process == null) {
          pausePending = true;
          return true;
        }
        if (paused) return true;
        paused = process!.kill(ProcessSignal.sigstop);
        return paused;
      },
      resume: () {
        if (Platform.isWindows || cancelled) return false;
        pausePending = false;
        if (process == null || !paused) return true;
        final ok = process!.kill(ProcessSignal.sigcont);
        if (ok) paused = false;
        return ok;
      },
      pauseAsync: Platform.isWindows ? () => windowsSuspend(true) : null,
      resumeAsync: Platform.isWindows
          ? () {
              pausePending = false;
              return windowsSuspend(false);
            }
          : null,
    );
  }
}

/// Parses `ffmpeg -encoders` output into an [EncoderProbeResult].
/// Shared by the process gateway (desktop/Android) and the iOS
/// in-process gateway so the capability check reads every bundled
/// build the same way.
EncoderProbeResult parseEncoderProbe(String out, {required String source}) {
  bool has(String name) =>
      RegExp('^\\s*[A-Z.]{6}\\s+$name\\s', multiLine: true).hasMatch(out);
  // Recognise the LGPL-clean software encoders and the platform
  // hardware encoders the bundled builds actually ship
  // (MediaCodec on Android, VideoToolbox on Apple). GPL names
  // (libx264/libx265) are recognised only so a desktop system
  // FFmpeg probe stays truthful; TongCut's own bundled builds
  // never contain them and export never selects them.
  final hardware =
      has('h264_mediacodec') ||
      has('hevc_mediacodec') ||
      has('h264_videotoolbox') ||
      has('hevc_videotoolbox');
  final encoders = <EncoderKind>{
    if (has('libopenh264') ||
        has('h264_videotoolbox') ||
        has('h264_mediacodec') ||
        has('h264_vaapi') ||
        has('h264_mf') ||
        has('libx264'))
      EncoderKind.h264,
    if (has('libkvazaar') ||
        has('hevc_videotoolbox') ||
        has('hevc_mediacodec') ||
        has('hevc_vaapi') ||
        has('libx265'))
      EncoderKind.h265,
    if (has('libvpx-vp9') || has('vp9_mediacodec')) EncoderKind.vp9,
    if (has('libsvtav1') || has('av1_mediacodec')) EncoderKind.av1,
    if (has('aac')) EncoderKind.aac,
    if (has('libopus')) EncoderKind.opus,
    if (has('libmp3lame')) EncoderKind.mp3,
    if (has('pcm_s16le')) EncoderKind.pcmWav,
    if (has('gif')) EncoderKind.gif,
    if (has('png')) EncoderKind.png,
    if (has('mjpeg')) EncoderKind.mjpeg,
  };
  if (encoders.isEmpty) return const EncoderProbeResult.unknown();
  return EncoderProbeResult(
    encoders: encoders,
    hardwareAccelerated: hardware,
    source: source,
  );
}

/// Per-codec export encoder pick for every gateway (N5a).
/// Process gateways (and Android, via its bundled-FFmpeg
/// delegate) trial-encode candidates; other gateways use the
/// platform family mapping on [MediaGateway] (MediaCodec on
/// Android, VideoToolbox on iOS — HEVC there is compiled in,
/// see docs/IOS_FFMPEG.md; VP9/AV1 fall back to the LGPL
/// software names, which the capability probe refuses where
/// the bundled build lacks them).
extension MediaGatewayExportEncoder on MediaGateway {
  Future<String> pickVideoEncoder(VideoCodec codec) async {
    if (codec == VideoCodec.none) return '';
    return pickVideoEncoderForCodec(codec);
  }
}
