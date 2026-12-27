/// Honest capability check (S8): can this device actually encode what a
/// preset asks for?
///
/// The platform layer probes real encoders (MediaCodec / VideoToolbox /
/// FFmpeg build) and hands the result in as an [EncoderProbeResult]. This
/// file never probes anything itself and never upgrades an unknown into a
/// yes: a missing/unknown probe is a warning, not an OK.
library;

import 'presets.dart';

/// Encoders a probe can report. Mirrors what presets can request.
enum EncoderKind {
  h264,
  h265,
  vp9,
  av1,
  aac,
  opus,
  mp3,
  pcmWav,
  gif,
  png,
  mjpeg
}

/// Result of probing the device's encoders, as reported by the platform
/// layer. Any field left null means "the probe did not establish this" —
/// the checker treats that as unknown, never as capable.
class EncoderProbeResult {
  const EncoderProbeResult({
    required this.encoders,
    this.maxWidth,
    this.maxHeight,
    this.maxFps,
    this.maxVideoBitrateKbps,
    this.hardwareAccelerated,
    this.source = 'unspecified probe',
  });

  /// A probe that established nothing (e.g. probing failed / not run yet).
  const EncoderProbeResult.unknown()
      : encoders = const {},
        maxWidth = null,
        maxHeight = null,
        maxFps = null,
        maxVideoBitrateKbps = null,
        hardwareAccelerated = null,
        source = 'no probe run';

  final Set<EncoderKind> encoders;

  /// Largest frame the encoder accepts, in landscape terms. The checker
  /// compares long-side to long-side and short-side to short-side, so a
  /// 3840x2160 probe also covers 2160x3840 vertical.
  final int? maxWidth;
  final int? maxHeight;
  final int? maxFps;
  final int? maxVideoBitrateKbps;

  /// True: hardware encoder. False: software only (works, but slow/hot).
  /// Null: unknown.
  final bool? hardwareAccelerated;

  /// Where this came from, for logs/UI ("MediaCodec probe", "ffmpeg
  /// -encoders", ...). Free text, never parsed.
  final String source;

  bool get isUnknown => encoders.isEmpty && maxWidth == null && maxFps == null;
}

enum CapabilityVerdict {
  /// No issues: export as-is.
  ok,

  /// Export can proceed, but the user should see the warnings first
  /// (software encoding, H.265 compatibility, huge GIF, unknown probe...).
  warn,

  /// Do not start: the device cannot do this. Offer [CapabilityReport]
  /// .suggestedFallback instead of failing mid-export.
  refuse,
}

enum IssueSeverity { warn, refuse }

class CapabilityIssue {
  const CapabilityIssue(this.severity, this.code, this.message);

  final IssueSeverity severity;

  /// Stable machine code, e.g. 'missing_encoder', 'frame_too_large'.
  final String code;
  final String message;

  @override
  String toString() => '[${severity.name}] $code: $message';
}

class CapabilityReport {
  const CapabilityReport({
    required this.preset,
    required this.verdict,
    required this.issues,
    this.suggestedFallback,
  });

  final ExportPreset preset;
  final CapabilityVerdict verdict;
  final List<CapabilityIssue> issues;

  /// A downgraded preset that passes this same check, when one exists and
  /// the original did not pass cleanly. Null when the original is OK or
  /// when no downgrade helps (e.g. no encoders at all).
  final ExportPreset? suggestedFallback;

  bool get canExport => verdict != CapabilityVerdict.refuse;
}

class CapabilityChecker {
  const CapabilityChecker();

  /// Check [preset] against [probe]. When [duration] and
  /// [availableBytes] are both given, the estimated output size is also
  /// checked against free storage.
  CapabilityReport check(
    ExportPreset preset,
    EncoderProbeResult probe, {
    Duration? duration,
    int? availableBytes,
  }) {
    final issues = _issuesFor(preset, probe,
        duration: duration, availableBytes: availableBytes);
    final verdict = issues.any((i) => i.severity == IssueSeverity.refuse)
        ? CapabilityVerdict.refuse
        : issues.isEmpty
            ? CapabilityVerdict.ok
            : CapabilityVerdict.warn;
    ExportPreset? fallback;
    if (verdict != CapabilityVerdict.ok) {
      fallback = _suggestFallback(preset, probe,
          duration: duration, availableBytes: availableBytes);
      // A "fallback" identical to the request is not a fallback.
      if (fallback == preset) fallback = null;
    }
    return CapabilityReport(
      preset: preset,
      verdict: verdict,
      issues: List.unmodifiable(issues),
      suggestedFallback: fallback,
    );
  }

  List<CapabilityIssue> _issuesFor(
    ExportPreset preset,
    EncoderProbeResult probe, {
    Duration? duration,
    int? availableBytes,
  }) {
    final issues = <CapabilityIssue>[];
    void warn(String code, String message) =>
        issues.add(CapabilityIssue(IssueSeverity.warn, code, message));
    void refuse(String code, String message) =>
        issues.add(CapabilityIssue(IssueSeverity.refuse, code, message));

    if (probe.isUnknown) {
      warn(
          'probe_unknown',
          'Encoder capability was not probed (${probe.source}); '
              'export may fail part-way. Probe before promising this preset.');
      // Still fall through: container-intrinsic warnings below apply.
    } else {
      // --- Required encoders -------------------------------------------
      final required = <EncoderKind>{};
      if (preset.container == ExportContainer.gif) {
        required.add(EncoderKind.gif);
      } else if (preset.container == ExportContainer.png) {
        required.add(EncoderKind.png);
      } else if (preset.container == ExportContainer.jpg) {
        required.add(EncoderKind.mjpeg);
      } else if (!preset.isAudioOnly) {
        required.add(switch (preset.videoCodec) {
          VideoCodec.h265 => EncoderKind.h265,
          VideoCodec.vp9 => EncoderKind.vp9,
          VideoCodec.av1 => EncoderKind.av1,
          _ => EncoderKind.h264,
        });
        // WebM audio is Opus; MP4/MOV audio is AAC. Requiring the wrong
        // one would refuse exports the device can do (and pass ones it
        // cannot).
        required.add(preset.container == ExportContainer.webm
            ? EncoderKind.opus
            : EncoderKind.aac);
      }
      if (preset.container == ExportContainer.mp3) {
        required.add(EncoderKind.mp3);
      }
      if (preset.container == ExportContainer.wav) {
        required.add(EncoderKind.pcmWav);
      }
      for (final kind in required) {
        if (!probe.encoders.contains(kind)) {
          refuse(
              'missing_encoder',
              'No ${kind.name} encoder reported by ${probe.source}; '
                  'this device cannot encode ${preset.label}.');
        }
      }

      // --- Frame size ----------------------------------------------------
      if (!preset.isAudioOnly && !preset.isImage) {
        if (probe.maxWidth == null || probe.maxHeight == null) {
          warn(
              'max_frame_unknown',
              'Probe did not report a maximum frame size; '
                  '${preset.width}x${preset.height} is unconfirmed.');
        } else {
          final probeLong = probe.maxWidth! > probe.maxHeight!
              ? probe.maxWidth!
              : probe.maxHeight!;
          final probeShort = probe.maxWidth! < probe.maxHeight!
              ? probe.maxWidth!
              : probe.maxHeight!;
          final long =
              preset.width! > preset.height! ? preset.width! : preset.height!;
          final short =
              preset.width! < preset.height! ? preset.width! : preset.height!;
          if (long > probeLong || short > probeShort) {
            refuse(
                'frame_too_large',
                '${preset.width}x${preset.height} exceeds the encoder '
                    'maximum ${probe.maxWidth}x${probe.maxHeight}.');
          }
        }
        if (probe.maxFps == null) {
          warn(
              'max_fps_unknown',
              'Probe did not report a maximum frame rate; '
                  '${preset.fps}fps is unconfirmed.');
        } else if (preset.fps > probe.maxFps!) {
          refuse(
              'fps_too_high',
              '${preset.fps}fps exceeds the encoder maximum '
                  '${probe.maxFps}fps.');
        }
        if (probe.maxVideoBitrateKbps != null &&
            preset.videoBitrateKbps > probe.maxVideoBitrateKbps!) {
          refuse(
              'bitrate_too_high',
              '${preset.videoBitrateKbps}kbps exceeds the encoder maximum '
                  '${probe.maxVideoBitrateKbps}kbps.');
        }
        if (probe.hardwareAccelerated == false &&
            preset.tier.index >= ResolutionTier.p2k.index) {
          warn(
              'software_encoding_slow',
              'No hardware encoder: ${preset.tier.label} software '
                  'encoding will be slow and may thermal-throttle.');
        } else if (probe.hardwareAccelerated == false) {
          warn(
              'software_encoding',
              'No hardware encoder: export uses software encoding and '
                  'will take longer than real time on most devices.');
        } else if (probe.hardwareAccelerated == null) {
          warn(
              'hardware_accel_unknown',
              'Probe did not say whether encoding is hardware-accelerated; '
                  'export speed is unconfirmed.');
        }
      }
    }

    // --- Container-intrinsic warnings (probe-independent) ----------------
    if (preset.videoCodec == VideoCodec.av1) {
      warn(
          'av1_compatibility',
          'AV1 software encoding is slow and older players cannot decode '
              'it; H.264 is the safe share format.');
    }
    if (preset.container == ExportContainer.webm) {
      warn(
          'webm_compatibility',
          'WebM does not play in Apple Photos/iMessage; use MP4 (H.264) '
              'for Apple share targets.');
    }
    if (preset.videoCodec == VideoCodec.h265) {
      warn(
          'h265_compatibility',
          'H.265 does not play everywhere; some players/platforms will '
              'reject or re-encode it. H.264 is the safe share format.');
    }
    if (preset.container == ExportContainer.mov) {
      warn('mov_compatibility',
          'MOV is less universally accepted than MP4 for sharing.');
    }
    if (preset.container == ExportContainer.gif &&
        (preset.fps > 30 || preset.pixelCount > 1280 * 720)) {
      warn(
          'gif_large',
          'Large/high-fps GIFs grow very fast and many platforms cap '
              'them; consider 720 wide at 24fps or less.');
    }
    if (preset.tier == ResolutionTier.p4k &&
        !preset.isAudioOnly &&
        !preset.isImage) {
      warn(
          'uhd_cost',
          '4K export is heavy: long render time, heat, and a large file. '
              'Confirm the source is really 4K before upscaling to it.');
    }

    // --- Storage -----------------------------------------------------------
    if (duration != null && availableBytes != null) {
      final estimate = preset.estimateBytes(duration);
      if (estimate > availableBytes) {
        refuse(
            'insufficient_storage',
            'Estimated output ${(estimate / 1048576).toStringAsFixed(1)} '
                'MiB exceeds free space '
                '${(availableBytes / 1048576).toStringAsFixed(1)} MiB.');
      } else if (estimate > availableBytes * 0.8) {
        warn(
            'storage_tight',
            'Estimated output uses over 80% of free space; the export '
                'may still fail if the estimate is low.');
      }
    }
    return issues;
  }

  /// Walk a downgrade ladder (codec -> fps -> tier, repeatedly) and return
  /// the first variant with no *refuse* issues. Warnings may remain; the
  /// caller shows them. Returns null if nothing on the ladder is encodable.
  ExportPreset? _suggestFallback(
    ExportPreset preset,
    EncoderProbeResult probe, {
    Duration? duration,
    int? availableBytes,
  }) {
    if (probe.isUnknown) return null; // Nothing honest to suggest.
    var candidate = preset;
    for (var step = 0; step < 24; step++) {
      final issues = _issuesFor(candidate, probe,
          duration: duration, availableBytes: availableBytes);
      if (!issues.any((i) => i.severity == IssueSeverity.refuse)) {
        return candidate == preset ? null : candidate;
      }
      final codes = issues.map((i) => i.code).toSet();
      ExportPreset? next;
      if (codes.contains('missing_encoder') &&
          candidate.videoCodec != VideoCodec.h264 &&
          candidate.videoCodec != VideoCodec.none) {
        // Downgrade codec to H.264; WebM cannot carry it, so the
        // container must move to MP4 at the same time or the fallback
        // preset would be invalid.
        next = candidate.copyWith(
          id: '${preset.id}_fallback',
          videoCodec: VideoCodec.h264,
          container: candidate.container == ExportContainer.webm
              ? ExportContainer.mp4
              : candidate.container,
        );
      } else if (codes.contains('fps_too_high') ||
          (codes.contains('insufficient_storage') && candidate.fps > kMinFps)) {
        final lowerFps = kOfferedFps
            .where((f) => f < candidate.fps)
            .fold<int?>(null, (a, b) => a == null || b > a ? b : a);
        if (lowerFps != null) {
          next = candidate.copyWith(id: '${preset.id}_fallback', fps: lowerFps);
        }
      }
      if (next == null &&
          (codes.contains('frame_too_large') ||
              codes.contains('insufficient_storage') ||
              codes.contains('bitrate_too_high'))) {
        final lower = candidate.tier.lower;
        if (lower != null) {
          next = ExportPreset(
            id: '${preset.id}_fallback',
            label: '${candidate.label} (downgraded to ${lower.label})',
            tier: lower,
            size: candidate.size,
            fps: candidate.fps,
            videoCodec: candidate.videoCodec,
            container: candidate.container,
            audioBitrateKbps: candidate.audioBitrateKbps,
            audioSampleRate: candidate.audioSampleRate,
            audioChannels: candidate.audioChannels,
            // Dimension overrides are dropped: they may be the problem.
          );
        } else if (codes.contains('bitrate_too_high') &&
            probe.maxVideoBitrateKbps != null) {
          next = candidate.copyWith(
            id: '${preset.id}_fallback',
            videoBitrateKbps: probe.maxVideoBitrateKbps,
          );
        }
      }
      if (next == null || next == candidate) return null;
      candidate = next;
    }
    return null;
  }
}
