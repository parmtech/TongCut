/// TongCut export + audio layer (S8+S10), pure Dart, zero dependencies.
///
/// - presets.dart: 720p/1080p/2K/4K, 24-60fps, H.264/H.265, bitrates,
///   MP4/MOV/GIF/MP3/WAV, platform sizes 9:16/16:9/1:1.
/// - encoder_matrix.dart: LGPL-clean H.264/H.265/VP9/AV1 hardware+
///   software encoder catalogue, `ffmpeg -encoders` parsing, and
///   trial-encode-aware selection (listed != proven, GPL forbidden).
/// - capability.dart: honest check of a preset against an encoder-probe
///   result (ok / warn / refuse + downgrade suggestion). Unknown probe
///   is a warning, never an OK.
/// - job_queue.dart: export job state machine (progress/cancel/pause/
///   resume/failure+retry) with the no-partial-in-gallery rule.
/// - ffmpeg_args.dart: preset (+ audio chain) -> FFmpeg argument list.
/// - audio.dart: volume keyframes, fades, ducking, EQ, loudness, voice
///   effects, noise reduction — model maths + FFmpeg filter mapping.
///
/// NOT in this package (platform layer): probing real device encoders,
/// background OS export execution, gallery publishing.
library;

export 'src/audio.dart';
export 'src/capability.dart';
export 'src/encoder_matrix.dart';
export 'src/ffmpeg_args.dart';
export 'src/job_queue.dart';
export 'src/presets.dart';
