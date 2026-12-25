/// Caption track model: styled, timed cues in one language.
library;

import 'model.dart';

/// Vertical placement of captions on the canvas.
enum CaptionVerticalPosition { top, center, bottom }

/// Style applied to every cue in a track (per-cue styling is out of scope
/// for SRT; WebVTT/ASS exporters map this style onto their formats).
class CaptionStyle {
  CaptionStyle({
    FontRef? font,
    this.fontSizePx = 42,
    this.color = TextColor.white,
    this.backgroundColor,
    this.stroke,
    this.shadow,
    this.alignment = TextAlignment.center,
    this.verticalPosition = CaptionVerticalPosition.bottom,
    this.marginVerticalPx = 48,
    this.marginHorizontalPx = 32,
    this.lineSpacingPx = 0,
  }) : font = font ?? FontRef(family: 'Noto Sans', weight: 600) {
    checkPositive('fontSizePx', fontSizePx);
    checkNonNegative('marginVerticalPx', marginVerticalPx);
    checkNonNegative('marginHorizontalPx', marginHorizontalPx);
    if (!lineSpacingPx.isFinite) {
      throw ArgumentError.value(
          lineSpacingPx, 'lineSpacingPx', 'must be finite');
    }
  }

  factory CaptionStyle.fromJson(Map<String, Object?> json) {
    T lookup<T extends Enum>(List<T> values, String? name, T fallback) {
      for (final value in values) {
        if (value.name == name) {
          return value;
        }
      }
      if (name == null) {
        return fallback;
      }
      throw FormatException('unknown caption style value: $name');
    }

    final fontJson = json['font'];
    final strokeJson = json['stroke'];
    final shadowJson = json['shadow'];
    return CaptionStyle(
      font: fontJson == null
          ? null
          : FontRef.fromJson((fontJson as Map).cast<String, Object?>()),
      fontSizePx: (json['fontSizePx'] as num?)?.toDouble() ?? 42,
      color: TextColor.parse(json['color'] as String? ?? '#FFFFFFFF'),
      backgroundColor: json['backgroundColor'] == null
          ? null
          : TextColor.parse(json['backgroundColor'] as String),
      stroke: strokeJson == null
          ? null
          : TextStroke.fromJson((strokeJson as Map).cast<String, Object?>()),
      shadow: shadowJson == null
          ? null
          : TextShadow.fromJson((shadowJson as Map).cast<String, Object?>()),
      alignment: lookup(
        TextAlignment.values,
        json['alignment'] as String?,
        TextAlignment.center,
      ),
      verticalPosition: lookup(
        CaptionVerticalPosition.values,
        json['verticalPosition'] as String?,
        CaptionVerticalPosition.bottom,
      ),
      marginVerticalPx: (json['marginVerticalPx'] as num?)?.toDouble() ?? 48,
      marginHorizontalPx:
          (json['marginHorizontalPx'] as num?)?.toDouble() ?? 32,
      lineSpacingPx: (json['lineSpacingPx'] as num?)?.toDouble() ?? 0,
    );
  }

  final FontRef font;
  final double fontSizePx;
  final TextColor color;

  /// Box behind the caption text; null means no box.
  final TextColor? backgroundColor;
  final TextStroke? stroke;
  final TextShadow? shadow;
  final TextAlignment alignment;
  final CaptionVerticalPosition verticalPosition;
  final double marginVerticalPx;
  final double marginHorizontalPx;
  final double lineSpacingPx;

  Map<String, Object?> toJson() => {
        'font': font.toJson(),
        'fontSizePx': fontSizePx,
        'color': color.toJson(),
        if (backgroundColor != null)
          'backgroundColor': backgroundColor!.toJson(),
        if (stroke != null) 'stroke': stroke!.toJson(),
        if (shadow != null) 'shadow': shadow!.toJson(),
        'alignment': alignment.name,
        'verticalPosition': verticalPosition.name,
        'marginVerticalPx': marginVerticalPx,
        'marginHorizontalPx': marginHorizontalPx,
        'lineSpacingPx': lineSpacingPx,
      };

  @override
  bool operator ==(Object other) =>
      other is CaptionStyle &&
      other.font == font &&
      other.fontSizePx == fontSizePx &&
      other.color == color &&
      other.backgroundColor == backgroundColor &&
      other.stroke == stroke &&
      other.shadow == shadow &&
      other.alignment == alignment &&
      other.verticalPosition == verticalPosition &&
      other.marginVerticalPx == marginVerticalPx &&
      other.marginHorizontalPx == marginHorizontalPx &&
      other.lineSpacingPx == lineSpacingPx;

  @override
  int get hashCode => Object.hashAll([
        font,
        fontSizePx,
        color,
        backgroundColor,
        stroke,
        shadow,
        alignment,
        verticalPosition,
        marginVerticalPx,
        marginHorizontalPx,
        lineSpacingPx,
      ]);
}

/// One caption cue. [end] is exclusive. [lines] preserves the authored
/// line breaks (SRT/WebVTT multi-line cues round-trip through this).
class CaptionCue {
  CaptionCue({
    this.id,
    required this.start,
    required this.end,
    required List<String> lines,
    this.speaker,
    this.settings,
  }) : lines = List.unmodifiable(lines) {
    checkTimeRange('caption cue', start, end);
    if (this.lines.isEmpty || this.lines.every((l) => l.trim().isEmpty)) {
      throw ArgumentError.value(lines, 'lines', 'cue text must not be empty');
    }
    if (id != null && (id!.contains('\n') || id!.contains('-->'))) {
      throw ArgumentError.value(id, 'id', 'must not contain newline or -->');
    }
  }

  /// Convenience constructor splitting [text] on newlines.
  factory CaptionCue.text({
    String? id,
    required Duration start,
    required Duration end,
    required String text,
    String? speaker,
    String? settings,
  }) {
    return CaptionCue(
      id: id,
      start: start,
      end: end,
      lines: text.split('\n'),
      speaker: speaker,
      settings: settings,
    );
  }

  factory CaptionCue.fromJson(Map<String, Object?> json) {
    return CaptionCue(
      id: json['id'] as String?,
      start: Duration(milliseconds: (json['startMs'] as num?)?.toInt() ?? 0),
      end: Duration(milliseconds: (json['endMs'] as num?)?.toInt() ?? 0),
      lines: [
        for (final line in (json['lines'] as List<Object?>? ?? const []))
          line as String,
      ],
      speaker: json['speaker'] as String?,
      settings: json['settings'] as String?,
    );
  }

  /// Optional cue identifier (WebVTT cue id; SRT indexes are positional
  /// and are regenerated on serialize, so they are not stored here).
  final String? id;
  final Duration start;
  final Duration end;
  final List<String> lines;

  /// Optional speaker name (WebVTT `<v Speaker>`; dropped by SRT).
  final String? speaker;

  /// Raw trailing settings from an SRT timing line (e.g. `X1:10 X2:600`),
  /// preserved verbatim so SRT round-trips do not lose them.
  final String? settings;

  Duration get duration => end - start;
  String get text => lines.join('\n');

  /// Text with simple markup tags (`<i>`, `<b>`, `<font ...>`) removed,
  /// for reading-speed checks and plain previews.
  String get plainText =>
      text.replaceAll(RegExp(r'<[^>]*>'), '').replaceAll('\n', ' ').trim();

  bool isActiveAt(Duration time) => time >= start && time < end;

  CaptionCue shiftedBy(Duration offset) {
    return CaptionCue(
      id: id,
      start: start + offset,
      end: end + offset,
      lines: lines,
      speaker: speaker,
      settings: settings,
    );
  }

  Map<String, Object?> toJson() => {
        if (id != null) 'id': id,
        'startMs': start.inMilliseconds,
        'endMs': end.inMilliseconds,
        'lines': lines,
        if (speaker != null) 'speaker': speaker,
        if (settings != null) 'settings': settings,
      };

  @override
  bool operator ==(Object other) =>
      other is CaptionCue &&
      other.id == id &&
      other.start == start &&
      other.end == end &&
      other.speaker == speaker &&
      other.settings == settings &&
      _linesEq(other.lines, lines);

  @override
  int get hashCode =>
      Object.hash(id, start, end, speaker, settings, Object.hashAll(lines));

  @override
  String toString() => 'CaptionCue($start..$end, "$text")';
}

bool _linesEq(List<String> a, List<String> b) {
  if (a.length != b.length) {
    return false;
  }
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) {
      return false;
    }
  }
  return true;
}

/// A non-fatal caption quality problem found by [CaptionTrack.validate].
class CaptionIssue {
  const CaptionIssue({
    required this.code,
    required this.message,
    required this.cueIndex,
  });

  /// Machine-readable code: `overlap`, `long-line`, `fast-reading`,
  /// `short-cue`, `many-lines`.
  final String code;
  final String message;

  /// Index into [CaptionTrack.cues] (sorted order).
  final int cueIndex;

  @override
  String toString() => 'CaptionIssue($code, cue $cueIndex: $message)';
}

/// A styled set of cues in one language. Cues are stored sorted by start
/// time (then end time); overlapping cues are allowed in the model but
/// reported by [validate], because SRT players handle them inconsistently.
class CaptionTrack {
  CaptionTrack({
    required String id,
    required this.name,
    this.languageTag = 'en',
    List<CaptionCue> cues = const [],
    CaptionStyle? style,
  })  : id = checkId('id', id),
        cues = List.unmodifiable(_sorted(cues)),
        style = style ?? CaptionStyle() {
    if (name.trim().isEmpty) {
      throw ArgumentError.value(name, 'name', 'must not be empty');
    }
    if (!RegExp(r'^[A-Za-z]{2,3}(-[A-Za-z0-9]+)*$').hasMatch(languageTag)) {
      throw ArgumentError.value(
        languageTag,
        'languageTag',
        'expected a BCP-47-like tag, e.g. en, pa, pa-Guru',
      );
    }
  }

  factory CaptionTrack.fromJson(Map<String, Object?> json) {
    final styleJson = json['style'];
    return CaptionTrack(
      id: json['id'] as String? ?? '',
      name: json['name'] as String? ?? '',
      languageTag: json['languageTag'] as String? ?? 'en',
      cues: [
        for (final cue in (json['cues'] as List<Object?>? ?? const []))
          CaptionCue.fromJson((cue as Map).cast<String, Object?>()),
      ],
      style: styleJson == null
          ? null
          : CaptionStyle.fromJson((styleJson as Map).cast<String, Object?>()),
    );
  }

  static List<CaptionCue> _sorted(List<CaptionCue> cues) {
    final copy = [...cues];
    copy.sort((a, b) {
      final byStart = a.start.compareTo(b.start);
      return byStart != 0 ? byStart : a.end.compareTo(b.end);
    });
    return copy;
  }

  final String id;
  final String name;

  /// BCP-47-like tag, e.g. `en`, `pa`, `pa-Guru` (Punjabi in Gurmukhi).
  final String languageTag;
  final List<CaptionCue> cues;
  final CaptionStyle style;

  bool get isEmpty => cues.isEmpty;

  /// End of the last cue, or zero for an empty track.
  Duration get totalDuration => cues.isEmpty
      ? Duration.zero
      : cues.map((c) => c.end).reduce((a, b) => a > b ? a : b);

  List<CaptionCue> activeCuesAt(Duration time) => [
        for (final cue in cues)
          if (cue.isActiveAt(time)) cue
      ];

  /// Returns a copy with every cue shifted; throws if that would move a
  /// cue before zero.
  CaptionTrack shiftedBy(Duration offset) {
    return CaptionTrack(
      id: id,
      name: name,
      languageTag: languageTag,
      cues: [for (final cue in cues) cue.shiftedBy(offset)],
      style: style,
    );
  }

  CaptionTrack withStyle(CaptionStyle newStyle) {
    return CaptionTrack(
      id: id,
      name: name,
      languageTag: languageTag,
      cues: cues,
      style: newStyle,
    );
  }

  /// Quality checks (not format errors): overlaps, lines over 42 chars,
  /// reading speed over 21 chars/sec, cues under 500ms, over 2 lines.
  /// Thresholds are common caption-guideline values, reported as issues
  /// for the editor UI to surface — never silently "fixed".
  List<CaptionIssue> validate() {
    final issues = <CaptionIssue>[];
    for (var i = 0; i < cues.length; i++) {
      final cue = cues[i];
      if (i > 0 && cue.start < cues[i - 1].end) {
        issues.add(CaptionIssue(
          code: 'overlap',
          message: 'cue starts before previous cue ends',
          cueIndex: i,
        ));
      }
      if (cue.lines.length > 2) {
        issues.add(CaptionIssue(
          code: 'many-lines',
          message: '${cue.lines.length} lines (guideline: at most 2)',
          cueIndex: i,
        ));
      }
      for (final line in cue.lines) {
        if (line.length > 42) {
          issues.add(CaptionIssue(
            code: 'long-line',
            message: 'line of ${line.length} chars (guideline: at most 42)',
            cueIndex: i,
          ));
          break;
        }
      }
      final seconds = cue.duration.inMicroseconds / 1000000.0;
      if (seconds > 0 && cue.plainText.length / seconds > 21) {
        issues.add(CaptionIssue(
          code: 'fast-reading',
          message: '${(cue.plainText.length / seconds).toStringAsFixed(1)} '
              'chars/sec (guideline: at most 21)',
          cueIndex: i,
        ));
      }
      if (cue.duration < const Duration(milliseconds: 500)) {
        issues.add(CaptionIssue(
          code: 'short-cue',
          message: 'cue shorter than 500ms',
          cueIndex: i,
        ));
      }
    }
    return issues;
  }

  Map<String, Object?> toJson() => {
        'id': id,
        'name': name,
        'languageTag': languageTag,
        'style': style.toJson(),
        'cues': [for (final cue in cues) cue.toJson()],
      };

  @override
  bool operator ==(Object other) =>
      other is CaptionTrack &&
      other.id == id &&
      other.name == name &&
      other.languageTag == languageTag &&
      other.style == style &&
      _cuesEq(other.cues, cues);

  @override
  int get hashCode =>
      Object.hash(id, name, languageTag, style, Object.hashAll(cues));

  @override
  String toString() => 'CaptionTrack($id, $languageTag, ${cues.length} cues)';
}

bool _cuesEq(List<CaptionCue> a, List<CaptionCue> b) {
  if (a.length != b.length) {
    return false;
  }
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) {
      return false;
    }
  }
  return true;
}
