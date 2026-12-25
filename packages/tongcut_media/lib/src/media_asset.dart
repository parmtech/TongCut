/// Probed media asset model (blueprint slice S5).
///
/// This package owns *what we know about a media file* after probing:
/// kind, duration, dimensions, frame rate, codecs, rotation. It does
/// not probe, decode, or touch the filesystem — the platform/FFmpeg
/// layer runs ffprobe and hands the JSON to FfprobeParser (see
/// ffprobe.dart), and the gallery/file picker is a platform concern.
///
/// Naming: the core package already has a `MediaAsset` (the project
/// file's reference to media). The richer probed record here is
/// [ProbedMediaAsset] so an app importing both packages needs no
/// prefix; [ProbedMediaAsset.toCoreMediaJson] emits the exact map
/// shape core's `MediaAsset.fromJson` expects, without this package
/// depending on core.
library;

import 'equality.dart';
import 'json_helpers.dart';

/// What a probed file is. Fonts/LUTs/captions are not media assets in
/// this package; import validation rejects them as media (they enter
/// the project through their own paths).
enum MediaKind { video, audio, image }

/// Kind of one elementary stream inside a container.
enum StreamKind { video, audio, subtitle, data, attachment, unknown }

/// Identity of the source file's *contents*, as far as the platform
/// layer can cheaply establish it. Used for cache keys and duplicate
/// detection: two imports with the same [contentHash] are the same
/// media even if the uri moved.
///
/// [contentHash] is opaque to this package (the platform layer picks
/// the algorithm, e.g. SHA-256 of the file, and prefixes it like
/// `sha256:...`). When no hash is available, size + modification time
/// is the fallback identity — weaker, and [isStrong] says so honestly.
class SourceFingerprint {
  /// Creates a fingerprint. At least one of [contentHash] /
  /// [sizeBytes] must be present, otherwise it identifies nothing.
  SourceFingerprint({this.sizeBytes, this.modifiedAt, this.contentHash}) {
    if (sizeBytes != null && sizeBytes! < 0) {
      throw ArgumentError.value(sizeBytes, 'sizeBytes', 'Must be >= 0');
    }
    if (contentHash != null && contentHash!.isEmpty) {
      throw ArgumentError.value(
        contentHash,
        'contentHash',
        'Must not be empty',
      );
    }
    if (contentHash == null && sizeBytes == null) {
      throw ArgumentError(
        'A fingerprint needs a contentHash and/or a sizeBytes',
      );
    }
  }

  /// File size in bytes when known.
  final int? sizeBytes;

  /// Last-modified time (UTC) when known.
  final DateTime? modifiedAt;

  /// Opaque content hash when the platform layer computed one.
  final String? contentHash;

  /// True when identity rests on a content hash, not size+mtime.
  bool get isStrong => contentHash != null;

  /// Stable canonical string for cache keys / duplicate checks.
  /// A strong fingerprint ignores size/mtime (same bytes = same media
  /// even if touched); a weak one includes both.
  String get canonical => contentHash != null
      ? 'hash:$contentHash'
      : 'weak:${sizeBytes ?? -1}:${modifiedAt?.toUtc().microsecondsSinceEpoch ?? -1}';

  /// Serializes to JSON.
  Map<String, Object?> toJson() => {
    'sizeBytes': sizeBytes,
    'modifiedAt': modifiedAt?.toUtc().toIso8601String(),
    'contentHash': contentHash,
  };

  /// Parses [toJson] output. Throws [FormatException] on bad input.
  factory SourceFingerprint.fromJson(Map<String, Object?> json) {
    return SourceFingerprint(
      sizeBytes: asNullableInt(json['sizeBytes'], 'fingerprint.sizeBytes'),
      modifiedAt: asNullableDateTime(
        json['modifiedAt'],
        'fingerprint.modifiedAt',
      ),
      contentHash: asNullableString(
        json['contentHash'],
        'fingerprint.contentHash',
      ),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is SourceFingerprint &&
      other.sizeBytes == sizeBytes &&
      other.modifiedAt == modifiedAt &&
      other.contentHash == contentHash;

  @override
  int get hashCode => Object.hash(sizeBytes, modifiedAt, contentHash);

  @override
  String toString() => 'SourceFingerprint($canonical)';
}

/// One video (or still-image) stream, as probed.
///
/// [width]/[height] are the stored (coded-orientation) dimensions;
/// [displayWidth]/[displayHeight] apply [rotationDegrees], which is
/// what the editor canvas and thumbnails must use — a phone portrait
/// video is commonly stored 1920x1080 with rotation 90.
class VideoStreamInfo {
  /// Creates video stream info. Dimensions must be positive,
  /// [rotationDegrees] one of 0/90/180/270 (see [normalizeRotation]),
  /// [fps] positive and finite when present.
  VideoStreamInfo({
    required this.index,
    required this.codec,
    this.profile,
    required this.width,
    required this.height,
    this.codedWidth,
    this.codedHeight,
    this.fps,
    this.rotationDegrees = 0,
    this.pixelFormat,
    this.colorSpace,
    this.colorTransfer,
    this.colorPrimaries,
    this.bitRate,
    this.isAttachedPicture = false,
    this.isVariableFrameRate = false,
  }) {
    if (index < 0) throw ArgumentError.value(index, 'index', 'Must be >= 0');
    if (codec.isEmpty) {
      throw ArgumentError.value(codec, 'codec', 'Must not be empty');
    }
    if (width <= 0 || height <= 0) {
      throw ArgumentError(
        'Video dimensions must be positive: ${width}x$height',
      );
    }
    if (!const {0, 90, 180, 270}.contains(rotationDegrees)) {
      throw ArgumentError.value(
        rotationDegrees,
        'rotationDegrees',
        'Must be one of 0, 90, 180, 270',
      );
    }
    if (fps != null && (fps! <= 0 || !fps!.isFinite)) {
      throw ArgumentError.value(fps, 'fps', 'Must be positive and finite');
    }
    if (bitRate != null && bitRate! < 0) {
      throw ArgumentError.value(bitRate, 'bitRate', 'Must be >= 0');
    }
  }

  /// Stream index inside the container.
  final int index;

  /// Codec name as ffprobe reports it, lower-case (`h264`, `hevc`,
  /// `png`, ...).
  final String codec;

  /// Codec profile when reported (`High`, `Main 10`, ...).
  final String? profile;

  /// Stored width in pixels (before rotation).
  final int width;

  /// Stored height in pixels (before rotation).
  final int height;

  /// Coded width when it differs (alignment padding), else null.
  final int? codedWidth;

  /// Coded height when it differs, else null.
  final int? codedHeight;

  /// Average frame rate when known. Null for still images and for
  /// streams where ffprobe reports `0/0` — never invented.
  final double? fps;

  /// Clockwise rotation to apply for display: 0, 90, 180 or 270.
  final int rotationDegrees;

  /// Pixel format (`yuv420p`, `yuv420p10le`, `rgb24`, ...).
  final String? pixelFormat;

  /// Colour space (`bt709`, `bt2020nc`, ...).
  final String? colorSpace;

  /// Colour transfer (`bt709`, `smpte2084` = PQ/HDR10,
  /// `arib-std-b67` = HLG, ...).
  final String? colorTransfer;

  /// Colour primaries (`bt709`, `bt2020`, ...).
  final String? colorPrimaries;

  /// Stream bit rate in bits/second when reported.
  final int? bitRate;

  /// True for cover art embedded in an audio file — not moving video.
  final bool isAttachedPicture;

  /// True when average and nominal frame rates disagree materially
  /// (screen recordings, some phone captures). Timeline math must not
  /// assume a constant frame interval for these.
  final bool isVariableFrameRate;

  /// Width after applying rotation — what the user sees.
  int get displayWidth =>
      (rotationDegrees == 90 || rotationDegrees == 270) ? height : width;

  /// Height after applying rotation — what the user sees.
  int get displayHeight =>
      (rotationDegrees == 90 || rotationDegrees == 270) ? width : height;

  /// Display aspect ratio (width / height).
  double get aspectRatio => displayWidth / displayHeight;

  /// True when the display orientation is portrait.
  bool get isPortrait => displayHeight > displayWidth;

  /// Longest display side in pixels (proxy decisions key off this).
  int get longSide =>
      displayWidth > displayHeight ? displayWidth : displayHeight;

  /// True for HDR transfer functions (PQ / HLG). Tone-mapping is a
  /// render concern; the probe only reports it honestly.
  bool get isHdr =>
      colorTransfer == 'smpte2084' || colorTransfer == 'arib-std-b67';

  /// Snaps any reported rotation to the nearest quarter turn in
  /// 0..270. ffprobe side-data reports exact quarter turns for phone
  /// video (sometimes negative, e.g. -90); arbitrary angles are not
  /// display rotation and are snapped rather than silently kept.
  static int normalizeRotation(num degrees) {
    final snapped = (degrees / 90).round() * 90;
    return ((snapped % 360) + 360) % 360;
  }

  /// Returns a copy with the given fields replaced.
  /// Pass explicit null for [fps] to clear it.
  VideoStreamInfo copyWith({Object? fps = unset, int? rotationDegrees}) {
    return VideoStreamInfo(
      index: index,
      codec: codec,
      profile: profile,
      width: width,
      height: height,
      codedWidth: codedWidth,
      codedHeight: codedHeight,
      fps: identical(fps, unset) ? this.fps : fps as double?,
      rotationDegrees: rotationDegrees ?? this.rotationDegrees,
      pixelFormat: pixelFormat,
      colorSpace: colorSpace,
      colorTransfer: colorTransfer,
      colorPrimaries: colorPrimaries,
      bitRate: bitRate,
      isAttachedPicture: isAttachedPicture,
      isVariableFrameRate: isVariableFrameRate,
    );
  }

  /// Serializes to JSON.
  Map<String, Object?> toJson() => {
    'index': index,
    'codec': codec,
    'profile': profile,
    'width': width,
    'height': height,
    'codedWidth': codedWidth,
    'codedHeight': codedHeight,
    'fps': fps,
    'rotationDegrees': rotationDegrees,
    'pixelFormat': pixelFormat,
    'colorSpace': colorSpace,
    'colorTransfer': colorTransfer,
    'colorPrimaries': colorPrimaries,
    'bitRate': bitRate,
    'isAttachedPicture': isAttachedPicture,
    'isVariableFrameRate': isVariableFrameRate,
  };

  /// Parses [toJson] output. Throws [FormatException] on bad input.
  factory VideoStreamInfo.fromJson(Map<String, Object?> json) {
    return VideoStreamInfo(
      index: asInt(json['index'], 'video.index'),
      codec: asString(json['codec'], 'video.codec'),
      profile: asNullableString(json['profile'], 'video.profile'),
      width: asInt(json['width'], 'video.width'),
      height: asInt(json['height'], 'video.height'),
      codedWidth: asNullableInt(json['codedWidth'], 'video.codedWidth'),
      codedHeight: asNullableInt(json['codedHeight'], 'video.codedHeight'),
      fps: asNullableDouble(json['fps'], 'video.fps'),
      rotationDegrees: asInt(
        json['rotationDegrees'],
        'video.rotationDegrees',
        fallback: 0,
      ),
      pixelFormat: asNullableString(json['pixelFormat'], 'video.pixelFormat'),
      colorSpace: asNullableString(json['colorSpace'], 'video.colorSpace'),
      colorTransfer: asNullableString(
        json['colorTransfer'],
        'video.colorTransfer',
      ),
      colorPrimaries: asNullableString(
        json['colorPrimaries'],
        'video.colorPrimaries',
      ),
      bitRate: asNullableInt(json['bitRate'], 'video.bitRate'),
      isAttachedPicture: asBool(
        json['isAttachedPicture'],
        'video.isAttachedPicture',
        fallback: false,
      ),
      isVariableFrameRate: asBool(
        json['isVariableFrameRate'],
        'video.isVariableFrameRate',
        fallback: false,
      ),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is VideoStreamInfo &&
      other.index == index &&
      other.codec == codec &&
      other.profile == profile &&
      other.width == width &&
      other.height == height &&
      other.codedWidth == codedWidth &&
      other.codedHeight == codedHeight &&
      other.fps == fps &&
      other.rotationDegrees == rotationDegrees &&
      other.pixelFormat == pixelFormat &&
      other.colorSpace == colorSpace &&
      other.colorTransfer == colorTransfer &&
      other.colorPrimaries == colorPrimaries &&
      other.bitRate == bitRate &&
      other.isAttachedPicture == isAttachedPicture &&
      other.isVariableFrameRate == isVariableFrameRate;

  @override
  int get hashCode => Object.hash(
    index,
    codec,
    profile,
    width,
    height,
    codedWidth,
    codedHeight,
    fps,
    rotationDegrees,
    pixelFormat,
    colorSpace,
    colorTransfer,
    colorPrimaries,
    bitRate,
    isAttachedPicture,
    isVariableFrameRate,
  );

  @override
  String toString() =>
      'VideoStreamInfo($codec ${displayWidth}x$displayHeight'
      '${fps == null ? '' : ' @${fps!.toStringAsFixed(3)}fps'}'
      '${rotationDegrees == 0 ? '' : ' rot$rotationDegrees'})';
}

/// One audio stream, as probed.
class AudioStreamInfo {
  /// Creates audio stream info. [sampleRate] and [channels] must be
  /// positive when present.
  AudioStreamInfo({
    required this.index,
    required this.codec,
    this.profile,
    this.sampleRate,
    this.channels,
    this.channelLayout,
    this.bitRate,
    this.language,
    this.title,
  }) {
    if (index < 0) throw ArgumentError.value(index, 'index', 'Must be >= 0');
    if (codec.isEmpty) {
      throw ArgumentError.value(codec, 'codec', 'Must not be empty');
    }
    if (sampleRate != null && sampleRate! <= 0) {
      throw ArgumentError.value(sampleRate, 'sampleRate', 'Must be > 0');
    }
    if (channels != null && channels! <= 0) {
      throw ArgumentError.value(channels, 'channels', 'Must be > 0');
    }
    if (bitRate != null && bitRate! < 0) {
      throw ArgumentError.value(bitRate, 'bitRate', 'Must be >= 0');
    }
  }

  /// Stream index inside the container.
  final int index;

  /// Codec name as ffprobe reports it (`aac`, `mp3`, `pcm_s16le`, ...).
  final String codec;

  /// Codec profile when reported (`LC`, `HE-AAC`, ...).
  final String? profile;

  /// Sample rate in Hz when reported.
  final int? sampleRate;

  /// Channel count when reported.
  final int? channels;

  /// Channel layout (`mono`, `stereo`, `5.1`, ...) when reported.
  final String? channelLayout;

  /// Stream bit rate in bits/second when reported.
  final int? bitRate;

  /// Language tag (`eng`, `pan`, `und`, ...) when reported.
  final String? language;

  /// Stream title tag when reported.
  final String? title;

  /// Serializes to JSON.
  Map<String, Object?> toJson() => {
    'index': index,
    'codec': codec,
    'profile': profile,
    'sampleRate': sampleRate,
    'channels': channels,
    'channelLayout': channelLayout,
    'bitRate': bitRate,
    'language': language,
    'title': title,
  };

  /// Parses [toJson] output. Throws [FormatException] on bad input.
  factory AudioStreamInfo.fromJson(Map<String, Object?> json) {
    return AudioStreamInfo(
      index: asInt(json['index'], 'audio.index'),
      codec: asString(json['codec'], 'audio.codec'),
      profile: asNullableString(json['profile'], 'audio.profile'),
      sampleRate: asNullableInt(json['sampleRate'], 'audio.sampleRate'),
      channels: asNullableInt(json['channels'], 'audio.channels'),
      channelLayout: asNullableString(
        json['channelLayout'],
        'audio.channelLayout',
      ),
      bitRate: asNullableInt(json['bitRate'], 'audio.bitRate'),
      language: asNullableString(json['language'], 'audio.language'),
      title: asNullableString(json['title'], 'audio.title'),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is AudioStreamInfo &&
      other.index == index &&
      other.codec == codec &&
      other.profile == profile &&
      other.sampleRate == sampleRate &&
      other.channels == channels &&
      other.channelLayout == channelLayout &&
      other.bitRate == bitRate &&
      other.language == language &&
      other.title == title;

  @override
  int get hashCode => Object.hash(
    index,
    codec,
    profile,
    sampleRate,
    channels,
    channelLayout,
    bitRate,
    language,
    title,
  );

  @override
  String toString() =>
      'AudioStreamInfo($codec ${sampleRate ?? '?'}Hz ${channels ?? '?'}ch)';
}

/// Summary of one elementary stream (all streams, including ones the
/// editor does not use directly — subtitles, attachments — so import
/// validation can warn about them instead of dropping them silently).
class MediaStreamSummary {
  /// Creates a stream summary.
  const MediaStreamSummary({
    required this.index,
    required this.kind,
    required this.codec,
    this.language,
    this.title,
    this.isDefault = false,
  });

  /// Stream index inside the container.
  final int index;

  /// Stream kind.
  final StreamKind kind;

  /// Codec name (may be `unknown` if ffprobe could not identify it).
  final String codec;

  /// Language tag when reported.
  final String? language;

  /// Title tag when reported.
  final String? title;

  /// Disposition `default` flag.
  final bool isDefault;

  /// Serializes to JSON.
  Map<String, Object?> toJson() => {
    'index': index,
    'kind': kind.name,
    'codec': codec,
    'language': language,
    'title': title,
    'isDefault': isDefault,
  };

  /// Parses [toJson] output. Throws [FormatException] on bad input.
  factory MediaStreamSummary.fromJson(Map<String, Object?> json) {
    return MediaStreamSummary(
      index: asInt(json['index'], 'stream.index'),
      kind: asEnum(StreamKind.values, json['kind'], 'stream.kind'),
      codec: asString(json['codec'], 'stream.codec'),
      language: asNullableString(json['language'], 'stream.language'),
      title: asNullableString(json['title'], 'stream.title'),
      isDefault: asBool(json['isDefault'], 'stream.isDefault', fallback: false),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is MediaStreamSummary &&
      other.index == index &&
      other.kind == kind &&
      other.codec == codec &&
      other.language == language &&
      other.title == title &&
      other.isDefault == isDefault;

  @override
  int get hashCode =>
      Object.hash(index, kind, codec, language, title, isDefault);

  @override
  String toString() => 'MediaStreamSummary($index ${kind.name} $codec)';
}

/// Everything probing established about one file.
///
/// [kind] is the classification the editor acts on. For
/// [MediaKind.image], [video] holds the still-image stream (ffprobe
/// reports images as video streams) and [duration] is normally null.
/// For [MediaKind.audio] with embedded cover art, the art is in
/// [coverArt], never in [video] — an MP3 is not a video.
class MediaProbe {
  /// Creates a probe result. Kind/stream consistency is enforced:
  /// video needs a video stream, audio needs an audio stream, image
  /// needs a visual stream; duration must not be negative.
  MediaProbe({
    required this.kind,
    this.containerFormat,
    this.duration,
    this.sizeBytes,
    this.bitRate,
    this.video,
    this.audio,
    this.coverArt,
    Iterable<MediaStreamSummary> streams = const [],
  }) : streams = List.unmodifiable(streams) {
    if (duration != null && duration!.isNegative) {
      throw ArgumentError.value(duration, 'duration', 'Must be >= 0');
    }
    if (sizeBytes != null && sizeBytes! < 0) {
      throw ArgumentError.value(sizeBytes, 'sizeBytes', 'Must be >= 0');
    }
    if (bitRate != null && bitRate! < 0) {
      throw ArgumentError.value(bitRate, 'bitRate', 'Must be >= 0');
    }
    switch (kind) {
      case MediaKind.video:
        if (video == null || video!.isAttachedPicture) {
          throw ArgumentError('A video probe needs a moving video stream');
        }
      case MediaKind.audio:
        if (audio == null) {
          throw ArgumentError('An audio probe needs an audio stream');
        }
        if (video != null && !video!.isAttachedPicture) {
          throw ArgumentError(
            'An audio probe must not carry a moving video stream; '
            'cover art belongs in coverArt',
          );
        }
      case MediaKind.image:
        if (video == null) {
          throw ArgumentError('An image probe needs a visual stream');
        }
    }
  }

  /// Classification: video / audio / image.
  final MediaKind kind;

  /// Container format name as ffprobe reports it (`mov,mp4,...`,
  /// `matroska,webm`, `mp3`, `png_pipe`, ...). Kept verbatim; it is
  /// a comma list of demuxer names, not a single extension.
  final String? containerFormat;

  /// Container duration. Null for still images and when ffprobe
  /// reports none — callers must not treat null as zero.
  final Duration? duration;

  /// File size in bytes when reported.
  final int? sizeBytes;

  /// Overall bit rate in bits/second when reported.
  final int? bitRate;

  /// Primary video stream (or the still-image stream for images).
  final VideoStreamInfo? video;

  /// Primary audio stream, if any.
  final AudioStreamInfo? audio;

  /// Embedded cover art for audio files, if any.
  final VideoStreamInfo? coverArt;

  /// Every stream in the container, in index order.
  final List<MediaStreamSummary> streams;

  /// True when there is moving video.
  bool get hasMovingVideo => kind == MediaKind.video && video != null;

  /// True when there is an audio stream.
  bool get hasAudio => audio != null;

  /// Display width (rotation applied) when there is a visual stream.
  int? get displayWidth => video?.displayWidth ?? coverArt?.displayWidth;

  /// Display height (rotation applied) when there is a visual stream.
  int? get displayHeight => video?.displayHeight ?? coverArt?.displayHeight;

  /// Number of subtitle streams (import warns; they are not imported
  /// as clips in this slice).
  int get subtitleCount =>
      streams.where((s) => s.kind == StreamKind.subtitle).length;

  /// Number of audio streams (multi-language files have several;
  /// only the primary is modelled in [audio]).
  int get audioStreamCount =>
      streams.where((s) => s.kind == StreamKind.audio).length;

  /// Serializes to JSON.
  Map<String, Object?> toJson() => {
    'kind': kind.name,
    'containerFormat': containerFormat,
    'durationUs': duration?.inMicroseconds,
    'sizeBytes': sizeBytes,
    'bitRate': bitRate,
    'video': video?.toJson(),
    'audio': audio?.toJson(),
    'coverArt': coverArt?.toJson(),
    'streams': [for (final s in streams) s.toJson()],
  };

  /// Parses [toJson] output. Throws [FormatException] on bad input.
  factory MediaProbe.fromJson(Map<String, Object?> json) {
    VideoStreamInfo? videoField(String name) {
      final raw = json[name];
      return raw == null ? null : VideoStreamInfo.fromJson(asMap(raw, name));
    }

    final rawAudio = json['audio'];
    return MediaProbe(
      kind: asEnum(MediaKind.values, json['kind'], 'probe.kind'),
      containerFormat: asNullableString(
        json['containerFormat'],
        'probe.containerFormat',
      ),
      duration: asNullableDuration(json['durationUs'], 'probe.durationUs'),
      sizeBytes: asNullableInt(json['sizeBytes'], 'probe.sizeBytes'),
      bitRate: asNullableInt(json['bitRate'], 'probe.bitRate'),
      video: videoField('video'),
      audio: rawAudio == null
          ? null
          : AudioStreamInfo.fromJson(asMap(rawAudio, 'probe.audio')),
      coverArt: videoField('coverArt'),
      streams: [
        for (final raw in asList(json['streams'] ?? const [], 'probe.streams'))
          MediaStreamSummary.fromJson(asMap(raw, 'probe.streams[]')),
      ],
    );
  }

  @override
  bool operator ==(Object other) =>
      other is MediaProbe &&
      other.kind == kind &&
      other.containerFormat == containerFormat &&
      other.duration == duration &&
      other.sizeBytes == sizeBytes &&
      other.bitRate == bitRate &&
      other.video == video &&
      other.audio == audio &&
      other.coverArt == coverArt &&
      listEquals(other.streams, streams);

  @override
  int get hashCode => Object.hash(
    kind,
    containerFormat,
    duration,
    sizeBytes,
    bitRate,
    video,
    audio,
    coverArt,
    Object.hashAll(streams),
  );

  @override
  String toString() =>
      'MediaProbe(${kind.name}, ${duration ?? 'no duration'}, '
      '${video ?? audio ?? ''})';
}

/// A media file the editor knows about: identity + probe result.
///
/// Immutable. [uri] is whatever the platform layer uses (file path,
/// content URI, security-scoped bookmark resolved to a path); this
/// package never opens it.
class ProbedMediaAsset {
  /// Creates a probed asset. [displayName] defaults to the last path
  /// segment of [uri] when empty.
  ProbedMediaAsset({
    required this.id,
    required this.uri,
    String displayName = '',
    required this.probe,
    this.fingerprint,
    this.importedAt,
  }) : displayName = displayName.isEmpty ? _baseName(uri) : displayName {
    if (id.isEmpty) throw ArgumentError.value(id, 'id', 'Must not be empty');
    if (uri.isEmpty) throw ArgumentError.value(uri, 'uri', 'Must not be empty');
  }

  /// Unique within the project/media bin; clips reference this id
  /// (same id space as core's `MediaAsset.id`).
  final String id;

  /// File path or URI of the original media.
  final String uri;

  /// Name shown in the media bin.
  final String displayName;

  /// Probe result for this file.
  final MediaProbe probe;

  /// Content identity for cache keys / duplicates, when known.
  final SourceFingerprint? fingerprint;

  /// When the user imported it (UTC), when recorded.
  final DateTime? importedAt;

  /// Shortcut for `probe.kind`.
  MediaKind get kind => probe.kind;

  /// Shortcut for `probe.duration` (null for images).
  Duration? get duration => probe.duration;

  /// Identity string for cache keys: the fingerprint when present,
  /// otherwise the uri (honest fallback — a moved file then misses
  /// the cache instead of serving a wrong entry).
  String get cacheIdentity => fingerprint?.canonical ?? 'uri:$uri';

  /// Whether a proxy is recommended for smooth editing: moving video
  /// whose long display side exceeds [longSideThreshold] (default
  /// 1920, i.e. above 1080p-class) or whose bit rate exceeds
  /// [bitRateThreshold] when given. Images/audio never need one.
  /// This is advice for the job planner, not a promise about device
  /// performance.
  bool needsProxy({int longSideThreshold = 1920, int? bitRateThreshold}) {
    final v = probe.video;
    if (!probe.hasMovingVideo || v == null) return false;
    if (v.longSide > longSideThreshold) return true;
    final rate = v.bitRate ?? probe.bitRate;
    if (bitRateThreshold != null && rate != null && rate > bitRateThreshold) {
      return true;
    }
    return false;
  }

  /// The map shape core's `MediaAsset.fromJson` expects, so the app
  /// layer can register this asset in a project without this package
  /// depending on core. [mode] is core's reference mode name
  /// (`linked` / `copied`); [proxyUri] is set once a proxy exists.
  /// Display (rotation-applied) dimensions are used, matching what
  /// the timeline canvas sees.
  Map<String, Object?> toCoreMediaJson({
    String mode = 'linked',
    String? proxyUri,
  }) {
    if (mode != 'linked' && mode != 'copied') {
      throw ArgumentError.value(mode, 'mode', "Must be 'linked' or 'copied'");
    }
    return {
      'id': id,
      'uri': uri,
      'kind': kind.name,
      'mode': mode,
      'durationUs': duration?.inMicroseconds,
      'width': probe.displayWidth,
      'height': probe.displayHeight,
      'proxyUri': proxyUri,
      'displayName': displayName,
    };
  }

  /// Returns a copy with the given fields replaced.
  /// Pass explicit null for [fingerprint]/[importedAt] to clear them.
  ProbedMediaAsset copyWith({
    String? id,
    String? uri,
    String? displayName,
    MediaProbe? probe,
    Object? fingerprint = unset,
    Object? importedAt = unset,
  }) {
    return ProbedMediaAsset(
      id: id ?? this.id,
      uri: uri ?? this.uri,
      displayName: displayName ?? this.displayName,
      probe: probe ?? this.probe,
      fingerprint: identical(fingerprint, unset)
          ? this.fingerprint
          : fingerprint as SourceFingerprint?,
      importedAt: identical(importedAt, unset)
          ? this.importedAt
          : importedAt as DateTime?,
    );
  }

  /// Serializes to JSON (this package's own shape, richer than core's).
  Map<String, Object?> toJson() => {
    'id': id,
    'uri': uri,
    'displayName': displayName,
    'probe': probe.toJson(),
    'fingerprint': fingerprint?.toJson(),
    'importedAt': importedAt?.toUtc().toIso8601String(),
  };

  /// Parses [toJson] output. Throws [FormatException] on bad input.
  factory ProbedMediaAsset.fromJson(Map<String, Object?> json) {
    final rawFingerprint = json['fingerprint'];
    return ProbedMediaAsset(
      id: asString(json['id'], 'asset.id'),
      uri: asString(json['uri'], 'asset.uri'),
      displayName: json['displayName'] == null
          ? ''
          : asString(json['displayName'], 'asset.displayName'),
      probe: MediaProbe.fromJson(asMap(json['probe'], 'asset.probe')),
      fingerprint: rawFingerprint == null
          ? null
          : SourceFingerprint.fromJson(
              asMap(rawFingerprint, 'asset.fingerprint'),
            ),
      importedAt: asNullableDateTime(json['importedAt'], 'asset.importedAt'),
    );
  }

  static String _baseName(String uri) {
    final trimmed = uri.replaceAll('\\', '/');
    final slash = trimmed.lastIndexOf('/');
    final name = slash >= 0 ? trimmed.substring(slash + 1) : trimmed;
    return name.isEmpty ? uri : name;
  }

  @override
  bool operator ==(Object other) =>
      other is ProbedMediaAsset &&
      other.id == id &&
      other.uri == uri &&
      other.displayName == displayName &&
      other.probe == probe &&
      other.fingerprint == fingerprint &&
      other.importedAt == importedAt;

  @override
  int get hashCode =>
      Object.hash(id, uri, displayName, probe, fingerprint, importedAt);

  @override
  String toString() => 'ProbedMediaAsset($id, ${kind.name}, $displayName)';
}
