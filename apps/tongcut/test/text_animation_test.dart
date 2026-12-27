import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tongcut/design/theme.dart';
import 'package:tongcut/editor/editor_controller.dart';
import 'package:tongcut/editor/export_planner.dart';
import 'package:tongcut/editor/text_animation.dart';
import 'package:tongcut/editor/tool_sheets.dart';
import 'package:tongcut/screens/editor_screen.dart';
import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_export/tongcut_export.dart';
import 'package:tongcut_media/tongcut_media.dart' as media;
import 'package:tongcut_text/tongcut_text.dart' as text;

/// Text animation + lyrics wiring: own in/out/loop presets stored on
/// clips (undoable), preview overlay evaluating the same formulas
/// export emits as drawtext expressions/segments, lyrics line-by-line
/// highlight from manual captions, and real-FFmpeg pixel proof
/// (typewriter reveal, fade, scale, lyrics highlight/dim neighbours).
/// Auto captions are AI and skipped — captions here are manual.

media.ProbedMediaAsset _asset(String id, String uri) =>
    media.FfprobeParser.parseAsset(
      jsonEncode({
        'streams': [
          {
            'index': 0,
            'codec_name': 'h264',
            'codec_type': 'video',
            'width': 320,
            'height': 240,
            'pix_fmt': 'yuv420p',
            'r_frame_rate': '30/1',
            'avg_frame_rate': '30/1',
            'duration': '6.000000',
            'disposition': {'attached_pic': 0},
          },
          {
            'index': 1,
            'codec_name': 'aac',
            'codec_type': 'audio',
            'sample_rate': '48000',
            'channels': 2,
            'duration': '6.000000',
            'disposition': {'attached_pic': 0},
          },
        ],
        'format': {'format_name': 'mov,mp4', 'duration': '6.000000'},
      }),
      id: id,
      uri: uri,
      importedAt: DateTime.utc(2026),
    );

text.TextAnimation _anim(
  text.TextAnimationType type,
  int ms, [
  text.AnimationEasing easing = text.AnimationEasing.linear,
]) => text.TextAnimation(
  type: type,
  duration: Duration(milliseconds: ms),
  easing: easing,
);

core.Clip _textClip(
  String id,
  int startSec,
  String content,
  text.TextAnimationSet set,
) => core.Clip(
  id: id,
  start: Duration(seconds: startSec),
  duration: const Duration(seconds: 2),
  label: content,
  text: content,
  properties: {
    'textX': 0.08,
    'textY': 0.06,
    'fontSizeFraction': 0.11,
    'textColorArgb': 0xFFFFFFFF,
    'fontBold': true,
    ...textAnimationProperties(set),
  },
);

core.Clip _captionClip(String id, int startSec, String content) => core.Clip(
  id: id,
  start: Duration(seconds: startSec),
  duration: const Duration(seconds: 2),
  label: content,
  text: content,
  properties: {
    'fontSizeFraction': 0.075,
    'textColorArgb': 0xFFFFFFFF,
    'fontBold': true,
    'captionAlign': 'center',
    'captionPosition': 'bottom',
    'captionMarginXFraction': 0.03,
    'captionMarginYFraction': 0.08,
    lyricsProperty: text.LyricsSettings(enabled: true).toJson(),
  },
);

core.Project _project() {
  final now = DateTime.utc(2026);
  return core.Project(
    id: 'text-anim',
    name: 'Text animation (synthetic)',
    canvas: core.CanvasSettings(width: 320, height: 240),
    fps: 30,
    timeline: core.Timeline(
      tracks: [
        core.Track(
          id: 'v',
          type: core.TrackType.video,
          name: 'Video',
          clips: [
            core.Clip(
              id: 'base1',
              start: Duration.zero,
              duration: const Duration(seconds: 6),
              mediaId: 'base',
              label: 'Base',
            ),
          ],
        ),
        core.Track(
          id: 't',
          type: core.TrackType.text,
          name: 'Text',
          clips: [
            _textClip(
              'tx-type',
              0,
              'HELLO',
              text.TextAnimationSet(
                animationIn: _anim(text.TextAnimationType.typewriter, 1000),
              ),
            ),
            _textClip(
              'tx-fade',
              2,
              'FADEIN',
              text.TextAnimationSet(
                animationIn: _anim(text.TextAnimationType.fade, 1500),
                animationOut: _anim(text.TextAnimationType.slideDown, 500),
                loop: text.TextLoopAnimation.pulse,
              ),
            ),
            _textClip(
              'tx-scale',
              4,
              'SCALE',
              text.TextAnimationSet(
                animationIn: _anim(text.TextAnimationType.scale, 2000),
                loop: text.TextLoopAnimation.bounce,
              ),
            ),
          ],
        ),
        core.Track(
          id: 'c',
          type: core.TrackType.caption,
          name: 'Captions',
          clips: [
            _captionClip('cap1', 0, 'first line'),
            _captionClip('cap2', 2, 'second line'),
            _captionClip('cap3', 4, 'third line'),
          ],
        ),
      ],
    ),
    createdAt: now,
    modifiedAt: now,
  );
}

ExportPreset _preset() => ExportPreset(
  id: 'text-anim-test',
  label: '320x240',
  size: PlatformSize.landscape169,
  fps: 30,
  widthOverride: 320,
  heightOverride: 240,
);

String? _h264Encoder() {
  try {
    final enc = Process.runSync('ffmpeg', ['-hide_banner', '-encoders']);
    if (enc.exitCode != 0) return null;
    if (Process.runSync('ffprobe', ['-version']).exitCode != 0) return null;
    final out = enc.stdout.toString();
    for (final name in ['libopenh264', 'libx264']) {
      if (out.contains(name)) return name;
    }
    return null;
  } catch (_) {
    return null;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('clip property bridge', () {
    test('animation + lyrics round-trip project JSON, bad data throws', () {
      final project = _project();
      final restored = core.Project.fromJson(project.toJson());
      final fade = restored.timeline.clipById('tx-fade')!;
      final set = textAnimationForClip(fade);
      expect(set.animationIn.type, text.TextAnimationType.fade);
      expect(set.animationOut.type, text.TextAnimationType.slideDown);
      expect(set.loop, text.TextLoopAnimation.pulse);
      expect(
        describeTextAnimation(set),
        'fade in · slideDown out · pulse loop',
      );
      final cap = restored.timeline.clipById('cap2')!;
      expect(lyricsForClip(cap)!.enabled, isTrue);
      expect(lyricsForClip(cap)!.highlightColor, text.TextColor.matteLemon);
      final track = restored.timeline.tracks.firstWhere((t) => t.id == 'c');
      final neighbours = captionNeighbours(track, cap);
      expect(neighbours.previous, 'first line');
      expect(neighbours.next, 'third line');
      final bad = cap.copyWith(
        properties: {...cap.properties, textAnimationProperty: 'nope'},
      );
      expect(() => textAnimationForClip(bad), throwsFormatException);
      expect(textAnimationForClipOrNone(bad), text.TextAnimationSet.none);
      final badLyrics = cap.copyWith(
        properties: {...cap.properties, lyricsProperty: 42},
      );
      expect(() => lyricsForClip(badLyrics), throwsFormatException);
    });
  });

  group('controller wiring (undoable)', () {
    test('add text with animation, change it, undo/redo', () {
      final controller = EditorController(project: _project());
      addTearDown(controller.dispose);
      final preset = text.textAnimationPresetById('bounce-in')!;
      final added = controller.addTextClip(
        'Bounce me',
        duration: const Duration(seconds: 2),
        animation: preset.set,
      );
      expect(added, isNotNull);
      expect(
        textAnimationForClip(controller.selectedClip!).animationIn.type,
        text.TextAnimationType.bounce,
      );
      controller.setClipTextAnimation(
        added!.id,
        text.TextAnimationSet(
          animationIn: _anim(text.TextAnimationType.typewriter, 900),
          loop: text.TextLoopAnimation.fade,
        ),
      );
      expect(
        controller.selectedTextAnimation.loop,
        text.TextLoopAnimation.fade,
      );
      controller.undo();
      expect(
        controller.selectedTextAnimation.animationIn.type,
        text.TextAnimationType.bounce,
      );
      controller.redo();
      expect(
        controller.selectedTextAnimation.animationIn.type,
        text.TextAnimationType.typewriter,
      );
      // Clearing removes the stored property.
      controller.setClipTextAnimation(added.id, text.TextAnimationSet.none);
      expect(
        controller.selectedClip!.properties,
        isNot(contains(textAnimationProperty)),
      );
    });

    test('lyrics apply to all captions as one undoable command', () {
      final controller = EditorController(project: _project());
      addTearDown(controller.dispose);
      // Fixture captions already carry lyrics; turn off + recolour.
      controller.applyLyricsSettings(
        text.LyricsSettings(
          enabled: false,
          highlightColor: const text.TextColor(0xFF43A047),
          dimOpacity: 0.3,
          showNeighbours: false,
        ),
      );
      for (final clip in controller.clipsOfType(core.TrackType.caption)) {
        final settings = lyricsForClip(clip)!;
        expect(settings.enabled, isFalse);
        expect(settings.dimOpacity, 0.3);
        expect(settings.showNeighbours, isFalse);
      }
      expect(controller.lyricsSettings!.enabled, isFalse);
      controller.undo();
      expect(controller.lyricsSettings!.enabled, isTrue);
      controller.redo();
      expect(controller.lyricsSettings!.enabled, isFalse);
    });

    test('lyrics with no captions explains, stores nothing', () {
      final now = DateTime.utc(2026);
      final controller = EditorController(
        project: core.Project(
          id: 'empty',
          name: 'Empty',
          canvas: core.CanvasSettings(width: 320, height: 240),
          fps: 30,
          timeline: core.Timeline(tracks: const []),
          createdAt: now,
          modifiedAt: now,
        ),
      );
      addTearDown(controller.dispose);
      controller.applyLyricsSettings(text.LyricsSettings(enabled: true));
      expect(controller.status, contains('needs caption clips'));
      expect(controller.canUndo, isFalse);
    });
  });

  group('export planner graph', () {
    test('animation expressions + typewriter segments + lyrics lines', () {
      final plan = planExport(
        project: _project(),
        bin: {'base': _asset('base', '/media/base.mp4')},
        preset: _preset(),
        tempOutputPath: '/tmp/text-anim.mp4.part',
        bundledFontPaths: const {
          'noto-sans': '/fonts/NotoSans-Regular.ttf',
          'noto-sans-bold': '/fonts/NotoSans-Bold.ttf',
          'noto-sans-gurmukhi': '/fonts/NotoSansGurmukhi-Bold.ttf',
          'noto-sans-devanagari': '/fonts/NotoSansDevanagari-Bold.ttf',
          'bebas-neue': '/fonts/BebasNeue-Regular.ttf',
        },
      );
      final graph = plan.args[plan.args.indexOf('-filter_complex') + 1];
      // Typewriter stepped prefixes.
      expect(
        graph,
        contains("drawtext=fontfile='/fonts/NotoSans-Bold.ttf':text='H'"),
      );
      expect(graph, contains("text='HEL'"));
      expect(graph, contains("text='HELLO'"));
      // Fade alpha + slide-down out offset + pulse loop scale.
      expect(graph, contains('alpha='));
      expect(graph, contains('clip((t-2)/1.5,0,1)'));
      expect(graph, contains('1+0.08*sin(2*PI*'));
      // Scale fontsize expression + bounce loop y offset.
      expect(graph, contains('fontsize='));
      expect(graph, contains('0.2+0.8*'));
      expect(graph, contains('abs(sin(PI*'));
      // Lyrics: highlight colour (Matte Lemon) + dimmed neighbours.
      expect(graph, contains('fontcolor=0xE8E277:'));
      expect(graph, contains("alpha='0.45*(1)'"));
      expect(graph, contains("text='first line'"));
      expect(graph, contains("text='second line'"));
      expect(graph, contains("text='third line'"));
      expect(
        plan.compositedClipIds,
        containsAll(['tx-type', 'tx-fade', 'tx-scale', 'cap1', 'cap2', 'cap3']),
      );
    });

    test('unreadable animation refuses export', () {
      final project = _project();
      final tracks = [
        for (final track in project.timeline.tracks)
          if (track.id == 't')
            track.copyWith(
              clips: [
                for (final clip in track.clips)
                  if (clip.id == 'tx-fade')
                    clip.copyWith(
                      properties: {
                        ...clip.properties,
                        textAnimationProperty: {'loop': 'spin'},
                      },
                    )
                  else
                    clip,
              ],
            )
          else
            track,
      ];
      expect(
        () => planExport(
          project: project.copyWith(timeline: core.Timeline(tracks: tracks)),
          bin: {'base': _asset('base', '/media/base.mp4')},
          preset: _preset(),
          tempOutputPath: '/tmp/text-anim.mp4.part',
        ),
        throwsStateError,
      );
    });

    test('preview layers carry animation + lyrics detail', () {
      final layers = previewLayersAt(_project(), const Duration(seconds: 3));
      final textLayer = layers.firstWhere((l) => l.clipId == 'tx-fade');
      expect(textLayer.detail, contains('fade in'));
      expect(textLayer.detail, contains('pulse loop'));
      final caption = layers.firstWhere((l) => l.clipId == 'cap2');
      expect(caption.detail, contains('lyrics highlight'));
    });
  });

  group('preview + sheets (widget)', () {
    testWidgets('preview overlay: typewriter prefix + lyrics lines', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final controller = EditorController(project: _project());
      addTearDown(controller.dispose);
      controller.setPlayhead(const Duration(milliseconds: 400));
      await tester.pumpWidget(
        MaterialApp(
          theme: tongCutTheme(),
          home: EditorScreen(controller: controller),
        ),
      );
      await tester.pumpAndSettle();
      // Typewriter at 0.4s of a 1s reveal over HELLO = "HE".
      expect(find.text('HE'), findsOneWidget);
      // Lyrics: current first line highlighted, next dimmed below.
      expect(
        find.byKey(const Key('preview-lyrics-current-cap1')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('preview-lyrics-next-cap1')), findsOneWidget);
      final current = tester.widget<Text>(
        find.byKey(const Key('preview-lyrics-current-cap1')),
      );
      expect(current.style!.color, const Color(0xFFE8E277));
      // Seek into second caption: neighbours on both sides.
      controller.setPlayhead(const Duration(milliseconds: 3000));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('preview-lyrics-previous-cap2')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('preview-lyrics-current-cap2')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('preview-lyrics-next-cap2')), findsOneWidget);
    });

    testWidgets('text sheet animation controls + captions lyrics controls', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final controller = EditorController(project: _project());
      addTearDown(controller.dispose);
      controller.selectClip('tx-fade');
      await tester.pumpWidget(
        MaterialApp(
          theme: tongCutTheme(),
          home: Scaffold(
            body: Builder(
              builder: (context) => Column(
                children: [
                  FilledButton(
                    onPressed: () => showTextSheet(context, controller),
                    child: const Text('open text'),
                  ),
                  FilledButton(
                    onPressed: () => showCaptionsSheet(context, controller),
                    child: const Text('open captions'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open text'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.byKey(const Key('text-anim-preset-bounce-in')),
        120,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('text-anim-preset-bounce-in')));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.byKey(const Key('text-anim-summary')),
        120,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('bounce in'), findsWidgets);
      await tester.scrollUntilVisible(
        find.byKey(const Key('text-save')),
        120,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.tap(find.byKey(const Key('text-save')));
      await tester.pumpAndSettle();
      expect(
        textAnimationForClip(controller.project.timeline.clipById('tx-fade')!)
            .animationIn
            .type,
        text.TextAnimationType.bounce,
      );
      controller.undo();
      expect(
        textAnimationForClip(controller.project.timeline.clipById('tx-fade')!)
            .animationIn
            .type,
        text.TextAnimationType.fade,
      );

      await tester.tap(find.text('open captions'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.byKey(const Key('lyrics-apply')),
        120,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('lyrics-enabled')), findsOneWidget);
      await tester.tap(find.byKey(const Key('lyrics-apply')));
      await tester.pumpAndSettle();
      expect(controller.lyricsSettings!.enabled, isTrue);
      expect(controller.status, contains('Lyrics highlight on'));
    });
  });

  test('real FFmpeg: typewriter/fade/scale/lyrics pixels', () async {
    final encoder = _h264Encoder();
    if (encoder == null) {
      markTestSkipped('no ffmpeg/ffprobe + h264 encoder on this host');
      return;
    }
    final dir = await Directory.systemTemp.createTemp('tongcut-textanim');
    addTearDown(() => dir.delete(recursive: true));
    final basePath = '${dir.path}/base.mp4';
    var r = await Process.run('ffmpeg', [
      '-y',
      '-v',
      'error',
      '-f',
      'lavfi',
      '-i',
      'color=c=black:s=320x240:r=30:d=6',
      '-f',
      'lavfi',
      '-i',
      'sine=frequency=440:sample_rate=48000:d=6',
      '-c:v',
      encoder,
      '-pix_fmt',
      'yuv420p',
      '-c:a',
      'aac',
      '-shortest',
      basePath,
    ]);
    expect(r.exitCode, 0, reason: '${r.stderr}');
    final fontPath = File('assets/fonts/NotoSans-Bold.ttf').absolute.path;
    expect(File(fontPath).existsSync(), isTrue);
    final outPath = '${dir.path}/out.mp4';
    final plan = planExport(
      project: _project(),
      bin: {'base': _asset('base', basePath)},
      preset: _preset(),
      tempOutputPath: outPath,
      videoEncoder: encoder,
      bundledFontPaths: {'noto-sans': fontPath, 'noto-sans-bold': fontPath},
    );
    r = await Process.run('ffmpeg', plan.args);
    expect(r.exitCode, 0, reason: '${r.stderr}');
    final probe = await Process.run('ffprobe', [
      '-v',
      'error',
      '-show_entries',
      'format=duration',
      '-of',
      'csv=p=0',
      outPath,
    ]);
    expect(probe.exitCode, 0);
    expect(double.parse(probe.stdout.toString().trim()), closeTo(6, 0.3));

    Future<List<int>> frameAt(double seconds) async {
      final f = await Process.run('ffmpeg', [
        '-v',
        'error',
        '-ss',
        '$seconds',
        '-i',
        outPath,
        '-frames:v',
        '1',
        '-f',
        'rawvideo',
        '-pix_fmt',
        'rgb24',
        '-',
      ], stdoutEncoding: null);
      expect(f.exitCode, 0, reason: '${f.stderr}');
      return f.stdout as List<int>;
    }

    int countPixels(
      List<int> rgb, {
      required int y0,
      required int y1,
      required bool Function(int r, int g, int b) match,
    }) {
      var count = 0;
      for (var y = y0; y < y1; y++) {
        for (var x = 0; x < 320; x++) {
          final i = (y * 320 + x) * 3;
          if (match(rgb[i], rgb[i + 1], rgb[i + 2])) count++;
        }
      }
      return count;
    }

    bool bright(int r, int g, int b) => r > 160 && g > 160 && b > 160;
    bool lemon(int r, int g, int b) =>
        r > 170 && g > 160 && b > 60 && b < 180 && r - b > 60;

    // Typewriter: "H" at 0.1s vs full "HELLO" at 1.5s (top region).
    final early = await frameAt(0.1);
    final full = await frameAt(1.5);
    final earlyWhite = countPixels(early, y0: 0, y1: 80, match: bright);
    final fullWhite = countPixels(full, y0: 0, y1: 80, match: bright);
    expect(earlyWhite, greaterThan(0), reason: 'first cluster visible');
    expect(
      fullWhite,
      greaterThan(earlyWhite * 2),
      reason: 'typewriter reveals more text ($earlyWhite -> $fullWhite)',
    );

    // Fade: FADEIN at 2.2s (alpha ~0.1) vs 3.8s (alpha ~0.9).
    final fadeEarly = await frameAt(2.2);
    final fadeLate = await frameAt(3.8);
    final fadeEarlyWhite = countPixels(fadeEarly, y0: 0, y1: 80, match: bright);
    final fadeLateWhite = countPixels(fadeLate, y0: 0, y1: 80, match: bright);
    expect(
      fadeLateWhite,
      greaterThan(fadeEarlyWhite * 3 + 50),
      reason: 'fade-in brightens ($fadeEarlyWhite -> $fadeLateWhite)',
    );

    // Scale: SCALE small at 4.1s vs full size at 5.8s.
    final scaleEarly = await frameAt(4.1);
    final scaleLate = await frameAt(5.8);
    final scaleEarlyWhite = countPixels(
      scaleEarly,
      y0: 0,
      y1: 90,
      match: bright,
    );
    final scaleLateWhite = countPixels(scaleLate, y0: 0, y1: 90, match: bright);
    expect(
      scaleLateWhite,
      greaterThan(scaleEarlyWhite * 2),
      reason: 'scale-in grows ($scaleEarlyWhite -> $scaleLateWhite)',
    );

    // Lyrics at 3.0s: current "second line" in Matte Lemon near
    // the bottom anchor, dimmed neighbours above/below it.
    final lyricsFrame = await frameAt(3.0);
    final lemonCount = countPixels(lyricsFrame, y0: 120, y1: 240, match: lemon);
    expect(lemonCount, greaterThan(100), reason: 'highlight line burned');
    // Dimmed neighbour text (grey-white, alpha 0.45 over black)
    // present in the caption band but not full-bright.
    final dimCount = countPixels(
      lyricsFrame,
      y0: 120,
      y1: 240,
      match: (r, g, b) =>
          r > 60 && r < 170 && (r - g).abs() < 25 && (g - b).abs() < 25,
    );
    expect(dimCount, greaterThan(50), reason: 'dimmed neighbours burned');
  }, timeout: const Timeout(Duration(minutes: 3)));
}
