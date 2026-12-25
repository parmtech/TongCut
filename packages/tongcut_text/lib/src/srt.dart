/// SRT (SubRip) parsing and serialization.
///
/// Parser contract:
/// - Tolerates a UTF-8 BOM, CRLF/CR/LF line endings, blank lines between
///   cues, a missing numeric index, non-sequential indexes (renumbered on
///   serialize), `.` instead of `,` before milliseconds, 1-3 millisecond
///   digits (right-padded), and trailing positioning settings on the
///   timing line (preserved in [CaptionCue.settings]).
/// - Rejects, with [SrtParseException] naming the 1-based line: garbage
///   where an index/timing line is expected, malformed timestamps,
///   minutes/seconds >= 60, more than 3 millisecond digits, end <= start,
///   and a cue with no text lines.
/// - Empty/whitespace-only input parses to an empty cue list.
///
/// Serializer contract: canonical SRT — sequential indexes from 1,
/// `HH:MM:SS,mmm` timestamps (hours pad to 2, grow beyond 99), multi-line
/// text preserved, blank line after every cue including the last.
/// Canonical input therefore round-trips byte-for-byte.
library;

import 'caption.dart';

/// A malformed-SRT error with the offending 1-based [lineNumber].
class SrtParseException implements Exception {
  const SrtParseException(this.message, this.lineNumber, [this.lineText]);

  final String message;
  final int lineNumber;
  final String? lineText;

  @override
  String toString() => 'SrtParseException(line $lineNumber): $message'
      '${lineText == null ? '' : ' — "$lineText"'}';
}

final RegExp _timingPattern = RegExp(
  r'^(\d+):(\d{1,2}):(\d{1,2})[,.](\d{1,3})\s+-->\s+'
  r'(\d+):(\d{1,2}):(\d{1,2})[,.](\d{1,3})(?:\s+(.*\S))?\s*$',
);
final RegExp _indexPattern = RegExp(r'^\d+$');

Duration _timestamp(
  String hours,
  String minutes,
  String seconds,
  String millis,
  int lineNumber,
  String lineText,
) {
  final m = int.parse(minutes);
  final s = int.parse(seconds);
  if (m >= 60 || s >= 60) {
    throw SrtParseException(
      'minutes/seconds must be < 60 in timestamp',
      lineNumber,
      lineText,
    );
  }
  return Duration(
    hours: int.parse(hours),
    minutes: m,
    seconds: s,
    milliseconds: int.parse(millis.padRight(3, '0')),
  );
}

/// Parses SRT [source] into cues, in file order.
List<CaptionCue> parseSrt(String source) {
  var text = source;
  if (text.startsWith('\uFEFF')) {
    text = text.substring(1);
  }
  final lines =
      text.replaceAll('\r\n', '\n').replaceAll('\r', '\n').split('\n');
  final cues = <CaptionCue>[];
  var i = 0;

  String? peekAfter(int index) =>
      index + 1 < lines.length ? lines[index + 1] : null;

  String? peekNonBlank() {
    var j = i;
    while (j < lines.length && lines[j].trim().isEmpty) {
      j++;
    }
    return j < lines.length ? lines[j] : null;
  }

  while (true) {
    // Skip blank separators between cues.
    while (i < lines.length && lines[i].trim().isEmpty) {
      i++;
    }
    if (i >= lines.length) {
      break;
    }

    var line = lines[i].trim();
    // Optional numeric index line.
    if (_indexPattern.hasMatch(line)) {
      final indexLineNumber = i + 1;
      i++;
      while (i < lines.length && lines[i].trim().isEmpty) {
        i++;
      }
      if (i >= lines.length) {
        throw SrtParseException(
          'cue index with no timing line after it',
          indexLineNumber,
          line,
        );
      }
      line = lines[i].trim();
    }

    final timingLineNumber = i + 1;
    final match = _timingPattern.firstMatch(line);
    if (match == null) {
      throw SrtParseException(
        line.contains('-->')
            ? 'malformed timing line (expected '
                'HH:MM:SS,mmm --> HH:MM:SS,mmm)'
            : 'expected cue index or timing line',
        timingLineNumber,
        lines[i],
      );
    }
    final start = _timestamp(
      match.group(1)!,
      match.group(2)!,
      match.group(3)!,
      match.group(4)!,
      timingLineNumber,
      lines[i],
    );
    final end = _timestamp(
      match.group(5)!,
      match.group(6)!,
      match.group(7)!,
      match.group(8)!,
      timingLineNumber,
      lines[i],
    );
    if (end <= start) {
      throw SrtParseException(
        'cue end must be after start',
        timingLineNumber,
        lines[i],
      );
    }
    final settings = match.group(9);
    i++;

    final textLines = <String>[];
    while (i < lines.length && lines[i].trim().isNotEmpty) {
      // A timing/index line immediately after text with no blank
      // separator is almost certainly a missing blank line; treating it
      // as caption text would silently corrupt both cues, so error.
      final candidate = lines[i].trim();
      if (textLines.isNotEmpty &&
          (_timingPattern.hasMatch(candidate) ||
              (_indexPattern.hasMatch(candidate) &&
                  peekAfter(i) != null &&
                  _timingPattern.hasMatch(peekAfter(i)!.trim())))) {
        throw SrtParseException(
          'missing blank line between cues',
          i + 1,
          lines[i],
        );
      }
      textLines.add(lines[i].trimRight());
      i++;
    }
    if (textLines.isEmpty) {
      throw SrtParseException(
        'cue has no text lines',
        timingLineNumber,
        lines[timingLineNumber - 1],
      );
    }
    cues.add(CaptionCue(
      start: start,
      end: end,
      lines: textLines,
      settings: settings,
    ));
    // peekNonBlank keeps the loop honest about trailing blank lines;
    // the blank-skip at the top handles the actual advance.
    if (peekNonBlank() == null) {
      break;
    }
  }
  return cues;
}

/// Parses SRT into a [CaptionTrack] with the given identity/style.
CaptionTrack parseSrtTrack(
  String source, {
  required String id,
  required String name,
  String languageTag = 'en',
  CaptionStyle? style,
}) {
  return CaptionTrack(
    id: id,
    name: name,
    languageTag: languageTag,
    cues: parseSrt(source),
    style: style,
  );
}

/// `HH:MM:SS,mmm` — hours pad to at least 2 digits.
String formatSrtTimestamp(Duration time) {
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
  return '${two(h)}:${two(m)}:${two(s)},${ms.toString().padLeft(3, '0')}';
}

/// Serializes cues to canonical SRT. Indexes are regenerated from 1;
/// [CaptionCue.speaker]/[CaptionCue.id] have no SRT representation and
/// are dropped (use WebVTT to keep them).
String serializeSrt(List<CaptionCue> cues) {
  final buffer = StringBuffer();
  for (var i = 0; i < cues.length; i++) {
    final cue = cues[i];
    buffer
      ..writeln(i + 1)
      ..write(formatSrtTimestamp(cue.start))
      ..write(' --> ')
      ..write(formatSrtTimestamp(cue.end));
    if (cue.settings != null && cue.settings!.trim().isNotEmpty) {
      buffer.write(' ${cue.settings!.trim()}');
    }
    buffer.writeln();
    for (final line in cue.lines) {
      buffer.writeln(line);
    }
    buffer.writeln();
  }
  return buffer.toString();
}

/// Serializes a whole track (style is not representable in SRT).
String serializeSrtTrack(CaptionTrack track) => serializeSrt(track.cues);
