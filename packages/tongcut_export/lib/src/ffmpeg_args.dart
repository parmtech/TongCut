/// FFmpeg argument builder for an [ExportPreset] (S8) with an optional
/// [AudioChain] (S10).
///
/// Args exclude the `ffmpeg` binary itself, so the platform layer can run
/// them with Process.run / a bundled FFmpegKit-style API without shell
/// quoting hazards. [shellPreview] exists for logs only.
library;

import 'audio.dart';
import 'encoder_matrix.dart';
import 'presets.dart';

class FfmpegArgsBuilder {
  const FfmpegArgsBuilder();

  /// Full argument list: `-y -i <input> ... <output>`.
  ///
  /// [outputPath] should be the job's TEMP path (see job_queue.dart):
  /// promotion to the final/gallery path happens only on completion.
  /// [clipDuration] is needed to place fade-outs / loudness in the audio
  /// chain; required when [audioChain] has a fade-out.
  List<String> build({
    required ExportPreset preset,
    required String inputPath,
    required String outputPath,
    AudioChain? audioChain,
    Duration clipDuration = Duration.zero,
    bool overwrite = true,
    String? videoEncoder,
  }) {
    return [
      if (overwrite) '-y',
      '-i',
      inputPath,
      ...encodingArgs(
        preset: preset,
        outputPath: outputPath,
        audioChain: audioChain,
        clipDuration: clipDuration,
        videoEncoder: videoEncoder,
      ),
    ];
  }

  /// The encoding tail (everything after the input spec, ending with the
  /// output path). Split out so callers with non-file inputs — lavfi
  /// test sources in smoke tests, filtergraph inputs from the render
  /// layer — can supply their own `-i` arguments.
  /// [videoEncoder] is the encoder the matrix selected for this device
  /// (e.g. `h264_videotoolbox`). Omit it to use the codec's LGPL-clean
  /// software fallback. GPL/nonfree encoders (libx264/libx265/...) and
  /// encoders that do not encode the preset's codec are refused with
  /// [ArgumentError] — a wrong-licence or wrong-codec export must fail
  /// here, not halfway through rendering.
  List<String> encodingArgs({
    required ExportPreset preset,
    required String outputPath,
    AudioChain? audioChain,
    Duration clipDuration = Duration.zero,
    String? videoEncoder,

    /// False when the caller already sized the frame (the app export
    /// planner's filtergraph composites at the preset size): no
    /// scale/pad `-vf` is emitted, because `-vf` cannot combine with
    /// the planner's `-filter_complex` + `-map` output.
    bool fitToFrame = true,

    /// Explicit muxer (`-f`), required when [outputPath] is a temp
    /// `.part` path whose extension names no format. Null lets
    /// FFmpeg infer the muxer from the output extension.
    String? muxerFormat,

    /// Permit a GPL encoder (libx264/libx265) ONLY when it comes
    /// from the user's own system FFmpeg on a development desktop.
    /// TongCut's bundled FFmpeg is LGPL-clean and never contains
    /// these encoders, so a shipped build can never select one;
    /// the default stays refuse.
    bool allowSystemGplEncoder = false,
  }) {
    final args = <String>[];
    final chain = audioChain?.toFfmpegFilterChain(clipDuration) ?? '';

    if (preset.isAudioOnly) {
      args.add('-vn');
      if (chain.isNotEmpty) args.addAll(['-af', chain]);
      if (preset.container == ExportContainer.mp3) {
        args.addAll([
          '-c:a',
          'libmp3lame',
          '-b:a',
          '${preset.audioBitrateKbps}k',
        ]);
      } else {
        // WAV: uncompressed 16-bit PCM; bitrate does not apply.
        args.addAll(['-c:a', 'pcm_s16le']);
      }
      args.addAll([
        '-ar',
        '${preset.audioSampleRate}',
        '-ac',
        '${preset.audioChannels}',
        if (muxerFormat != null) ...['-f', muxerFormat],
        outputPath,
      ]);
      return args;
    }

    // --- Video -----------------------------------------------------------
    final w = preset.width!;
    final h = preset.height!;
    // Fit inside the target frame preserving aspect, pad to exact size,
    // square pixels, constant fps. (Crop-to-fill is a render-layer
    // decision; export must not silently crop the user's framing.)
    if (fitToFrame) {
      final vf = 'scale=$w:$h:force_original_aspect_ratio=decrease'
          ',pad=$w:$h:(ow-iw)/2:(oh-ih)/2,setsar=1,fps=${preset.fps}';
      args.addAll(['-vf', vf]);
    }

    if (preset.isImage) {
      // Cover/thumbnail still: exactly one frame, no audio. The
      // caller seeks (-ss on the output side, accurate) before
      // this tail or takes the first frame; image2 muxer named
      // explicitly because the temp path ends in .part.
      args.addAll([
        '-frames:v',
        '1',
        '-an',
        if (preset.container == ExportContainer.jpg) ...['-q:v', '2'],
        '-c:v',
        preset.container == ExportContainer.png ? 'png' : 'mjpeg',
        '-f',
        'image2',
        outputPath,
      ]);
      return args;
    }

    if (preset.container == ExportContainer.gif) {
      args.addAll([
        '-an',
        '-c:v',
        'gif',
        '-loop',
        '0',
        if (muxerFormat != null) ...['-f', muxerFormat],
        outputPath,
      ]);
      return args;
    }

    final encoder = videoEncoder ?? preset.videoCodec.softwareEncoder;
    // Distro-system fallback only (see allowSystemGplEncoder): the
    // encoder must still encode the preset's codec.
    final systemGplMatch = allowSystemGplEncoder &&
        ((encoder == 'libx264' && preset.videoCodec == VideoCodec.h264) ||
            (encoder == 'libx265' && preset.videoCodec == VideoCodec.h265));
    if (isForbiddenEncoder(encoder) && !systemGplMatch) {
      throw ArgumentError('$encoder is GPL/nonfree and forbidden in TongCut\'s '
          'LGPL-clean FFmpeg build; pick a hardware encoder or the '
          '${preset.videoCodec.label} software fallback '
          '(${preset.videoCodec.softwareEncoder}) via EncoderMatrix');
    }
    final known = systemGplMatch ||
        kEncoderCatalogue.any(
            (c) => c.codec == preset.videoCodec && c.ffmpegName == encoder);
    if (!known) {
      throw ArgumentError(
          '$encoder does not encode ${preset.videoCodec.label} in the '
          'TongCut encoder matrix');
    }
    args.addAll([
      '-c:v',
      encoder,
      '-b:v',
      '${preset.videoBitrateKbps}k',
      // maxrate must EXCEED bitrate where used, and VBV-capped
      // hardware encoders behave better with headroom.
      // SVT-AV1 gets NEITHER maxrate nor bufsize: maxrate == bitrate
      // is refused ("Max Bitrate must be greater than Target
      // Bitrate") and maxrate/bufsize combinations fail to open on
      // some libsvtav1 builds (I3 CI); target bitrate alone is the
      // portable VBR control there.
      if (encoder != 'libsvtav1') ...[
        '-maxrate',
        '${preset.videoBitrateKbps * 3 ~/ 2}k',
        '-bufsize',
        '${preset.videoBitrateKbps * 3}k',
      ],
      '-pix_fmt',
      'yuv420p',
      '-r',
      '${preset.fps}',
    ]);
    if (preset.videoCodec == VideoCodec.h265) {
      // hvc1 tag: without it, Apple players refuse H.265 in MP4/MOV.
      args.addAll(['-tag:v', 'hvc1']);
    }

    // --- Audio -------------------------------------------------------------
    if (chain.isNotEmpty) args.addAll(['-af', chain]);
    final isWebm = preset.container == ExportContainer.webm;
    args.addAll([
      // WebM audio is Opus (AAC is not a WebM codec); MP4/MOV use the
      // native LGPL AAC encoder.
      '-c:a', isWebm ? 'libopus' : 'aac',
      '-b:a', '${preset.audioBitrateKbps}k',
      '-ar', '${preset.audioSampleRate}',
      '-ac', '${preset.audioChannels}',
      // faststart: moov atom first, so shares stream before full
      // download. MP4/MOV only — the flag is meaningless for WebM.
      if (!isWebm) ...['-movflags', '+faststart'],
      if (muxerFormat != null) ...['-f', muxerFormat],
      outputPath,
    ]);
    return args;
  }

  /// Human-readable one-line preview for logs. NOT for execution: paths
  /// with spaces are single-quoted here, but real runs must pass the
  /// argument list directly.
  String shellPreview(List<String> args) {
    String quote(String a) =>
        a.contains(RegExp(r'[\s]')) ? "'${a.replaceAll("'", r"'\''")}'" : a;
    return 'ffmpeg ${args.map(quote).join(' ')}';
  }
}
