/// Encoder matrix + availability detection (I3).
///
/// TongCut's FFmpeg build is LGPL-clean (see native/ffmpeg/BUILD_PLAN.md):
/// no `--enable-gpl`, no `--enable-nonfree`, no `--enable-version3`.
/// That has a hard consequence this file encodes in data instead of
/// folklore:
///
///  * H.264 / H.265 have NO LGPL software encoder in FFmpeg itself.
///    `libx264` / `libx265` are GPL and are FORBIDDEN here (see
///    [kForbiddenGplEncoders]). H.264 software fallback is OpenH264
///    (BSD-2); H.265 software fallback is Kvazaar (BSD-3, optional dep).
///    Otherwise H.264/H.265 encode is hardware: VideoToolbox,
///    MediaCodec, MediaFoundation, NVENC, QSV (libvpl), AMF, VAAPI.
///  * VP9 software is libvpx (BSD-3); AV1 software is SVT-AV1 (BSD-3 +
///    patent grant) with libaom (BSD-2) as the slower alternative.
///
/// Listing != working: hardware encoders routinely enumerate and then
/// fail to open (no GPU, driver, session limit, profile cap). A probe
/// therefore reports a [ProbeStatus] per encoder name, and only
/// [ProbeStatus.trialPassed] (a real trial encode produced packets)
/// counts as proven. Selection prefers trial-passed hardware, then
/// trial-passed software; listed-but-untested encoders are only chosen
/// when the caller explicitly allows unproven encoders, and the
/// selection says so. Absent / trial-failed / GPL encoders are never
/// selected, and a codec with no usable encoder selects nothing —
/// export must fail honestly or offer another codec, never silently
/// substitute one.
library;

import 'presets.dart';

enum TongPlatform { android, ios, macos, windows, linux }

enum EncoderAccel { hardware, software }

/// What a probe established about one encoder on this device/build.
enum ProbeStatus {
  /// Not in the build / not on this device.
  absent,

  /// Enumerated (e.g. in `ffmpeg -encoders`) but never trial-encoded.
  /// This is NOT evidence it works.
  listed,

  /// Trial encode at the probed shape produced packets.
  trialPassed,

  /// Enumerated but the trial encode failed (driver/GPU/session/...).
  trialFailed,
}

/// One way to encode one codec: an FFmpeg encoder name, where it can
/// exist, and the licence it brings into the build.
class EncoderCandidate {
  const EncoderCandidate({
    required this.codec,
    required this.ffmpegName,
    required this.accel,
    required this.platforms,
    required this.licence,
    this.notes = '',
  });

  final VideoCodec codec;

  /// Exact FFmpeg encoder name, e.g. `h264_videotoolbox`.
  final String ffmpegName;
  final EncoderAccel accel;

  /// Platforms whose pinned build can contain this encoder. Runtime
  /// availability still depends on the device — that is the probe's job.
  final Set<TongPlatform> platforms;

  /// Licence of the encoder implementation / headers as shipped.
  final String licence;
  final String notes;

  bool get isHardware => accel == EncoderAccel.hardware;

  @override
  String toString() => '$ffmpegName (${codec.label}, ${accel.name})';
}

const _apple = {TongPlatform.ios, TongPlatform.macos};
const _desktopHw = {TongPlatform.windows, TongPlatform.linux};

/// The full LGPL-clean candidate catalogue, in preference order within
/// each codec (platform hardware first, software fallback last).
/// Order here is the fallback ladder; [EncoderMatrix.select] walks it.
const List<EncoderCandidate> kEncoderCatalogue = [
  // --- H.264 ------------------------------------------------------------
  EncoderCandidate(
      codec: VideoCodec.h264,
      ffmpegName: 'h264_videotoolbox',
      accel: EncoderAccel.hardware,
      platforms: _apple,
      licence: 'LGPL-2.1-or-later (FFmpeg) + Apple frameworks'),
  EncoderCandidate(
      codec: VideoCodec.h264,
      ffmpegName: 'h264_mediacodec',
      accel: EncoderAccel.hardware,
      platforms: {TongPlatform.android},
      licence: 'LGPL-2.1-or-later (FFmpeg) + Android MediaCodec'),
  EncoderCandidate(
      codec: VideoCodec.h264,
      ffmpegName: 'h264_mf',
      accel: EncoderAccel.hardware,
      platforms: {TongPlatform.windows},
      licence: 'LGPL-2.1-or-later (FFmpeg) + MediaFoundation'),
  EncoderCandidate(
      codec: VideoCodec.h264,
      ffmpegName: 'h264_nvenc',
      accel: EncoderAccel.hardware,
      platforms: _desktopHw,
      licence: 'LGPL-2.1-or-later (FFmpeg) + nv-codec-headers (MIT)'),
  EncoderCandidate(
      codec: VideoCodec.h264,
      ffmpegName: 'h264_qsv',
      accel: EncoderAccel.hardware,
      platforms: _desktopHw,
      licence: 'LGPL-2.1-or-later (FFmpeg) + libvpl (MIT)'),
  EncoderCandidate(
      codec: VideoCodec.h264,
      ffmpegName: 'h264_amf',
      accel: EncoderAccel.hardware,
      platforms: {TongPlatform.windows},
      licence: 'LGPL-2.1-or-later (FFmpeg) + AMF headers (MIT)'),
  EncoderCandidate(
      codec: VideoCodec.h264,
      ffmpegName: 'h264_vaapi',
      accel: EncoderAccel.hardware,
      platforms: {TongPlatform.linux},
      licence: 'LGPL-2.1-or-later (FFmpeg) + libva (MIT/X11)'),
  EncoderCandidate(
      codec: VideoCodec.h264,
      ffmpegName: 'h264_v4l2m2m',
      accel: EncoderAccel.hardware,
      platforms: {TongPlatform.linux},
      licence: 'LGPL-2.1-or-later (FFmpeg) + V4L2',
      notes: 'ARM Linux SoC encoders (e.g. Raspberry Pi class).'),
  EncoderCandidate(
      codec: VideoCodec.h264,
      ffmpegName: 'libopenh264',
      accel: EncoderAccel.software,
      platforms: {
        TongPlatform.android,
        TongPlatform.ios,
        TongPlatform.macos,
        TongPlatform.windows,
        TongPlatform.linux,
      },
      licence: 'BSD-2-Clause (OpenH264)',
      notes: 'Constrained/baseline/main profiles; H.264 patent-pool '
          'position is an owner/counsel item, separate from copyright.'),
  // --- H.265 / HEVC -------------------------------------------------------
  EncoderCandidate(
      codec: VideoCodec.h265,
      ffmpegName: 'hevc_videotoolbox',
      accel: EncoderAccel.hardware,
      platforms: _apple,
      licence: 'LGPL-2.1-or-later (FFmpeg) + Apple frameworks'),
  EncoderCandidate(
      codec: VideoCodec.h265,
      ffmpegName: 'hevc_mediacodec',
      accel: EncoderAccel.hardware,
      platforms: {TongPlatform.android},
      licence: 'LGPL-2.1-or-later (FFmpeg) + Android MediaCodec'),
  EncoderCandidate(
      codec: VideoCodec.h265,
      ffmpegName: 'hevc_mf',
      accel: EncoderAccel.hardware,
      platforms: {TongPlatform.windows},
      licence: 'LGPL-2.1-or-later (FFmpeg) + MediaFoundation'),
  EncoderCandidate(
      codec: VideoCodec.h265,
      ffmpegName: 'hevc_nvenc',
      accel: EncoderAccel.hardware,
      platforms: _desktopHw,
      licence: 'LGPL-2.1-or-later (FFmpeg) + nv-codec-headers (MIT)'),
  EncoderCandidate(
      codec: VideoCodec.h265,
      ffmpegName: 'hevc_qsv',
      accel: EncoderAccel.hardware,
      platforms: _desktopHw,
      licence: 'LGPL-2.1-or-later (FFmpeg) + libvpl (MIT)'),
  EncoderCandidate(
      codec: VideoCodec.h265,
      ffmpegName: 'hevc_amf',
      accel: EncoderAccel.hardware,
      platforms: {TongPlatform.windows},
      licence: 'LGPL-2.1-or-later (FFmpeg) + AMF headers (MIT)'),
  EncoderCandidate(
      codec: VideoCodec.h265,
      ffmpegName: 'hevc_vaapi',
      accel: EncoderAccel.hardware,
      platforms: {TongPlatform.linux},
      licence: 'LGPL-2.1-or-later (FFmpeg) + libva (MIT/X11)'),
  EncoderCandidate(
      codec: VideoCodec.h265,
      ffmpegName: 'hevc_v4l2m2m',
      accel: EncoderAccel.hardware,
      platforms: {TongPlatform.linux},
      licence: 'LGPL-2.1-or-later (FFmpeg) + V4L2'),
  EncoderCandidate(
      codec: VideoCodec.h265,
      ffmpegName: 'libkvazaar',
      accel: EncoderAccel.software,
      platforms: {
        TongPlatform.android,
        TongPlatform.ios,
        TongPlatform.macos,
        TongPlatform.windows,
        TongPlatform.linux,
      },
      licence: 'BSD-3-Clause (Kvazaar)',
      notes: 'OPTIONAL dep: only in builds that enable it after licence '
          '+ quality/speed evaluation. Absent = no H.265 software path.'),
  // --- VP9 ----------------------------------------------------------------
  EncoderCandidate(
      codec: VideoCodec.vp9,
      ffmpegName: 'vp9_mediacodec',
      accel: EncoderAccel.hardware,
      platforms: {TongPlatform.android},
      licence: 'LGPL-2.1-or-later (FFmpeg) + Android MediaCodec'),
  EncoderCandidate(
      codec: VideoCodec.vp9,
      ffmpegName: 'vp9_qsv',
      accel: EncoderAccel.hardware,
      platforms: _desktopHw,
      licence: 'LGPL-2.1-or-later (FFmpeg) + libvpl (MIT)'),
  EncoderCandidate(
      codec: VideoCodec.vp9,
      ffmpegName: 'vp9_vaapi',
      accel: EncoderAccel.hardware,
      platforms: {TongPlatform.linux},
      licence: 'LGPL-2.1-or-later (FFmpeg) + libva (MIT/X11)'),
  EncoderCandidate(
      codec: VideoCodec.vp9,
      ffmpegName: 'libvpx-vp9',
      accel: EncoderAccel.software,
      platforms: {
        TongPlatform.android,
        TongPlatform.ios,
        TongPlatform.macos,
        TongPlatform.windows,
        TongPlatform.linux,
      },
      licence: 'BSD-3-Clause (libvpx)'),
  // --- AV1 ----------------------------------------------------------------
  EncoderCandidate(
      codec: VideoCodec.av1,
      ffmpegName: 'av1_mediacodec',
      accel: EncoderAccel.hardware,
      platforms: {TongPlatform.android},
      licence: 'LGPL-2.1-or-later (FFmpeg) + Android MediaCodec'),
  EncoderCandidate(
      codec: VideoCodec.av1,
      ffmpegName: 'av1_mf',
      accel: EncoderAccel.hardware,
      platforms: {TongPlatform.windows},
      licence: 'LGPL-2.1-or-later (FFmpeg) + MediaFoundation'),
  EncoderCandidate(
      codec: VideoCodec.av1,
      ffmpegName: 'av1_nvenc',
      accel: EncoderAccel.hardware,
      platforms: _desktopHw,
      licence: 'LGPL-2.1-or-later (FFmpeg) + nv-codec-headers (MIT)'),
  EncoderCandidate(
      codec: VideoCodec.av1,
      ffmpegName: 'av1_qsv',
      accel: EncoderAccel.hardware,
      platforms: _desktopHw,
      licence: 'LGPL-2.1-or-later (FFmpeg) + libvpl (MIT)'),
  EncoderCandidate(
      codec: VideoCodec.av1,
      ffmpegName: 'av1_amf',
      accel: EncoderAccel.hardware,
      platforms: {TongPlatform.windows},
      licence: 'LGPL-2.1-or-later (FFmpeg) + AMF headers (MIT)'),
  EncoderCandidate(
      codec: VideoCodec.av1,
      ffmpegName: 'av1_vaapi',
      accel: EncoderAccel.hardware,
      platforms: {TongPlatform.linux},
      licence: 'LGPL-2.1-or-later (FFmpeg) + libva (MIT/X11)'),
  EncoderCandidate(
      codec: VideoCodec.av1,
      ffmpegName: 'libsvtav1',
      accel: EncoderAccel.software,
      platforms: {
        TongPlatform.android,
        TongPlatform.ios,
        TongPlatform.macos,
        TongPlatform.windows,
        TongPlatform.linux,
      },
      licence: 'BSD-3-Clause + patent grant (SVT-AV1)',
      notes: 'Preferred AV1 software encoder (speed). No AV1 '
          'VideoToolbox encoder exists in FFmpeg 9.1.'),
  EncoderCandidate(
      codec: VideoCodec.av1,
      ffmpegName: 'libaom-av1',
      accel: EncoderAccel.software,
      platforms: {
        TongPlatform.android,
        TongPlatform.ios,
        TongPlatform.macos,
        TongPlatform.windows,
        TongPlatform.linux,
      },
      licence: 'BSD-2-Clause (libaom)',
      notes: 'Slow; quality reference / fallback if SVT-AV1 absent.'),
];

/// Encoders that must NEVER be selected or shipped: enabling any of
/// these forces FFmpeg into GPL / nonfree / version3 territory and
/// breaks the LGPL-clean build decision. If a probe reports one, the
/// build being probed is not a TongCut LGPL build.
const Set<String> kForbiddenGplEncoders = {
  'libx264',
  'libx264rgb',
  'libx265',
  'libxvid',
  'libfdk_aac',
  'libvidstab',
  'librubberband',
};

bool isForbiddenEncoder(String ffmpegName) =>
    kForbiddenGplEncoders.contains(ffmpegName);

/// Candidates for [codec] that can exist on [platform], ladder order.
List<EncoderCandidate> candidatesFor(VideoCodec codec, TongPlatform platform) =>
    [
      for (final c in kEncoderCatalogue)
        if (c.codec == codec && c.platforms.contains(platform)) c,
    ];

/// Parse `ffmpeg -encoders` output into exact encoder names.
///
/// The old smoke code used `text.contains('libx264')`, which matches
/// substrings anywhere (descriptions, other names) and cannot tell a
/// listed encoder from a mentioned one. This parses the table rows:
/// flags column, then the encoder name column.
Set<String> parseFfmpegEncoders(String output) {
  final names = <String>{};
  var inTable = false;
  for (final line in output.split('\n')) {
    if (line.trim().startsWith('------')) {
      inTable = true;
      continue;
    }
    if (!inTable) continue;
    final parts = line.trim().split(RegExp(r'\s+'));
    // Row: <flags> <name> <description...>; flags are 6 chars like V....D
    if (parts.length >= 2 && RegExp(r'^[VASD.]{6}$').hasMatch(parts[0])) {
      names.add(parts[1]);
    }
  }
  return names;
}

/// The outcome of picking an encoder for one codec on one device.
class EncoderSelection {
  const EncoderSelection({
    required this.codec,
    required this.platform,
    this.candidate,
    this.status,
    required this.reason,
  });

  final VideoCodec codec;
  final TongPlatform platform;

  /// Null when nothing usable exists — export must not proceed for
  /// this codec (offer another codec; never silently substitute).
  final EncoderCandidate? candidate;

  /// Probe status of [candidate]; [ProbeStatus.listed] means chosen
  /// but unproven (only when unproven encoders were allowed).
  final ProbeStatus? status;
  final String reason;

  bool get usable => candidate != null;
  bool get proven => status == ProbeStatus.trialPassed;

  @override
  String toString() => usable
      ? '${codec.label} on ${platform.name}: ${candidate!.ffmpegName} '
          '(${candidate!.accel.name}, ${status!.name}) — $reason'
      : '${codec.label} on ${platform.name}: NO usable encoder — $reason';
}

/// A device/build probe snapshot + selection logic over it.
class EncoderMatrix {
  EncoderMatrix(Map<String, ProbeStatus> probe)
      : probe = Map.unmodifiable(probe);

  /// From a mere `ffmpeg -encoders` listing: everything present is
  /// [ProbeStatus.listed] — enumerated, NOT proven to work.
  factory EncoderMatrix.fromListing(Set<String> listedNames) => EncoderMatrix({
        for (final name in listedNames) name: ProbeStatus.listed,
      });

  /// Encoder name -> what the probe established. Names missing from
  /// the map are [ProbeStatus.absent]. Forbidden (GPL/nonfree) names
  /// may appear if a non-TongCut build was probed; they are reported
  /// via [forbiddenPresent] and never selected.
  final Map<String, ProbeStatus> probe;

  ProbeStatus statusOf(String ffmpegName) =>
      probe[ffmpegName] ?? ProbeStatus.absent;

  /// GPL/nonfree encoders the probed build contains. Non-empty means
  /// this is NOT an LGPL-clean TongCut build — a release blocker.
  List<String> get forbiddenPresent => [
        for (final name in probe.keys)
          if (isForbiddenEncoder(name) && probe[name] != ProbeStatus.absent)
            name,
      ]..sort();

  /// Pick the best encoder for [codec] on [platform].
  ///
  /// Ladder: trial-passed hardware, trial-passed software, then —
  /// only if [allowUnproven] — listed hardware, listed software.
  /// Trial-failed and absent candidates are skipped, so a broken
  /// hardware encoder falls through to software instead of failing
  /// the export.
  EncoderSelection select(
    VideoCodec codec,
    TongPlatform platform, {
    bool allowUnproven = false,
  }) {
    final ladder = candidatesFor(codec, platform);
    EncoderCandidate? pick(ProbeStatus status, EncoderAccel accel) {
      for (final c in ladder) {
        if (c.accel == accel && statusOf(c.ffmpegName) == status) return c;
      }
      return null;
    }

    for (final (status, accel) in [
      (ProbeStatus.trialPassed, EncoderAccel.hardware),
      (ProbeStatus.trialPassed, EncoderAccel.software),
      if (allowUnproven) (ProbeStatus.listed, EncoderAccel.hardware),
      if (allowUnproven) (ProbeStatus.listed, EncoderAccel.software),
    ]) {
      final c = pick(status, accel);
      if (c != null) {
        return EncoderSelection(
          codec: codec,
          platform: platform,
          candidate: c,
          status: status,
          reason: status == ProbeStatus.trialPassed
              ? 'trial encode passed'
              : 'listed but NOT trial-encoded; may fail to open',
        );
      }
    }
    final detail = ladder
        .map((c) => '${c.ffmpegName}=${statusOf(c.ffmpegName).name}')
        .join(', ');
    return EncoderSelection(
      codec: codec,
      platform: platform,
      reason: 'no ${allowUnproven ? 'listed or proven' : 'trial-passed'} '
          'LGPL-clean encoder ($detail)',
    );
  }

  /// One selection per video codec, for logs / settings UI.
  List<EncoderSelection> summary(TongPlatform platform,
          {bool allowUnproven = false}) =>
      [
        for (final codec in [
          VideoCodec.h264,
          VideoCodec.h265,
          VideoCodec.vp9,
          VideoCodec.av1,
        ])
          select(codec, platform, allowUnproven: allowUnproven),
      ];
}
