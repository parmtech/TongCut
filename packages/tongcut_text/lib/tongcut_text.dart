/// TongCut text layer (S9): text/caption/sticker models (incl.
/// Gurmukhi/Punjabi content), SRT parse+serialize, WebVTT parse+export, own
/// caption style presets, and an FFmpeg drawtext/subtitles filter-args
/// builder with escaping.
///
/// NOT RUN in S9 (platform-layer work, honestly flagged):
/// - actual font rendering / GPU text preview or export;
/// - executing FFmpeg with the built filter strings;
/// - bundling or licence-verifying a Punjabi font asset — see
///   [gurmukhiFontLicensingNote] (bundle Noto Sans Gurmukhi, SIL OFL 1.1).
library;

export 'src/animation.dart';
export 'src/caption.dart';
export 'src/ffmpeg_text.dart';
export 'src/model.dart';
export 'src/presets.dart';
export 'src/srt.dart';
export 'src/sticker.dart';
export 'src/text_layer.dart';
export 'src/webvtt.dart';

/// What S9 deliberately did not run, for status reporting.
const List<String> textNotRun = [
  'font rendering / GPU text preview and export',
  'FFmpeg execution of built drawtext/subtitles filters',
  'Punjabi font asset bundling and licence verification '
      '(recommended: Noto Sans Gurmukhi, SIL OFL 1.1)',
  'sticker asset decoding/compositing',
];
