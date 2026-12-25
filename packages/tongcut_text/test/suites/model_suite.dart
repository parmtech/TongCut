import 'package:tongcut_text/tongcut_text.dart';

import '../harness.dart';

void runModelSuite(Harness h) {
  h.test('colour parse/hex/ffmpeg/ASS/CSS forms', () {
    h.expectEq(TextColor.parse('#E8E277'), TextColor.matteLemon);
    h.expectEq(TextColor.parse('80FF0000').a, 0x80);
    h.expectEq(TextColor.matteLemon.toHex(), '#FFE8E277');
    h.expectEq(TextColor.matteLemon.toFfmpeg(), '0xE8E277');
    h.expectEq(
      const TextColor(0x80FF0000).toFfmpeg(),
      '0xFF0000@0.502',
    );
    // ASS: alpha inverted (00 opaque), bytes BBGGRR.
    h.expectEq(TextColor.white.toAss(), '&H00FFFFFF');
    h.expectEq(const TextColor(0xB3000000).toAss(), '&H4C000000');
    h.expectEq(TextColor.matteLemon.toCss(), 'rgba(232, 226, 119, 1.000)');
    h.expectThrows<FormatException>(() => TextColor.parse('#XYZ'));
    h.expectThrows<FormatException>(() => TextColor.parse('#12345'));
  });

  h.test('font ref validation and Gurmukhi recommendation', () {
    h.expectEq(recommendedGurmukhiFont.family, 'Noto Sans Gurmukhi');
    h.expectEq(recommendedGurmukhiFont.source, FontSource.bundled);
    h.expectTrue(gurmukhiFontLicensingNote.contains('OFL'));
    h.expectTrue(gurmukhiFontLicensingNote.contains('NOT RUN'));
    h.expectThrows<ArgumentError>(() => FontRef(family: ' '));
    h.expectThrows<ArgumentError>(() => FontRef(family: 'X', weight: 50));
    h.expectThrows<ArgumentError>(
      () => FontRef(family: 'X', source: FontSource.userFile),
    );
    h.expectTrue(FontRef(family: 'X', weight: 700).isBold);
    h.expectFalse(FontRef(family: 'X', weight: 500).isBold);
  });

  h.test('text layer holds Gurmukhi content and effects', () {
    final layer = TextLayer(
      id: 't1',
      content: 'ਸਤਿ ਸ੍ਰੀ ਅਕਾਲ\nਪੰਜਾਬੀ ਕੈਪਸ਼ਨ',
      start: sec(1),
      end: sec(4),
      font: recommendedGurmukhiFont,
      fontSizePx: 54,
      color: TextColor.matteLemon,
      stroke: TextStroke(widthPx: 4),
      shadow: TextShadow(),
      glow: TextGlow(radiusPx: 12, color: TextColor.matteLemon),
      background: TextBackground(color: const TextColor(0x99000000)),
      alignment: TextAlignment.center,
      animationIn: TextAnimation(
        type: TextAnimationType.fade,
        duration: ms(400),
      ),
      animationOut: TextAnimation(
        type: TextAnimationType.slideDown,
        duration: ms(300),
      ),
    );
    h.expectTrue(layer.isMultiline);
    h.expectEq(layer.lines.length, 2);
    h.expectEq(layer.lines[0], 'ਸਤਿ ਸ੍ਰੀ ਅਕਾਲ');
    h.expectTrue(layer.isActiveAt(sec(1)));
    h.expectTrue(layer.isActiveAt(sec(3.999)));
    h.expectFalse(layer.isActiveAt(sec(4)), 'end is exclusive');
    h.expectClose(layer.progressAt(sec(2.5)), 0.5);
    h.expectClose(layer.progressAt(sec(0)), 0);
    h.expectClose(layer.progressAt(sec(9)), 1);
  });

  h.test('text layer validation rejects bad values', () {
    TextLayer make({
      String content = 'hi',
      Duration? start,
      Duration? end,
      double fontSizePx = 48,
      double positionX = 0.5,
      double opacity = 1,
      TextAnimation? animationIn,
      TextAnimation? animationOut,
    }) {
      return TextLayer(
        id: 'x',
        content: content,
        start: start ?? sec(0),
        end: end ?? sec(2),
        fontSizePx: fontSizePx,
        positionX: positionX,
        opacity: opacity,
        animationIn: animationIn,
        animationOut: animationOut,
      );
    }

    h.expectThrows<ArgumentError>(() => make(content: '  '), 'content');
    h.expectThrows<ArgumentError>(() => make(end: sec(0)), 'end');
    h.expectThrows<ArgumentError>(
      () => make(start: const Duration(seconds: -1)),
      'start',
    );
    h.expectThrows<ArgumentError>(() => make(fontSizePx: 0), 'fontSizePx');
    h.expectThrows<ArgumentError>(() => make(positionX: 1.5), 'positionX');
    h.expectThrows<ArgumentError>(() => make(opacity: -0.1), 'opacity');
    h.expectThrows<ArgumentError>(
      () => make(
        animationIn: TextAnimation(
          type: TextAnimationType.fade,
          duration: sec(1.5),
        ),
        animationOut: TextAnimation(
          type: TextAnimationType.fade,
          duration: sec(1),
        ),
      ),
      'animation',
    );
    h.expectThrows<ArgumentError>(
      () => TextStroke(widthPx: -1),
      'widthPx',
    );
    h.expectThrows<ArgumentError>(
      () => TextAnimation(duration: const Duration(milliseconds: -5)),
    );
  });

  h.test('text layer JSON round-trip and copyWith clearing', () {
    final layer = TextLayer(
      id: 't9',
      content: 'ਪੰਜਾਬੀ',
      start: ms(250),
      end: ms(2750),
      font: FontRef(
        family: 'Noto Sans Gurmukhi',
        weight: 700,
        source: FontSource.bundled,
        fallbacks: const ['Noto Sans'],
      ),
      stroke: TextStroke(widthPx: 3, color: TextColor.black),
      glow: TextGlow(radiusPx: 8, color: TextColor.matteLemon),
      alignment: TextAlignment.right,
      opacity: 0.9,
      animationIn: TextAnimation(
        type: TextAnimationType.slideUp,
        duration: ms(500),
        easing: AnimationEasing.easeInOut,
      ),
    );
    final restored = TextLayer.fromJson(layer.toJson());
    h.expectEq(restored, layer);
    h.expectEq(restored.hashCode, layer.hashCode);
    final cleared = layer.copyWith(stroke: null, glow: null);
    h.expectEq(cleared.stroke, null);
    h.expectEq(cleared.glow, null);
    h.expectEq(cleared.content, 'ਪੰਜਾਬੀ');
    h.expectThrows<FormatException>(
      () => TextLayer.fromJson({...layer.toJson(), 'alignment': 'sideways'}),
      'alignment',
    );
  });

  h.test('caption track sorts cues and answers active cues', () {
    final track = CaptionTrack(
      id: 'cap1',
      name: 'Punjabi',
      languageTag: 'pa-Guru',
      cues: [
        CaptionCue.text(start: sec(4), end: sec(6), text: 'ਦੂਜਾ'),
        CaptionCue.text(start: sec(0), end: sec(2), text: 'ਪਹਿਲਾ'),
        CaptionCue.text(start: sec(2), end: sec(4), text: 'ਵਿਚਕਾਰ'),
      ],
    );
    h.expectEq(track.cues[0].text, 'ਪਹਿਲਾ');
    h.expectEq(track.cues[2].text, 'ਦੂਜਾ');
    h.expectEq(track.activeCuesAt(sec(2)).single.text, 'ਵਿਚਕਾਰ');
    h.expectEq(track.activeCuesAt(sec(6)).length, 0);
    h.expectEq(track.totalDuration, sec(6));
    h.expectThrows<ArgumentError>(
      () => CaptionTrack(id: 'x', name: 'x', languageTag: 'not a tag!'),
      'languageTag',
    );
  });

  h.test('caption validate reports overlap/long/fast/short issues', () {
    final track = CaptionTrack(
      id: 'cap2',
      name: 'QA',
      cues: [
        CaptionCue.text(start: sec(0), end: sec(2), text: 'fine cue here'),
        CaptionCue.text(
          start: sec(1),
          end: sec(1.3),
          text: 'overlapping and far too much text to read in time ok',
        ),
        CaptionCue.text(
          start: sec(3),
          end: sec(6),
          text: 'line one\nline two\nline three',
        ),
      ],
    );
    final codes = track.validate().map((i) => i.code).toSet();
    h.expectTrue(codes.contains('overlap'));
    h.expectTrue(codes.contains('long-line'));
    h.expectTrue(codes.contains('fast-reading'));
    h.expectTrue(codes.contains('short-cue'));
    h.expectTrue(codes.contains('many-lines'));
    final clean = CaptionTrack(
      id: 'cap3',
      name: 'Clean',
      cues: [CaptionCue.text(start: sec(0), end: sec(2), text: 'hello')],
    );
    h.expectEq(clean.validate().length, 0);
  });

  h.test('caption track JSON round-trip and shifting', () {
    final track = CaptionTrack(
      id: 'cap4',
      name: 'English',
      cues: [
        CaptionCue(
          id: 'cue-1',
          start: sec(0),
          end: sec(2),
          lines: const ['<i>hello</i>', 'world'],
          speaker: 'Raman',
        ),
      ],
      style: captionPresetById('clean-box')!.style,
    );
    h.expectEq(CaptionTrack.fromJson(track.toJson()), track);
    h.expectEq(track.cues.single.plainText, 'hello world');
    final shifted = track.shiftedBy(sec(10));
    h.expectEq(shifted.cues.single.start, sec(10));
    h.expectThrows<ArgumentError>(() => track.shiftedBy(sec(-1)));
    h.expectThrows<ArgumentError>(
      () => CaptionCue.text(start: sec(2), end: sec(2), text: 'x'),
    );
    h.expectThrows<ArgumentError>(
      () => CaptionCue(start: sec(0), end: sec(1), lines: const ['  ']),
    );
  });

  h.test('sticker layer model validation and JSON', () {
    final sticker = StickerLayer(
      id: 's1',
      kind: StickerKind.animatedImage,
      start: sec(1),
      end: sec(3),
      assetRef: 'assets/stickers/star.gif',
      positionX: 0.8,
      positionY: 0.2,
      scale: 1.5,
      rotationDeg: -12,
      flipHorizontal: true,
      animationIn: TextAnimation(
        type: TextAnimationType.pop,
        duration: ms(300),
      ),
    );
    h.expectTrue(sticker.isActiveAt(sec(2)));
    h.expectFalse(sticker.isActiveAt(sec(3)));
    h.expectEq(StickerLayer.fromJson(sticker.toJson()), sticker);

    final emoji = StickerLayer(
      id: 's2',
      kind: StickerKind.emoji,
      start: sec(0),
      end: sec(1),
      emojiText: '⭐',
    );
    h.expectEq(emoji.emojiText, '⭐');
    h.expectThrows<ArgumentError>(
      () => StickerLayer(
        id: 'x',
        kind: StickerKind.image,
        start: sec(0),
        end: sec(1),
      ),
      'assetRef',
    );
    h.expectThrows<ArgumentError>(
      () => StickerLayer(
        id: 'x',
        kind: StickerKind.emoji,
        start: sec(0),
        end: sec(1),
        emojiText: '⭐',
        assetRef: 'a.png',
      ),
    );
    h.expectThrows<ArgumentError>(
      () => StickerLayer(
        id: 'x',
        kind: StickerKind.emoji,
        start: sec(0),
        end: sec(1),
        emojiText: '⭐',
        scale: 0,
      ),
      'scale',
    );
    h.expectThrows<FormatException>(
      () => StickerLayer.fromJson({...emoji.toJson(), 'kind': 'video'}),
      'kind',
    );
  });
}
