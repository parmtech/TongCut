/// Export presets (S8): resolution tiers, frame rates, codecs, containers
/// and platform size presets, with validation and size estimation.
///
/// Pure model: nothing here probes a device or runs an encoder. Whether a
/// given device can actually honour a preset is [CapabilityChecker]'s job
/// (capability.dart); turning a preset into an FFmpeg command line is
/// ffmpeg_args.dart's job.
library;

/// Resolution tier. The number is the *short* side for 16:9/9:16 (so 1080p
/// landscape is 1920x1080 and 1080p vertical is 1080x1920) and the side
/// length for 1:1.
enum ResolutionTier {
  p720(720, '720p'),
  p1080(1080, '1080p'),
  p2k(1440, '2K'),
  p4k(2160, '4K');

  const ResolutionTier(this.shortSide, this.label);

  /// Short side in pixels (720 / 1080 / 1440 / 2160).
  final int shortSide;
  final String label;

  /// Next tier down, or null at the bottom. Used for fallback suggestions.
  ResolutionTier? get lower => switch (this) {
        ResolutionTier.p720 => null,
        ResolutionTier.p1080 => ResolutionTier.p720,
        ResolutionTier.p2k => ResolutionTier.p1080,
        ResolutionTier.p4k => ResolutionTier.p2k,
      };
}

/// Platform size presets (aspect ratios). Names describe the shape, not a
/// promise about any particular platform's current upload rules.
enum PlatformSize {
  vertical916(9, 16, '9:16 vertical'),
  landscape169(16, 9, '16:9 landscape'),
  square11(1, 1, '1:1 square');

  const PlatformSize(this.aspectW, this.aspectH, this.label);

  final int aspectW;
  final int aspectH;
  final String label;

  /// Pixel dimensions for [tier]. All results are even (H.264/H.265 with
  /// yuv420p require even dimensions).
  ({int width, int height}) dimensionsFor(ResolutionTier tier) {
    final s = tier.shortSide;
    return switch (this) {
      PlatformSize.landscape169 => (width: s * 16 ~/ 9, height: s),
      PlatformSize.vertical916 => (width: s, height: s * 16 ~/ 9),
      PlatformSize.square11 => (width: s, height: s),
    };
  }
}

/// Video codecs TongCut can export. The encoder used for a codec is
/// chosen per device by the encoder matrix (encoder_matrix.dart):
/// hardware first, LGPL-clean software fallback. There is deliberately
/// no libx264/libx265 anywhere: those are GPL and the pinned FFmpeg
/// build is LGPL-clean (native/ffmpeg/BUILD_PLAN.md).
enum VideoCodec {
  h264('H.264', 'libopenh264'),
  h265('H.265', 'libkvazaar'),
  vp9('VP9', 'libvpx-vp9'),
  av1('AV1', 'libsvtav1'),

  /// No video stream (audio-only export).
  none('none', '');

  const VideoCodec(this.label, this.softwareEncoder);

  final String label;

  /// LGPL-clean SOFTWARE fallback encoder ('' for [none]). Hardware
  /// encoders (VideoToolbox/MediaCodec/NVENC/...) are preferred when
  /// the probe proves them; see EncoderMatrix. Note libkvazaar is an
  /// optional build dep: without it H.265 is hardware-only.
  final String softwareEncoder;

  /// Back-compat alias. Used to return the GPL libx264/libx265 names;
  /// that was a licence bug (I3) and the values changed on purpose.
  @Deprecated('Use softwareEncoder, or EncoderMatrix for the real pick')
  String get ffmpegEncoder => softwareEncoder;
}

enum ExportContainer {
  mp4('mp4', 'video/mp4'),
  mov('mov', 'video/quicktime'),
  webm('webm', 'video/webm'),
  gif('gif', 'image/gif'),
  mp3('mp3', 'audio/mpeg'),
  wav('wav', 'audio/wav'),

  /// Cover/thumbnail stills (export-completion slice): one frame
  /// from the same render graph as the video export. The nominal
  /// preset codec is H.264 (as with GIF); the png/mjpeg image
  /// encoder is what actually runs, and there is no audio.
  png('png', 'image/png'),
  jpg('jpg', 'image/jpeg');

  const ExportContainer(this.extension, this.mimeType);

  final String extension;
  final String mimeType;

  bool get isAudioOnly =>
      this == ExportContainer.mp3 || this == ExportContainer.wav;
  bool get hasAudio => !isAudioOnly && this != ExportContainer.gif && !isImage;
  bool get hasVideo => !isAudioOnly;

  /// Single-frame cover/thumbnail still (PNG/JPEG).
  bool get isImage =>
      this == ExportContainer.png || this == ExportContainer.jpg;
}

/// Frame rates the UI offers. Custom rates inside 24..60 are also accepted
/// by [ExportPreset]; anything outside that range is rejected.
const List<int> kOfferedFps = [24, 25, 30, 50, 60];
const int kMinFps = 24;
const int kMaxFps = 60;

/// An immutable, validated export preset.
class ExportPreset {
  ExportPreset({
    required this.id,
    required this.label,
    this.tier = ResolutionTier.p1080,
    this.size = PlatformSize.landscape169,
    this.fps = 30,
    this.videoCodec = VideoCodec.h264,
    this.container = ExportContainer.mp4,
    int? videoBitrateKbps,
    this.audioBitrateKbps = 192,
    this.audioSampleRate = 48000,
    this.audioChannels = 2,
    int? widthOverride,
    int? heightOverride,
  })  : widthOverride = widthOverride,
        heightOverride = heightOverride,
        videoBitrateKbps = videoBitrateKbps ??
            recommendedVideoBitrateKbps(
              tier: tier,
              size: size,
              fps: fps,
              codec: videoCodec,
            ) {
    if (id.trim().isEmpty) {
      throw ArgumentError.value(id, 'id', 'preset id must not be empty');
    }
    if (fps < kMinFps || fps > kMaxFps) {
      throw ArgumentError.value(
          fps, 'fps', 'fps must be in $kMinFps..$kMaxFps');
    }
    if (this.videoBitrateKbps <= 0) {
      throw ArgumentError.value(
          this.videoBitrateKbps, 'videoBitrateKbps', 'must be positive');
    }
    if (audioBitrateKbps <= 0) {
      throw ArgumentError.value(
          audioBitrateKbps, 'audioBitrateKbps', 'must be positive');
    }
    if (audioSampleRate != 44100 && audioSampleRate != 48000) {
      throw ArgumentError.value(
          audioSampleRate, 'audioSampleRate', 'must be 44100 or 48000');
    }
    if (audioChannels != 1 && audioChannels != 2) {
      throw ArgumentError.value(
          audioChannels, 'audioChannels', 'must be 1 or 2');
    }
    if ((widthOverride == null) != (heightOverride == null)) {
      throw ArgumentError(
          'widthOverride and heightOverride must be given together');
    }
    if (widthOverride != null &&
        (widthOverride < 16 ||
            heightOverride! < 16 ||
            widthOverride.isOdd ||
            heightOverride.isOdd)) {
      throw ArgumentError(
          'override dimensions must be even and >= 16 (yuv420p)');
    }
    if (container.isAudioOnly && videoCodec != VideoCodec.none) {
      throw ArgumentError(
          '${container.extension} is audio-only: videoCodec must be none');
    }
    if (container.hasVideo && videoCodec == VideoCodec.none) {
      throw ArgumentError(
          '${container.extension} needs a video codec (h264/h265/vp9/av1)');
    }
    if (container == ExportContainer.gif && videoCodec != VideoCodec.h264) {
      throw ArgumentError('GIF cannot carry ${videoCodec.label}; use h264 '
          'as the nominal codec (the gif encoder is used at build time)');
    }
    if (container.isImage && videoCodec != VideoCodec.h264) {
      throw ArgumentError(
          '${container.extension.toUpperCase()} cover stills cannot carry '
          '${videoCodec.label}; use h264 as the nominal codec (the '
          'png/mjpeg image encoder is used at build time)');
    }
    // Container/codec honesty: only combinations players actually accept.
    // WebM = VP9/AV1 + Opus; MP4/MOV = H.264/H.265/AV1 + AAC (VP9-in-MP4
    // exists on paper but Apple/share targets reject it, so we refuse it
    // here instead of producing a file that does not play where sent).
    if (container == ExportContainer.webm &&
        videoCodec != VideoCodec.vp9 &&
        videoCodec != VideoCodec.av1) {
      throw ArgumentError(
          'WebM carries VP9/AV1, not ${videoCodec.label}; use MP4 for '
          'H.264/H.265');
    }
    if ((container == ExportContainer.mp4 ||
            container == ExportContainer.mov) &&
        videoCodec == VideoCodec.vp9) {
      throw ArgumentError(
          'VP9 in ${container.extension.toUpperCase()} is not accepted by '
          'share targets; use WebM for VP9');
    }
  }

  final String id;
  final String label;
  final ResolutionTier tier;
  final PlatformSize size;
  final int fps;
  final VideoCodec videoCodec;
  final ExportContainer container;

  /// Target video bitrate. For GIF this is only a size-estimate input;
  /// the GIF encoder itself is not bitrate-driven.
  final int videoBitrateKbps;
  final int audioBitrateKbps;
  final int audioSampleRate;
  final int audioChannels;

  /// Explicit pixel size, bypassing [tier]/[size] (e.g. a 720-wide GIF).
  final int? widthOverride;
  final int? heightOverride;

  bool get isAudioOnly => container.isAudioOnly;
  bool get hasAudio => container.hasAudio;

  /// True for a cover/thumbnail still preset (PNG/JPEG).
  bool get isImage => container.isImage;

  /// Output width, or null for audio-only presets.
  int? get width =>
      isAudioOnly ? null : (widthOverride ?? size.dimensionsFor(tier).width);

  /// Output height, or null for audio-only presets.
  int? get height =>
      isAudioOnly ? null : (heightOverride ?? size.dimensionsFor(tier).height);

  int get pixelCount => (width ?? 0) * (height ?? 0);

  /// Recommended video bitrate (kbps) for a shape: a bits-per-pixel budget
  /// scaled by pixels x fps. H.265 gets ~60% of the H.264 budget for
  /// comparable quality. These are starting points for the UI slider, not
  /// quality guarantees.
  static int recommendedVideoBitrateKbps({
    required ResolutionTier tier,
    required PlatformSize size,
    required int fps,
    required VideoCodec codec,
  }) {
    if (codec == VideoCodec.none) return 1;
    final dims = size.dimensionsFor(tier);
    final pixelsPerSecond = dims.width * dims.height * fps;
    // Bits/pixel budget: H.264 ~0.10, VP9 ~0.08, H.265/AV1 ~0.06.
    final bpp = switch (codec) {
      VideoCodec.h265 || VideoCodec.av1 => 0.06,
      VideoCodec.vp9 => 0.08,
      _ => 0.10,
    };
    final kbps = (pixelsPerSecond * bpp / 1000).round();
    return kbps < 500 ? 500 : kbps;
  }

  /// Estimated output size in bytes for [duration]. WAV is uncompressed
  /// PCM (16-bit), so its estimate ignores [audioBitrateKbps]; GIF is
  /// notoriously content-dependent, so treat that estimate as rough.
  int estimateBytes(Duration duration) {
    // A cover still is one frame: rough per-pixel estimate
    // (PNG ~1.5 bytes/px, JPEG ~0.35 bytes/px), duration-free.
    if (container.isImage) {
      final bpp = container == ExportContainer.png ? 1.5 : 0.35;
      return (pixelCount * bpp).round() + 1024;
    }
    final seconds = duration.inMicroseconds / Duration.microsecondsPerSecond;
    if (container == ExportContainer.wav) {
      final bytesPerSecond = audioSampleRate * audioChannels * 2;
      return (bytesPerSecond * seconds).round() + 44; // WAV header.
    }
    var kbps = 0;
    if (container.hasVideo) kbps += videoBitrateKbps;
    if (container.hasAudio || container.isAudioOnly) {
      kbps += audioBitrateKbps;
    }
    // ~2% container overhead.
    return (kbps * 1000 / 8 * seconds * 1.02).round();
  }

  ExportPreset copyWith({
    String? id,
    String? label,
    ResolutionTier? tier,
    PlatformSize? size,
    int? fps,
    VideoCodec? videoCodec,
    ExportContainer? container,
    int? videoBitrateKbps,
    int? audioBitrateKbps,
    int? audioSampleRate,
    int? audioChannels,
  }) {
    final newTier = tier ?? this.tier;
    final newSize = size ?? this.size;
    final newFps = fps ?? this.fps;
    final newCodec = videoCodec ?? this.videoCodec;
    // Recompute the recommended bitrate only when the shape changed and
    // the caller did not pin a bitrate explicitly.
    final shapeChanged =
        tier != null || size != null || fps != null || videoCodec != null;
    return ExportPreset(
      id: id ?? this.id,
      label: label ?? this.label,
      tier: newTier,
      size: newSize,
      fps: newFps,
      videoCodec: newCodec,
      container: container ?? this.container,
      videoBitrateKbps:
          videoBitrateKbps ?? (shapeChanged ? null : this.videoBitrateKbps),
      audioBitrateKbps: audioBitrateKbps ?? this.audioBitrateKbps,
      audioSampleRate: audioSampleRate ?? this.audioSampleRate,
      audioChannels: audioChannels ?? this.audioChannels,
      widthOverride: widthOverride,
      heightOverride: heightOverride,
    );
  }

  /// JSON shape used by the persisted export queue (slice B):
  /// every field round-trips exactly, including explicit
  /// bitrate and dimension overrides.
  Map<String, Object?> toJson() => {
        'id': id,
        'label': label,
        'tier': tier.name,
        'size': size.name,
        'fps': fps,
        'videoCodec': videoCodec.name,
        'container': container.name,
        'videoBitrateKbps': videoBitrateKbps,
        'audioBitrateKbps': audioBitrateKbps,
        'audioSampleRate': audioSampleRate,
        'audioChannels': audioChannels,
        'widthOverride': widthOverride,
        'heightOverride': heightOverride,
      };

  factory ExportPreset.fromJson(Map<String, Object?> json) {
    T byName<T extends Enum>(List<T> values, String key) =>
        values.firstWhere((v) => v.name == json[key],
            orElse: () => throw FormatException('bad $key: ${json[key]}'));
    return ExportPreset(
      id: json['id']! as String,
      label: json['label']! as String,
      tier: byName(ResolutionTier.values, 'tier'),
      size: byName(PlatformSize.values, 'size'),
      fps: json['fps']! as int,
      videoCodec: byName(VideoCodec.values, 'videoCodec'),
      container: byName(ExportContainer.values, 'container'),
      videoBitrateKbps: json['videoBitrateKbps']! as int,
      audioBitrateKbps: json['audioBitrateKbps']! as int,
      audioSampleRate: json['audioSampleRate']! as int,
      audioChannels: json['audioChannels']! as int,
      widthOverride: json['widthOverride'] as int?,
      heightOverride: json['heightOverride'] as int?,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is ExportPreset &&
      other.id == id &&
      other.label == label &&
      other.tier == tier &&
      other.size == size &&
      other.fps == fps &&
      other.videoCodec == videoCodec &&
      other.container == container &&
      other.videoBitrateKbps == videoBitrateKbps &&
      other.audioBitrateKbps == audioBitrateKbps &&
      other.audioSampleRate == audioSampleRate &&
      other.audioChannels == audioChannels &&
      other.widthOverride == widthOverride &&
      other.heightOverride == heightOverride;

  @override
  int get hashCode => Object.hash(
      id,
      label,
      tier,
      size,
      fps,
      videoCodec,
      container,
      videoBitrateKbps,
      audioBitrateKbps,
      audioSampleRate,
      audioChannels,
      widthOverride,
      heightOverride);

  @override
  String toString() => isAudioOnly
      ? 'ExportPreset($id, ${container.extension}, ${audioBitrateKbps}kbps)'
      : 'ExportPreset($id, ${width}x$height@${fps}fps, '
          '${videoCodec.label}, ${container.extension}, '
          '${videoBitrateKbps}kbps)';
}

/// Built-in presets offered by the export sheet. Every entry is a starting
/// point the user can tweak; capability is checked separately per device.
List<ExportPreset> builtInPresets() => [
      ExportPreset(
          id: 'hd720_30', label: '720p 30fps MP4', tier: ResolutionTier.p720),
      ExportPreset(id: 'hd1080_30', label: '1080p 30fps MP4'),
      ExportPreset(id: 'hd1080_60', label: '1080p 60fps MP4', fps: 60),
      ExportPreset(
          id: 'vertical1080_30',
          label: '1080x1920 9:16 30fps MP4',
          size: PlatformSize.vertical916),
      ExportPreset(
          id: 'vertical720_30',
          label: '720x1280 9:16 30fps MP4',
          tier: ResolutionTier.p720,
          size: PlatformSize.vertical916),
      ExportPreset(
          id: 'square1080_30',
          label: '1080x1080 1:1 30fps MP4',
          size: PlatformSize.square11),
      ExportPreset(
          id: 'uhd2k_30',
          label: '2K 30fps MP4 (H.265)',
          tier: ResolutionTier.p2k,
          videoCodec: VideoCodec.h265),
      ExportPreset(
          id: 'uhd4k_30',
          label: '4K 30fps MP4 (H.265)',
          tier: ResolutionTier.p4k,
          videoCodec: VideoCodec.h265),
      ExportPreset(
          id: 'uhd4k_60_mov',
          label: '4K 60fps MOV (H.265)',
          tier: ResolutionTier.p4k,
          fps: 60,
          videoCodec: VideoCodec.h265,
          container: ExportContainer.mov),
      ExportPreset(id: 'film1080_24', label: '1080p 24fps MP4', fps: 24),
      ExportPreset(
          id: 'vp9_webm1080_30',
          label: '1080p 30fps WebM (VP9)',
          videoCodec: VideoCodec.vp9,
          container: ExportContainer.webm),
      ExportPreset(
          id: 'av1_1080_30',
          label: '1080p 30fps MP4 (AV1)',
          videoCodec: VideoCodec.av1),
      ExportPreset(
        id: 'gif720',
        label: 'GIF 720 wide',
        tier: ResolutionTier.p720,
        fps: 24,
        container: ExportContainer.gif,
        widthOverride: 720,
        heightOverride: 404,
      ),
      ExportPreset(
        id: 'audio_mp3',
        label: 'Audio only MP3',
        videoCodec: VideoCodec.none,
        container: ExportContainer.mp3,
        audioBitrateKbps: 320,
      ),
      ExportPreset(
        id: 'audio_wav',
        label: 'Audio only WAV',
        videoCodec: VideoCodec.none,
        container: ExportContainer.wav,
      ),
    ];
