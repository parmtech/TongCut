import 'package:tongcut_text/tongcut_text.dart';

import '../harness.dart';

const String canonicalSrt = '1\n'
    '00:00:01,000 --> 00:00:03,500\n'
    'ਸਤਿ ਸ੍ਰੀ ਅਕਾਲ\n'
    'ਪੰਜਾਬੀ ਕੈਪਸ਼ਨ\n'
    '\n'
    '2\n'
    '00:00:04,000 --> 00:00:06,250\n'
    'Hello, world!\n'
    '\n'
    '3\n'
    '01:02:03,004 --> 01:02:05,000 X1:10 X2:600\n'
    '<i>styled</i> line\n'
    '\n';

void runSrtSuite(Harness h) {
  h.test('canonical SRT round-trips byte-for-byte (incl. Gurmukhi)', () {
    final cues = parseSrt(canonicalSrt);
    h.expectEq(cues.length, 3);
    h.expectEq(cues[0].start, ms(1000));
    h.expectEq(cues[0].end, ms(3500));
    h.expectListEq(cues[0].lines, ['ਸਤਿ ਸ੍ਰੀ ਅਕਾਲ', 'ਪੰਜਾਬੀ ਕੈਪਸ਼ਨ']);
    h.expectEq(cues[2].settings, 'X1:10 X2:600');
    h.expectEq(serializeSrt(cues), canonicalSrt);
    // And again: parse(serialize(parse(x))) is stable.
    h.expectEq(serializeSrt(parseSrt(serializeSrt(cues))), canonicalSrt);
  });

  h.test('tolerates BOM, CRLF, missing/non-sequential indexes', () {
    const messy = '\uFEFF7\r\n'
        '00:00:00,000 --> 00:00:01,500\r\n'
        'first\r\n'
        '\r\n'
        '\r\n'
        '00:00:02.000 --> 00:00:03.25\r\n'
        'second, no index, dot millis\r\n'
        '\r\n'
        '42\r\n'
        '00:00:04,5 --> 00:00:05,000\r\n'
        'third\r\n';
    final cues = parseSrt(messy);
    h.expectEq(cues.length, 3);
    h.expectEq(cues[1].start, ms(2000));
    h.expectEq(cues[1].end, ms(3250), '2-digit millis right-padded');
    h.expectEq(cues[2].start, ms(4500), '1-digit millis right-padded');
    final out = serializeSrt(cues);
    h.expectTrue(out.startsWith('1\n00:00:00,000 --> 00:00:01,500\n'));
    h.expectTrue(out.contains('\n2\n00:00:02,000 --> 00:00:03,250\n'));
    h.expectTrue(out.contains('\n3\n00:00:04,500 --> 00:00:05,000\n'));
  });

  h.test('empty and whitespace input parse to no cues', () {
    h.expectEq(parseSrt('').length, 0);
    h.expectEq(parseSrt('\n\n  \n').length, 0);
    h.expectEq(serializeSrt(const []), '');
  });

  h.test('timing edge cases: zero, hour rollover, >99 hours', () {
    h.expectEq(formatSrtTimestamp(Duration.zero), '00:00:00,000');
    h.expectEq(
      formatSrtTimestamp(
          const Duration(hours: 1, minutes: 2, seconds: 3, milliseconds: 4)),
      '01:02:03,004',
    );
    h.expectEq(
      formatSrtTimestamp(const Duration(hours: 100, milliseconds: 999)),
      '100:00:00,999',
    );
    final cues = parseSrt(
      '1\n100:00:00,999 --> 100:00:02,000\nfar future\n',
    );
    h.expectEq(
        cues.single.start, const Duration(hours: 100, milliseconds: 999));
    h.expectThrows<ArgumentError>(
      () => formatSrtTimestamp(const Duration(milliseconds: -1)),
    );
  });

  h.test('malformed input gives honest line-numbered errors', () {
    void bad(String source, String messagePart, int line) {
      try {
        parseSrt(source);
        h.expectTrue(false, 'expected SrtParseException for: $source');
      } on SrtParseException catch (e) {
        h.expectEq(e.lineNumber, line, source);
        h.expectTrue(
          e.message.contains(messagePart),
          '"${e.message}" should contain "$messagePart"',
        );
      }
    }

    bad('hello\n', 'expected cue index or timing', 1);
    bad('1\nnot a timing line\ntext\n', 'expected cue index or timing', 2);
    bad('1\n00:00:01 --> 00:00:02\ntext\n', 'malformed timing', 2);
    bad(
      '1\n00:00:01,0000 --> 00:00:02,000\ntext\n',
      'malformed timing',
      2,
    );
    bad(
      '1\n00:60:01,000 --> 00:60:02,000\ntext\n',
      'minutes/seconds must be < 60',
      2,
    );
    bad(
      '1\n00:00:02,000 --> 00:00:02,000\ntext\n',
      'end must be after start',
      2,
    );
    bad(
      '1\n00:00:03,000 --> 00:00:02,000\ntext\n',
      'end must be after start',
      2,
    );
    bad('1\n00:00:01,000 --> 00:00:02,000\n', 'no text lines', 2);
    bad('1\n00:00:01,000 --> 00:00:02,000\n\n', 'no text lines', 2);
    bad('5\n', 'no timing line', 1);
    bad(
      '1\n00:00:01,000 --> 00:00:02,000\ntext\n'
          '2\n00:00:03,000 --> 00:00:04,000\nmore\n',
      'missing blank line',
      4,
    );
  });

  h.test('numeric caption text is not mistaken for an index', () {
    final cues = parseSrt(
      '1\n00:00:01,000 --> 00:00:02,000\n42\nthe answer\n\n'
      '2\n00:00:03,000 --> 00:00:04,000\ndone\n',
    );
    h.expectListEq(cues[0].lines, ['42', 'the answer']);
    h.expectEq(cues.length, 2);
  });

  h.test('parseSrtTrack wraps cues with identity and style', () {
    final track = parseSrtTrack(
      canonicalSrt,
      id: 'pa1',
      name: 'Punjabi',
      languageTag: 'pa-Guru',
      style: captionPresetById('gurmukhi-readable')!.style,
    );
    h.expectEq(track.cues.length, 3);
    h.expectEq(track.languageTag, 'pa-Guru');
    h.expectEq(serializeSrtTrack(track), canonicalSrt);
  });
}
