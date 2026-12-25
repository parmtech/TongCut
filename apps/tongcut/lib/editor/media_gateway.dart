import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:tongcut_export/tongcut_export.dart';

/// Platform media execution layer (I1 integration, J2 Android).
///
/// The pure-Dart packages own the models (probe parsing, validation,
/// render graph, export presets/queue); this gateway is the only place
/// that actually runs FFmpeg/ffprobe processes. On Linux/desktop it
/// uses the system `ffmpeg`/`ffprobe` on PATH. On Android it runs the
/// bundled LGPL FFmpeg executables shipped in jniLibs as
/// `libffmpeg.so`/`libffprobe.so` (see android_media.dart and
/// docs/ANDROID_FFMPEG.md) — never a system ffmpeg, which Android
/// does not provide. On iOS it runs the bundled LGPL FFmpeg
/// in-process from embedded frameworks (see ios_media.dart and
/// docs/IOS_FFMPEG.md), since iOS cannot spawn a bundled
/// executable.
abstract class MediaGateway {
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

  /// Runs FFmpeg with [args] (excluding the binary name), reporting
  /// 0..1 progress against [totalDuration]. The returned handle can
  /// cancel the process; [ExportRun.done] completes with the exit
  /// code, or throws [MediaGatewayException] if FFmpeg cannot start.
  ExportRun runExport(
    List<String> args, {
    required Duration totalDuration,
    void Function(double progress)? onProgress,
  });
}

/// A running export process.
class ExportRun {
  ExportRun(this.done, this._cancel);

  /// Exit code of the FFmpeg process (0 = success).
  final Future<int> done;
  final void Function() _cancel;

  /// Kills the process. [done] then completes with a non-zero code.
  void cancel() => _cancel();
}

/// FFmpeg/ffprobe could not be run, or ran and failed.
class MediaGatewayException implements Exception {
  MediaGatewayException(this.message, [this.detail]);

  final String message;
  final String? detail;

  @override
  String toString() => detail == null ? message : '$message ($detail)';
}

/// [MediaGateway] backed by FFmpeg/ffprobe processes.
///
/// Desktop: system `ffmpeg`/`ffprobe` on PATH. Android: the bundled
/// executables in the app's native library directory, with
/// [environment] carrying `LD_LIBRARY_PATH` so the bundled LGPL
/// shared libraries are the ones loaded.
class ProcessMediaGateway implements MediaGateway {
  ProcessMediaGateway({
    String? ffmpeg,
    String? ffprobe,
    this.environment,
    this.exportVideoEncoder,
    String? sourceLabel,
  }) : ffmpeg = ffmpeg ?? Platform.environment['TONGCUT_FFMPEG'] ?? 'ffmpeg',
       ffprobe =
           ffprobe ?? Platform.environment['TONGCUT_FFPROBE'] ?? 'ffprobe',
       sourceLabel =
           sourceLabel ??
           (Platform.environment.containsKey('TONGCUT_FFMPEG')
               ? 'pinned FFmpeg (TONGCUT_FFMPEG)'
               : 'system FFmpeg');

  final String ffmpeg;
  final String ffprobe;

  /// Extra environment for child processes (merged over the parent
  /// environment by dart:io when [Process.run]/[Process.start] get it
  /// together with includeParentEnvironment).
  final Map<String, String>? environment;

  @override
  final String? exportVideoEncoder;

  /// Human-readable origin of the FFmpeg being run, for probe reports.
  final String sourceLabel;

  Future<ProcessResult> _run(String exe, List<String> args) async {
    try {
      return await Process.run(exe, args, environment: environment);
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
      final result = await Process.run(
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
        stdoutEncoding: null,
        environment: environment,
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
    final encoder = await pickH264Encoder();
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
      exportVideoEncoder ?? encoder,
      '-pix_fmt',
      'yuv420p',
      '-c:a',
      'aac',
      '-shortest',
      outputPath,
    ]);
    if (result.exitCode != 0) {
      throw MediaGatewayException(
        'Could not generate the sample clip.',
        (result.stderr as String).trim(),
      );
    }
    return outputPath;
  }

  String? _pickedEncoder;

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
        // one tiny frame. Hardware encoders listed on a host with
        // no GPU (e.g. h264_vaapi in CI) fail here and fall through
        // to the next candidate instead of failing the export.
        final trial = await Process.run(ffmpeg, [
          '-v',
          'error',
          '-f',
          'lavfi',
          '-i',
          'color=c=black:s=64x64:r=1:d=1',
          '-frames:v',
          '1',
          '-c:v',
          name,
          '-pix_fmt',
          'yuv420p',
          '-f',
          'null',
          '-',
        ], stdoutEncoding: null);
        if (trial.exitCode == 0) {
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
  ExportRun runExport(
    List<String> args, {
    required Duration totalDuration,
    void Function(double progress)? onProgress,
  }) {
    final completer = Completer<int>();
    Process? process;
    var cancelled = false;
    () async {
      try {
        process = await Process.start(ffmpeg, [
          '-hide_banner',
          '-nostats',
          '-progress',
          'pipe:1',
          ...args,
        ], environment: environment);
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
    return ExportRun(completer.future, () {
      cancelled = true;
      process?.kill(ProcessSignal.sigkill);
    });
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
  };
  if (encoders.isEmpty) return const EncoderProbeResult.unknown();
  return EncoderProbeResult(
    encoders: encoders,
    hardwareAccelerated: hardware,
    source: source,
  );
}
