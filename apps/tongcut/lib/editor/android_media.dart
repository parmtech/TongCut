import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_export/tongcut_export.dart';

import 'media_gateway.dart';
import 'native_media_bridge.dart';

/// Android native bridge (J2): bundled FFmpeg paths, system file
/// picker / gallery import, and MediaStore export publishing.
///
/// The Kotlin side is `AndroidMediaBridge.kt` + `MainActivity.kt`.
/// Channel contract (`au.parmtech.tongcut/native_media`):
///  * `nativePaths` -> {nativeLibraryDir, filesDir, cacheDir, sdkInt,
///    appSupportDir, draftsDir} (M2: appSupportDir is `filesDir`,
///    Android's persistent internal app storage; draftsDir is
///    `filesDir/drafts`, created by the native side)
///  * `pickMedia` {gallery: bool} returns app-private file paths
///    paths the picked content was copied to (empty = user cancelled).
///    Copying in means FFmpeg always gets a real filesystem path and
///    no scoped-storage permission is ever requested.
///  * `publishExport` {path, displayName} returns String content URI (or
///    file path on API < 29) of the copy placed in Movies/TongCut.
///  * `publishPhoto` {path, displayName} (M2) is the image twin:
///    MediaStore Images under Pictures/TongCut (app-specific
///    Pictures folder on API < 29).
class AndroidNativeBridge extends NativeMediaBridge {
  AndroidNativeBridge([MethodChannel? channel])
    : _channel = channel ?? const MethodChannel(channelName);

  static const String channelName = 'au.parmtech.tongcut/native_media';

  final MethodChannel _channel;

  Future<AndroidNativePaths> nativePaths() async {
    final raw = await _channel.invokeMapMethod<String, Object?>('nativePaths');
    if (raw == null) {
      throw MediaGatewayException(
        'Android native bridge returned no paths; bundled FFmpeg '
        'cannot be located.',
      );
    }
    return AndroidNativePaths.fromMap(raw);
  }

  /// Opens the gallery (photo picker / visual media) or the system
  /// file picker and returns app-private copies of the chosen media.
  /// An empty list means the user cancelled — not an error.
  @override
  Future<List<String>> pickMedia({required bool gallery}) async {
    final raw = await _channel.invokeListMethod<String>('pickMedia', {
      'gallery': gallery,
    });
    return raw ?? const [];
  }

  /// Link/copy picker (slice B). Linked mode uses
  /// ACTION_OPEN_DOCUMENT with persistable read permission —
  /// the project references the original `content://` URI;
  /// the returned path is a staged working copy in cache for
  /// FFmpeg. Copy mode is the existing app-private copy.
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
            displayName: entry['displayName'] as String?,
          ),
    ].where((item) => item.path.isNotEmpty).toList();
  }

  @override
  Future<String?> resolveLinkedMedia({
    String? linkUri,
    String? linkBookmark,
  }) async {
    if (linkUri == null || !linkUri.startsWith('content://')) return null;
    try {
      return await _channel.invokeMethod<String>('resolveLinkedMedia', {
        'linkUri': linkUri,
      });
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  @override
  Future<String> importsDir() async => (await nativePaths()).importsDir;

  @override
  Future<String> exportsDir() async => (await nativePaths()).exportsDir;

  @override
  Future<String> appFilesDir() async => (await nativePaths()).filesDir;

  @override
  Future<String> appSupportDir() async => (await nativePaths()).appSupportDir;

  @override
  Future<String> draftsDir() async => (await nativePaths()).draftsDir;

  /// Copies a finished export at [path] into the public gallery
  /// (Movies/TongCut via MediaStore on API 29+, app-specific Movies
  /// folder before that). Returns the gallery URI/path.
  @override
  Future<String> publishExport(String path, String displayName) async {
    final uri = await _channel.invokeMethod<String>('publishExport', {
      'path': path,
      'displayName': displayName,
    });
    if (uri == null || uri.isEmpty) {
      throw MediaGatewayException(
        'Export finished but publishing to the gallery returned no URI.',
      );
    }
    return uri;
  }

  /// Copies a finished photo export at [path] into the public
  /// gallery (Pictures/TongCut via MediaStore Images on API 29+,
  /// app-specific Pictures folder before that). Returns the
  /// gallery URI/path.
  @override
  Future<String> publishPhoto(String path, String displayName) async {
    final uri = await _channel.invokeMethod<String>('publishPhoto', {
      'path': path,
      'displayName': displayName,
    });
    if (uri == null || uri.isEmpty) {
      throw MediaGatewayException(
        'Photo export finished but publishing to the gallery '
        'returned no URI.',
      );
    }
    return uri;
  }
}

/// Paths the Android side reports for this install.
class AndroidNativePaths {
  const AndroidNativePaths({
    required this.nativeLibraryDir,
    required this.filesDir,
    required this.cacheDir,
    required this.sdkInt,
    this._appSupportDir,
    this._draftsDir,
  });

  factory AndroidNativePaths.fromMap(Map<String, Object?> map) {
    String need(String key) {
      final value = map[key];
      if (value is! String || value.isEmpty) {
        throw MediaGatewayException(
          'Android native bridge did not report $key; bundled FFmpeg '
          'cannot be located.',
        );
      }
      return value;
    }

    String? optional(String key) {
      final value = map[key];
      return value is String && value.isNotEmpty ? value : null;
    }

    return AndroidNativePaths(
      nativeLibraryDir: need('nativeLibraryDir'),
      filesDir: need('filesDir'),
      cacheDir: need('cacheDir'),
      sdkInt: (map['sdkInt'] as num?)?.toInt() ?? 0,
      appSupportDir: optional('appSupportDir'),
      draftsDir: optional('draftsDir'),
    );
  }

  /// Directory Android extracted the app's `.so` files to. The
  /// bundled FFmpeg executables live here as `libffmpeg.so` /
  /// `libffprobe.so` next to the LGPL shared libraries; this is the
  /// only app location Android allows executing native code from.
  final String nativeLibraryDir;

  /// App-private files directory (imports/exports staging).
  final String filesDir;

  final String cacheDir;
  final int sdkInt;

  final String? _appSupportDir;
  final String? _draftsDir;

  /// Persistent app-support directory (M2). Android's `filesDir`
  /// *is* the app-support equivalent (internal storage, not
  /// cache/temp), so deriving it here when an older native side
  /// did not report it is exact, not a fallback to somewhere
  /// purgeable.
  String get appSupportDir => _appSupportDir ?? filesDir;

  /// Drafts directory inside app-support (M2).
  String get draftsDir => _draftsDir ?? '$appSupportDir/drafts';

  String get ffmpegPath => '$nativeLibraryDir/libffmpeg.so';
  String get ffprobePath => '$nativeLibraryDir/libffprobe.so';
  String get exportsDir => '$filesDir/exports';
  String get importsDir => '$filesDir/imports';
}

/// [MediaGateway] for Android: runs the bundled LGPL FFmpeg
/// executables from the native library directory with
/// `LD_LIBRARY_PATH` pointing at the bundled shared libraries.
///
/// There is deliberately no fallback to a `ffmpeg` on PATH: Android
/// has no system FFmpeg, and silently using some other binary would
/// break the licence/provenance story. If the bundled files are
/// missing (e.g. a debug build made without staging them), calls
/// fail honestly with [MediaGatewayException].
class AndroidMediaGateway extends MediaGateway {
  @override
  bool get exportPauseSupported => true; // child process, SIGSTOP

  AndroidMediaGateway({AndroidNativeBridge? bridge})
    : _bridge = bridge ?? AndroidNativeBridge();

  final AndroidNativeBridge _bridge;
  Future<ProcessMediaGateway>? _delegateFuture;

  /// H.264 via MediaCodec hardware (or the platform software codec
  /// where no hardware encoder exists). The bundled LGPL build has
  /// no libopenh264/libx264, so this override is what makes Android
  /// export possible at all; the capability probe recognises it.
  @override
  String? get exportVideoEncoder => 'h264_mediacodec';

  @override
  Future<String> pickH264Encoder() async =>
      (await _delegate()).pickH264Encoder();

  /// Trial-proven encoder pick through the bundled FFmpeg:
  /// h264_mediacodec first where it actually encodes, bundled
  /// libopenh264 where MediaCodec is listed but broken (CI
  /// emulator). Export/sample must never hard-fail on a
  /// listed-but-broken hardware encoder.
  @override
  Future<String> pickVideoEncoderForCodec(VideoCodec codec) async =>
      (await _delegate()).pickVideoEncoderForCodec(codec);

  Future<ProcessMediaGateway> _delegate() {
    return _delegateFuture ??= () async {
      final paths = await _bridge.nativePaths();
      return ProcessMediaGateway(
        ffmpeg: paths.ffmpegPath,
        ffprobe: paths.ffprobePath,
        environment: {'LD_LIBRARY_PATH': paths.nativeLibraryDir},
        exportVideoEncoder: exportVideoEncoder,
        sourceLabel: 'bundled LGPL FFmpeg (Android jniLibs)',
      );
    }();
  }

  @override
  Future<String> probeJson(String path) async {
    try {
      return await (await _delegate()).probeJson(path);
    } on MediaGatewayException {
      // Device fallback: bundled ffprobe could not run/read here
      // (real-device import failure while emulator passed). Use
      // Android's own metadata retriever so a valid picker copy
      // still imports to the timeline; export still needs the
      // bundled FFmpeg and will fail honestly if that cannot run.
      final raw = await _bridge._channel.invokeMapMethod<String, Object?>(
        'probeMedia',
        {'path': path},
      );
      if (raw == null) rethrow;
      final width = (raw['width'] as num?)?.toInt();
      final height = (raw['height'] as num?)?.toInt();
      final durationMs = (raw['durationMs'] as num?)?.toInt();
      final hasVideo = raw['hasVideo'] as bool?;
      final hasAudio = raw['hasAudio'] as bool?;
      final mime = raw['mime'] as String?;
      final isImage =
          hasVideo == false &&
          width != null &&
          height != null &&
          (mime?.startsWith('image/') ?? false);
      if (width == null || height == null) {
        if (hasAudio == true && durationMs != null && durationMs > 0) {
          return jsonEncode({
            'streams': [
              {'index': 0, 'codec_type': 'audio', 'codec_name': 'aac'},
            ],
            'format': {
              'format_name': 'android-native-probe',
              'duration': (durationMs / 1000).toString(),
              'size': raw['sizeBytes']?.toString(),
            },
          });
        }
        rethrow;
      }
      final rotation = (raw['rotation'] as num?)?.toInt() ?? 0;
      return jsonEncode({
        'streams': [
          {
            'index': 0,
            'codec_type': 'video',
            'codec_name': isImage ? 'mjpeg' : 'h264',
            'width': width,
            'height': height,
            'avg_frame_rate': isImage ? '0/0' : '30/1',
            'r_frame_rate': isImage ? '0/0' : '30/1',
            if (rotation != 0)
              'side_data_list': [
                {'side_data_type': 'Display Matrix', 'rotation': -rotation},
              ],
            if (isImage) 'disposition': {'still_image': 1},
          },
          if (hasAudio == true)
            {'index': 1, 'codec_type': 'audio', 'codec_name': 'aac'},
        ],
        'format': {
          'format_name': isImage ? 'image2' : 'android-native-probe',
          'duration': isImage ? null : ((durationMs ?? 0) / 1000).toString(),
          'size': raw['sizeBytes']?.toString(),
        },
      });
    }
  }

  @override
  Future<Uint8List?> extractFrame(
    String path, {
    required Duration at,
    int maxWidth = 480,
  }) async =>
      (await _delegate()).extractFrame(path, at: at, maxWidth: maxWidth);

  @override
  Future<Uint8List?> extractGraphFrame(List<String> args) async =>
      (await _delegate()).extractGraphFrame(args);

  @override
  Future<String> generateSampleClip(
    String outputPath, {
    Duration duration = const Duration(seconds: 6),
    int width = 320,
    int height = 240,
    int fps = 30,
  }) async => (await _delegate()).generateSampleClip(
    outputPath,
    duration: duration,
    width: width,
    height: height,
    fps: fps,
  );

  @override
  Future<EncoderProbeResult> probeEncoders() async =>
      (await _delegate()).probeEncoders();

  @override
  Future<({int exitCode, String stderr})> runFfmpegCapture(
    List<String> args,
  ) async => (await _delegate()).runFfmpegCapture(args);

  @override
  ExportRun runExport(
    List<String> args, {
    required Duration totalDuration,
    void Function(double progress)? onProgress,
  }) {
    // The delegate resolves asynchronously (one channel round-trip),
    // so bridge it into the synchronous ExportRun handle: cancel
    // before start prevents the process from ever launching.
    final completer = Completer<int>();
    ExportRun? inner;
    var cancelled = false;
    var pausePending = false;
    () async {
      try {
        final delegate = await _delegate();
        if (cancelled) {
          completer.complete(-1);
          return;
        }
        inner = delegate.runExport(
          args,
          totalDuration: totalDuration,
          onProgress: onProgress,
        );
        if (pausePending) inner!.pause();
        completer.complete(await inner!.done);
      } catch (e, stack) {
        if (!completer.isCompleted) completer.completeError(e, stack);
      }
    }();
    return ExportRun(
      completer.future,
      () {
        cancelled = true;
        inner?.cancel();
      },
      // Android FFmpeg is a child process: SIGSTOP/SIGCONT pause
      // is real (delegate is ProcessMediaGateway).
      pause: () {
        if (inner == null) {
          pausePending = true;
          return true;
        }
        return inner!.pause();
      },
      resume: () {
        pausePending = false;
        return inner?.resume() ?? true;
      },
    );
  }
}
