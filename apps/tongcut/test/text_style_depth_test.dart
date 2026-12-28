import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tongcut/design/theme.dart';
import 'package:tongcut/editor/caption_io.dart';
import 'package:tongcut/editor/editor_controller.dart';
import 'package:tongcut/editor/export_planner.dart';
import 'package:tongcut/editor/text_decoration.dart';
import 'package:tongcut/editor/tool_sheets.dart';
import 'package:tongcut/screens/editor_screen.dart';
import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_export/tongcut_export.dart';
import 'package:tongcut_media/tongcut_media.dart' as media;
import 'package:tongcut_text/tongcut_text.dart' as text;

/// Slice 6 text/caption depth: per-property stroke/shadow/glow/
/// background controls on text clips + per-cue caption styling.
/// One TextDecoration model drives preview overlay and export
/// drawtext; customized cues survive track-preset applies until
/// reset. Real-FFmpeg pixel proof at the end; device NOT RUN.

const _decoration = TextDecoration(
  strokeEnabled: true,
  strokeWidthFraction: 0.01,
  strokeColorArgb: 0xFFE53935,
  shadowEnabled: true,
  shadowXFraction: 0.012,
  shadowYFraction: 0.012,
  shadowColorArgb: 0xFF1E88E5,
  glowEnabled: true,
  glowRadiusFraction: 0.03,
  glowColorArgb: 0xFF43A047,
  backgroundEnabled: true,
  backgroundColorArgb: 0xCC000000,
  backgroundPaddingFraction: 0.02,
);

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

core.Clip _caption(String id, int startSec, String content) => core.Clip(
  id: id,
  start: Duration(seconds: startSec),
  duration: const Duration(seconds: 2),
  label: content,
  text: content,
  properties: captionStyleProperties(
    text.captionPresetById(defaultCaptionStylePresetId)!,
  ),
);

core.Project _project() {
  final now = DateTime.utc(2026);
  return core.Project(
    id: 'text-style-depth',
    name: 'Text style depth (synthetic)',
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
            core.Clip(
              id: 'tx1',
              start: Duration.zero,
              duration: const Duration(seconds: 2),
              label: 'HI',
              text: 'HI',
              properties: {
                'textX': 0.3,
                'textY': 0.25,
                'fontSizeFraction': 0.22,
                'textColorArgb': 0xFFFFFFFF,
                'fontBold': true,
                ..._decoration.toProperties(),
              },
            ),
          ],
        ),
        core.Track(
          id: 'c',
          type: core.TrackType.caption,
          name: 'Captions',
          clips: [
            _caption('cap1', 2, 'first cue'),
            _caption('cap2', 4, 'second cue'),
          ],
        ),
      ],
    ),
    createdAt: now,
    modifiedAt: now,
  );
}

ExportPreset _preset() => ExportPreset(
  id: 'text-style-test',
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

  group('decoration model', () {
    test('round-trips clip properties + project JSON, mirrors legacy', () {
      final clip = _project().timeline.clipById('tx1')!;
      expect(textDecorationForClip(clip), _decoration);
      expect(clip.properties['captionStrokeWidthFraction'], 0.01);
      expect(clip.properties['captionShadowXFraction'], 0.012);
      expect(clip.properties['textBox'], isTrue);
      final restored = core.Project.fromJson(_project().toJson());
      expect(
        textDecorationForClip(restored.timeline.clipById('tx1')!),
        _decoration,
      );
      expect(_decoration.describe(), 'stroke + shadow + glow + background');
    });

    test('legacy caption preset keys read as the same decoration', () {
      final pop = text.captionPresetById('matte-lemon-pop')!;
      final clip = core.Clip(
        id: 'legacy',
        start: Duration.zero,
        duration: const Duration(seconds: 1),
        label: 'legacy',
        text: 'legacy',
        properties: {
          'captionStrokeWidthFraction': 6 / 1080,
          'captionStrokeColorArgb': 0xFF000000,
          'captionShadowXFraction': 3 / 1080,
          'captionShadowYFraction': 3 / 1080,
          'captionShadowColorArgb': 0x99000000,
          'textBox': true,
          'textBoxColorArgb': 0x80000000,
        },
      );
      final d = textDecorationForClip(clip);
      expect(d.strokeEnabled, isTrue);
      expect(d.shadowEnabled, isTrue);
      expect(d.glowEnabled, isFalse);
      expect(d.backgroundEnabled, isTrue);
      expect(d.backgroundPaddingFraction, isNull);
      // Preset properties now carry the authoritative keys too.
      final fromPreset = textDecorationForClip(
        clip.copyWith(properties: captionStyleProperties(pop)),
      );
      expect(fromPreset.strokeWidthFraction, closeTo(6 / 1080, 1e-9));
      expect(fromPreset.backgroundEnabled, pop.style.backgroundColor != null);
    });

    test('unreadable decoration throws; preview fallback is none', () {
      final clip = _project().timeline.clipById('tx1')!;
      for (final bad in [
        {'textGlowRadiusFraction': 9},
        {'textStrokeEnabled': 'yes'},
        {'textShadowColorArgb': -1},
        {'textBackgroundPaddingFraction': 'wide'},
      ]) {
        final broken = clip.copyWith(properties: {...clip.properties, ...bad});
        expect(
          () => textDecorationForClip(broken),
          throwsFormatException,
          reason: '$bad',
        );
        expect(textDecorationForClipOrNone(broken), TextDecoration.none);
      }
    });
  });

  group('controller wiring (undoable)', () {
    test('add text with decoration, undo/redo', () {
      final controller = EditorController(project: _project());
      addTearDown(controller.dispose);
      final added = controller.addTextClip(
        'Glow',
        duration: const Duration(seconds: 2),
        decoration: _decoration,
      );
      expect(added, isNotNull);
      expect(textDecorationForClip(controller.selectedClip!), _decoration);
      controller.undo();
      expect(controller.project.timeline.clipById(added!.id), isNull);
      controller.redo();
      expect(controller.project.timeline.clipById(added.id), isNotNull);
    });

    test('per-cue style: only that cue, survives track preset, reset', () {
      final controller = EditorController(project: _project());
      addTearDown(controller.dispose);
      controller.applyCaptionCueStyle('cap2', {
        'fontSizeFraction': 0.09,
        'textColorArgb': 0xFF000000,
        'fontBold': true,
        'fontId': 'bebas-neue',
        'captionAlign': 'left',
        'captionPosition': 'top',
        ...const TextDecoration(
          glowEnabled: true,
          glowRadiusFraction: 0.02,
          glowColorArgb: 0xFFE8E277,
          backgroundEnabled: true,
          backgroundColorArgb: 0xFFE8E277,
          backgroundPaddingFraction: 0.02,
        ).toProperties(),
      });
      var cap1 = controller.project.timeline.clipById('cap1')!;
      var cap2 = controller.project.timeline.clipById('cap2')!;
      expect(captionCueIsCustomized(cap2), isTrue);
      expect(captionCueIsCustomized(cap1), isFalse);
      expect(cap2.properties['captionPosition'], 'top');
      expect(cap2.properties, isNot(contains('captionStyle')));
      expect(cap1.properties['captionPosition'], isNot('top'));

      // Track preset restyles cap1 only; cap2 keeps its own style.
      controller.applyCaptionStylePreset(
        text.captionPresetById('matte-lemon-pop')!,
      );
      cap1 = controller.project.timeline.clipById('cap1')!;
      cap2 = controller.project.timeline.clipById('cap2')!;
      expect(cap1.properties['captionStyleId'], 'matte-lemon-pop');
      expect(cap2.properties['textColorArgb'], 0xFF000000);
      expect(cap2.properties['captionPosition'], 'top');
      expect(controller.status, contains('1 customized cue(s) kept'));
      expect(controller.captionStylePreset.id, 'matte-lemon-pop');

      // Undo preset, then undo cue style.
      controller.undo();
      expect(
        controller.project.timeline
            .clipById('cap1')!
            .properties['captionStyleId'],
        defaultCaptionStylePresetId,
      );
      controller.undo();
      expect(
        captionCueIsCustomized(controller.project.timeline.clipById('cap2')!),
        isFalse,
      );
      controller.redo();
      controller.redo();

      // Reset returns cap2 to the track style, undoable.
      controller.resetCaptionCueStyle('cap2');
      cap2 = controller.project.timeline.clipById('cap2')!;
      expect(captionCueIsCustomized(cap2), isFalse);
      expect(cap2.properties['captionStyleId'], 'matte-lemon-pop');
      expect(textDecorationForClip(cap2).glowEnabled, isFalse);
      controller.undo();
      expect(
        captionCueIsCustomized(controller.project.timeline.clipById('cap2')!),
        isTrue,
      );
    });

    test('new caption with own cue style is customized at add', () {
      final controller = EditorController(project: _project());
      addTearDown(controller.dispose);
      controller.setPlayhead(const Duration(seconds: 6));
      final added = controller.addCaptionClip(
        'own style cue',
        cueStyleProperties: {
          'textColorArgb': 0xFFE8E277,
          ...const TextDecoration(glowEnabled: true).toProperties(),
        },
      );
      expect(added, isNotNull);
      expect(captionCueIsCustomized(controller.selectedClip!), isTrue);
      expect(
        textDecorationForClip(controller.selectedClip!).glowEnabled,
        isTrue,
      );
    });
  });

  group('export planner graph', () {
    test('stroke/shadow/background + layered glow passes', () {
      final plan = planExport(
        project: _project(),
        bin: {'base': _asset('base', '/media/base.mp4')},
        preset: _preset(),
        tempOutputPath: '/tmp/text-style.mp4.part',
        bundledFontPaths: const {'noto-sans-bold': '/fonts/NotoSans-Bold.ttf'},
      );
      final graph = plan.args.join(' ');
      // Height 240: stroke 0.01->2px red, shadow 0.012->3px blue,
      // box padding 0.02->5px.
      expect(graph, contains('borderw=2:bordercolor=0xE53935@1'));
      expect(graph, contains('shadowx=3:shadowy=3'));
      expect(graph, contains('shadowcolor=0x1E88E5@1'));
      expect(graph, contains('box=1:boxcolor=0x000000@0.8:boxborderw=5'));
      // Glow radius 0.03*240=7px: three passes 7/5/3 in glow green.
      expect(RegExp(r'bordercolor=0x43A047@1').allMatches(graph).length, 3);
      expect(graph, contains('borderw=7'));
      expect(graph, contains('borderw=5'));
      expect(graph, contains('borderw=3'));
      // Preview layer detail names the decoration.
      final layers = previewLayersAt(_project(), const Duration(seconds: 1));
      final textLayer = layers.firstWhere((l) => l.kind == 'text');
      expect(textLayer.detail, contains('decoration:stroke'));
      expect(textLayer.detail, contains('glow'));
    });

    test('unreadable decoration refuses export', () {
      final project = _project();
      final clip = project.timeline.clipById('tx1')!;
      final broken = project.copyWith(
        timeline: core.Timeline(
          tracks: [
            for (final track in project.timeline.tracks)
              track.copyWith(
                clips: [
                  for (final c in track.clips)
                    c.id == 'tx1'
                        ? clip.copyWith(
                            properties: {
                              ...clip.properties,
                              'textGlowRadiusFraction': 9,
                            },
                          )
                        : c,
                ],
              ),
          ],
        ),
      );
      expect(
        () => planExport(
          project: broken,
          bin: {'base': _asset('base', '/media/base.mp4')},
          preset: _preset(),
          tempOutputPath: '/tmp/text-style.mp4.part',
        ),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('unreadable'),
          ),
        ),
      );
    });
  });

  group('preview + sheets (widget)', () {
    testWidgets('preview overlay carries glow/stroke/shadow/box', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final controller = EditorController(project: _project());
      addTearDown(controller.dispose);
      controller.setPlayhead(const Duration(seconds: 1));
      await tester.pumpWidget(
        MaterialApp(
          theme: tongCutTheme(),
          home: EditorScreen(controller: controller),
        ),
      );
      await tester.pumpAndSettle();
      final textWidget = tester.widget<Text>(
        find.descendant(
          of: find.byKey(const Key('preview-overlay-tx1')),
          matching: find.byType(Text),
        ),
      );
      final shadows = textWidget.style!.shadows!;
      // 3 glow (blurred) + 8 stroke offsets + 1 shadow.
      expect(shadows.length, 12);
      expect(shadows.where((s) => s.blurRadius > 0).length, 3);
      expect(shadows.map((s) => s.color), contains(const Color(0xFFE53935)));
      final box = tester.widget<Container>(
        find.byKey(const Key('preview-overlay-tx1')),
      );
      expect(box.color, const Color(0xCC000000));
      expect((box.padding! as EdgeInsets).left, greaterThan(0));
    });

    testWidgets('text sheet decoration controls save undoably', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final controller = EditorController(project: _project());
      addTearDown(controller.dispose);
      // Start from an undecorated selected text clip.
      controller.updateClip(
        'tx1',
        properties: const TextDecoration().toProperties(),
        commandLabel: 'clear',
        status: 'cleared',
      );
      controller.selectClip('tx1');
      await tester.pumpWidget(
        MaterialApp(
          theme: tongCutTheme(),
          home: Scaffold(
            body: Builder(
              builder: (context) => FilledButton(
                onPressed: () => showTextSheet(context, controller),
                child: const Text('open text'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open text'));
      await tester.pumpAndSettle();
      for (final key in ['text-stroke-enabled', 'text-glow-enabled']) {
        await tester.scrollUntilVisible(
          find.byKey(Key(key)),
          120,
          scrollable: find.byType(Scrollable).last,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(Key(key)));
        await tester.pumpAndSettle();
      }
      expect(find.byKey(const Key('text-glow-radius')), findsOneWidget);
      expect(find.byKey(const Key('text-stroke-width')), findsOneWidget);
      await tester.scrollUntilVisible(
        find.byKey(const Key('text-save')),
        120,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.tap(find.byKey(const Key('text-save')));
      await tester.pumpAndSettle();
      final d = textDecorationForClip(
        controller.project.timeline.clipById('tx1')!,
      );
      expect(d.strokeEnabled, isTrue);
      expect(d.glowEnabled, isTrue);
      controller.undo();
      expect(
        textDecorationForClip(controller.project.timeline.clipById('tx1')!)
            .glowEnabled,
        isFalse,
      );
    });

    testWidgets('captions sheet per-cue apply + reset', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final controller = EditorController(project: _project());
      addTearDown(controller.dispose);
      controller.selectClip('cap2');
      await tester.pumpWidget(
        MaterialApp(
          theme: tongCutTheme(),
          home: Scaffold(
            body: Builder(
              builder: (context) => FilledButton(
                onPressed: () => showCaptionsSheet(context, controller),
                child: const Text('open captions'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open captions'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.byKey(const Key('caption-cue-summary')),
        120,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('follows the track style'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.byKey(const Key('caption-cue-glow-enabled')),
        120,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('caption-cue-glow-enabled')));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.byKey(const Key('caption-cue-apply')),
        120,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('caption-cue-apply')));
      await tester.pumpAndSettle();
      final cap2 = controller.project.timeline.clipById('cap2')!;
      expect(captionCueIsCustomized(cap2), isTrue);
      expect(textDecorationForClip(cap2).glowEnabled, isTrue);
      expect(
        captionCueIsCustomized(controller.project.timeline.clipById('cap1')!),
        isFalse,
      );
      await tester.scrollUntilVisible(
        find.byKey(const Key('caption-cue-reset')),
        120,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('caption-cue-reset')));
      await tester.pumpAndSettle();
      expect(
        captionCueIsCustomized(controller.project.timeline.clipById('cap2')!),
        isFalse,
      );
    });
  });

  test('real FFmpeg: stroke/shadow/glow/background + per-cue pixels', () async {
    final encoder = _h264Encoder();
    if (encoder == null) {
      markTestSkipped('no ffmpeg/ffprobe + h264 encoder on this host');
      return;
    }
    final dir = await Directory.systemTemp.createTemp('tongcut-textstyle');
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

    // Customize cap2 only: black text on opaque Matte Lemon box at
    // the top; cap1 stays the track style at the bottom.
    final controller = EditorController(project: _project());
    addTearDown(controller.dispose);
    controller.applyCaptionCueStyle('cap2', {
      'fontSizeFraction': 0.09,
      'textColorArgb': 0xFF000000,
      'fontBold': true,
      'captionAlign': 'center',
      'captionPosition': 'top',
      ...const TextDecoration(
        backgroundEnabled: true,
        backgroundColorArgb: 0xFFE8E277,
        backgroundPaddingFraction: 0.03,
      ).toProperties(),
    });

    final outPath = '${dir.path}/out.mp4';
    final plan = planExport(
      project: controller.project,
      bin: {'base': _asset('base', basePath)},
      preset: _preset(),
      tempOutputPath: outPath,
      videoEncoder: encoder,
      bundledFontPaths: {'noto-sans': fontPath, 'noto-sans-bold': fontPath},
    );
    r = await Process.run('ffmpeg', plan.args);
    expect(r.exitCode, 0, reason: '${r.stderr}');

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

    int count(
      List<int> rgb, {
      required int y0,
      required int y1,
      required bool Function(int r, int g, int b) match,
    }) {
      var n = 0;
      for (var y = y0; y < y1; y++) {
        for (var x = 0; x < 320; x++) {
          final i = (y * 320 + x) * 3;
          if (match(rgb[i], rgb[i + 1], rgb[i + 2])) n++;
        }
      }
      return n;
    }

    bool red(int r, int g, int b) => r > 150 && g < 110 && b < 110;
    bool blue(int r, int g, int b) => b > 120 && b - r > 50 && g > 60;
    bool green(int r, int g, int b) => g > 70 && g - r > 30 && g - b > 15;
    bool lemon(int r, int g, int b) =>
        r > 180 && g > 170 && b > 60 && b < 180 && r - b > 60;

    // Text frame: red stroke, blue shadow, green glow halo.
    final textFrame = await frameAt(1);
    expect(
      count(textFrame, y0: 0, y1: 200, match: red),
      greaterThan(50),
      reason: 'red stroke burned',
    );
    expect(
      count(textFrame, y0: 0, y1: 200, match: blue),
      greaterThan(20),
      reason: 'blue shadow burned',
    );
    expect(
      count(textFrame, y0: 0, y1: 200, match: green),
      greaterThan(50),
      reason: 'green glow halo burned',
    );

    // Cue 1 (track style, bottom): no lemon box anywhere.
    final cue1 = await frameAt(3);
    expect(
      count(cue1, y0: 0, y1: 240, match: lemon),
      lessThan(50),
      reason: 'track-style cue has no lemon box',
    );
    // Cue 2 (customized, top): large lemon background box up top,
    // proving per-cue styling reaches export for that cue only.
    final cue2 = await frameAt(5);
    expect(
      count(cue2, y0: 0, y1: 110, match: lemon),
      greaterThan(800),
      reason: 'customized cue lemon box burned at top',
    );
    expect(
      count(cue2, y0: 170, y1: 240, match: lemon),
      lessThan(50),
      reason: 'customized cue moved off the bottom anchor',
    );
  }, timeout: const Timeout(Duration(minutes: 3)));
}
