import 'dart:io';

import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_text/tongcut_text.dart' as text;

import 'text_decoration.dart';

/// SRT + WebVTT import/export + caption style presets (N4c;
/// WebVTT import/export added with audio-depth-2).
///
/// `tongcut_text` was model-only (SRT parse/serialize, WebVTT export,
/// own caption style presets, zero app imports). This file is the
/// bridge between that model and the timeline's caption clips:
///
/// - Import parses SRT with the package parser (line-numbered
///   rejection, nothing imported on failure) and turns each cue into
///   a real caption clip at its authored time.
/// - Export serializes the caption track back to canonical SRT, so
///   import → export round-trips cue times and multi-line text.
/// - A style preset is stored on every caption clip it is applied
///   to, both as the full [text.CaptionStyle] JSON (`captionStyle`,
///   round-trips the `.tongcut` draft) and as the flat clip
///   properties the preview overlay and the export planner already
///   read (`fontSizeFraction`, `textColorArgb`, `textBox`, … plus
///   the N4c `captionAlign` / `captionPosition` / stroke / shadow /
///   box-colour properties), so preview and burned-in export show
///   the same style.
///
/// Captions stay manual: auto captions are AI, skipped in this
/// build; the `AiProvider.transcribe` hook in tongcut_core is the
/// future path and is untouched here.

/// Default preset for new manual/imported captions until the user
/// picks another: white text on a translucent black box, matching
/// the boxed look manual captions already shipped with.
const String defaultCaptionStylePresetId = 'clean-box';

/// Preset font sizes are authored against a 1080px-tall canvas;
/// clip properties store the size as a fraction of canvas height so
/// preview and every export tier scale together.
const double captionStyleReferenceHeightPx = 1080;

/// Bundled font-pack id for a preset font family, or null when the
/// family is not in the pack (export then detects by script).
String? fontIdForFamily(String family) => switch (family) {
  'Noto Sans' => 'noto-sans',
  'Noto Sans Gurmukhi' => 'noto-sans-gurmukhi',
  'Noto Sans Devanagari' => 'noto-sans-devanagari',
  'Bebas Neue' => 'bebas-neue',
  _ => null,
};

/// Flat clip properties that make preview + export render [preset].
///
/// Positions are fractions of the canvas: `textX`/`textY` keep the
/// legacy top-left anchor for left/top placement, while
/// `captionAlign`/`captionPosition` tell preview and export how to
/// anchor centre/right/bottom placement exactly (drawtext
/// `x=(w-text_w)/2`, `y=h-text_h-margin`, …) instead of guessing a
/// text width. Stroke/shadow sizes are stored as fractions of
/// canvas height, like the font size.
Map<String, Object?> captionStyleProperties(text.CaptionStylePreset preset) {
  final style = preset.style;
  final marginX = style.marginHorizontalPx / 1920;
  final marginY = style.marginVerticalPx / captionStyleReferenceHeightPx;
  return {
    'captionStyleId': preset.id,
    'captionStyle': style.toJson(),
    'fontSizeFraction': style.fontSizePx / captionStyleReferenceHeightPx,
    'textColorArgb': style.color.argb,
    'fontBold': style.font.weight >= 600,
    'fontId': ?fontIdForFamily(style.font.family),
    'textBox': style.backgroundColor != null,
    'textBoxColorArgb': ?style.backgroundColor?.argb,
    'captionAlign': style.alignment.name,
    'captionPosition': style.verticalPosition.name,
    'captionMarginXFraction': marginX,
    'captionMarginYFraction': marginY,
    'textX': marginX,
    'textY': switch (style.verticalPosition) {
      text.CaptionVerticalPosition.top => marginY,
      text.CaptionVerticalPosition.center => 0.46,
      text.CaptionVerticalPosition.bottom => 1 - marginY - 0.08,
    },
    'captionStrokeWidthFraction':
        (style.stroke?.widthPx ?? 0) / captionStyleReferenceHeightPx,
    'captionStrokeColorArgb': ?style.stroke?.color.argb,
    'captionShadowXFraction':
        (style.shadow?.offsetXPx ?? 0) / captionStyleReferenceHeightPx,
    'captionShadowYFraction':
        (style.shadow?.offsetYPx ?? 0) / captionStyleReferenceHeightPx,
    'captionShadowColorArgb': ?style.shadow?.color.argb,
    'captionLineSpacingFraction':
        style.lineSpacingPx / captionStyleReferenceHeightPx,
    // Authoritative per-property decoration keys (slice 6) for the
    // same stroke/shadow/background, glow off, legacy box padding.
    ...TextDecoration(
      strokeEnabled: (style.stroke?.widthPx ?? 0) > 0,
      strokeWidthFraction: (style.stroke?.widthPx ?? 0) > 0
          ? style.stroke!.widthPx / captionStyleReferenceHeightPx
          : 0.004,
      strokeColorArgb: style.stroke?.color.argb ?? 0xFF000000,
      shadowEnabled: style.shadow != null,
      shadowXFraction: style.shadow == null
          ? 0.003
          : style.shadow!.offsetXPx / captionStyleReferenceHeightPx,
      shadowYFraction: style.shadow == null
          ? 0.003
          : style.shadow!.offsetYPx / captionStyleReferenceHeightPx,
      shadowColorArgb: style.shadow?.color.argb ?? 0x99000000,
      backgroundEnabled: style.backgroundColor != null,
      backgroundColorArgb: style.backgroundColor?.argb ?? 0x80000000,
    ).toProperties(),
  };
}

/// The preset named by a caption clip's `captionStyleId`, or null
/// for legacy/hand-styled clips.
text.CaptionStylePreset? captionPresetOf(core.Clip clip) {
  final id = clip.properties['captionStyleId'];
  return id is String ? text.captionPresetById(id) : null;
}

/// Outcome of an SRT import attempt. Exactly one of [clips] /
/// [error] is meaningful: a parse failure imports nothing.
class SrtImportResult {
  const SrtImportResult._({required this.clips, required this.error});

  factory SrtImportResult.ok(List<core.Clip> clips) =>
      SrtImportResult._(clips: clips, error: null);

  factory SrtImportResult.rejected(String error) =>
      SrtImportResult._(clips: const [], error: error);

  /// Caption clips ready to add to the caption track, in cue order.
  final List<core.Clip> clips;

  /// User-readable rejection (parser line number included).
  final String? error;

  bool get isOk => error == null;
}

/// Parses [source] as SRT and builds caption clips styled with
/// [preset]. [idFor] mints a clip id per cue index.
///
/// Overlapping cues are rejected here, before anything is added:
/// the timeline's caption track is non-overlapping by construction,
/// and silently shifting a cue would corrupt its authored timing.
/// The error names both cues so the file can be fixed.
SrtImportResult captionClipsFromSrt(
  String source, {
  required text.CaptionStylePreset preset,
  required String Function(int cueIndex) idFor,
}) {
  final List<text.CaptionCue> cues;
  try {
    cues = text.parseSrt(source);
  } on text.SrtParseException catch (e) {
    return SrtImportResult.rejected(
      'SRT import rejected at line ${e.lineNumber}: ${e.message}'
      '${e.lineText == null ? '' : ' — "${e.lineText}"'}. '
      'Nothing was imported.',
    );
  }
  if (cues.isEmpty) {
    return SrtImportResult.rejected(
      'SRT import rejected: the file contains no cues. '
      'Nothing was imported.',
    );
  }
  final sorted = [...cues]..sort((a, b) => a.start.compareTo(b.start));
  for (var i = 1; i < sorted.length; i++) {
    if (sorted[i].start < sorted[i - 1].end) {
      return SrtImportResult.rejected(
        'SRT import rejected: cue ${i + 1} '
        '(${text.formatSrtTimestamp(sorted[i].start)}) overlaps cue $i '
        '(ends ${text.formatSrtTimestamp(sorted[i - 1].end)}). '
        'Caption clips cannot overlap; fix the file and retry. '
        'Nothing was imported.',
      );
    }
  }
  final properties = captionStyleProperties(preset);
  return SrtImportResult.ok([
    for (var i = 0; i < sorted.length; i++)
      core.Clip(
        id: idFor(i),
        start: sorted[i].start,
        duration: sorted[i].duration,
        label: sorted[i].lines.first,
        text: sorted[i].text,
        properties: {
          ...properties,
          if (sorted[i].settings != null)
            'captionSrtSettings': sorted[i].settings,
        },
      ),
  ]);
}

/// Canonical SRT for the caption [clips] (any order; sorted by
/// start). Multi-line cue text and preserved SRT positioning
/// settings round-trip; style is not representable in SRT and is
/// not written (it stays on the clips for preview/export).
String srtFromCaptionClips(List<core.Clip> clips) {
  final sorted = [...clips]..sort((a, b) => a.start.compareTo(b.start));
  return text.serializeSrt([
    for (final clip in sorted)
      text.CaptionCue.text(
        start: clip.start,
        end: clip.end,
        text: (clip.text ?? clip.label).trim(),
        settings: clip.properties['captionSrtSettings'] as String?,
      ),
  ]);
}

/// Reads an `.srt` file as UTF-8. Throws [FileSystemException] /
/// [FormatException] with the path named; callers surface it and
/// import nothing.
Future<String> readSrtFile(String path) async {
  final file = File(path.trim());
  if (!file.existsSync()) {
    throw FileSystemException('SRT file not found', file.path);
  }
  return file.readAsString();
}

/// Writes [srt] to [path] (creating parent directories), returning
/// the file. Export goes through a temp sibling + rename so a crash
/// cannot leave a truncated .srt that looks complete.
Future<File> writeSrtFile(String path, String srt) async {
  final file = File(path.trim());
  await file.parent.create(recursive: true);
  final temp = File('${file.path}.tmp');
  await temp.writeAsString(srt, flush: true);
  return temp.rename(file.path);
}

/// Outcome alias: SRT and WebVTT imports share the fail-closed
/// result shape (clips on success, named error + nothing on failure).
typedef CaptionImportResult = SrtImportResult;

/// Shared cue -> caption-clip conversion for both import formats:
/// overlap rejection (the caption track is non-overlapping by
/// construction; silently shifting a cue would corrupt its timing)
/// plus the current style preset on every clip.
CaptionImportResult _clipsFromCues(
  List<text.CaptionCue> cues, {
  required String formatName,
  required String settingsKey,
  required text.CaptionStylePreset preset,
  required String Function(int cueIndex) idFor,
}) {
  if (cues.isEmpty) {
    return SrtImportResult.rejected(
      '$formatName import rejected: the file contains no cues. '
      'Nothing was imported.',
    );
  }
  final sorted = [...cues]..sort((a, b) => a.start.compareTo(b.start));
  for (var i = 1; i < sorted.length; i++) {
    if (sorted[i].start < sorted[i - 1].end) {
      return SrtImportResult.rejected(
        '$formatName import rejected: cue ${i + 1} '
        '(${text.formatSrtTimestamp(sorted[i].start)}) overlaps cue $i '
        '(ends ${text.formatSrtTimestamp(sorted[i - 1].end)}). '
        'Caption clips cannot overlap; fix the file and retry. '
        'Nothing was imported.',
      );
    }
  }
  final properties = captionStyleProperties(preset);
  return SrtImportResult.ok([
    for (var i = 0; i < sorted.length; i++)
      core.Clip(
        id: idFor(i),
        start: sorted[i].start,
        duration: sorted[i].duration,
        label: sorted[i].lines.first,
        text: sorted[i].text,
        properties: {
          ...properties,
          if (sorted[i].settings != null) settingsKey: sorted[i].settings,
          if (sorted[i].id != null) 'captionCueId': sorted[i].id,
          if (sorted[i].speaker != null) 'captionSpeaker': sorted[i].speaker,
        },
      ),
  ]);
}

/// Parses [source] as WebVTT and builds caption clips styled with
/// [preset] — the `.vtt` twin of [captionClipsFromSrt], same
/// fail-closed contract (line named, nothing imported on failure).
CaptionImportResult captionClipsFromWebVtt(
  String source, {
  required text.CaptionStylePreset preset,
  required String Function(int cueIndex) idFor,
}) {
  final List<text.CaptionCue> cues;
  try {
    cues = text.parseWebVtt(source);
  } on text.WebVttParseException catch (e) {
    return SrtImportResult.rejected(
      'WebVTT import rejected at line ${e.lineNumber}: ${e.message}'
      '${e.lineText == null ? '' : ' — "${e.lineText}"'}. '
      'Nothing was imported.',
    );
  }
  return _clipsFromCues(
    cues,
    formatName: 'WebVTT',
    settingsKey: 'captionVttSettings',
    preset: preset,
    idFor: idFor,
  );
}

/// WebVTT for the caption [clips] (any order; sorted by start),
/// styled from [preset] (align/line cue settings + STYLE block),
/// keeping cue ids and speakers recorded at import. Round-trips
/// through [captionClipsFromWebVtt].
String webVttFromCaptionClips(
  List<core.Clip> clips, {
  required text.CaptionStylePreset preset,
}) {
  final sorted = [...clips]..sort((a, b) => a.start.compareTo(b.start));
  return text.exportWebVtt(
    text.CaptionTrack(
      id: 'captions',
      name: 'Captions',
      style: preset.style,
      cues: [
        for (final clip in sorted)
          text.CaptionCue.text(
            id: clip.properties['captionCueId'] as String?,
            start: clip.start,
            end: clip.end,
            text: (clip.text ?? clip.label).trim(),
            speaker: clip.properties['captionSpeaker'] as String?,
          ),
      ],
    ),
    includeStyleBlock: true,
  );
}
