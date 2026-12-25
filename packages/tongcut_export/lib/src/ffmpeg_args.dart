/// FFmpeg argument builder for an [ExportPreset] (S8) with an optional
/// [AudioChain] (S10).
///
/// Args exclude the `ffmpeg` binary itself, so the platform layer can run
/// them with Process.run / a bundled FFmpegKit-style API without shell
/// quoting hazards. [shellPreview] exists for logs only.
library;

import 'audio.dart';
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
      ),
    ];
  }

  /// The encoding tail (everything after the input spec, ending with the
  /// output path). Split out so callers with non-file inputs — lavfi
  /// test sources in smoke tests, filtergraph inputs from the render
  /// layer — can supply their own `-i` arguments.
  List<String> encodingArgs({
    required ExportPreset preset,
    required String outputPath,
    AudioChain? audioChain,
    Duration clipDuration = Duration.zero,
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
    final vf = 'scale=$w:$h:force_original_aspect_ratio=decrease'
        ',pad=$w:$h:(ow-iw)/2:(oh-ih)/2,setsar=1,fps=${preset.fps}';
    args.addAll(['-vf', vf]);

    if (preset.container == ExportContainer.gif) {
      args.addAll(['-an', '-c:v', 'gif', '-loop', '0', outputPath]);
      return args;
    }

    args.addAll([
      '-c:v',
      preset.videoCodec.ffmpegEncoder,
      '-b:v',
      '${preset.videoBitrateKbps}k',
      '-maxrate',
      '${preset.videoBitrateKbps}k',
      '-bufsize',
      '${preset.videoBitrateKbps * 2}k',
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
    args.addAll([
      '-c:a', 'aac',
      '-b:a', '${preset.audioBitrateKbps}k',
      '-ar', '${preset.audioSampleRate}',
      '-ac', '${preset.audioChannels}',
      // faststart: moov atom first, so shares stream before full download.
      '-movflags', '+faststart',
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
