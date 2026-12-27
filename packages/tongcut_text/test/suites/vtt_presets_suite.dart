import 'package:tongcut_text/tongcut_text.dart';

import '../harness.dart';

CaptionTrack sampleTrack() {
  return CaptionTrack(
    id: 'vtt1',
    name: 'Punjabi',
    languageTag: 'pa-Guru',
    style: captionPresetById('gurmukhi-readable')!.style,
    cues: [
      CaptionCue(
        id: 'intro',
        start: ms(1000),
        end: ms(3500),
        lines: const ['ਸਤਿ ਸ੍ਰੀ ਅਕਾਲ', 'ਪੰਜਾਬੀ ਕੈਪਸ਼ਨ'],
        speaker: 'Raman',
      ),
      CaptionCue.text(
        start: sec(4),
        end: sec(6),
        text: '5 < 6 & 7 > 2',
      ),
    ],
  );
}

void runVttPresetsSuite(Harness h) {
  h.test('WebVTT export: header, ids, speaker, settings, escaping', () {
    final vtt = exportWebVtt(sampleTrack());
    const expected = 'WEBVTT\n'
        '\n'
        'intro\n'
        '00:00:01.000 --> 00:00:03.500 align:center line:90%\n'
        '<v Raman>ਸਤਿ ਸ੍ਰੀ ਅਕਾਲ\n'
        'ਪੰਜਾਬੀ ਕੈਪਸ਼ਨ</v>\n'
        '\n'
        '00:00:04.000 --> 00:00:06.000 align:center line:90%\n'
        '5 &lt; 6 &amp; 7 &gt; 2\n'
        '\n';
    h.expectEq(vtt, expected);
  });

  h.test('WebVTT preserveMarkup keeps simple tags', () {
    final track = CaptionTrack(
      id: 'v2',
      name: 'x',
      cues: [
        CaptionCue.text(start: sec(0), end: sec(1), text: '<i>whisper</i>'),
      ],
    );
    h.expectTrue(exportWebVtt(track).contains('&lt;i&gt;whisper'));
    h.expectTrue(
      exportWebVtt(track, preserveMarkup: true).contains('<i>whisper</i>'),
    );
  });

  h.test('WebVTT style block and alignment/position settings', () {
    final track = CaptionTrack(
      id: 'v3',
      name: 'x',
      style: captionPresetById('top-banner')!.style,
      cues: [CaptionCue.text(start: sec(0), end: sec(1), text: 'top')],
    );
    final vtt = exportWebVtt(track, includeStyleBlock: true);
    h.expectTrue(vtt.contains('STYLE\n::cue {'));
    h.expectTrue(vtt.contains('color: rgba(232, 226, 119, 1.000);'));
    h.expectTrue(vtt.contains("font-family: 'Noto Sans', sans-serif;"));
    h.expectTrue(vtt.contains('align:center line:10%'));

    final left = CaptionTrack(
      id: 'v4',
      name: 'x',
      style: captionPresetById('minimal-lower-third')!.style,
      cues: [CaptionCue.text(start: sec(0), end: sec(1), text: 'left')],
    );
    h.expectTrue(exportWebVtt(left).contains('align:start line:90%'));
  });

  h.test('WebVTT timestamp formatting', () {
    h.expectEq(formatWebVttTimestamp(Duration.zero), '00:00:00.000');
    h.expectEq(
      formatWebVttTimestamp(
        const Duration(hours: 2, minutes: 3, seconds: 4, milliseconds: 5),
      ),
      '02:03:04.005',
    );
    h.expectThrows<ArgumentError>(
      () => formatWebVttTimestamp(const Duration(seconds: -1)),
    );
    h.expectEq(
      exportWebVtt(CaptionTrack(id: 'e', name: 'empty')),
      'WEBVTT\n\n',
    );
  });

  h.test('own caption presets are complete and lookup works', () {
    h.expectEq(captionStylePresets.length, 7);
    final ids = captionStylePresets.map((p) => p.id).toSet();
    h.expectEq(ids.length, 7, 'preset ids unique');
    for (final preset in captionStylePresets) {
      h.expectTrue(preset.name.isNotEmpty);
      h.expectTrue(preset.description.isNotEmpty);
      h.expectTrue(preset.style.fontSizePx > 0);
    }
    h.expectEq(captionPresetById('nope'), null);
    final lemon = captionPresetById('matte-lemon-pop')!;
    h.expectEq(lemon.style.color, TextColor.matteLemon);
    h.expectTrue(lemon.style.stroke!.isVisible);
    final gurmukhi = captionPresetById('gurmukhi-readable')!;
    h.expectEq(gurmukhi.style.font.family, 'Noto Sans Gurmukhi');
    h.expectEq(gurmukhi.style.font.source, FontSource.bundled);
    h.expectTrue(gurmukhi.style.lineSpacingPx > 0);
    // Presets apply cleanly to a track.
    final track = sampleTrack().withStyle(lemon.style);
    h.expectEq(track.style, lemon.style);
  });

  h.test('WebVTT parse: header, NOTE/STYLE skip, ids, voice, settings', () {
    const source = 'WEBVTT - TongCut test\n'
        '\n'
        'NOTE this is a comment\n'
        'spanning two lines\n'
        '\n'
        'STYLE\n'
        '::cue { color: lime }\n'
        '\n'
        'intro\n'
        '00:00:01.000 --> 00:00:03.500 align:center line:90%\n'
        '<v Raman>ਸਤਿ ਸ੍ਰੀ ਅਕਾਲ</v>\n'
        'ਪੰਜਾਬੀ ਕੈਪਸ਼ਨ\n'
        '\n'
        '00:04.000 --> 00:06.250\n'
        '5 &lt; 6 &amp; <i>seven</i>\n';
    final cues = parseWebVtt(source);
    h.expectEq(cues.length, 2);
    h.expectEq(cues[0].id, 'intro');
    h.expectEq(cues[0].start, ms(1000));
    h.expectEq(cues[0].end, ms(3500));
    h.expectEq(cues[0].speaker, 'Raman');
    h.expectEq(cues[0].settings, 'align:center line:90%');
    h.expectEq(cues[0].text, 'ਸਤਿ ਸ੍ਰੀ ਅਕਾਲ\nਪੰਜਾਬੀ ਕੈਪਸ਼ਨ');
    h.expectEq(cues[1].start, ms(4000));
    h.expectEq(cues[1].end, ms(6250));
    h.expectEq(cues[1].text, '5 < 6 & seven');
  });

  h.test('WebVTT export -> parse round-trips cues', () {
    final cues = parseWebVtt(exportWebVtt(sampleTrack()));
    h.expectEq(cues.length, 2);
    h.expectEq(cues[0].id, 'intro');
    h.expectEq(cues[0].speaker, 'Raman');
    h.expectEq(cues[0].start, ms(1000));
    h.expectEq(cues[0].end, ms(3500));
    h.expectEq(cues[1].text, '5 < 6 & 7 > 2');
  });

  h.test('WebVTT parse rejects malformed files with the line named', () {
    void bad(String source, int line) {
      try {
        parseWebVtt(source);
        h.expectTrue(false, 'should have thrown for line $line');
      } on WebVttParseException catch (e) {
        h.expectEq(e.lineNumber, line);
      }
    }

    bad('not a vtt file\n', 1);
    bad('WEBVTT\n\n00:00:02.000 --> 00:00:01.000\nbackwards\n', 3);
    bad('WEBVTT\n\nxx --> 00:00:01.000\nbad time\n', 3);
    bad('WEBVTT\n\n00:00:01.000 --> 00:00:02.000\n', 3);
    bad('WEBVTT\n\nlonely-id\n', 3);
  });
}
