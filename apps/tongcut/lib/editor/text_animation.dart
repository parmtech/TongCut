import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_text/tongcut_text.dart' as text;

/// Text animation + lyrics wiring (own presets, preview = export).
///
/// A text/caption clip carries its animation in JSON-safe clip
/// properties so it round-trips the `.tongcut` draft:
/// `textAnimation` (tongcut_text TextAnimationSet JSON: in/out/loop)
/// and, for captions, `lyrics` (LyricsSettings JSON). The preview
/// overlay evaluates the set at the playhead with
/// `text.evaluateTextAnimation`; the export planner emits drawtext
/// expressions/segments from the same formulas
/// (`text.buildTextAnimFfmpeg` / `text.typewriterSegments`), and
/// both highlight lyrics lines via `text.lyricsLinesFor`.
///
/// Captions stay manual — auto captions are AI and skipped; lyrics
/// mode only restyles captions the user typed or imported.

/// Clip property holding the TextAnimationSet JSON.
const String textAnimationProperty = 'textAnimation';

/// Clip property holding the LyricsSettings JSON (caption clips).
const String lyricsProperty = 'lyrics';

/// The animation set stored on [clip], or [text.TextAnimationSet.none]
/// when the clip has none. Unreadable stored data throws
/// [FormatException] naming the clip — export refuses honestly
/// instead of silently dropping the animation.
text.TextAnimationSet textAnimationForClip(core.Clip clip) {
  final raw = clip.properties[textAnimationProperty];
  if (raw == null) return text.TextAnimationSet.none;
  if (raw is! Map) {
    throw FormatException(
      'Text clip "${clip.label}" has unreadable animation data; '
      'fix or remove its animation before exporting.',
    );
  }
  try {
    return text.TextAnimationSet.fromJson(raw.cast<String, Object?>());
  } on FormatException catch (e) {
    throw FormatException(
      'Text clip "${clip.label}" has unreadable animation data '
      '(${e.message}); fix or remove its animation before exporting.',
    );
  }
}

/// Fail-soft variant for preview/UI: unreadable data shows as no
/// animation (export still refuses via [textAnimationForClip]).
text.TextAnimationSet textAnimationForClipOrNone(core.Clip clip) {
  try {
    return textAnimationForClip(clip);
  } on FormatException {
    return text.TextAnimationSet.none;
  }
}

/// Properties storing [set] (empty when inactive, so plain clips
/// keep their exact legacy property set).
Map<String, Object?> textAnimationProperties(text.TextAnimationSet set) =>
    set.isActive ? {textAnimationProperty: set.toJson()} : const {};

/// The lyrics settings stored on [clip], or null when lyrics mode
/// was never applied to it. Unreadable data throws [FormatException]
/// naming the clip (export refuses; preview uses the OrNull variant).
text.LyricsSettings? lyricsForClip(core.Clip clip) {
  final raw = clip.properties[lyricsProperty];
  if (raw == null) return null;
  if (raw is! Map) {
    throw FormatException(
      'Caption clip "${clip.label}" has unreadable lyrics data; '
      're-apply lyrics mode before exporting.',
    );
  }
  try {
    return text.LyricsSettings.fromJson(raw.cast<String, Object?>());
  } on FormatException catch (e) {
    throw FormatException(
      'Caption clip "${clip.label}" has unreadable lyrics data '
      '(${e.message}); re-apply lyrics mode before exporting.',
    );
  }
}

text.LyricsSettings? lyricsForClipOrNull(core.Clip clip) {
  try {
    return lyricsForClip(clip);
  } on FormatException {
    return null;
  }
}

/// Previous/next caption clip texts around [clip] within [track]
/// (track order = time order for caption clips), for lyrics
/// neighbour lines. Preview and export share this lookup.
({String? previous, String? next}) captionNeighbours(
  core.Track track,
  core.Clip clip,
) {
  final clips = [...track.clips]..sort((a, b) => a.start.compareTo(b.start));
  final index = clips.indexWhere((c) => c.id == clip.id);
  if (index < 0) return (previous: null, next: null);
  String? textOf(int i) =>
      i < 0 || i >= clips.length ? null : (clips[i].text ?? clips[i].label);
  return (previous: textOf(index - 1), next: textOf(index + 1));
}

/// Short human label for an animation set, e.g. `bounce in · fade
/// out · pulse loop` (preview layer detail + sheet status).
String describeTextAnimation(text.TextAnimationSet set) {
  if (!set.isActive) return 'no animation';
  final parts = <String>[
    if (set.animationIn.isActive) '${set.animationIn.type.name} in',
    if (set.animationOut.isActive) '${set.animationOut.type.name} out',
    if (set.loop != text.TextLoopAnimation.none) '${set.loop.name} loop',
  ];
  return parts.join(' · ');
}
