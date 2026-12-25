/// Proxy-media editing for low-end devices.
///
/// A proxy is a small stand-in for a heavy source: same duration,
/// same orientation, capped frame rate, far fewer pixels. Preview
/// uses the proxy when one is ready; export always uses the original
/// full-resolution source. That split is enforced here, not left to
/// UI convention.
library;

/// Device performance class (blueprint section 6).
enum DeviceClass { lowEnd, mid, highEnd, desktop }

/// Proxy lifecycle for one source.
enum ProxyStatus { missing, generating, ready, stale, failed }

/// Encoders allowed for proxy generation. GPL encoders are refused:
/// TongCut ships an LGPL FFmpeg (docs/LICENCES.md).
const Set<String> kAllowedProxyEncoders = {
  'mpeg4',
  'libopenh264',
  'h264_mediacodec',
  'h264_videotoolbox',
  'h264_nvenc',
  'h264_qsv',
  'h264_vaapi',
};

/// GPL encoders that must never be selected.
const Set<String> kRefusedGplEncoders = {'libx264', 'libx265'};

/// A probed source clip (display dimensions, rotation applied).
class SourceMedia {
  /// Creates a source description; values are validated.
  SourceMedia({
    required this.id,
    required this.uri,
    required this.width,
    required this.height,
    required this.fps,
    required this.durationSeconds,
    required this.fingerprint,
    this.hasAudio = true,
  }) {
    if (id.isEmpty || uri.isEmpty) {
      throw ArgumentError('Source id and uri must not be empty');
    }
    if (width <= 0 || height <= 0) {
      throw ArgumentError('Source dimensions must be positive');
    }
    if (fps <= 0 || !fps.isFinite) {
      throw ArgumentError.value(fps, 'fps', 'Must be positive');
    }
    if (durationSeconds <= 0 || !durationSeconds.isFinite) {
      throw ArgumentError.value(durationSeconds, 'durationSeconds', '> 0');
    }
    if (fingerprint.isEmpty) {
      throw ArgumentError('Source fingerprint must not be empty');
    }
  }

  /// Asset id.
  final String id;

  /// Original full-resolution file uri/path.
  final String uri;

  /// Display width in pixels.
  final int width;

  /// Display height in pixels.
  final int height;

  /// Frame rate.
  final double fps;

  /// Duration in seconds.
  final double durationSeconds;

  /// Content fingerprint; a changed source makes its proxy stale.
  final String fingerprint;

  /// Whether the source has an audio stream.
  final bool hasAudio;

  /// Longest display side.
  int get longSide => width > height ? width : height;

  /// Pixels per frame.
  int get pixels => width * height;

  /// True for 4K-class sources (long side >= 3840).
  bool get is4kClass => longSide >= 3840;
}

/// What proxy to build for one source on one device class.
class ProxyPlan {
  /// Creates a plan (normally via [ProxyPolicy.decide]).
  const ProxyPlan({
    required this.sourceId,
    required this.outputWidth,
    required this.outputHeight,
    required this.maxLongSide,
    required this.fpsCap,
    required this.videoBitrateKbps,
    required this.audioBitrateKbps,
  });

  /// Source asset id.
  final String sourceId;

  /// Proxy width (even, never upscaled).
  final int outputWidth;

  /// Proxy height (even, never upscaled).
  final int outputHeight;

  /// Long-side cap the plan was built with.
  final int maxLongSide;

  /// Frame-rate cap for the proxy.
  final double fpsCap;

  /// Video bitrate target, kbit/s.
  final int videoBitrateKbps;

  /// Audio bitrate target, kbit/s (0 = silent proxy).
  final int audioBitrateKbps;

  /// Proxy pixels per frame.
  int get pixels => outputWidth * outputHeight;

  /// Proxy pixels as a fraction of [source] pixels (0..1).
  double pixelRatio(SourceMedia source) => pixels / source.pixels;

  /// Estimated proxy file size in bytes for [durationSeconds].
  int estimatedBytes(double durationSeconds) =>
      ((videoBitrateKbps + audioBitrateKbps) * 1000 / 8 * durationSeconds)
          .round();
}

/// Decision for one source: proxy or not, why, and the plan.
class ProxyDecision {
  /// Creates a decision.
  const ProxyDecision({
    required this.needsProxy,
    required this.reasons,
    required this.plan,
  });

  /// Whether a proxy should be generated.
  final bool needsProxy;

  /// Human-honest reasons (empty when no proxy is needed).
  final List<String> reasons;

  /// The plan when [needsProxy], else null.
  final ProxyPlan? plan;
}

/// Per-device-class proxy policy.
class ProxyPolicy {
  /// Creates a policy.
  const ProxyPolicy({
    required this.deviceClass,
    required this.maxLongSide,
    required this.fpsCap,
    required this.videoBitrateKbps,
    this.audioBitrateKbps = 128,
  });

  /// Policy for a device class. Low-end defaults to a 720-long-side,
  /// 30 fps proxy (blueprint: preview 720p on 3-4 GB RAM phones).
  factory ProxyPolicy.forDevice(DeviceClass deviceClass) {
    return switch (deviceClass) {
      DeviceClass.lowEnd => const ProxyPolicy(
          deviceClass: DeviceClass.lowEnd,
          maxLongSide: 720,
          fpsCap: 30,
          videoBitrateKbps: 1500,
        ),
      DeviceClass.mid => const ProxyPolicy(
          deviceClass: DeviceClass.mid,
          maxLongSide: 960,
          fpsCap: 30,
          videoBitrateKbps: 2500,
        ),
      DeviceClass.highEnd => const ProxyPolicy(
          deviceClass: DeviceClass.highEnd,
          maxLongSide: 1280,
          fpsCap: 60,
          videoBitrateKbps: 4000,
        ),
      DeviceClass.desktop => const ProxyPolicy(
          deviceClass: DeviceClass.desktop,
          maxLongSide: 1280,
          fpsCap: 60,
          videoBitrateKbps: 4000,
        ),
    };
  }

  /// Device class this policy serves.
  final DeviceClass deviceClass;

  /// Longest proxy side in pixels (even).
  final int maxLongSide;

  /// Proxy frame-rate cap.
  final double fpsCap;

  /// Video bitrate target, kbit/s.
  final int videoBitrateKbps;

  /// Audio bitrate target, kbit/s.
  final int audioBitrateKbps;

  /// Decides whether [source] needs a proxy on this device.
  /// [force] always plans one (user explicitly enabled proxies).
  ProxyDecision decide(SourceMedia source, {bool force = false}) {
    final reasons = <String>[];
    if (source.longSide > maxLongSide) {
      reasons.add(
        'source long side ${source.longSide}px exceeds '
        '${deviceClass.name} preview cap ${maxLongSide}px',
      );
    }
    if (source.fps > fpsCap) {
      reasons.add(
        'source ${source.fps} fps exceeds ${deviceClass.name} '
        'preview cap $fpsCap fps',
      );
    }
    if (force && reasons.isEmpty) reasons.add('proxy forced by user setting');
    if (reasons.isEmpty) {
      return const ProxyDecision(
        needsProxy: false,
        reasons: [],
        plan: null,
      );
    }
    final scale =
        source.longSide > maxLongSide ? maxLongSide / source.longSide : 1.0;
    int even(double value) {
      // Floor to even so the proxy never exceeds the cap or the
      // source aspect (405 -> 404, not 406).
      final floored = (value / 2).floor() * 2;
      return floored < 2 ? 2 : floored;
    }

    return ProxyDecision(
      needsProxy: true,
      reasons: reasons,
      plan: ProxyPlan(
        sourceId: source.id,
        outputWidth: even(source.width * scale),
        outputHeight: even(source.height * scale),
        maxLongSide: maxLongSide,
        fpsCap: fpsCap,
        videoBitrateKbps: videoBitrateKbps,
        audioBitrateKbps: source.hasAudio ? audioBitrateKbps : 0,
      ),
    );
  }
}

/// Builds FFmpeg arguments that generate the proxy for [source].
///
/// The caller runs FFmpeg (bundled LGPL build in the app; system
/// FFmpeg in tool/proxy_perf.dart). GPL encoders are refused.
List<String> proxyFfmpegArgs({
  required SourceMedia source,
  required ProxyPlan plan,
  required String proxyUri,
  String encoder = 'mpeg4',
}) {
  if (kRefusedGplEncoders.contains(encoder)) {
    throw ArgumentError.value(
      encoder,
      'encoder',
      'GPL encoder refused; TongCut ships LGPL FFmpeg',
    );
  }
  if (!kAllowedProxyEncoders.contains(encoder)) {
    throw ArgumentError.value(encoder, 'encoder', 'Unknown proxy encoder');
  }
  if (plan.sourceId != source.id) {
    throw ArgumentError('Plan is for ${plan.sourceId}, not ${source.id}');
  }
  if (proxyUri.isEmpty || proxyUri == source.uri) {
    throw ArgumentError('Proxy uri must differ from the source uri');
  }
  final filters = <String>[
    'scale=${plan.outputWidth}:${plan.outputHeight}:flags=bilinear',
    if (source.fps > plan.fpsCap) 'fps=${_trimNum(plan.fpsCap)}',
    'format=yuv420p',
  ];
  return [
    '-y',
    '-i',
    source.uri,
    '-vf',
    filters.join(','),
    '-c:v',
    encoder,
    '-b:v',
    '${plan.videoBitrateKbps}k',
    if (source.hasAudio && plan.audioBitrateKbps > 0) ...[
      '-c:a',
      'aac',
      '-b:a',
      '${plan.audioBitrateKbps}k',
    ] else
      '-an',
    '-movflags',
    '+faststart',
    proxyUri,
  ];
}

String _trimNum(double value) =>
    value == value.roundToDouble() ? '${value.round()}' : '$value';

/// Record of a generated (or attempted) proxy for one source.
class ProxyRecord {
  /// Creates a record.
  const ProxyRecord({
    required this.sourceId,
    required this.sourceFingerprint,
    required this.proxyUri,
    required this.status,
    this.width = 0,
    this.height = 0,
    this.fps = 0,
    this.durationSeconds = 0,
    this.errorMessage,
  });

  /// Source asset id.
  final String sourceId;

  /// Fingerprint of the source the proxy was made from.
  final String sourceFingerprint;

  /// Proxy file uri/path.
  final String proxyUri;

  /// Lifecycle status.
  final ProxyStatus status;

  /// Probed proxy width (0 until probed).
  final int width;

  /// Probed proxy height.
  final int height;

  /// Probed proxy frame rate.
  final double fps;

  /// Probed proxy duration in seconds.
  final double durationSeconds;

  /// Failure reason when [status] is failed.
  final String? errorMessage;

  /// True when the source changed since this proxy was made.
  bool isStaleFor(SourceMedia source) =>
      sourceId != source.id || sourceFingerprint != source.fingerprint;

  /// Effective status for [source]: a ready proxy of a changed
  /// source is stale and must not be previewed as current.
  ProxyStatus effectiveStatusFor(SourceMedia source) {
    if (status == ProxyStatus.ready && isStaleFor(source)) {
      return ProxyStatus.stale;
    }
    return status;
  }

  /// Problems if this proxy were used to preview [source]: wrong
  /// source, stale, not ready, duration/fps drift beyond tolerance,
  /// or a proxy that is not actually smaller than the source.
  List<String> validateAgainst(
    SourceMedia source, {
    double durationToleranceSeconds = 0.15,
    double fpsTolerance = 1.0,
  }) {
    final problems = <String>[];
    if (sourceId != source.id) {
      problems.add('proxy is for $sourceId, not ${source.id}');
    }
    if (isStaleFor(source)) {
      problems.add('proxy is stale: source fingerprint changed');
    }
    if (status != ProxyStatus.ready) {
      problems.add('proxy status is ${status.name}, not ready');
    }
    if (proxyUri.isEmpty || proxyUri == source.uri) {
      problems.add('proxy uri must differ from the source uri');
    }
    if (width <= 0 || height <= 0) {
      problems.add('proxy dimensions not probed');
    } else if (source.longSide > 720 &&
        (width * height >= source.pixels ||
            (width > height ? width : height) >= source.longSide)) {
      problems.add(
        'proxy ${width}x$height is not smaller than '
        'source ${source.width}x${source.height}',
      );
    }
    if (durationSeconds > 0 &&
        (durationSeconds - source.durationSeconds).abs() >
            durationToleranceSeconds) {
      problems.add(
        'proxy duration ${durationSeconds}s drifts from source '
        '${source.durationSeconds}s',
      );
    }
    if (fps > 0 && fps > source.fps + fpsTolerance) {
      problems.add('proxy fps $fps exceeds source fps ${source.fps}');
    }
    return problems;
  }
}

/// Which file preview/export must read. The export side is the
/// safety-critical one: it never returns a proxy.
abstract final class SourceSelector {
  /// Preview source: the ready, current proxy when available, else
  /// the original with an honest warning for heavy sources.
  static ({String uri, bool usingProxy, String? warning}) preview(
    SourceMedia source, {
    ProxyRecord? proxy,
  }) {
    if (proxy != null && proxy.validateAgainst(source).isEmpty) {
      return (uri: proxy.proxyUri, usingProxy: true, warning: null);
    }
    final warning = source.is4kClass
        ? 'Previewing original ${source.width}x${source.height}; '
            'proxy not ready, playback may stutter on low-end devices'
        : null;
    return (uri: source.uri, usingProxy: false, warning: warning);
  }

  /// Export source: always the original full-resolution file.
  /// Throws if the record is mislabelled so the "original" is
  /// actually the proxy file.
  static String export(SourceMedia source, {ProxyRecord? proxy}) {
    if (proxy != null && proxy.proxyUri == source.uri) {
      throw StateError(
        'Refusing export: source uri equals proxy uri (${source.uri})',
      );
    }
    return source.uri;
  }

  /// Guard for export planners: throws when [exportUri] is a proxy.
  static void assertExportIsNotProxy(
    String exportUri, {
    ProxyRecord? proxy,
  }) {
    if (proxy != null && exportUri == proxy.proxyUri) {
      throw StateError('Refusing export from proxy file $exportUri');
    }
  }
}
