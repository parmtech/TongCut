/// Filter/transition/template preset behaviour.
library;

import 'package:tongcut_assets/tongcut_assets.dart';

import '../harness.dart';

void registerPresetsSuite(Harness h) {
  h.test('filter chain uses LGPL filters only, intensity lerps', () {
    final preset = FilterPreset(
      id: 'x',
      name: 'X',
      redShift: 0.1,
      blueShift: -0.2,
      hueDegrees: -6,
      saturation: 1.4,
      gamma: 1.1,
    );
    final full = preset.ffmpegFilter();
    h.expectTrue(full.contains('colorbalance=rs=0.1:gs=0:bs=-0.2'));
    h.expectTrue(full.contains('hue=h=-6:s=1.4'));
    h.expectTrue(full.contains('curves='));
    h.expectFalse(full.contains('eq='));
    h.expectEq(preset.ffmpegFilter(intensity: 0), 'null');
    final half = preset.ffmpegFilter(intensity: 0.5);
    h.expectTrue(half.contains('rs=0.05'), half);
    h.expectTrue(half.contains('s=1.2'), half);
    h.expectThrows<ArgumentError>(() => preset.ffmpegFilter(intensity: 2));
  });

  h.test('mono preset zeroes saturation', () {
    final mono = FilterPreset(id: 'm', name: 'M', saturation: 0);
    h.expectTrue(mono.ffmpegFilter().contains('s=0'));
  });

  h.test('filter validation rejects out-of-range params', () {
    h.expectThrows<ArgumentError>(
      () => FilterPreset(id: 'x', name: 'X', redShift: 2),
    );
    h.expectThrows<ArgumentError>(
      () => FilterPreset(id: 'x', name: 'X', saturation: -1),
    );
    h.expectThrows<ArgumentError>(
      () => FilterPreset(id: 'x', name: 'X', gamma: 0),
    );
  });

  h.test('transition xfade string and validation', () {
    final t = TransitionPreset(
      id: 'fade-soft',
      name: 'Soft Fade',
      xfade: 'fade',
      defaultDurationSeconds: 0.5,
    );
    h.expectEq(
      t.ffmpegFilter(offsetSeconds: 1.5),
      'xfade=transition=fade:duration=0.5:offset=1.5',
    );
    h.expectEq(
      t.ffmpegFilter(offsetSeconds: 0, durationSeconds: 0.25),
      'xfade=transition=fade:duration=0.25:offset=0',
    );
    h.expectThrows<ArgumentError>(
      () => TransitionPreset(id: 'x', name: 'X', xfade: 'not-real'),
    );
    h.expectThrows<ArgumentError>(() => t.ffmpegFilter(offsetSeconds: -1));
  });

  h.test('template instantiate builds sequential skeleton', () {
    final template = TemplateDef(
      id: 'reel',
      name: 'Reel',
      canvas: '9:16',
      filterId: 'vivid-pop',
      textSlots: const ['title'],
      slots: const [
        TemplateSlot(index: 0, durationSeconds: 2, transitionIn: 'fade-soft'),
        TemplateSlot(index: 1, durationSeconds: 2.5, transitionIn: 'slide-up'),
      ],
    );
    h.expectClose(template.totalDurationSeconds, 4.5);
    h.expectClose(template.aspectRatio, 0.5625);
    final doc = template.instantiate(['a.mp4', 'b.mp4']);
    h.expectEq(doc['templateId'], 'reel');
    h.expectEq(doc['totalDurationSeconds'], 4.5);
    final clips = doc['clips'] as List<Object?>;
    h.expectEq(clips.length, 2);
    final second = clips[1] as Map<String, Object?>;
    h.expectEq(second['startSeconds'], 2.0);
    h.expectEq(second['mediaId'], 'b.mp4');
    h.expectThrows<ArgumentError>(() => template.instantiate(['only']));
    h.expectThrows<ArgumentError>(() => template.instantiate(['a', ' ']));
  });

  h.test('word sticker + text style parsing and validation', () {
    final sticker = WordSticker.fromJson(const {
      'id': 'mubarak',
      'name': 'Mubarak',
      'category': 'punjabi',
      'format': 'word',
      'content': 'ਮੁਬਾਰਕ',
      'fontId': 'noto-sans-gurmukhi',
      'glyphVerifiedIn': 'NotoSansGurmukhi-Regular.ttf',
    });
    h.expectEq(sticker.category, 'punjabi');
    h.expectThrows<FormatException>(
      () => WordSticker.fromJson(const {'format': 'svg'}),
    );
    h.expectThrows<ArgumentError>(
      () => WordSticker(id: 'x', name: 'X', content: ' ', fontId: 'f'),
    );
    final style = TextStylePreset.fromJson(const {
      'id': 'punjabi-title',
      'name': 'Punjabi Title',
      'category': 'punjabi',
      'fontId': 'noto-sans-gurmukhi',
      'bold': true,
      'box': true,
      'sizeFraction': 0.075,
      'x': 0.05,
      'y': 0.08,
      'color': '#E8E277',
      'sampleText': 'ਪੰਜਾਬੀ',
    });
    h.expectEq(style.colorArgb, 0xFFE8E277);
    h.expectTrue(style.bold && style.box);
    h.expectThrows<FormatException>(
      () => TextStylePreset.fromJson(const {
        'id': 'x',
        'name': 'X',
        'fontId': 'noto-sans',
        'color': 'lemon',
      }),
    );
    h.expectThrows<ArgumentError>(
      () => TextStylePreset(
        id: 'x',
        name: 'X',
        fontId: 'noto-sans',
        sizeFraction: 1,
        colorArgb: 0xFFFFFFFF,
      ),
    );
  });

  h.test('expansion xfade primitives are allowlisted', () {
    for (final xfade in [
      'fadeblack',
      'fadewhite',
      'wipeup',
      'slideleft',
      'zoomin',
      'hblur',
      'circlecrop',
      'squeezeh',
    ]) {
      final t = TransitionPreset(
        id: 'x-$xfade',
        name: xfade,
        category: 'wedding',
        xfade: xfade,
      );
      h.expectEq(t.category, 'wedding');
      h.expectTrue(t.ffmpegFilter(offsetSeconds: 0).contains(xfade));
    }
  });

  h.test('template validation', () {
    h.expectThrows<ArgumentError>(
      () => TemplateDef(
        id: 'x',
        name: 'X',
        canvas: 'wide',
        filterId: 'f',
        textSlots: const [],
        slots: const [
          TemplateSlot(index: 0, durationSeconds: 1, transitionIn: 'fade-soft'),
        ],
      ),
    );
    h.expectThrows<ArgumentError>(
      () => TemplateDef(
        id: 'x',
        name: 'X',
        canvas: '9:16',
        filterId: 'f',
        textSlots: const [],
        slots: const [],
      ),
    );
  });
}
