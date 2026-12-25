/// Parsing of `ffprobe -show_format -show_streams -of json` output.
///
/// The platform/FFmpeg layer runs ffprobe; this parser turns its JSON
/// into a [MediaProbe]. It is deliberately strict about the things the
/// editor depends on (a usable stream, positive dimensions) and
/// forgiving about the rest (missing optional tags become null, never
/// invented values). Every failure is a [ProbeException] with a
/// user-honest reason — import validation surfaces it verbatim.
library;

import 'dart:convert';

import 'media_asset.dart';

/// Probing failed: the file could not be understood as media.
///
/// [message] is written for the user ("This file has no video or
/// audio stream TongCut can use"), [detail] carries the technical
/// reason for logs/support.
class ProbeException implements Exception {
  /// Creates a probe exception.
  const ProbeException(this.message, [this.detail]);

  /// User-facing reason.
  final String message;

  /// Technical detail for logs, when available.
  final String? detail;

  @override
  String toString() =>
      'ProbeException: $message${detail == null ? '' : ' ($detail)'}';
}

/// Codecs that are still images even though ffprobe reports them as
/// video streams. Animated variants (gif/webp/apng) are classified
/// image only when they carry a single frame or no duration; see
/// [FfprobeParser].
const Set<String> _imageCodecs = {
  'png',
  'mjpeg',
  'jpeg2000',
  'bmp',
  'tiff',
  'webp',
  'gif',
  'apng',
  'heic',
  'heif',
  'avif',
  'jp2',
  'jxl',
};

/// Container format names that mean "a still image" regardless of
/// stream shape.
const Set<String> _imageContainers = {
  'png_pipe',
  'jpeg_pipe',
  'bmp_pipe',
  'webp_pipe',
  'gif',
  'image2',
  'heic',
  'avif',
};

/// Parses ffprobe JSON into [MediaProbe] / [ProbedMediaAsset].
abstract final class FfprobeParser {
  /// Parses one ffprobe JSON document.
  ///
  /// Classification, in order:
  /// 1. A moving video stream (not attached picture, not a still
  ///    image) makes it [MediaKind.video].
  /// 2. Otherwise an audio stream makes it [MediaKind.audio]; an
  ///    attached picture becomes cover art.
  /// 3. Otherwise a still-image stream makes it [MediaKind.image].
  /// 4. Otherwise [ProbeException] — subtitle/data-only files, empty
  ///    stream lists and corrupt JSON all fail loudly here.
  ///
  /// A gif/webp/apng with multiple frames *and* a real duration is
  /// moving video (that is how an animated sticker should edit); the
  /// same codec with one frame or no duration is an image.
  static MediaProbe parse(String ffprobeJson) {
    final Object? decoded;
    try {
      decoded = jsonDecode(ffprobeJson);
    } on FormatException catch (e) {
      throw ProbeException(
        'This file could not be read as media.',
        'ffprobe output was not valid JSON: ${e.message}',
      );
    }
    if (decoded is! Map) {
      throw const ProbeException(
        'This file could not be read as media.',
        'ffprobe output was not a JSON object',
      );
    }
    final root = decoded.map((k, v) => MapEntry(k.toString(), v));

    final rawStreams = root['streams'];
    if (rawStreams is! List || rawStreams.isEmpty) {
      throw const ProbeException(
        'This file has no video, audio or image stream TongCut can use.',
        'ffprobe reported no streams',
      );
    }
    final format = root['format'] is Map
        ? (root['format'] as Map).map((k, v) => MapEntry(k.toString(), v))
        : const <String, Object?>{};
    final containerFormat = _string(format['format_name']);
    final duration = _durationSeconds(format['duration']);
    final sizeBytes = _int(format['size']);
    final bitRate = _int(format['bit_rate']);

    final summaries = <MediaStreamSummary>[];
    VideoStreamInfo? movingVideo;
    VideoStreamInfo? stillImage;
    VideoStreamInfo? coverArt;
    AudioStreamInfo? primaryAudio;
    var primaryAudioIsDefault = false;

    for (final raw in rawStreams) {
      if (raw is! Map) continue;
      final stream = raw.map((k, v) => MapEntry(k.toString(), v));
      final index = _int(stream['index']) ?? summaries.length;
      final codec = (_string(stream['codec_name']) ?? 'unknown').toLowerCase();
      final type = _string(stream['codec_type']) ?? '';
      final tags = stream['tags'] is Map
          ? (stream['tags'] as Map).map((k, v) => MapEntry(k.toString(), v))
          : const <String, Object?>{};
      final disposition = stream['disposition'] is Map
          ? (stream['disposition'] as Map).map(
              (k, v) => MapEntry(k.toString(), v),
            )
          : const <String, Object?>{};
      final isDefault = _int(disposition['default']) == 1;
      final attachedPic = _int(disposition['attached_pic']) == 1;
      final stillImageFlag = _int(disposition['still_image']) == 1;
      final kind = switch (type) {
        'video' => StreamKind.video,
        'audio' => StreamKind.audio,
        'subtitle' => StreamKind.subtitle,
        'data' => StreamKind.data,
        'attachment' => StreamKind.attachment,
        _ => StreamKind.unknown,
      };
      summaries.add(
        MediaStreamSummary(
          index: index,
          kind: kind,
          codec: codec,
          language: _string(tags['language']),
          title: _string(tags['title']),
          isDefault: isDefault,
        ),
      );

      switch (kind) {
        case StreamKind.video:
          final info = _videoInfo(
            stream,
            index: index,
            codec: codec,
            attachedPic: attachedPic,
            tags: tags,
          );
          if (info == null) break;
          if (attachedPic) {
            coverArt ??= info;
          } else if (_isStillImage(
            codec: codec,
            containerFormat: containerFormat,
            stream: stream,
            containerDuration: duration,
            stillImageFlag: stillImageFlag,
          )) {
            // A still has no frame rate, whatever the container claims.
            stillImage ??= info.copyWith(fps: null);
          } else if (movingVideo == null ||
              (isDefault && movingVideo.index != index)) {
            // First moving stream wins unless a later one is the
            // container's default (multi-angle files).
            if (movingVideo == null || isDefault) movingVideo = info;
          }
        case StreamKind.audio:
          final info = AudioStreamInfo(
            index: index,
            codec: codec,
            profile: _string(stream['profile']),
            sampleRate: _int(stream['sample_rate']),
            channels: _int(stream['channels']),
            channelLayout: _string(stream['channel_layout']),
            bitRate: _int(stream['bit_rate']),
            language: _string(tags['language']),
            title: _string(tags['title']),
          );
          if (primaryAudio == null || (isDefault && !primaryAudioIsDefault)) {
            primaryAudio = info;
            primaryAudioIsDefault = isDefault;
          }
        case StreamKind.subtitle:
        case StreamKind.data:
        case StreamKind.attachment:
        case StreamKind.unknown:
          break;
      }
    }

    if (movingVideo != null) {
      return MediaProbe(
        kind: MediaKind.video,
        containerFormat: containerFormat,
        duration: duration ?? _streamDuration(rawStreams, movingVideo.index),
        sizeBytes: sizeBytes,
        bitRate: bitRate,
        video: movingVideo,
        audio: primaryAudio,
        coverArt: coverArt,
        streams: summaries,
      );
    }
    if (primaryAudio != null) {
      return MediaProbe(
        kind: MediaKind.audio,
        containerFormat: containerFormat,
        duration: duration ?? _streamDuration(rawStreams, primaryAudio.index),
        sizeBytes: sizeBytes,
        bitRate: bitRate,
        audio: primaryAudio,
        coverArt: coverArt ?? stillImage,
        streams: summaries,
      );
    }
    if (stillImage != null) {
      return MediaProbe(
        kind: MediaKind.image,
        containerFormat: containerFormat,
        // A still has no duration; an animated file classified as
        // image above had none worth keeping either.
        sizeBytes: sizeBytes,
        bitRate: bitRate,
        video: stillImage,
        streams: summaries,
      );
    }
    if (coverArt != null) {
      // Cover art with no audio/video around it is just a picture.
      return MediaProbe(
        kind: MediaKind.image,
        containerFormat: containerFormat,
        sizeBytes: sizeBytes,
        bitRate: bitRate,
        video: coverArt,
        streams: summaries,
      );
    }
    throw ProbeException(
      'This file has no video, audio or image stream TongCut can use.',
      'streams present: '
          '${summaries.map((s) => '${s.kind.name}/${s.codec}').join(', ')}',
    );
  }

  /// Parses ffprobe JSON and wraps it as an asset in one step.
  static ProbedMediaAsset parseAsset(
    String ffprobeJson, {
    required String id,
    required String uri,
    String displayName = '',
    SourceFingerprint? fingerprint,
    DateTime? importedAt,
  }) {
    return ProbedMediaAsset(
      id: id,
      uri: uri,
      displayName: displayName,
      probe: parse(ffprobeJson),
      fingerprint: fingerprint,
      importedAt: importedAt,
    );
  }

  /// Parses an ffprobe rational (`30000/1001`, `30/1`, `0/0`).
  /// Returns null for `0/0`, malformed input, and non-positive
  /// results — an unknown frame rate stays unknown.
  static double? parseRational(Object? value) {
    if (value is num) {
      final d = value.toDouble();
      return d > 0 && d.isFinite ? d : null;
    }
    if (value is! String) return null;
    final parts = value.split('/');
    if (parts.length == 1) {
      final d = double.tryParse(parts[0]);
      return d != null && d > 0 && d.isFinite ? d : null;
    }
    if (parts.length != 2) return null;
    final numerator = double.tryParse(parts[0]);
    final denominator = double.tryParse(parts[1]);
    if (numerator == null || denominator == null || denominator == 0) {
      return null;
    }
    final result = numerator / denominator;
    return result > 0 && result.isFinite ? result : null;
  }

  static bool _isStillImage({
    required String codec,
    required String? containerFormat,
    required Map<String, Object?> stream,
    required Duration? containerDuration,
    bool stillImageFlag = false,
  }) {
    if (stillImageFlag) return true;
    if (containerFormat != null &&
        containerFormat
            .split(',')
            .any((name) => _imageContainers.contains(name.trim()))) {
      // gif container with real duration + many frames is animation.
      if (codec != 'gif') return true;
    }
    if (!_imageCodecs.contains(codec)) return false;
    final frames = _int(stream['nb_frames']);
    if (frames != null) return frames <= 1;
    final streamDuration = _durationSeconds(stream['duration']);
    final effective = streamDuration ?? containerDuration;
    // No frame count and no (or negligible) duration: a still.
    // Animated gif/webp report both frames and duration.
    return effective == null || effective <= const Duration(milliseconds: 100);
  }

  static VideoStreamInfo? _videoInfo(
    Map<String, Object?> stream, {
    required int index,
    required String codec,
    required bool attachedPic,
    required Map<String, Object?> tags,
  }) {
    final width = _int(stream['width']);
    final height = _int(stream['height']);
    if (width == null || height == null || width <= 0 || height <= 0) {
      // A video stream without dimensions is unusable; skip it so a
      // sibling stream can still classify the file, and the final
      // no-usable-stream error stays honest if none can.
      return null;
    }
    final avgFps = parseRational(stream['avg_frame_rate']);
    final nominalFps = parseRational(stream['r_frame_rate']);
    // avg is the truth for duration math; r_frame_rate is a nominal
    // container rate (and sometimes a huge timebase artifact).
    final fps = avgFps ?? nominalFps;
    final isVfr =
        avgFps != null &&
        nominalFps != null &&
        nominalFps <= 1000 &&
        (avgFps - nominalFps).abs() / nominalFps > 0.02;
    return VideoStreamInfo(
      index: index,
      codec: codec,
      profile: _string(stream['profile']),
      width: width,
      height: height,
      codedWidth: _int(stream['coded_width']),
      codedHeight: _int(stream['coded_height']),
      fps: attachedPic ? null : fps,
      rotationDegrees: _rotation(stream, tags),
      pixelFormat: _string(stream['pix_fmt']),
      colorSpace: _string(stream['color_space']),
      colorTransfer: _string(stream['color_transfer']),
      colorPrimaries: _string(stream['color_primaries']),
      bitRate: _int(stream['bit_rate']),
      isAttachedPicture: attachedPic,
      isVariableFrameRate: isVfr,
    );
  }

  /// Rotation from display-matrix side data (modern ffprobe) or the
  /// legacy `rotate` tag. Side data wins when both exist; its sign
  /// convention is counter-clockwise, so -90 there is 90 clockwise
  /// display rotation — normalizeRotation(-(-90)) == 90 either way
  /// after negation. The legacy tag is already clockwise.
  static int _rotation(Map<String, Object?> stream, Map<String, Object?> tags) {
    final sideData = stream['side_data_list'];
    if (sideData is List) {
      for (final raw in sideData) {
        if (raw is! Map) continue;
        final entry = raw.map((k, v) => MapEntry(k.toString(), v));
        final rotation = entry['rotation'];
        if (rotation is num) {
          return VideoStreamInfo.normalizeRotation(-rotation);
        }
        if (rotation is String) {
          final parsed = num.tryParse(rotation);
          if (parsed != null) {
            return VideoStreamInfo.normalizeRotation(-parsed);
          }
        }
      }
    }
    final tag = tags['rotate'];
    if (tag is num) return VideoStreamInfo.normalizeRotation(tag);
    if (tag is String) {
      final parsed = num.tryParse(tag);
      if (parsed != null) return VideoStreamInfo.normalizeRotation(parsed);
    }
    return 0;
  }

  static Duration? _streamDuration(List<Object?> rawStreams, int index) {
    for (final raw in rawStreams) {
      if (raw is! Map) continue;
      final stream = raw.map((k, v) => MapEntry(k.toString(), v));
      if (_int(stream['index']) == index) {
        return _durationSeconds(stream['duration']);
      }
    }
    return null;
  }

  static String? _string(Object? value) {
    if (value is String && value.isNotEmpty && value != 'N/A') return value;
    return null;
  }

  static int? _int(Object? value) {
    if (value is int) return value;
    if (value is double && value.isFinite) return value.round();
    if (value is String) {
      if (value == 'N/A' || value.isEmpty) return null;
      return int.tryParse(value) ?? double.tryParse(value)?.round();
    }
    return null;
  }

  static Duration? _durationSeconds(Object? value) {
    double? seconds;
    if (value is num) seconds = value.toDouble();
    if (value is String && value != 'N/A') seconds = double.tryParse(value);
    if (seconds == null || !seconds.isFinite || seconds < 0) return null;
    return Duration(microseconds: (seconds * 1000000).round());
  }
}
