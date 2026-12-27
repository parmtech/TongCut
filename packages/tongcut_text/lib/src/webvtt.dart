/// WebVTT import + export (export S9; parser added with the
/// audio-depth-2 slice so .vtt captions import like .srt).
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

/// WebVTT parse failure, with the 1-based line that caused it so
/// importers can name it and import nothing (fail closed, like SRT).
class WebVttParseException implements Exception {
  WebVttParseException(this.lineNumber, this.message, [this.lineText]);

  final int lineNumber;
  final String message;
  final String? lineText;

  @override
  String toString() => 'WebVTT parse error at line $lineNumber: $message'
      '${lineText == null ? '' : ' — "$lineText"'}';
}

final _vttTimestamp = RegExp(
  r'^(?:(\d{2,}):)?([0-5]\d):([0-5]\d)\.(\d{3})$',
);

Duration _parseVttTimestamp(String raw, int lineNumber, String line) {
  final match = _vttTimestamp.firstMatch(raw.trim());
  if (match == null) {
    throw WebVttParseException(
      lineNumber,
      'bad WebVTT timestamp "$raw" (want MM:SS.mmm or HH:MM:SS.mmm)',
      line,
    );
  }
  return Duration(
    hours: int.parse(match.group(1) ?? '0'),
    minutes: int.parse(match.group(2)!),
    seconds: int.parse(match.group(3)!),
    milliseconds: int.parse(match.group(4)!),
  );
}

String _unescapeVttText(String text) => text
    .replaceAll('&nbsp;', '\u00A0')
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&amp;', '&');

/// Parses WebVTT [source] into cues (the import half S9 deferred).
///
/// Handles the shapes real files carry: optional BOM, `WEBVTT`
/// header text, `NOTE` / `STYLE` / `REGION` blocks (skipped — style
/// stays the project's caption preset), cue identifiers, cue
/// settings (preserved verbatim in [CaptionCue.settings]), voice
/// spans (`<v Speaker>…</v>` → [CaptionCue.speaker]) and inline
/// markup/timestamp tags (stripped to plain text, entities
/// unescaped — captions render as plain text in preview/export).
/// Anything malformed throws [WebVttParseException] naming the
/// line; callers import nothing on failure.
List<CaptionCue> parseWebVtt(String source) {
  final text = source.startsWith('\uFEFF') ? source.substring(1) : source;
  final lines =
      text.replaceAll('\r\n', '\n').replaceAll('\r', '\n').split('\n');
  if (lines.isEmpty ||
      !(lines.first == 'WEBVTT' ||
          lines.first.startsWith('WEBVTT ') ||
          lines.first.startsWith('WEBVTT\t'))) {
    throw WebVttParseException(
      1,
      'missing WEBVTT header',
      lines.isEmpty ? null : lines.first,
    );
  }
  final cues = <CaptionCue>[];
  var i = 1;
  // Header metadata lines run until the first blank line.
  while (i < lines.length && lines[i].trim().isNotEmpty) {
    i++;
  }
  while (i < lines.length) {
    while (i < lines.length && lines[i].trim().isEmpty) {
      i++;
    }
    if (i >= lines.length) break;
    final blockStart = i;
    final block = <String>[];
    while (i < lines.length && lines[i].trim().isNotEmpty) {
      block.add(lines[i]);
      i++;
    }
    final first = block.first.trim();
    if (first == 'NOTE' ||
        first.startsWith('NOTE ') ||
        first.startsWith('NOTE\t') ||
        first == 'STYLE' ||
        first == 'REGION') {
      continue;
    }
    var cursor = 0;
    String? id;
    if (!block.first.contains('-->')) {
      id = block.first.trim();
      cursor = 1;
      if (block.length < 2) {
        throw WebVttParseException(
          blockStart + 1,
          'cue identifier without a timing line',
          block.first,
        );
      }
    }
    final timingLine = block[cursor];
    final timingLineNumber = blockStart + cursor + 1;
    final arrow = timingLine.indexOf('-->');
    if (arrow < 0) {
      throw WebVttParseException(
        timingLineNumber,
        'expected a cue timing line (start --> end)',
        timingLine,
      );
    }
    final start = _parseVttTimestamp(
      timingLine.substring(0, arrow),
      timingLineNumber,
      timingLine,
    );
    final rest = timingLine.substring(arrow + 3).trim();
    final restParts = rest.split(RegExp(r'\s+'));
    final end = _parseVttTimestamp(
      restParts.first,
      timingLineNumber,
      timingLine,
    );
    if (end <= start) {
      throw WebVttParseException(
        timingLineNumber,
        'cue end is not after its start',
        timingLine,
      );
    }
    final settings =
        restParts.length > 1 ? restParts.sublist(1).join(' ') : null;
    final payload = block.sublist(cursor + 1);
    if (payload.isEmpty) {
      throw WebVttParseException(
        timingLineNumber,
        'cue has no text',
        timingLine,
      );
    }
    String? speaker;
    final plainLines = <String>[];
    for (final rawLine in payload) {
      var line = rawLine;
      final voice = RegExp(r'<v(?:\.[^ >]*)?\s+([^>]*)>').firstMatch(line);
      if (voice != null) {
        speaker ??= _unescapeVttText(voice.group(1)!.trim());
      }
      line = line.replaceAll(RegExp(r'<[^>]*>'), '');
      plainLines.add(_unescapeVttText(line).trimRight());
    }
    if (plainLines.every((l) => l.trim().isEmpty)) {
      throw WebVttParseException(
        timingLineNumber,
        'cue text is empty after removing markup',
        timingLine,
      );
    }
    cues.add(
      CaptionCue(
        id: (id == null || id.isEmpty) ? null : id,
        start: start,
        end: end,
        lines: plainLines,
        speaker: (speaker == null || speaker.isEmpty) ? null : speaker,
        settings: settings,
      ),
    );
  }
  return cues;
}
