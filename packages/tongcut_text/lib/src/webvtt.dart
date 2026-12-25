/// WebVTT export (export only in S9; no WebVTT parser).
library;

import 'caption.dart';
import 'model.dart';

/// `HH:MM:SS.mmm` — hours always present, pad to at least 2 digits.
String formatWebVttTimestamp(Duration time) {
  if (time.isNegative) {
    throw ArgumentError.value(time, 'time', 'must not be negative');
  }
  final totalMs = time.inMilliseconds;
  final ms = totalMs % 1000;
  final totalSeconds = totalMs ~/ 1000;
  final s = totalSeconds % 60;
  final m = (totalSeconds ~/ 60) % 60;
  final h = totalSeconds ~/ 3600;
  String two(int v) => v.toString().padLeft(2, '0');
  return '${two(h)}:${two(m)}:${two(s)}.${ms.toString().padLeft(3, '0')}';
}

String _escapeVttText(String text) => text
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;');

String _alignSetting(TextAlignment alignment) {
  switch (alignment) {
    case TextAlignment.left:
      return 'align:start';
    case TextAlignment.center:
    case TextAlignment.justify:
      return 'align:center';
    case TextAlignment.right:
      return 'align:end';
  }
}

String _lineSetting(CaptionVerticalPosition position) {
  switch (position) {
    case CaptionVerticalPosition.top:
      return 'line:10%';
    case CaptionVerticalPosition.center:
      return 'line:50%';
    case CaptionVerticalPosition.bottom:
      return 'line:90%';
  }
}

/// Exports [track] as WebVTT.
///
/// - Cue ids and speakers are kept (`<v Speaker>text</v>`).
/// - By default cue text is escaped (`&`, `<`, `>`), so authored markup
///   like `<i>` shows literally. Pass [preserveMarkup] to keep simple
///   WebVTT markup (`<i>`, `<b>`, `<u>`) as-is — only for trusted text.
/// - [includeStyleBlock] emits a `STYLE` block mapping the track style
///   (colour, background, font family/size) to `::cue` CSS. Alignment and
///   vertical position are emitted as per-cue settings either way.
/// - SRT positioning [CaptionCue.settings] have no WebVTT meaning and
///   are not emitted.
String exportWebVtt(
  CaptionTrack track, {
  bool preserveMarkup = false,
  bool includeStyleBlock = false,
}) {
  final buffer = StringBuffer()
    ..writeln('WEBVTT')
    ..writeln();
  if (includeStyleBlock) {
    final style = track.style;
    buffer
      ..writeln('STYLE')
      ..writeln('::cue {')
      ..writeln('  color: ${style.color.toCss()};');
    if (style.backgroundColor != null) {
      buffer.writeln('  background-color: ${style.backgroundColor!.toCss()};');
    }
    buffer
      ..writeln("  font-family: '${style.font.family}', sans-serif;")
      ..writeln('  font-size: ${style.fontSizePx.toStringAsFixed(0)}px;')
      ..writeln('}')
      ..writeln();
  }
  final settings = '${_alignSetting(track.style.alignment)} '
      '${_lineSetting(track.style.verticalPosition)}';
  for (final cue in track.cues) {
    if (cue.id != null && cue.id!.trim().isNotEmpty) {
      buffer.writeln(cue.id!.trim());
    }
    buffer.writeln(
      '${formatWebVttTimestamp(cue.start)} --> '
      '${formatWebVttTimestamp(cue.end)} $settings',
    );
    final body = cue.lines
        .map((line) => preserveMarkup ? line : _escapeVttText(line))
        .join('\n');
    if (cue.speaker != null && cue.speaker!.trim().isNotEmpty) {
      buffer.writeln('<v ${_escapeVttText(cue.speaker!.trim())}>$body</v>');
    } else {
      buffer.writeln(body);
    }
    buffer.writeln();
  }
  return buffer.toString();
}
