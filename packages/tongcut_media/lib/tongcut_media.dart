/// TongCut media layer: the pure-Dart logic around probing and
/// derived media (blueprint slice S5).
///
/// Zero platform dependencies and zero pub dependencies. The
/// platform/FFmpeg layer runs ffprobe and executes jobs; the gallery
/// / file picker is platform UI. This package owns:
///
/// - **Model:** [ProbedMediaAsset], [MediaProbe], [VideoStreamInfo],
///   [AudioStreamInfo] — kind, duration, dimensions (rotation
///   applied), fps, codecs, HDR/VFR flags. Emits core's
///   `MediaAsset` JSON shape without depending on core.
/// - **Probe parsing:** [FfprobeParser] turns
///   `ffprobe -show_format -show_streams -of json` output into a
///   [MediaProbe], classifying video/audio/image (cover art is not
///   video, animated gif/webp is), with honest [ProbeException]s.
/// - **Jobs:** [MediaJob] + [ThumbnailSpec] / [WaveformSpec] /
///   [ProxySpec] state machine and [MediaJobPlanner] (which jobs an
///   asset needs, de-duplicated, filmstrip times).
/// - **Cache:** [MediaCacheKey] (stable, filesystem-safe names) and
///   [MediaCache] LRU eviction with pinning, expiry and capacity
///   honesty.
/// - **Import validation:** [ImportValidator] extension + probe
///   gates with user-honest errors and warnings.
library;

export 'src/cache.dart';
export 'src/ffprobe.dart';
export 'src/import_validation.dart';
export 'src/jobs.dart';
export 'src/media_asset.dart';
