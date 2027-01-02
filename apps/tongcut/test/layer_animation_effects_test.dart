import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tongcut/design/theme.dart';
import 'package:tongcut/editor/editor_controller.dart';
import 'package:tongcut/editor/effect_library.dart';
import 'package:tongcut/editor/export_planner.dart';
import 'package:tongcut/editor/layer_animation.dart';
import 'package:tongcut/editor/motion_edit.dart';
import 'package:tongcut/editor/tool_sheets.dart';
import 'package:tongcut/preview/preview_audio.dart';
import 'package:tongcut/screens/editor_screen.dart';
import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_export/tongcut_export.dart';
import 'package:tongcut_media/tongcut_media.dart' as media;

/// Layer animation in/out/combo for every layer type + video/
/// body/photo effect libraries (own presets): storage/undo,
/// shared evaluation formulas, preview layers/stage, export
/// planner refusals, and real-FFmpeg pixel/audio proof (base
/// slide, overlay zoom+invert, text pop, shape spin, range
/// thermal envelope, audio fade envelope, library stack).
/// Body effects are classic-CV edge/glow looks — no
/// segmentation model (AI skipped). Device NOT RUN.

media.ProbedMediaAsset _asset(String id, String uri, {bool audio = true}) =>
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
            'duration': '8.000000',
            'disposition': {'attached_pic': 0},
          },
          if (audio)
            {
              'index': 1,
              'codec_name': 'aac',
              'codec_type': 'audio',
              'sample_rate': '48000',
              'channels': 2,
              'duration': '8.000000',
              'disposition': {'attached_pic': 0},
            },
        ],
        'format': {'format_name': 'mov,mp4', 'duration': '8.000000'},
      }),
      id: id,
      uri: uri,
      importedAt: DateTime.utc(2026),
    );

core.Clip _clip(
  String id,
  int startSec,
  int durSec, {
  String? mediaId,
  String? text,
  Map<String, Object?> properties = const {},
  Map<core.KeyframeProperty, double> baseValues = const {},
}) => core.Clip(
  id: id,
  start: Duration(seconds: startSec),
  duration: Duration(seconds: durSec),
  mediaId: mediaId,
  label: id,
  text: text,
  properties: properties,
  baseValues: baseValues,
);

Map<String, Object?> _anim(LayerAnimationSet set) =>
    layerAnimationProperties(set);

core.Project _project(List<core.Track> tracks) {
  final now = DateTime.utc(2026);
  return core.Project(
    id: 'layer-anim',
    name: 'Layer animation (synthetic)',
    canvas: core.CanvasSettings(width: 320, height: 240),
    fps: 30,
    timeline: core.Timeline(tracks: tracks),
    createdAt: now,
    modifiedAt: now,
  );
}

ExportPreset _preset() => ExportPreset(
  id: 'layer-anim-test',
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
    final out = enc.stdout.toString();
    for (final name in ['libopenh264', 'libx264']) {
      if (out.contains(name)) return name;
    }
  } catch (_) {}
  return null;
}

/// Mean RGB over a rectangle of an rgb24 frame.
(double, double, double) _mean(
  Uint8List frame,
  int x0,
  int y0,
  int x1,
  int y1,
) {
  var r = 0.0, g = 0.0, b = 0.0, n = 0;
  for (var y = y0; y < y1; y++) {
    for (var x = x0; x < x1; x++) {
      final i = (y * 320 + x) * 3;
      r += frame[i];
      g += frame[i + 1];
      b += frame[i + 2];
      n++;
    }
  }
  return (r / n, g / n, b / n);
}

Future<Uint8List> _frameAt(String path, double t) async {
  final r = await Process.run('ffmpeg', [
    '-v',
    'error',
    '-ss',
    '$t',
    '-i',
    path,
    '-frames:v',
    '1',
    '-f',
    'rawvideo',
    '-pix_fmt',
    'rgb24',
    '-',
  ], stdoutEncoding: null);
  expect(r.exitCode, 0, reason: '${r.stderr}');
  return Uint8List.fromList(r.stdout as List<int>);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('model + evaluation', () {
    test('round-trip, windows clamp, unreadable throws', () {
      const set = LayerAnimationSet(
        animationIn: LayerAnimIn.pop,
        inDurationMs: 800,
        animationOut: LayerAnimOut.slideLeft,
        outDurationMs: 600,
        combo: LayerAnimCombo.pulse,
      );
      final clip = _clip('c', 0, 2, properties: _anim(set));
      expect(layerAnimationForClip(clip), set);
      expect(
        describeLayerAnimation(set),
        'pop in · slideLeft out · pulse combo',
      );
      final restored = core.Project.fromJson(
        _project([
          core.Track(
            id: 'v',
            type: core.TrackType.video,
            name: 'V',
            clips: [clip],
          ),
        ]).toJson(),
      );
      expect(layerAnimationForClip(restored.timeline.clipById('c')!), set);
      final bad = _clip('b', 0, 2, properties: {layerAnimationProperty: 42});
      expect(() => layerAnimationForClip(bad), throwsFormatException);
      expect(layerAnimationForClipOrNone(bad), LayerAnimationSet.none);
      // In+out longer than the clip scale down to meet exactly.
      final w = layerAnimWindows(
        const LayerAnimationSet(
          animationIn: LayerAnimIn.fade,
          inDurationMs: 3000,
          animationOut: LayerAnimOut.fade,
          outDurationMs: 1000,
        ),
        const Duration(seconds: 2),
      );
      expect(w.inSec + w.outSec, closeTo(2, 1e-9));
      expect(w.inSec, closeTo(1.5, 1e-9));
    });

    test('every in/out/combo preset evaluates sanely', () {
      for (final preset in LayerAnimIn.values) {
        final set = LayerAnimationSet(animationIn: preset, inDurationMs: 1000);
        final start = evaluateLayerAnimation(
          set,
          const Duration(seconds: 4),
          Duration.zero,
        );
        final end = evaluateLayerAnimation(
          set,
          const Duration(seconds: 4),
          const Duration(seconds: 2),
        );
        expect(end.isIdentity, isTrue, reason: 'in $preset settles');
        if (preset != LayerAnimIn.none) {
          expect(start.isIdentity, isFalse, reason: 'in $preset starts off');
        }
      }
      for (final preset in LayerAnimOut.values) {
        final set = LayerAnimationSet(
          animationOut: preset,
          outDurationMs: 1000,
        );
        final before = evaluateLayerAnimation(
          set,
          const Duration(seconds: 4),
          const Duration(seconds: 2),
        );
        final end = evaluateLayerAnimation(
          set,
          const Duration(seconds: 4),
          const Duration(seconds: 4),
        );
        expect(before.isIdentity, isTrue, reason: 'out $preset waits');
        if (preset != LayerAnimOut.none) {
          expect(end.isIdentity, isFalse, reason: 'out $preset leaves');
        }
      }
      for (final preset in LayerAnimCombo.values) {
        final set = LayerAnimationSet(combo: preset);
        var moved = false;
        for (var ms = 0; ms <= 3000; ms += 50) {
          final t = evaluateLayerAnimation(
            set,
            const Duration(seconds: 4),
            Duration(milliseconds: ms),
          );
          if (!t.isIdentity) moved = true;
          expect(t.opacity, inInclusiveRange(0, 1));
          expect(t.scale, greaterThan(0));
        }
        expect(moved, preset != LayerAnimCombo.none, reason: 'combo $preset');
      }
    });

    test('motion merge: animation over user keyframes, sampled', () {
      final clip = _clip(
        'c',
        0,
        4,
        properties: _anim(
          const LayerAnimationSet(
            animationIn: LayerAnimIn.fade,
            inDurationMs: 1000,
          ),
        ),
        baseValues: {core.KeyframeProperty.opacity: 0.8},
      );
      final node = motionNodeForClip(clip);
      expect(node, isNotNull);
      expect(motionStateAt(clip, Duration.zero).opacity, closeTo(0, 0.01));
      expect(
        motionStateAt(clip, const Duration(seconds: 2)).opacity,
        closeTo(0.8, 0.01),
      );
      // Keyframe editor view excludes the preset animation.
      expect(
        motionStateAt(
          clip,
          Duration.zero,
          includeLayerAnimation: false,
        ).opacity,
        0.8,
      );
    });
  });

  group('effect library catalogue', () {
    test('categories, stack round-trip, unknown id throws', () {
      expect(libraryEffectsIn(EffectCategory.video).length, 14);
      expect(libraryEffectsIn(EffectCategory.body).length, 19);
      expect(libraryEffectsIn(EffectCategory.photo).length, 8);
      final ids = effectLibrary.map((e) => e.id).toSet();
      expect(ids.length, effectLibrary.length);
      final clip = _clip(
        'c',
        0,
        2,
        properties: libraryEffectsProperties(const [
          AppliedLibraryEffect(id: 'body-neon-outline', strength: 0.5),
          AppliedLibraryEffect(id: 'photo-sepia'),
        ]),
      );
      final stack = libraryEffectsForClip(clip);
      expect(stack.map((e) => e.id), ['body-neon-outline', 'photo-sepia']);
      expect(describeLibraryEffects(stack), 'fx:Neon outline+Sepia print');
      final bad = _clip(
        'b',
        0,
        2,
        properties: {
          libraryEffectsProperty: [
            {'id': 'nope', 'strength': 0.5},
          ],
        },
      );
      expect(() => libraryEffectsForClip(bad), throwsFormatException);
      // Every fragment preset compiles to chains with no GPL
      // filter names. Slice-I cutout presets have no fragment:
      // chains refuse naming the pre-render requirement.
      for (final preset in effectLibrary) {
        if (preset.segmentationPrerender) {
          expect(
            () => libraryEffectChains(
              [AppliedLibraryEffect(id: preset.id, strength: 0.7)],
              inputLabel: 'in',
              outputLabel: 'out',
              scratchPrefix: 'x',
              width: 320,
              height: 240,
            ),
            throwsStateError,
            reason: preset.id,
          );
          continue;
        }
        final chains = libraryEffectChains(
          [AppliedLibraryEffect(id: preset.id, strength: 0.7)],
          inputLabel: 'in',
          outputLabel: 'out',
          scratchPrefix: 'x',
          width: 320,
          height: 240,
        ).join(';');
        // GPL eq filter only; allowlisted geq= (slice G centre
        // masks) must not trip the substring check.
        expect(
          RegExp(r'(^|[,;\]])eq=').hasMatch(chains),
          isFalse,
          reason: '${preset.id} eq',
        );
        for (final gpl in ['boxblur', 'hqdn3d']) {
          expect(chains, isNot(contains(gpl)), reason: '${preset.id} $gpl');
        }
        expect(chains, contains('[out]'), reason: preset.id);
      }
    });
  });

  test('every library preset runs in real FFmpeg', () async {
    if (_h264Encoder() == null) {
      markTestSkipped('no ffmpeg on this host');
      return;
    }
    for (final preset in effectLibrary) {
      if (preset.segmentationPrerender) continue; // pre-render, no fragment
      final chains = libraryEffectChains(
        [AppliedLibraryEffect(id: preset.id, strength: 0.7)],
        inputLabel: '0:v',
        outputLabel: 'out',
        scratchPrefix: 'x',
        width: 160,
        height: 120,
      ).join(';');
      final r = await Process.run('ffmpeg', [
        '-v',
        'error',
        '-f',
        'lavfi',
        '-i',
        'testsrc2=s=160x120:r=10:d=0.5',
        '-filter_complex',
        chains,
        '-map',
        '[out]',
        '-frames:v',
        '3',
        '-f',
        'null',
        '-',
      ]);
      expect(r.exitCode, 0, reason: '${preset.id}: ${r.stderr}');
    }
  }, timeout: const Timeout(Duration(minutes: 2)));

  group('controller wiring (undoable)', () {
    test('animation + library stack + range, undo/redo', () {
      final controller = EditorController(
        project: _project([
          core.Track(
            id: 'v',
            type: core.TrackType.video,
            name: 'V',
            clips: [_clip('base', 0, 4, mediaId: 'base')],
          ),
        ]),
      );
      addTearDown(controller.dispose);
      controller.selectClip('base');
      controller.setSelectedLayerAnimation(
        const LayerAnimationSet(
          animationIn: LayerAnimIn.slideLeft,
          combo: LayerAnimCombo.float,
        ),
      );
      expect(
        layerAnimationForClip(controller.selectedClip!).animationIn,
        LayerAnimIn.slideLeft,
      );
      controller.setSelectedLibraryEffect('video-rgb-split', 0.8);
      controller.setSelectedLibraryEffect('photo-duotone', 0.5);
      controller.setSelectedLibraryEffect('video-rgb-split', 0.3);
      expect(controller.selectedLibraryEffects.length, 2);
      expect(controller.selectedLibraryEffects.first.strength, 0.3);
      controller.removeSelectedLibraryEffect('photo-duotone');
      expect(controller.selectedLibraryEffects.length, 1);
      final range = controller.addLibraryEffectRangeClip(
        id: 'body-aura',
        strength: 0.6,
      );
      expect(libraryEffectsForClip(range).single.id, 'body-aura');
      controller.undo();
      expect(controller.project.timeline.clipById(range.id), isNull);
      controller.redo();
      expect(controller.project.timeline.clipById(range.id), isNotNull);
    });

    test('preview layers carry animation + library detail', () {
      final project = _project([
        core.Track(
          id: 'v',
          type: core.TrackType.video,
          name: 'V',
          clips: [
            _clip(
              'base',
              0,
              4,
              mediaId: 'base',
              properties: {
                ..._anim(
                  const LayerAnimationSet(animationIn: LayerAnimIn.fade),
                ),
                ...libraryEffectsProperties(const [
                  AppliedLibraryEffect(id: 'video-thermal'),
                ]),
              },
            ),
          ],
        ),
        core.Track(
          id: 'a',
          type: core.TrackType.audio,
          name: 'A',
          clips: [
            _clip(
              'aud',
              0,
              4,
              mediaId: 'base',
              properties: _anim(
                const LayerAnimationSet(animationIn: LayerAnimIn.fade),
              ),
            ),
          ],
        ),
      ]);
      final layers = previewLayersAt(project, const Duration(seconds: 1));
      expect(layers.first.detail, contains('anim:fade in'));
      expect(layers.first.detail, contains('fx:Thermal'));
      expect(layers.last.kind, 'audio');
      expect(layers.last.detail, contains('anim:fade in'));
      // Preview audio gain follows the animation envelope.
      final aud = project.timeline.clipById('aud')!;
      expect(previewClipGainAt(aud, Duration.zero), closeTo(0, 0.01));
      expect(
        previewClipGainAt(aud, const Duration(seconds: 2)),
        closeTo(1, 0.01),
      );
    });
  });

  group('planner refusals (honest, never silent)', () {
    core.Project withText(Map<String, Object?> props) => _project([
      core.Track(
        id: 'v',
        type: core.TrackType.video,
        name: 'V',
        clips: [_clip('base', 0, 2, mediaId: 'base')],
      ),
      core.Track(
        id: 't',
        type: core.TrackType.text,
        name: 'T',
        clips: [_clip('tx', 0, 2, text: 'HI', properties: props)],
      ),
    ]);

    test('rotation on text, library on text, unreadable data', () {
      final bin = {'base': _asset('base', '/media/base.mp4')};
      expect(
        () => planExport(
          project: withText(
            _anim(const LayerAnimationSet(animationIn: LayerAnimIn.spin)),
          ),
          bin: bin,
          preset: _preset(),
          tempOutputPath: '/tmp/out.mp4',
        ),
        throwsStateError,
      );
      expect(
        () => planExport(
          project: withText(
            libraryEffectsProperties(const [
              AppliedLibraryEffect(id: 'video-invert'),
            ]),
          ),
          bin: bin,
          preset: _preset(),
          tempOutputPath: '/tmp/out.mp4',
        ),
        throwsStateError,
      );
      expect(
        () => planExport(
          project: withText({layerAnimationProperty: 'junk'}),
          bin: bin,
          preset: _preset(),
          tempOutputPath: '/tmp/out.mp4',
        ),
        throwsStateError,
      );
    });
  });

  testWidgets('effects sheet: animation + library sections commit', (
    tester,
  ) async {
    final controller = EditorController(
      project: _project([
        core.Track(
          id: 'v',
          type: core.TrackType.video,
          name: 'V',
          clips: [_clip('base', 0, 4, mediaId: 'base')],
        ),
      ]),
    );
    addTearDown(controller.dispose);
    controller.selectClip('base');
    await tester.pumpWidget(
      MaterialApp(
        theme: tongCutTheme(),
        home: Scaffold(
          body: Builder(
            builder: (context) => FilledButton(
              onPressed: () => showEffectsSheet(context, controller),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('layer-anim-in-pop')), findsOneWidget);
    await tester.ensureVisible(find.byKey(const Key('layer-anim-in-pop')));
    await tester.tap(find.byKey(const Key('layer-anim-in-pop')));
    await tester.pumpAndSettle();
    expect(
      layerAnimationForClip(controller.selectedClip!).animationIn,
      LayerAnimIn.pop,
    );
    await tester.ensureVisible(
      find.byKey(const Key('effect-library-category-body')),
    );
    await tester.tap(find.byKey(const Key('effect-library-category-body')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(
      find.byKey(const Key('effect-library-body-neon-outline')),
    );
    await tester.tap(find.byKey(const Key('effect-library-body-neon-outline')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const Key('effect-library-apply')));
    await tester.tap(find.byKey(const Key('effect-library-apply')));
    await tester.pumpAndSettle();
    expect(controller.selectedLibraryEffects.single.id, 'body-neon-outline');
  });

  testWidgets('preview stage: text + shape at animated transform', (
    tester,
  ) async {
    final controller = EditorController(
      project: _project([
        core.Track(
          id: 'v',
          type: core.TrackType.video,
          name: 'V',
          clips: [_clip('base', 0, 4, mediaId: 'base')],
        ),
        core.Track(
          id: 't',
          type: core.TrackType.text,
          name: 'T',
          clips: [
            _clip(
              'tx',
              0,
              4,
              text: 'POP',
              properties: {
                'textX': 0.1,
                'textY': 0.1,
                'fontSizeFraction': 0.1,
                ..._anim(
                  const LayerAnimationSet(
                    animationIn: LayerAnimIn.fade,
                    inDurationMs: 2000,
                  ),
                ),
              },
            ),
          ],
        ),
        core.Track(
          id: 's',
          type: core.TrackType.sticker,
          name: 'S',
          clips: [
            _clip(
              'shape',
              0,
              4,
              properties: {
                'stickerShapeId': 'star',
                'textX': 0.6,
                'textY': 0.5,
                ..._anim(const LayerAnimationSet(combo: LayerAnimCombo.spin)),
              },
            ),
          ],
        ),
      ]),
    );
    addTearDown(controller.dispose);
    tester.view.physicalSize = const Size(1200, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: tongCutTheme(),
        home: EditorScreen(controller: controller),
      ),
    );
    await tester.pump();
    // Let the bundled SVG asset load finish in real async so
    // later rasterisation in this file is not blocked.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
    await tester.pump();
    expect(find.byKey(const Key('preview-overlay-tx')), findsOneWidget);
    expect(
      find.byKey(const Key('preview-shape-sticker-shape')),
      findsOneWidget,
    );
  });

  test('real FFmpeg: animation + libraries pixel/audio proof', () async {
    final encoder = _h264Encoder();
    if (encoder == null) {
      markTestSkipped('no ffmpeg H.264 encoder on this host');
      return;
    }
    final dir = await Directory.systemTemp.createTemp('tc-layeranim-');
    addTearDown(() => dir.delete(recursive: true));
    Future<void> gen(String name, String lavfi, {bool audio = true}) async {
      final r = await Process.run('ffmpeg', [
        '-y',
        '-v',
        'error',
        '-f',
        'lavfi',
        '-i',
        lavfi,
        if (audio) ...[
          '-f',
          'lavfi',
          '-i',
          'sine=frequency=440:sample_rate=48000',
        ],
        '-t',
        '6',
        '-c:v',
        encoder,
        '-pix_fmt',
        'yuv420p',
        if (audio) ...['-c:a', 'aac', '-shortest'],
        '${dir.path}/$name',
      ]);
      expect(r.exitCode, 0, reason: '$name ${r.stderr}');
    }

    // Base: white; overlay: red; audio clip media: white+sine.
    await gen('base.mp4', 'color=c=white:s=320x240:r=30:d=6');
    await gen('red.mp4', 'color=c=red:s=320x240:r=30:d=6', audio: false);
    // Transparent PNG with a saturated disc (the in-app SVG
    // rasteriser is proven in svg_sticker_test; here the
    // planner's animated shape path is what matters).
    final pngPath = '${dir.path}/star.png';
    final pngGen = await Process.run('ffmpeg', [
      '-y',
      '-v',
      'error',
      '-f',
      'lavfi',
      '-i',
      'color=c=yellow:s=240x240',
      '-vf',
      "format=rgba,geq=r='255':g='200':b='0'"
          ":a='if(lt(pow(X-120,2)+pow(Y-120,2),10000),255,0)'",
      '-frames:v',
      '1',
      pngPath,
    ]);
    expect(pngGen.exitCode, 0, reason: '${pngGen.stderr}');

    final project = _project([
      core.Track(
        id: 'v',
        type: core.TrackType.video,
        name: 'V',
        clips: [
          _clip(
            'base',
            0,
            6,
            mediaId: 'base',
            properties: {
              // Slides in from the left over 1s.
              ..._anim(
                const LayerAnimationSet(
                  animationIn: LayerAnimIn.slideLeft,
                  inDurationMs: 1000,
                ),
              ),
              // Photo library stack on the base (sepia whites).
              ...libraryEffectsProperties(const [
                AppliedLibraryEffect(id: 'photo-sepia', strength: 1),
              ]),
            },
          ),
        ],
      ),
      core.Track(
        id: 'o',
        type: core.TrackType.overlay,
        name: 'O',
        clips: [
          _clip(
            'ov',
            1,
            2,
            mediaId: 'red',
            baseValues: {core.KeyframeProperty.scale: 0.5},
            properties: {
              ..._anim(
                const LayerAnimationSet(
                  animationIn: LayerAnimIn.zoom,
                  inDurationMs: 1000,
                ),
              ),
              // Red inverted = cyan.
              ...libraryEffectsProperties(const [
                AppliedLibraryEffect(id: 'video-invert', strength: 1),
              ]),
            },
          ),
        ],
      ),
      core.Track(
        id: 't',
        type: core.TrackType.text,
        name: 'T',
        clips: [
          _clip(
            'tx',
            3,
            2,
            text: 'POP',
            properties: {
              'textX': 0.05,
              'textY': 0.05,
              'fontSizeFraction': 0.16,
              'textColorArgb': 0xFF000000,
              'fontBold': true,
              ..._anim(
                const LayerAnimationSet(
                  animationIn: LayerAnimIn.pop,
                  inDurationMs: 1000,
                  combo: LayerAnimCombo.pulse,
                ),
              ),
            },
          ),
        ],
      ),
      core.Track(
        id: 's',
        type: core.TrackType.sticker,
        name: 'S',
        clips: [
          _clip(
            'shape',
            3,
            2,
            properties: {
              'stickerShapeId': 'star',
              'textX': 0.65,
              'textY': 0.55,
              'stickerSizeFraction': 0.35,
              ..._anim(
                const LayerAnimationSet(
                  animationIn: LayerAnimIn.spin,
                  inDurationMs: 1000,
                ),
              ),
            },
          ),
        ],
      ),
      core.Track(
        id: 'e',
        type: core.TrackType.effect,
        name: 'E',
        clips: [
          _clip(
            'range',
            5,
            1,
            properties: {
              'effect': 'library',
              ...libraryEffectsProperties(const [
                AppliedLibraryEffect(id: 'video-thermal', strength: 1),
              ]),
              ..._anim(
                const LayerAnimationSet(
                  animationIn: LayerAnimIn.fade,
                  inDurationMs: 1000,
                ),
              ),
            },
          ),
        ],
      ),
      core.Track(
        id: 'a',
        type: core.TrackType.audio,
        name: 'A',
        clips: [
          _clip(
            'aud',
            0,
            6,
            mediaId: 'base',
            properties: _anim(
              const LayerAnimationSet(
                animationIn: LayerAnimIn.fade,
                inDurationMs: 3000,
              ),
            ),
          ),
        ],
      ),
    ]);
    final outPath = '${dir.path}/out.mp4';
    final plan = planExport(
      project: project,
      bin: {
        'base': _asset('base', '${dir.path}/base.mp4'),
        'red': _asset('red', '${dir.path}/red.mp4', audio: false),
      },
      preset: _preset(),
      tempOutputPath: outPath,
      videoEncoder: encoder,
      stickerPngPaths: {'shape': pngPath},
    );
    final run = await Process.run('ffmpeg', [
      '-y',
      '-v',
      'error',
      ...plan.args,
    ]);
    expect(run.exitCode, 0, reason: '${run.stderr}');

    // t=0.1: base still sliding in from left — right side is
    // canvas background (dark), left side sepia-white.
    var frame = await _frameAt(outPath, 0.1);
    var left = _mean(frame, 0, 100, 60, 140);
    var right = _mean(frame, 260, 100, 320, 140);
    expect(left.$1, greaterThan(180), reason: 'base entered from left');
    expect(right.$1, lessThan(80), reason: 'right still background');
    // Sepia on white: blue channel clearly below red.
    expect(left.$1 - left.$3, greaterThan(12), reason: 'sepia stack');

    // t=1.15: overlay zooming in (small), t=2.5 full size.
    // Inverted red = cyan (low R, high G/B) at centre.
    frame = await _frameAt(outPath, 1.15);
    var centre = _mean(frame, 150, 110, 170, 130);
    var corner = _mean(frame, 90, 70, 110, 90);
    // Zoom-in also fades opacity, so cyan blends over sepia:
    // green clearly above red is the invert signature.
    expect(centre.$2 - centre.$1, greaterThan(60), reason: 'cyan $centre');
    expect(centre.$2, greaterThan(200));
    expect(corner.$1, greaterThan(180), reason: 'overlay still small');
    frame = await _frameAt(outPath, 2.5);
    corner = _mean(frame, 90, 70, 110, 90);
    expect(corner.$1, lessThan(90), reason: 'overlay grown $corner');
    expect(corner.$2, greaterThan(150));

    // t=3.1 text popping in (small/faint) vs t=4.5 settled:
    // dark text pixels in the top-left region increase.
    int darkCount(Uint8List f) {
      var n = 0;
      for (var y = 0; y < 90; y++) {
        for (var x = 0; x < 200; x++) {
          final i = (y * 320 + x) * 3;
          if (f[i] < 90 && f[i + 1] < 90 && f[i + 2] < 90) n++;
        }
      }
      return n;
    }

    final early = darkCount(await _frameAt(outPath, 3.05));
    frame = await _frameAt(outPath, 4.5);
    final settled = darkCount(frame);
    expect(settled, greaterThan(200), reason: 'text burned in');
    expect(early, lessThan(settled), reason: 'pop-in grows $early<$settled');
    // Shape sticker visible bottom-right at t=4.5 (non-sepia
    // saturated pixels in its box).
    var saturated = 0;
    for (var y = 130; y < 230; y++) {
      for (var x = 200; x < 320; x++) {
        final i = (y * 320 + x) * 3;
        final mx = [
          frame[i],
          frame[i + 1],
          frame[i + 2],
        ].reduce((a, b) => a > b ? a : b);
        final mn = [
          frame[i],
          frame[i + 1],
          frame[i + 2],
        ].reduce((a, b) => a < b ? a : b);
        if (mx - mn > 70) saturated++;
      }
    }
    expect(saturated, greaterThan(100), reason: 'star sticker composited');

    // Range thermal envelope: t=5.05 near sepia-white, t=5.9
    // thermal palette (strong channel separation).
    frame = await _frameAt(outPath, 5.05);
    final before = _mean(frame, 140, 100, 180, 140);
    frame = await _frameAt(outPath, 5.9);
    final after = _mean(frame, 140, 100, 180, 140);
    expect(
      (after.$1 - before.$1).abs() + (after.$3 - before.$3).abs(),
      greaterThan(60),
      reason: 'thermal envelope $before -> $after',
    );

    // Audio fade envelope: RMS of first 0.5s << RMS at 4-4.5s
    // (base audio also present at unity; audio clip adds the
    // same sine, so total grows as the envelope opens).
    Future<double> rms(double start) async {
      final r = await Process.run('ffmpeg', [
        '-v',
        'error',
        '-ss',
        '$start',
        '-t',
        '0.5',
        '-i',
        outPath,
        '-ac',
        '1',
        '-ar',
        '48000',
        '-f',
        's16le',
        '-',
      ], stdoutEncoding: null);
      final bytes = Uint8List.fromList(r.stdout as List<int>);
      final data = ByteData.sublistView(bytes);
      var sum = 0.0;
      final n = bytes.length ~/ 2;
      for (var i = 0; i < n; i++) {
        final v = data.getInt16(i * 2, Endian.little) / 32768;
        sum += v * v;
      }
      return n == 0 ? 0 : (sum / n);
    }

    final earlyPower = await rms(0);
    final latePower = await rms(4);
    expect(
      latePower,
      greaterThan(earlyPower * 1.8),
      reason: 'audio envelope $earlyPower -> $latePower',
    );
  }, timeout: const Timeout(Duration(minutes: 3)));
}
