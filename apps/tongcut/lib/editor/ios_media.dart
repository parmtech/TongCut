import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_export/tongcut_export.dart';

import 'media_gateway.dart';
import 'native_media_bridge.dart';

/// iOS native bridge (K1): bundled LGPL FFmpeg execution, Photos
/// picker import, Files picker import, and Photos export save.
///
/// iOS cannot spawn a bundled executable (no process execution from
/// the app bundle, and App Store rules forbid it), so FFmpeg runs
/// **in-process**: the pinned LGPL libraries are staged as dynamic
/// frameworks/XCFrameworks (native/ffmpeg/scripts/stage-ios.sh) and
/// the FFmpeg/ffprobe command-line front-ends are linked into
/// `TongCutFFmpeg.framework` with their `main` symbols renamed. The
/// Swift side (`IosMediaBridge.swift` + `TongCutFFmpegRunner.swift`)
/// dlopens that framework and calls it on a serial queue, capturing
/// stdout/stderr through pipes. There is deliberately no fallback
/// to a system `ffmpeg` — iOS has none.
///
/// Channel contract (`au.parmtech.tongcut/native_media`, same name
/// as Android; the native side is per-platform):
///  * `nativePaths` -> {documentsDir, cacheDir, importsDir,
///    exportsDir, appSupportDir, draftsDir, bundledFfmpeg: bool}
///    (M2: appSupportDir is `Library/Application Support`,
///    draftsDir is `appSupportDir/drafts`, created by the native
///    side; both are required — missing keys fail closed, drafts
///    never fall back to Documents/cache/temp)
///  * `runFfmpeg` / `runFfprobe` {id, args} ->
///    {exitCode, stdout: Uint8List, stderr: String}. Progress is
///    reported back as channel calls `ffmpegProgress`
///    {id, outTimeMs} parsed from `-progress pipe:1` output.
///  * `cancelFfmpeg` {id} — interrupts the running encode.
///  * `pickMedia` {gallery: bool} -> app-private file paths the
///    picked Photos/Files media was copied to (empty = cancelled).
///    PHPicker runs out-of-process, so no Photos read permission is
///    requested for import.
///  * `publishExport` {path, displayName} -> Photos local
///    identifier of the saved video (add-only Photos permission).
///  * `publishPhoto` {path, displayName} (M2) -> Photos local
///    identifier of the saved image (same add-only permission).
class IosNativeBridge extends NativeMediaBridge {
  IosNativeBridge([MethodChannel? channel])
    : _channel = channel ?? const MethodChannel(channelName) {
    _channel.setMethodCallHandler(_onNativeCall);
  }

  static const String channelName = 'au.parmtech.tongcut/native_media';

  final MethodChannel _channel;
  final Map<String, void Function(int outTimeMs)> _progressHandlers = {};

  Future<Object?> _onNativeCall(MethodCall call) async {
    if (call.method == 'ffmpegProgress') {
      final args = call.arguments as Map<Object?, Object?>;
      final id = args['id'] as String?;
      final outTimeMs = (args['outTimeMs'] as num?)?.toInt();
      if (id != null && outTimeMs != null) {
        _progressHandlers[id]?.call(outTimeMs);
      }
    }
    return null;
  }

  Future<IosNativePaths>? _nativePathsFuture;

  /// Native paths, memoized per bridge instance: they are fixed
  /// for the install's lifetime, and startup now asks once in
  /// `main()` (smoke-config documents dir, PR #142 round 3) and
  /// reuses the same instance for drafts/settings resolution --
  /// one channel call total, as before. A failure is not cached:
  /// the next call on this instance retries the channel.
  Future<IosNativePaths> nativePaths() {
    final cached = _nativePathsFuture;
    if (cached != null) return cached;
    final future = _fetchNativePaths();
    _nativePathsFuture = future;
    future.then(
      (_) {},
      onError: (Object _) {
        if (identical(_nativePathsFuture, future)) {
          _nativePathsFuture = null;
        }
      },
    );
    return future;
  }

  Future<IosNativePaths> _fetchNativePaths() async {
    final raw = await _channel.invokeMapMethod<String, Object?>('nativePaths');
    if (raw == null) {
      throw MediaGatewayException(
        'iOS native bridge returned no paths; bundled FFmpeg '
        'cannot be located.',
      );
    }
    return IosNativePaths.fromMap(raw);
  }

  @override
  Future<List<String>> pickMedia({required bool gallery}) async {
    final raw = await _channel.invokeListMethod<String>('pickMedia', {
      'gallery': gallery,
    });
    return raw ?? const [];
  }

  /// Link/copy picker (slice B). Linked mode uses the Files
  /// document picker with `asCopy: false` + a security-scoped
  /// bookmark, so the project references the original file.
  /// Photos (PHPicker) cannot hand out a durable file link —
  /// linked+gallery therefore opens the document picker for
  /// visual media, and the status/UI say so; copy mode keeps
  /// the existing PHPicker/Files copies.
  @override
  Future<List<PickedMedia>> pickMediaDetailed({
    required bool gallery,
    required core.MediaReferenceMode mode,
  }) async {
    final List<Object?>? raw;
    try {
      raw = await _channel.invokeListMethod<Object?>('pickMediaDetailed', {
        'gallery': gallery,
        'mode': mode.name,
      });
    } on MissingPluginException {
      // Older native build without link mode: honest copies
      // via the legacy picker, reported as copied.
      final paths = await pickMedia(gallery: gallery);
      return [
        for (final path in paths)
          PickedMedia(path: path, mode: core.MediaReferenceMode.copied),
      ];
    }
    return [
      for (final entry in raw ?? const [])
        if (entry is Map)
          PickedMedia(
            path: entry['path'] as String? ?? '',
            mode: entry['mode'] == 'linked'
                ? core.MediaReferenceMode.linked
                : core.MediaReferenceMode.copied,
            linkUri: entry['linkUri'] as String?,
            linkBookmark: entry['linkBookmark'] as String?,
            displayName: entry['displayName'] as String?,
          ),
    ].where((item) => item.path.isNotEmpty).toList();
  }

  @override
  Future<String?> resolveLinkedMedia({
    String? linkUri,
    String? linkBookmark,
  }) async {
    if (linkBookmark == null || linkBookmark.isEmpty) return null;
    try {
      return await _channel.invokeMethod<String>('resolveLinkedMedia', {
        'linkBookmark': linkBookmark,
      });
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  @override
  Future<String> publishExport(String path, String displayName) async {
    final id = await _channel.invokeMethod<String>('publishExport', {
      'path': path,
      'displayName': displayName,
    });
    if (id == null || id.isEmpty) {
      throw MediaGatewayException(
        'Export finished but saving to Photos returned no identifier.',
      );
    }
    return id;
  }

  @override
  Future<String> publishPhoto(String path, String displayName) async {
    final id = await _channel.invokeMethod<String>('publishPhoto', {
      'path': path,
      'displayName': displayName,
    });
    if (id == null || id.isEmpty) {
      throw MediaGatewayException(
        'Photo export finished but saving to Photos returned no '
        'identifier.',
      );
    }
    return id;
  }

  @override
  Future<String> importsDir() async => (await nativePaths()).importsDir;

  @override
  Future<String> exportsDir() async => (await nativePaths()).exportsDir;

  @override
  Future<String> appFilesDir() async => (await nativePaths()).documentsDir;

  @override
  Future<String> appSupportDir() async => (await nativePaths()).appSupportDir;

  @override
  Future<String> draftsDir() async => (await nativePaths()).draftsDir;

  /// Runs the bundled in-process FFmpeg ([ffprobe] selects the
  /// ffprobe front-end) with [args] excluding the program name.
  /// [onProgressMs] receives `-progress` out_time values in
  /// milliseconds (the FFmpeg progress unit is microseconds despite
  /// the `out_time_ms` name; the native side forwards the raw
  /// number and the gateway converts).
  Future<IosFfmpegResult> runFfmpeg(
    String id,
    List<String> args, {
    bool ffprobe = false,
    void Function(int outTimeUs)? onProgressUs,
  }) async {
    if (onProgressUs != null) _progressHandlers[id] = onProgressUs;
    try {
      final raw = await _channel.invokeMapMethod<String, Object?>(
        ffprobe ? 'runFfprobe' : 'runFfmpeg',
        {'id': id, 'args': args},
      );
      if (raw == null) {
        throw MediaGatewayException(
          'iOS native bridge returned no result for '
          '${ffprobe ? 'ffprobe' : 'ffmpeg'}.',
        );
      }
      return IosFfmpegResult.fromMap(raw);
    } on PlatformException catch (e) {
      throw MediaGatewayException(
        'Bundled FFmpeg could not run on iOS: ${e.message ?? e.code}',
        e.details?.toString(),
      );
    } finally {
      _progressHandlers.remove(id);
    }
  }

  Future<void> cancelFfmpeg(String id) async {
    try {
      await _channel.invokeMethod<void>('cancelFfmpeg', {'id': id});
    } on PlatformException {
      // Cancelling a finished/unknown run is not an error.
    }
  }
}

/// Paths the iOS side reports for this install.
class IosNativePaths {
  const IosNativePaths({
    required this.documentsDir,
    required this.cacheDir,
    required this.importsDir,
    required this.exportsDir,
    required this.appSupportDir,
    required this.draftsDir,
    required this.bundledFfmpeg,
  });

  factory IosNativePaths.fromMap(Map<String, Object?> map) {
    String need(String key) {
      final value = map[key];
      if (value is! String || value.isEmpty) {
        throw MediaGatewayException(
          'iOS native bridge did not report $key; bundled FFmpeg '
          'cannot be located.',
        );
      }
      return value;
    }

    return IosNativePaths(
      documentsDir: need('documentsDir'),
      cacheDir: need('cacheDir'),
      importsDir: need('importsDir'),
      exportsDir: need('exportsDir'),
      // Required, not derived: Documents is user-visible storage,
      // not app-support, and deriving drafts from it (or from
      // cache/temp) would silently put drafts in the wrong place.
      appSupportDir: need('appSupportDir'),
      draftsDir: need('draftsDir'),
      bundledFfmpeg: map['bundledFfmpeg'] == true,
    );
  }

  final String documentsDir;
  final String cacheDir;
  final String importsDir;
  final String exportsDir;

  /// `Library/Application Support` (M2): persistent, backed up,
  /// not user-visible, never purged like Caches/tmp.
  final String appSupportDir;

  /// `appSupportDir/drafts` (M2), created by the native side.
  final String draftsDir;

  /// True when TongCutFFmpeg.framework is embedded in the app
  /// bundle. A UI-only build made without staging the XCFrameworks
  /// reports false and media calls fail honestly.
  final bool bundledFfmpeg;
}

/// One in-process FFmpeg/ffprobe invocation result.
class IosFfmpegResult {
  const IosFfmpegResult({
    required this.exitCode,
    required this.stdout,
    required this.stderr,
  });

  factory IosFfmpegResult.fromMap(Map<String, Object?> map) {
    final stdout = map['stdout'];
    return IosFfmpegResult(
      exitCode: (map['exitCode'] as num?)?.toInt() ?? -1,
      stdout: stdout is Uint8List
          ? stdout
          : Uint8List.fromList(
              stdout is List ? stdout.cast<int>() : const <int>[],
            ),
      stderr: map['stderr'] as String? ?? '',
    );
  }

  final int exitCode;
  final Uint8List stdout;
  final String stderr;

  String get stdoutText => utf8.decode(stdout, allowMalformed: true);
}

/// [MediaGateway] for iOS: runs the bundled LGPL FFmpeg in-process
/// via [IosNativeBridge], encoding H.264/HEVC with VideoToolbox
/// hardware (`h264_videotoolbox` / `hevc_videotoolbox`). The bundled
/// LGPL build has no libopenh264/libx264, so the VideoToolbox
/// override is what makes iOS export possible; the capability probe
/// recognises it.
///
/// Bounds FFmpeg thread use for the in-process iOS encoder
/// (slice E complex-timeline hang): by default every input
/// decoder, the filtergraph and each filter spawn core-count
/// threads, so a many-input timeline multiplies threads and
/// frame queues until iOS jetsam/watchdog territory. Cap decoder
/// threads per input and filter/filtergraph threads globally.
/// VideoToolbox hardware encode is unaffected. Pure function so
/// the exact transform is unit-tested.
List<String> iosBoundedThreadArgs(List<String> args) {
  final out = <String>['-filter_threads', '2', '-filter_complex_threads', '2'];
  for (final arg in args) {
    if (arg == '-i') out.addAll(['-threads', '2']);
    out.add(arg);
  }
  return out;
}

/// Permits VideoToolbox software-encoder fallback (slice K2
/// simulator complex-graph hang): the iOS Simulator has no
/// guaranteed hardware encoder session, and FFmpeg's
/// videotoolbox encoder by default requires one
/// (`allow_sw` defaults false) — session creation can then
/// queue/block instead of encoding, which presents as an
/// export that never makes progress in the simulator while
/// the same graph completes on desktop and in the small
/// XCTest transcodes. `-allow_sw 1` only *permits* the
/// software encoder; VideoToolbox still selects hardware
/// where it exists (real iPhone/iPad), so device behaviour
/// and quality are unchanged. Inserted immediately after
/// the `-c:v h264_videotoolbox`/`hevc_videotoolbox` selection
/// (encoder private options belong to that output), never
/// duplicated. Pure function so the exact transform is
/// unit-tested.
List<String> iosVideoToolboxArgs(List<String> args) {
  if (args.contains('-allow_sw')) return args;
  final out = <String>[];
  for (var i = 0; i < args.length; i++) {
    out.add(args[i]);
    if (args[i] == '-c:v' &&
        i + 1 < args.length &&
        (args[i + 1] == 'h264_videotoolbox' ||
            args[i + 1] == 'hevc_videotoolbox')) {
      out.add(args[++i]);
      out.addAll(['-allow_sw', '1']);
    }
  }
  return out;
}

/// FFmpeg's command-line front-end keeps global state and is not
/// re-entrant, so every invocation is serialised through one queue
/// here (and again on the Swift side). Concurrent exports queue
/// instead of corrupting each other.
///
/// Slice E hang hardening: every run is watchdog-bounded. An
/// export whose `-progress` out_time does not ADVANCE for
/// [stallTimeout] (or runs past a generous overall cap) is
/// cancelled once via SIGINT; if the native run still does not
/// return within the grace period the gateway is marked wedged
/// and later calls fail fast with a restart message instead of
/// queueing silently behind a dead in-process encoder forever.
/// Non-export runs get plain timeouts with the same cancel-once
/// path.
///
/// Slice K2: progress callbacks alone must not reset the stall
/// clock — FFmpeg emits `-progress` blocks whose out_time can
/// sit at 0 (or regress) while a graph/encoder is wedged, and
/// the PR #163 simulator gate hung at overall=0.0 until the
/// 240s e2e bound fired instead of the 90s stall watchdog.
/// Only an advancing out_time proves the encode is moving.
/// Exports also jump ahead of queued background runs
/// (waveform decode, preview stills) that have not started
/// yet: the serial queue must never make a user export wait
/// behind background work enqueued by an earlier edit.
class IosMediaGateway extends MediaGateway {
  @override
  bool get supportsDrawtext => false;

  /// iOS FFmpeg runs in-process: the encoder cannot be
  /// suspended in place without freezing the app. Running
  /// pause is therefore the honest checkpoint mechanism —
  /// stop the encode, hold the job (persisted), resume
  /// re-encodes from the start, labelled as such in the UI.
  @override
  bool get exportPauseSupported => true;

  @override
  ExportPauseMode get exportPauseMode => ExportPauseMode.checkpointRestart;

  IosMediaGateway({
    IosNativeBridge? bridge,
    this.stallTimeout = const Duration(seconds: 90),
    this.cancelGrace = const Duration(seconds: 15),
    this.overallTimeoutOverride,
  }) : _bridge = bridge ?? IosNativeBridge();

  final IosNativeBridge _bridge;

  /// No-progress window after which an export is declared stalled.
  final Duration stallTimeout;

  /// How long to wait for a cancelled native run to return
  /// before declaring the gateway wedged.
  final Duration cancelGrace;

  /// Test seam: replaces the computed overall export cap.
  final Duration? overallTimeoutOverride;

  final List<_QueuedGatewayTask> _pending = [];
  bool _taskRunning = false;
  int _runCounter = 0;
  bool _wedged = false;

  /// True after a native run ignored cancellation: the
  /// in-process encoder cannot be trusted again this launch.
  bool get isWedged => _wedged;

  @override
  String? get exportVideoEncoder => 'h264_videotoolbox';

  @override
  Future<String> pickH264Encoder() async => 'h264_videotoolbox';

  static MediaGatewayException _wedgedError() => MediaGatewayException(
    'The in-process FFmpeg encoder stopped responding and '
    'did not stop when cancelled. Restart TongCut to export '
    'again; your draft is saved.',
  );

  /// Serialises [task] on the one in-process front-end.
  /// [priority] tasks (exports) run ahead of queued
  /// non-priority tasks that have not started yet (FIFO within
  /// each class); a task already running is never preempted —
  /// the Swift runner serialises native runs on its own queue
  /// too, so this cannot make FFmpeg re-entrant.
  Future<T> _serial<T>(Future<T> Function() task, {bool priority = false}) {
    if (_wedged) return Future.error(_wedgedError());
    final completer = Completer<T>();
    final entry = _QueuedGatewayTask(
      priority: priority,
      run: () async {
        // Wedged while queued: fail fast instead of starting a
        // native run behind a hung one on the Swift queue.
        if (_wedged) {
          completer.completeError(_wedgedError());
          return;
        }
        try {
          completer.complete(await task());
        } on Object catch (e, stack) {
          completer.completeError(e, stack);
        }
      },
    );
    if (priority) {
      final firstBackground = _pending.indexWhere((e) => !e.priority);
      if (firstBackground < 0) {
        _pending.add(entry);
      } else {
        _pending.insert(firstBackground, entry);
      }
    } else {
      _pending.add(entry);
    }
    _pumpQueue();
    return completer.future;
  }

  void _pumpQueue() {
    if (_taskRunning || _pending.isEmpty) return;
    _taskRunning = true;
    final entry = _pending.removeAt(0);
    unawaited(
      entry.run().whenComplete(() {
        _taskRunning = false;
        _pumpQueue();
      }),
    );
  }

  String _nextId() => 'ios-ffmpeg-${++_runCounter}';

  Future<IosFfmpegResult> _run(
    List<String> args, {
    bool ffprobe = false,
    void Function(int outTimeUs)? onProgressUs,
    String? id,
  }) {
    // -nostdin: the in-process FFmpeg front-end must never read
    // the app's stdin for interactive commands. ffprobe has no
    // -nostdin option (it fails with "Option not found") and never
    // reads stdin, so it must not be passed there.
    return _bridge.runFfmpeg(
      id ?? _nextId(),
      ffprobe
          ? args
          : ['-nostdin', ...iosBoundedThreadArgs(iosVideoToolboxArgs(args))],
      ffprobe: ffprobe,
      onProgressUs: onProgressUs,
    );
  }

  /// Runs one native invocation with a hard timeout: on expiry
  /// the run is cancelled exactly once (a second SIGINT would
  /// make FFmpeg's handler exit the whole app in-process) and
  /// the caller gets a named [MediaGatewayException] instead of
  /// hanging. If the native side still has not returned after
  /// [cancelGrace], the gateway wedges (see class doc).
  Future<IosFfmpegResult> _runBounded(
    List<String> args, {
    bool ffprobe = false,
    required Duration timeout,
    required String what,
  }) async {
    final id = _nextId();
    final run = _run(args, ffprobe: ffprobe, id: id);
    try {
      return await run.timeout(timeout);
    } on TimeoutException {
      unawaited(_bridge.cancelFfmpeg(id));
      try {
        await run.timeout(cancelGrace);
      } on TimeoutException {
        _wedged = true;
      } on Object {
        // Cancelled run errored: encoder stopped, not wedged.
      }
      throw MediaGatewayException(
        '$what did not finish within ${timeout.inSeconds}s on the '
        'in-process iOS encoder and was cancelled.'
        '${_wedged ? ' It did not stop; restart TongCut to export again.' : ''}',
      );
    }
  }

  @override
  Future<String> probeJson(String path) {
    return _serial(() async {
      final result = await _runBounded(
        ['-v', 'error', '-show_format', '-show_streams', '-of', 'json', path],
        ffprobe: true,
        timeout: const Duration(seconds: 30),
        what: 'ffprobe of "$path"',
      );
      if (result.exitCode != 0) {
        throw MediaGatewayException(
          'ffprobe could not read "$path".',
          result.stderr.trim(),
        );
      }
      return result.stdoutText;
    });
  }

  @override
  Future<Uint8List?> extractFrame(
    String path, {
    required Duration at,
    int maxWidth = 480,
  }) {
    return _serial(() async {
      final seconds = at.inMicroseconds / 1e6;
      try {
        final result = await _runBounded(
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
            '-f',
            'image2',
            '-vcodec',
            'png',
            '-',
          ],
          timeout: const Duration(seconds: 30),
          what: 'Preview frame extract',
        );
        if (result.exitCode != 0 || result.stdout.isEmpty) return null;
        return result.stdout;
      } on MediaGatewayException {
        return null;
      }
    });
  }

  @override
  Future<Uint8List?> extractGraphFrame(List<String> args) {
    return _serial(() async {
      try {
        final result = await _runBounded(
          args,
          timeout: const Duration(seconds: 60),
          what: 'Preview graph frame',
        );
        if (result.exitCode != 0 || result.stdout.isEmpty) return null;
        return result.stdout;
      } on MediaGatewayException {
        return null;
      }
    });
  }

  @override
  Future<String> generateSampleClip(
    String outputPath, {
    Duration duration = const Duration(seconds: 6),
    int width = 320,
    int height = 240,
    int fps = 30,
  }) {
    return _serial(() async {
      final seconds = duration.inMicroseconds / 1e6;
      final result = await _runBounded(
        [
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
          'h264_videotoolbox',
          '-pix_fmt',
          'yuv420p',
          '-c:a',
          'aac',
          '-shortest',
          outputPath,
        ],
        timeout: const Duration(seconds: 120),
        what: 'Sample clip generation',
      );
      if (result.exitCode != 0) {
        throw MediaGatewayException(
          'Could not generate the sample clip.',
          result.stderr.trim(),
        );
      }
      return outputPath;
    });
  }

  @override
  Future<EncoderProbeResult> probeEncoders() async {
    // Deliberately NOT a runtime `ffmpeg -encoders` invocation:
    // in the simulator binary e2e (PR #152) that in-process run
    // hung after a prior encode, and because the Swift runner
    // serialises native runs, the export queued behind it never
    // started. The bundled iOS build is fixed by
    // native/ffmpeg/scripts/build-ios.sh (native encoders +
    // VideoToolbox H.264/HEVC, no external deps), and CI XCTest
    // verifies the real -encoders list contains
    // h264_videotoolbox/hevc_videotoolbox and no GPL encoders
    // (testEncodersContainVideoToolboxAndNoGpl). Report exactly
    // that build's encoders; VP9/AV1/Opus/MP3 presets are
    // refused by the capability check on iOS, as before.
    return const EncoderProbeResult(
      encoders: {
        EncoderKind.h264,
        EncoderKind.h265,
        EncoderKind.aac,
        EncoderKind.pcmWav,
        EncoderKind.gif,
        EncoderKind.png,
        EncoderKind.mjpeg,
      },
      hardwareAccelerated: true,
      source:
          'bundled iOS FFmpeg build configuration '
          '(build-ios.sh; -encoders list CI-XCTest-verified)',
    );
  }

  @override
  Future<({int exitCode, String stderr})> runFfmpegCapture(List<String> args) {
    return _serial(() async {
      final result = await _runBounded(
        args,
        timeout: const Duration(seconds: 180),
        what: 'FFmpeg capture run',
      );
      return (exitCode: result.exitCode, stderr: result.stderr);
    });
  }

  @override
  ExportRun runExport(
    List<String> args, {
    required Duration totalDuration,
    void Function(double progress)? onProgress,
  }) {
    final id = _nextId();
    var cancelled = false;
    // Priority: a real export (known duration) jumps queued
    // background runs; zero-duration runs through this entry
    // point are background decodes (waveform peaks) and stay
    // in the background class.
    final done = _serial(() async {
      if (cancelled) return -1;
      // Watchdog (slice E + K2): only ADVANCING out_time resets
      // the stall clock (see class doc); a complex graph that
      // wedges the in-process encoder is cancelled once and
      // reported by name instead of spinning forever with the
      // whole serial queue behind it.
      var lastAdvanceAt = DateTime.now();
      var maxOutTimeUs = 0;
      var progressCallbacks = 0;
      final startedAt = DateTime.now();
      final overallCap =
          overallTimeoutOverride ??
          Duration(microseconds: totalDuration.inMicroseconds * 30) +
              const Duration(minutes: 10);
      final run = _run(
        ['-hide_banner', '-nostats', '-progress', 'pipe:1', ...args],
        id: id,
        onProgressUs: (outTimeUs) {
          progressCallbacks++;
          if (outTimeUs > maxOutTimeUs) {
            maxOutTimeUs = outTimeUs;
            lastAdvanceAt = DateTime.now();
          }
          if (onProgress == null || totalDuration <= Duration.zero) return;
          final fraction = outTimeUs / totalDuration.inMicroseconds;
          onProgress(fraction.clamp(0.0, 1.0));
        },
      );
      var finished = false;
      unawaited(
        run.then((_) => finished = true, onError: (_) => finished = true),
      );
      String? stallReason;
      while (!finished) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
        if (finished || cancelled) break;
        final now = DateTime.now();
        if (now.difference(lastAdvanceAt) > stallTimeout) {
          stallReason =
              'FFmpeg export stalled: progress did not advance '
              'for ${stallTimeout.inSeconds}s '
              '(max out_time ${(maxOutTimeUs / 1e6).toStringAsFixed(2)}s, '
              '$progressCallbacks progress callbacks) on the '
              'in-process iOS encoder. The export was cancelled; '
              'try a lower resolution or fewer overlay/text layers.';
          break;
        }
        if (now.difference(startedAt) > overallCap) {
          stallReason =
              'FFmpeg export exceeded its overall time cap '
              '(${overallCap.inMinutes} min) on the in-process iOS '
              'encoder and was cancelled.';
          break;
        }
      }
      if (stallReason != null) {
        // Exactly one SIGINT (see _runBounded doc).
        unawaited(_bridge.cancelFfmpeg(id));
        try {
          await run.timeout(cancelGrace);
        } on TimeoutException {
          _wedged = true;
          stallReason =
              '$stallReason It did not stop when cancelled; '
              'restart TongCut to export again.';
        } on Object {
          // Cancelled run errored: encoder stopped, not wedged.
        }
        throw MediaGatewayException(stallReason);
      }
      final result = await run;
      if (cancelled) {
        return result.exitCode == 0 ? -1 : result.exitCode;
      }
      if (result.exitCode != 0) {
        throw MediaGatewayException(
          'FFmpeg export failed (exit ${result.exitCode}).',
          result.stderr.trim(),
        );
      }
      onProgress?.call(1.0);
      return result.exitCode;
    }, priority: totalDuration > Duration.zero);
    return ExportRun(done, () {
      cancelled = true;
      unawaited(_bridge.cancelFfmpeg(id));
    });
  }
}

/// One serialised gateway task (see [IosMediaGateway._serial]).
class _QueuedGatewayTask {
  const _QueuedGatewayTask({required this.priority, required this.run});

  final bool priority;
  final Future<void> Function() run;
}
