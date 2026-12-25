/// Thumbnail / waveform / proxy job model and planner.
///
/// A [MediaJob] is a unit of derived-media work the platform/FFmpeg
/// layer executes; this package owns the spec, the state machine,
/// de-duplication identity, and the decision of *which* jobs an asset
/// needs. Execution, progress callbacks from FFmpeg, and writing the
/// output file are platform concerns — a job reaching
/// [MediaJobStatus.succeeded] here only records that the platform
/// layer reported success with an output uri.
library;

import 'media_asset.dart';
import 'stable_hash.dart';

/// Kind of derived media a job produces.
enum MediaJobKind { thumbnail, waveform, proxy }

/// Lifecycle of a [MediaJob].
enum MediaJobStatus { queued, running, succeeded, failed, cancelled }

/// Scheduling priority. Higher runs first; ties break by creation
/// order in the queue (the queue itself is the app layer's).
enum MediaJobPriority { low, normal, high }

/// Image format for thumbnails.
enum ThumbnailFormat { jpeg, png }

/// What a job should produce. Sealed: exactly the three specs below,
/// each with a [canonical] string that feeds the cache key — same
/// asset + same canonical spec = same derived file, always.
sealed class MediaJobSpec {
  /// Base constructor for specs.
  const MediaJobSpec();

  /// Which kind of job this spec describes.
  MediaJobKind get kind;

  /// Stable canonical description for cache keys / de-duplication.
  /// Changing any output-affecting parameter changes this string;
  /// that is the contract the cache relies on.
  String get canonical;

  /// Serializes to JSON (includes a `kind` discriminator).
  Map<String, Object?> toJson();

  /// Parses [toJson] output. Throws [FormatException] on bad input.
  static MediaJobSpec fromJson(Map<String, Object?> json) {
    return switch (json['kind']) {
      'thumbnail' => ThumbnailSpec.fromJson(json),
      'waveform' => WaveformSpec.fromJson(json),
      'proxy' => ProxySpec.fromJson(json),
      _ => throw FormatException(
        'Unknown media job spec kind: ${json['kind']}',
      ),
    };
  }
}

int _intField(Map<String, Object?> json, String field, {int? fallback}) {
  final value = json[field];
  if (value is int) return value;
  if (value is double && value == value.roundToDouble()) return value.toInt();
  if (value == null && fallback != null) return fallback;
  throw FormatException('Field "$field" must be an integer, got: $value');
}

String _stringField(Map<String, Object?> json, String field) {
  final value = json[field];
  if (value is String) return value;
  throw FormatException('Field "$field" must be a string, got: $value');
}

/// One thumbnail frame at [time] (zero for still images), scaled to
/// fit within [maxWidth]x[maxHeight] preserving aspect, rotation
/// applied. The platform layer must not upscale beyond the source.
class ThumbnailSpec extends MediaJobSpec {
  /// Creates a thumbnail spec.
  ThumbnailSpec({
    this.time = Duration.zero,
    this.maxWidth = 320,
    this.maxHeight = 320,
    this.format = ThumbnailFormat.jpeg,
    this.quality = 80,
  }) {
    if (time.isNegative) {
      throw ArgumentError.value(time, 'time', 'Must be >= 0');
    }
    if (maxWidth <= 0 || maxHeight <= 0) {
      throw ArgumentError('Thumbnail bounds must be positive');
    }
    if (quality < 1 || quality > 100) {
      throw ArgumentError.value(quality, 'quality', 'Must be within 1..100');
    }
  }

  /// Source time of the frame.
  final Duration time;

  /// Maximum output width in pixels.
  final int maxWidth;

  /// Maximum output height in pixels.
  final int maxHeight;

  /// Output image format.
  final ThumbnailFormat format;

  /// Encoder quality 1..100 (jpeg; ignored for png but still part of
  /// identity only when format is jpeg — see [canonical]).
  final int quality;

  @override
  MediaJobKind get kind => MediaJobKind.thumbnail;

  @override
  String get canonical =>
      'thumb:t=${time.inMilliseconds}ms'
      ':${maxWidth}x$maxHeight:${format.name}'
      '${format == ThumbnailFormat.jpeg ? ':q$quality' : ''}';

  @override
  Map<String, Object?> toJson() => {
    'kind': kind.name,
    'timeUs': time.inMicroseconds,
    'maxWidth': maxWidth,
    'maxHeight': maxHeight,
    'format': format.name,
    'quality': quality,
  };

  /// Parses [toJson] output.
  factory ThumbnailSpec.fromJson(Map<String, Object?> json) {
    final formatName = _stringField(json, 'format');
    final format = ThumbnailFormat.values
        .where((f) => f.name == formatName)
        .firstOrNull;
    if (format == null) {
      throw FormatException('Unknown thumbnail format: $formatName');
    }
    return ThumbnailSpec(
      time: Duration(microseconds: _intField(json, 'timeUs', fallback: 0)),
      maxWidth: _intField(json, 'maxWidth', fallback: 320),
      maxHeight: _intField(json, 'maxHeight', fallback: 320),
      format: format,
      quality: _intField(json, 'quality', fallback: 80),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is ThumbnailSpec &&
      other.time == time &&
      other.maxWidth == maxWidth &&
      other.maxHeight == maxHeight &&
      other.format == format &&
      other.quality == quality;

  @override
  int get hashCode => Object.hash(time, maxWidth, maxHeight, format, quality);

  @override
  String toString() => 'ThumbnailSpec($canonical)';
}

/// Waveform peaks for timeline display: [bucketsPerSecond] min/max
/// peak pairs per second of audio. The output format (binary peaks
/// file) is the platform layer's; the bucket rate is the identity.
class WaveformSpec extends MediaJobSpec {
  /// Creates a waveform spec. [bucketsPerSecond] within 1..1000.
  WaveformSpec({this.bucketsPerSecond = 100, this.stereo = false}) {
    if (bucketsPerSecond < 1 || bucketsPerSecond > 1000) {
      throw ArgumentError.value(
        bucketsPerSecond,
        'bucketsPerSecond',
        'Must be within 1..1000',
      );
    }
  }

  /// Peak buckets per second of audio.
  final int bucketsPerSecond;

  /// Separate left/right peaks instead of a mono mixdown.
  final bool stereo;

  /// Bucket count for [duration] (at least 1 for any real audio).
  int bucketCountFor(Duration duration) {
    final count = (duration.inMicroseconds / 1000000 * bucketsPerSecond).ceil();
    return count < 1 ? 1 : count;
  }

  @override
  MediaJobKind get kind => MediaJobKind.waveform;

  @override
  String get canonical =>
      'wave:${bucketsPerSecond}bps:${stereo ? 'stereo' : 'mono'}';

  @override
  Map<String, Object?> toJson() => {
    'kind': kind.name,
    'bucketsPerSecond': bucketsPerSecond,
    'stereo': stereo,
  };

  /// Parses [toJson] output.
  factory WaveformSpec.fromJson(Map<String, Object?> json) {
    final stereo = json['stereo'];
    if (stereo != null && stereo is! bool) {
      throw FormatException('Field "stereo" must be a bool, got: $stereo');
    }
    return WaveformSpec(
      bucketsPerSecond: _intField(json, 'bucketsPerSecond', fallback: 100),
      stereo: stereo as bool? ?? false,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is WaveformSpec &&
      other.bucketsPerSecond == bucketsPerSecond &&
      other.stereo == stereo;

  @override
  int get hashCode => Object.hash(bucketsPerSecond, stereo);

  @override
  String toString() => 'WaveformSpec($canonical)';
}

/// Proxy video for smooth editing of heavy sources. Export always
/// uses the original, never the proxy (blueprint rule); the proxy is
/// a preview-only stand-in with the same duration, frame rate,
/// rotation-applied orientation and audio.
class ProxySpec extends MediaJobSpec {
  /// Creates a proxy spec. [maxLongSide] is the longest display side
  /// of the proxy; it must be even (H.264 macroblock alignment) and
  /// at least 160.
  ProxySpec({
    this.maxLongSide = 960,
    this.videoBitRateKbps = 2500,
    this.audioBitRateKbps = 128,
    this.codec = 'h264',
  }) {
    if (maxLongSide < 160 || maxLongSide.isOdd) {
      throw ArgumentError.value(
        maxLongSide,
        'maxLongSide',
        'Must be even and >= 160',
      );
    }
    if (videoBitRateKbps <= 0 || audioBitRateKbps < 0) {
      throw ArgumentError(
        'Proxy bit rates must be positive '
        '(audio may be 0 for a silent proxy)',
      );
    }
    if (codec.isEmpty) {
      throw ArgumentError.value(codec, 'codec', 'Must not be empty');
    }
  }

  /// Longest display side of the proxy in pixels.
  final int maxLongSide;

  /// Video bit rate target in kbit/s.
  final int videoBitRateKbps;

  /// Audio bit rate target in kbit/s (0 = no audio in proxy).
  final int audioBitRateKbps;

  /// Proxy video codec (`h264` by default: decodes everywhere).
  final String codec;

  /// Output dimensions for a source with display size
  /// [displayWidth]x[displayHeight]: scaled down to [maxLongSide],
  /// never upscaled, both sides even and >= 2.
  ({int width, int height}) outputSize(int displayWidth, int displayHeight) {
    if (displayWidth <= 0 || displayHeight <= 0) {
      throw ArgumentError('Source dimensions must be positive');
    }
    final longSide = displayWidth > displayHeight
        ? displayWidth
        : displayHeight;
    final scale = longSide > maxLongSide ? maxLongSide / longSide : 1.0;
    int even(double value) {
      final rounded = (value / 2).round() * 2;
      return rounded < 2 ? 2 : rounded;
    }

    return (
      width: even(displayWidth * scale),
      height: even(displayHeight * scale),
    );
  }

  @override
  MediaJobKind get kind => MediaJobKind.proxy;

  @override
  String get canonical =>
      'proxy:${maxLongSide}:v${videoBitRateKbps}k:a${audioBitRateKbps}k:$codec';

  @override
  Map<String, Object?> toJson() => {
    'kind': kind.name,
    'maxLongSide': maxLongSide,
    'videoBitRateKbps': videoBitRateKbps,
    'audioBitRateKbps': audioBitRateKbps,
    'codec': codec,
  };

  /// Parses [toJson] output.
  factory ProxySpec.fromJson(Map<String, Object?> json) {
    return ProxySpec(
      maxLongSide: _intField(json, 'maxLongSide', fallback: 960),
      videoBitRateKbps: _intField(json, 'videoBitRateKbps', fallback: 2500),
      audioBitRateKbps: _intField(json, 'audioBitRateKbps', fallback: 128),
      codec: json['codec'] == null ? 'h264' : _stringField(json, 'codec'),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is ProxySpec &&
      other.maxLongSide == maxLongSide &&
      other.videoBitRateKbps == videoBitRateKbps &&
      other.audioBitRateKbps == audioBitRateKbps &&
      other.codec == codec;

  @override
  int get hashCode =>
      Object.hash(maxLongSide, videoBitRateKbps, audioBitRateKbps, codec);

  @override
  String toString() => 'ProxySpec($canonical)';
}

/// One derived-media job. Immutable; transitions return new jobs and
/// throw [StateError] on illegal moves (a succeeded job cannot be
/// cancelled, progress cannot go backwards, failure needs a reason).
class MediaJob {
  /// Creates a job, normally [MediaJobStatus.queued] via
  /// [MediaJob.queued]; the full constructor exists for persistence
  /// round-trips and validates status/field consistency.
  MediaJob({
    required this.id,
    required this.assetId,
    required this.spec,
    this.status = MediaJobStatus.queued,
    this.priority = MediaJobPriority.normal,
    this.progress = 0,
    this.outputUri,
    this.errorMessage,
    this.attempts = 0,
    required this.createdAt,
    this.updatedAt,
  }) {
    if (id.isEmpty) throw ArgumentError.value(id, 'id', 'Must not be empty');
    if (assetId.isEmpty) {
      throw ArgumentError.value(assetId, 'assetId', 'Must not be empty');
    }
    if (progress < 0 || progress > 1 || !progress.isFinite) {
      throw ArgumentError.value(progress, 'progress', 'Must be within 0..1');
    }
    if (attempts < 0) {
      throw ArgumentError.value(attempts, 'attempts', 'Must be >= 0');
    }
    if (status == MediaJobStatus.succeeded &&
        (outputUri == null || outputUri!.isEmpty)) {
      throw ArgumentError('A succeeded job must record its outputUri');
    }
    if (status == MediaJobStatus.failed &&
        (errorMessage == null || errorMessage!.isEmpty)) {
      throw ArgumentError('A failed job must record an errorMessage');
    }
  }

  /// A fresh queued job.
  factory MediaJob.queued({
    required String id,
    required String assetId,
    required MediaJobSpec spec,
    MediaJobPriority priority = MediaJobPriority.normal,
    required DateTime createdAt,
  }) {
    return MediaJob(
      id: id,
      assetId: assetId,
      spec: spec,
      priority: priority,
      createdAt: createdAt.toUtc(),
      updatedAt: createdAt.toUtc(),
    );
  }

  /// Unique job id (caller-minted, e.g. from the cache key).
  final String id;

  /// Asset this job derives from ([ProbedMediaAsset.id]).
  final String assetId;

  /// What to produce.
  final MediaJobSpec spec;

  /// Current lifecycle status.
  final MediaJobStatus status;

  /// Scheduling priority.
  final MediaJobPriority priority;

  /// Completion fraction 0..1 (1 when succeeded).
  final double progress;

  /// Produced file, once succeeded.
  final String? outputUri;

  /// Honest failure reason, once failed.
  final String? errorMessage;

  /// How many times execution has started.
  final int attempts;

  /// Creation time (UTC).
  final DateTime createdAt;

  /// Last transition time (UTC), when recorded.
  final DateTime? updatedAt;

  /// Shortcut for `spec.kind`.
  MediaJobKind get kind => spec.kind;

  /// True in a terminal state (succeeded / failed / cancelled).
  bool get isTerminal =>
      status == MediaJobStatus.succeeded ||
      status == MediaJobStatus.failed ||
      status == MediaJobStatus.cancelled;

  /// De-duplication identity within one asset: same spec = same job.
  String get dedupeKey => '$assetId|${spec.canonical}';

  MediaJob _copy({
    MediaJobStatus? status,
    double? progress,
    Object? outputUri = _unset,
    Object? errorMessage = _unset,
    int? attempts,
    DateTime? updatedAt,
  }) {
    return MediaJob(
      id: id,
      assetId: assetId,
      spec: spec,
      status: status ?? this.status,
      priority: priority,
      progress: progress ?? this.progress,
      outputUri: identical(outputUri, _unset)
          ? this.outputUri
          : outputUri as String?,
      errorMessage: identical(errorMessage, _unset)
          ? this.errorMessage
          : errorMessage as String?,
      attempts: attempts ?? this.attempts,
      createdAt: createdAt,
      updatedAt: updatedAt?.toUtc() ?? this.updatedAt,
    );
  }

  /// queued -> running. Increments [attempts], resets progress.
  MediaJob start({required DateTime now}) {
    if (status != MediaJobStatus.queued) {
      throw StateError('Cannot start a ${status.name} job ($id)');
    }
    return _copy(
      status: MediaJobStatus.running,
      progress: 0,
      attempts: attempts + 1,
      errorMessage: null,
      updatedAt: now,
    );
  }

  /// Records progress while running. Progress must not go backwards
  /// (FFmpeg estimates can jitter; the platform layer clamps, this
  /// model refuses to lie about it).
  MediaJob reportProgress(double value, {required DateTime now}) {
    if (status != MediaJobStatus.running) {
      throw StateError('Cannot report progress on a ${status.name} job ($id)');
    }
    if (value < progress || value > 1 || !value.isFinite) {
      throw ArgumentError.value(
        value,
        'value',
        'Progress must be within $progress..1',
      );
    }
    return _copy(progress: value, updatedAt: now);
  }

  /// running -> succeeded with the produced [outputUri].
  MediaJob succeed(String outputUri, {required DateTime now}) {
    if (status != MediaJobStatus.running) {
      throw StateError('Cannot succeed a ${status.name} job ($id)');
    }
    if (outputUri.isEmpty) {
      throw ArgumentError.value(outputUri, 'outputUri', 'Must not be empty');
    }
    return _copy(
      status: MediaJobStatus.succeeded,
      progress: 1,
      outputUri: outputUri,
      errorMessage: null,
      updatedAt: now,
    );
  }

  /// running (or queued) -> failed with an honest [message].
  MediaJob fail(String message, {required DateTime now}) {
    if (status != MediaJobStatus.running && status != MediaJobStatus.queued) {
      throw StateError('Cannot fail a ${status.name} job ($id)');
    }
    if (message.isEmpty) {
      throw ArgumentError.value(message, 'message', 'Must not be empty');
    }
    return _copy(
      status: MediaJobStatus.failed,
      errorMessage: message,
      updatedAt: now,
    );
  }

  /// queued/running -> cancelled. Terminal jobs cannot be cancelled;
  /// cancelling a running job is a request the platform layer must
  /// also honour by stopping FFmpeg — this only records the state.
  MediaJob cancel({required DateTime now}) {
    if (isTerminal) {
      throw StateError('Cannot cancel a ${status.name} job ($id)');
    }
    return _copy(status: MediaJobStatus.cancelled, updatedAt: now);
  }

  /// failed/cancelled -> queued for another attempt.
  MediaJob retry({required DateTime now}) {
    if (status != MediaJobStatus.failed && status != MediaJobStatus.cancelled) {
      throw StateError('Cannot retry a ${status.name} job ($id)');
    }
    return _copy(
      status: MediaJobStatus.queued,
      progress: 0,
      errorMessage: null,
      outputUri: null,
      updatedAt: now,
    );
  }

  /// Serializes to JSON.
  Map<String, Object?> toJson() => {
    'id': id,
    'assetId': assetId,
    'spec': spec.toJson(),
    'status': status.name,
    'priority': priority.name,
    'progress': progress,
    'outputUri': outputUri,
    'errorMessage': errorMessage,
    'attempts': attempts,
    'createdAt': createdAt.toUtc().toIso8601String(),
    'updatedAt': updatedAt?.toUtc().toIso8601String(),
  };

  /// Parses [toJson] output. Throws [FormatException] on bad input.
  factory MediaJob.fromJson(Map<String, Object?> json) {
    T enumField<T extends Enum>(List<T> values, String field, T fallback) {
      final raw = json[field];
      if (raw == null) return fallback;
      for (final value in values) {
        if (value.name == raw) return value;
      }
      throw FormatException('Field "$field" has unknown value: $raw');
    }

    final rawSpec = json['spec'];
    if (rawSpec is! Map) {
      throw const FormatException('Field "spec" must be an object');
    }
    final rawProgress = json['progress'];
    final createdAt = DateTime.tryParse(_stringField(json, 'createdAt'));
    if (createdAt == null) {
      throw FormatException(
        'Field "createdAt" is not ISO-8601: ${json['createdAt']}',
      );
    }
    final rawUpdated = json['updatedAt'];
    return MediaJob(
      id: _stringField(json, 'id'),
      assetId: _stringField(json, 'assetId'),
      spec: MediaJobSpec.fromJson(
        rawSpec.map((k, v) => MapEntry(k.toString(), v)),
      ),
      status: enumField(MediaJobStatus.values, 'status', MediaJobStatus.queued),
      priority: enumField(
        MediaJobPriority.values,
        'priority',
        MediaJobPriority.normal,
      ),
      progress: rawProgress is num ? rawProgress.toDouble() : 0,
      outputUri: json['outputUri'] as String?,
      errorMessage: json['errorMessage'] as String?,
      attempts: _intField(json, 'attempts', fallback: 0),
      createdAt: createdAt.toUtc(),
      updatedAt: rawUpdated is String
          ? DateTime.tryParse(rawUpdated)?.toUtc()
          : null,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is MediaJob &&
      other.id == id &&
      other.assetId == assetId &&
      other.spec == spec &&
      other.status == status &&
      other.priority == priority &&
      other.progress == progress &&
      other.outputUri == outputUri &&
      other.errorMessage == errorMessage &&
      other.attempts == attempts &&
      other.createdAt == createdAt &&
      other.updatedAt == updatedAt;

  @override
  int get hashCode => Object.hash(
    id,
    assetId,
    spec,
    status,
    priority,
    progress,
    outputUri,
    errorMessage,
    attempts,
    createdAt,
    updatedAt,
  );

  @override
  String toString() =>
      'MediaJob($id, ${kind.name}, ${status.name}, asset $assetId)';
}

const Object _unset = Object();

/// Decides which derived-media jobs an asset needs, and removes
/// duplicates. Pure logic: given the same asset and options it
/// always plans the same jobs (ids are derived from asset id + spec,
/// so re-planning after a restart de-duplicates against persisted
/// jobs instead of piling up copies).
abstract final class MediaJobPlanner {
  /// Plans jobs for [asset]:
  ///
  /// - thumbnail: video (at [thumbnailTime], clamped inside the
  ///   duration) and image assets; audio only via its cover art when
  ///   [thumbnailCoverArt] is true.
  /// - waveform: any asset with an audio stream.
  /// - proxy: video only, when [ProbedMediaAsset.needsProxy] says so
  ///   (or [forceProxy]).
  ///
  /// [existing] jobs with the same dedupe key are not re-planned,
  /// whatever their status — a failed job is retried explicitly, not
  /// silently duplicated.
  static List<MediaJob> planForAsset(
    ProbedMediaAsset asset, {
    required DateTime now,
    Duration thumbnailTime = const Duration(seconds: 1),
    ThumbnailSpec? thumbnailSpec,
    WaveformSpec? waveformSpec,
    ProxySpec? proxySpec,
    bool thumbnailCoverArt = true,
    bool forceProxy = false,
    int proxyLongSideThreshold = 1920,
    Iterable<MediaJob> existing = const [],
  }) {
    final specs = <MediaJobSpec>[];
    final probe = asset.probe;

    final wantsThumbnail =
        probe.kind == MediaKind.video ||
        probe.kind == MediaKind.image ||
        (thumbnailCoverArt && probe.coverArt != null);
    if (wantsThumbnail) {
      var time = thumbnailSpec?.time ?? thumbnailTime;
      final duration = probe.duration;
      if (probe.kind != MediaKind.video || duration == null) {
        time = Duration.zero;
      } else if (time >= duration) {
        // Last frame territory: step back so the seek lands on a
        // real frame instead of past the end.
        time = duration > const Duration(milliseconds: 100)
            ? duration - const Duration(milliseconds: 100)
            : Duration.zero;
      }
      final base = thumbnailSpec ?? ThumbnailSpec();
      specs.add(
        ThumbnailSpec(
          time: time,
          maxWidth: base.maxWidth,
          maxHeight: base.maxHeight,
          format: base.format,
          quality: base.quality,
        ),
      );
    }

    if (probe.hasAudio) {
      specs.add(waveformSpec ?? WaveformSpec());
    }

    if (probe.hasMovingVideo &&
        (forceProxy ||
            asset.needsProxy(longSideThreshold: proxyLongSideThreshold))) {
      specs.add(proxySpec ?? ProxySpec());
    }

    final existingKeys = {for (final job in existing) job.dedupeKey};
    final planned = <MediaJob>[];
    final seen = <String>{};
    for (final spec in specs) {
      final key = '${asset.id}|${spec.canonical}';
      if (existingKeys.contains(key) || !seen.add(key)) continue;
      planned.add(
        MediaJob.queued(
          id:
              'job-${asset.id}-${spec.kind.name}-'
              '${stableHashHex(spec.canonical).substring(0, 8)}',
          assetId: asset.id,
          spec: spec,
          priority: spec.kind == MediaJobKind.thumbnail
              ? MediaJobPriority.high
              : MediaJobPriority.normal,
          createdAt: now,
        ),
      );
    }
    return planned;
  }

  /// Evenly spaced filmstrip thumbnail times across [duration]:
  /// [count] frames centred in equal slices, so none lands exactly
  /// on the first or last frame. Returns empty for zero duration.
  static List<Duration> filmstripTimes(Duration duration, int count) {
    if (count <= 0) {
      throw ArgumentError.value(count, 'count', 'Must be > 0');
    }
    if (duration <= Duration.zero) return const [];
    return [
      for (var i = 0; i < count; i++)
        Duration(
          microseconds: (duration.inMicroseconds * (i + 0.5) / count).round(),
        ),
    ];
  }
}
