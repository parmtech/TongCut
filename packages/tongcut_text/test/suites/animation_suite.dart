import 'package:tongcut_text/tongcut_text.dart';

import '../harness.dart';

TextAnimation _a(TextAnimationType type, int ms,
        [AnimationEasing easing = AnimationEasing.linear]) =>
    TextAnimation(
      type: type,
      duration: Duration(milliseconds: ms),
      easing: easing,
    );

TextAnimFrame _at(
  TextAnimationSet set,
  int localMs, {
  String text = 'Hello',
  int clipMs = 3000,
}) =>
    evaluateTextAnimation(
      set,
      clipDuration: Duration(milliseconds: clipMs),
      localTime: Duration(milliseconds: localMs),
      text: text,
    );

void runAnimationSuite(Harness h) {
  h.test('fade/slide/scale/bounce evaluator endpoints + midpoints', () {
    final fade = TextAnimationSet(
      animationIn: _a(TextAnimationType.fade, 1000),
      animationOut: _a(TextAnimationType.fade, 1000),
    );
    h.expectClose(_at(fade, 0).opacity, 0);
    h.expectClose(_at(fade, 500).opacity, 0.5);
    h.expectClose(_at(fade, 1500).opacity, 1);
    h.expectClose(_at(fade, 2500).opacity, 0.5);
    h.expectClose(_at(fade, 3000).opacity, 0);

    final slide = TextAnimationSet(
      animationIn: _a(TextAnimationType.slideUp, 1000),
      animationOut: _a(TextAnimationType.slideLeft, 1000),
    );
    // 80px on the 1080 reference canvas.
    h.expectClose(_at(slide, 0).offsetYFraction, 80 / 1080);
    h.expectClose(_at(slide, 500).offsetYFraction, 40 / 1080);
    h.expectClose(_at(slide, 1500).offsetYFraction, 0);
    h.expectClose(_at(slide, 3000).offsetXFraction, -80 / 1080);

    final scale = TextAnimationSet(
      animationIn: _a(TextAnimationType.scale, 1000),
      animationOut: _a(TextAnimationType.pop, 1000),
    );
    h.expectClose(_at(scale, 0).scale, 0.2);
    h.expectClose(_at(scale, 500).scale, 0.6);
    h.expectClose(_at(scale, 1500).scale, 1);
    h.expectClose(_at(scale, 3000).scale, 0.2);

    final bounce = TextAnimationSet(
      animationIn: _a(TextAnimationType.bounce, 900),
    );
    h.expectClose(_at(bounce, 0).offsetYFraction, 0);
    // First hop peak at p=1/6: -0.06 * (5/6) * sin(pi/2).
    h.expectClose(_at(bounce, 150).offsetYFraction, -0.05);
    h.expectClose(_at(bounce, 900).offsetYFraction, 0);
    h.expectClose(_at(bounce, 1500).offsetYFraction, 0);
  });

  h.test('loop animations repeat with period', () {
    for (final loop in TextLoopAnimation.values) {
      if (loop == TextLoopAnimation.none) continue;
      final set = TextAnimationSet(
        loop: loop,
        loopPeriod: const Duration(milliseconds: 1000),
      );
      final a = _at(set, 250);
      final b = _at(set, 1250);
      h.expectClose(a.opacity, b.opacity, 1e-9, '$loop opacity');
      h.expectClose(a.scale, b.scale, 1e-9, '$loop scale');
      h.expectClose(a.offsetXFraction, b.offsetXFraction, 1e-9, '$loop x');
      h.expectClose(a.offsetYFraction, b.offsetYFraction, 1e-9, '$loop y');
    }
    final pulse = TextAnimationSet(
      loop: TextLoopAnimation.pulse,
      loopPeriod: const Duration(milliseconds: 1000),
    );
    h.expectClose(_at(pulse, 250).scale, 1.08);
    final fadeLoop = TextAnimationSet(
      loop: TextLoopAnimation.fade,
      loopPeriod: const Duration(milliseconds: 1000),
    );
    h.expectClose(_at(fadeLoop, 0).opacity, 1);
    h.expectClose(_at(fadeLoop, 500).opacity, 0.5);
  });

  h.test('typewriter clusters keep Indic conjuncts together', () {
    // ਸਤਿ = ਸ + ਤ + ਿ(vowel sign) -> clusters [ਸ, ਤਿ]; ਸ੍ਰੀ = ਸ + ੍ + ਰ + ੀ.
    h.expectListEq(splitTextClusters('ਸਤਿ'), ['ਸ', 'ਤਿ']);
    h.expectListEq(splitTextClusters('ਸ੍ਰੀ'), ['ਸ੍ਰੀ']);
    h.expectListEq(splitTextClusters('Hello'), ['H', 'e', 'l', 'l', 'o']);
    h.expectEq(textClusterPrefix('ਸਤਿ ਸ੍ਰੀ', 3), 'ਸਤਿ ');
    h.expectEq(textClusterPrefix('Hello', 99), 'Hello');
    h.expectEq(textClusterPrefix('Hello', 0), '');
  });

  h.test('typewriter evaluator matches export segments', () {
    final set = TextAnimationSet(
      animationIn: _a(TextAnimationType.typewriter, 1000),
      animationOut: _a(TextAnimationType.typewriter, 1000),
    );
    h.expectEq(_at(set, 0).visibleClusters, 0);
    h.expectEq(_at(set, 200).visibleClusters, 1);
    h.expectEq(_at(set, 999).visibleClusters, 5);
    h.expectEq(_at(set, 1500).visibleClusters, null);
    h.expectEq(_at(set, 2800).visibleClusters, 1);
    final segments = typewriterSegments(
      set,
      text: 'Hello',
      clipStart: const Duration(seconds: 2),
      clipDuration: const Duration(seconds: 3),
    )!;
    // 5 reveal + 1 full + 5 erase.
    h.expectEq(segments.length, 11);
    h.expectEq(segments.first.text, 'H');
    h.expectEq(segments.first.start, const Duration(seconds: 2));
    h.expectEq(segments[5].text, 'Hello');
    h.expectEq(segments.last.text, 'H');
    h.expectEq(segments.last.end, const Duration(seconds: 5));
    // Every segment prefix equals the evaluator prefix mid-segment.
    for (final segment in segments) {
      final mid = segment.start +
          Duration(
            microseconds: (segment.end - segment.start).inMicroseconds ~/ 2,
          );
      final frame = _at(
        set,
        (mid - const Duration(seconds: 2)).inMilliseconds,
      );
      final shown = frame.visibleClusters == null
          ? 'Hello'
          : textClusterPrefix('Hello', frame.visibleClusters!);
      h.expectEq(shown, segment.text, 'segment at ${segment.start}');
    }
    // Long text steps are capped.
    final long = typewriterSegments(
      TextAnimationSet(
        animationIn: _a(TextAnimationType.typewriter, 1000),
      ),
      text: 'x' * 500,
      clipStart: Duration.zero,
      clipDuration: const Duration(seconds: 2),
    )!;
    h.expectEq(long.length, maxTypewriterSteps + 1);
    h.expectEq(
      typewriterSegments(
        TextAnimationSet.none,
        text: 'Hi',
        clipStart: Duration.zero,
        clipDuration: const Duration(seconds: 1),
      ),
      null,
    );
  });

  h.test('in+out longer than clip clamp proportionally', () {
    final set = TextAnimationSet(
      animationIn: _a(TextAnimationType.fade, 2000),
      animationOut: _a(TextAnimationType.fade, 2000),
    );
    final (:inDur, :outDur) =
        effectiveAnimDurations(set, const Duration(seconds: 2));
    h.expectEq(inDur, const Duration(seconds: 1));
    h.expectEq(outDur, const Duration(seconds: 1));
    h.expectClose(_at(set, 1000, clipMs: 2000).opacity, 1);
  });

  h.test('ffmpeg expressions mirror evaluator formulas', () {
    final set = TextAnimationSet(
      animationIn: _a(TextAnimationType.bounce, 800, AnimationEasing.easeOut),
      animationOut: _a(TextAnimationType.fade, 500),
      loop: TextLoopAnimation.pulse,
    );
    final expr = buildTextAnimFfmpeg(
      set,
      clipStart: const Duration(seconds: 1),
      clipDuration: const Duration(seconds: 3),
      canvasHeightPx: 720,
    );
    h.expectTrue(expr.alphaExpr.contains('clip((4-t)/0.5,0,1)'));
    // Bounce amplitude 0.06*720 = 43.2px, decaying sine.
    h.expectTrue(expr.yOffsetExpr.contains('-43.2*'));
    h.expectTrue(expr.yOffsetExpr.contains('abs(sin(3*PI*'));
    h.expectTrue(expr.scaleExpr.contains('0.9+0.1*'));
    h.expectTrue(expr.scaleExpr.contains('1+0.08*sin(2*PI*'));
    h.expectEq(expr.xOffsetExpr, '0');
    final identity = buildTextAnimFfmpeg(
      TextAnimationSet.none,
      clipStart: Duration.zero,
      clipDuration: const Duration(seconds: 1),
      canvasHeightPx: 720,
    );
    h.expectTrue(identity.isIdentity);
    // Slide distance scales with canvas height (80 @1080 -> 40 @540).
    final slide = buildTextAnimFfmpeg(
      TextAnimationSet(animationIn: _a(TextAnimationType.slideUp, 500)),
      clipStart: Duration.zero,
      clipDuration: const Duration(seconds: 2),
      canvasHeightPx: 540,
    );
    h.expectTrue(slide.yOffsetExpr.contains('*40)'));
  });

  h.test('animation set + presets JSON round-trip, bad input rejected', () {
    for (final preset in textAnimationPresets) {
      final restored = TextAnimationSet.fromJson(preset.set.toJson());
      h.expectEq(restored, preset.set, preset.id);
      h.expectTrue(textAnimationPresetById(preset.id) != null);
    }
    h.expectEq(textAnimationPresetById('nope'), null);
    h.expectThrows<FormatException>(
      () => TextAnimationSet.fromJson({'loop': 'spin'}),
      'unknown loop',
    );
    h.expectThrows<FormatException>(
      () => TextAnimationSet.fromJson({'in': 'fade'}),
      'must be an object',
    );
    h.expectThrows<FormatException>(
      () => TextAnimationSet.fromJson({
        'in': {'type': 'zoom', 'durationMs': 100},
      }),
      'unknown animation',
    );
    // Legacy JSON without loop fields still parses.
    final legacy = TextAnimationSet.fromJson({
      'in': {'type': 'pop', 'durationMs': 300},
    });
    h.expectEq(legacy.animationIn.type, TextAnimationType.pop);
    h.expectEq(legacy.loop, TextLoopAnimation.none);
  });

  h.test('lyrics lines: neighbours, multi-line timing, settings JSON', () {
    final settings = LyricsSettings(enabled: true);
    final lines = lyricsLinesFor(
      settings: settings,
      currentText: 'second line',
      previousText: 'first line',
      nextText: 'third line',
      clipDuration: const Duration(seconds: 2),
      localTime: const Duration(seconds: 1),
    );
    h.expectEq(lines.length, 3);
    h.expectEq(lines[0].role, LyricsLineRole.previous);
    h.expectFalse(lines[0].highlighted);
    h.expectTrue(lines[1].highlighted);
    h.expectEq(lines[2].text, 'third line');

    final noNeighbours = lyricsLinesFor(
      settings: settings.copyWith(showNeighbours: false),
      currentText: 'only',
      previousText: 'prev',
      nextText: 'next',
      clipDuration: const Duration(seconds: 2),
      localTime: Duration.zero,
    );
    h.expectEq(noNeighbours.length, 1);

    // Multi-line cue: highlight advances line by line.
    List<LyricsLine> at(int ms) => lyricsLinesFor(
          settings: settings,
          currentText: 'one\ntwo\nthree',
          clipDuration: const Duration(seconds: 3),
          localTime: Duration(milliseconds: ms),
        );
    h.expectEq(at(0).indexWhere((l) => l.highlighted), 0);
    h.expectEq(at(1500).indexWhere((l) => l.highlighted), 1);
    h.expectEq(at(2999).indexWhere((l) => l.highlighted), 2);
    h.expectEq(
      lyricsHighlightIndex(
        lineCount: 3,
        clipDuration: const Duration(seconds: 3),
        localTime: const Duration(seconds: 3),
      ),
      2,
    );

    final restored = LyricsSettings.fromJson(settings.toJson());
    h.expectEq(restored, settings);
    h.expectEq(restored.highlightColor, TextColor.matteLemon);
    h.expectThrows<FormatException>(
      () => LyricsSettings.fromJson({'dimOpacity': 2}),
      'invalid lyrics',
    );
    h.expectThrows<FormatException>(
      () => LyricsSettings.fromJson({'enabled': 'yes'}),
      'must be a bool',
    );
  });

  h.test('text layer loop animation JSON round-trips', () {
    final layer = TextLayer(
      id: 't',
      content: 'Hi',
      start: Duration.zero,
      end: const Duration(seconds: 3),
      animationIn: _a(TextAnimationType.bounce, 700),
      loopAnimation: TextLoopAnimation.bounce,
      loopPeriod: const Duration(milliseconds: 900),
    );
    final restored = TextLayer.fromJson(layer.toJson());
    h.expectEq(restored, layer);
    h.expectEq(restored.animationSet.loop, TextLoopAnimation.bounce);
    h.expectThrows<FormatException>(
      () => TextLayer.fromJson({...layer.toJson(), 'loopAnimation': 'spin'}),
      'unknown loop',
    );
  });
}
