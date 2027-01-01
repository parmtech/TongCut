import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tongcut/design/theme.dart';
import 'package:tongcut/editor/editor_controller.dart';
import 'package:tongcut/editor/export_planner.dart';
import 'package:tongcut/editor/media_gateway.dart';
import 'package:tongcut/screens/editor_screen.dart';
import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_export/tongcut_export.dart';
import 'package:tongcut_media/tongcut_media.dart' as media;

/// L1 editor tools: Audio/Text/Stickers/Effects/Captions sheets wired
/// to real timeline state (undoable), preview overlay/layers, and the
/// export planner (drawtext sticker/caption, timeline-enabled range
/// effects, base-clip audio fades). Only FFmpeg process execution is
/// faked in the widget/controller tests; the last test runs the real
/// FFmpeg on synthetic media when an H.264 encoder is present.
class FakeGateway extends MediaGateway {
  @override
  String? get exportVideoEncoder => null;

  static String probeJsonFor(String path) {
    final audioOnly = path.endsWith('.mp3');
    return jsonEncode({
      'streams': [
        if (!audioOnly)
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
          'index': audioOnly ? 0 : 1,
          'codec_name': audioOnly ? 'mp3' : 'aac',
          'codec_type': 'audio',
          'sample_rate': '48000',
          'channels': 2,
          'duration': '6.000000',
          'disposition': {'attached_pic': 0},
        },
      ],
      'format': {
        'format_name': audioOnly ? 'mp3' : 'mov,mp4',
        'duration': '6.000000',
        'size': '123456',
      },
    });
  }

  static final png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGN48aj8PwAIOANBjJBr7AAAAABJRU5ErkJggg==',
  );

  @override
  Future<String> probeJson(String path) async => probeJsonFor(path);

  @override
  Future<Uint8List?> extractFrame(
    String path, {
    required Duration at,
    int maxWidth = 480,
  }) async => Uint8List.fromList(png);

  @override
  Future<String> generateSampleClip(
    String outputPath, {
    Duration duration = const Duration(seconds: 6),
    int width = 320,
    int height = 240,
    int fps = 30,
  }) async {
    File(outputPath).writeAsBytesSync([0, 1, 2, 3]);
    return outputPath;
  }

  @override
  Future<EncoderProbeResult> probeEncoders() async => const EncoderProbeResult(
    encoders: {EncoderKind.h264, EncoderKind.aac},
    hardwareAccelerated: false,
    source: 'fake probe',
  );

  @override
  Future<String> pickH264Encoder() async => 'libopenh264';

  @override
  ExportRun runExport(
    List<String> args, {
    required Duration totalDuration,
    void Function(double progress)? onProgress,
  }) {
    final done = () async {
      File(args.last).writeAsBytesSync(List.filled(2048, 7));
      onProgress?.call(1.0);
      return 0;
    }();
    return ExportRun(done, () {});
  }
}

media.ProbedMediaAsset _asset(
  String id,
  String uri, {
  bool video = true,
  bool audio = true,
}) {
  final json = jsonEncode({
    'streams': [
      if (video)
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
      if (audio)
        {
          'index': video ? 1 : 0,
          'codec_name': 'aac',
          'codec_type': 'audio',
          'sample_rate': '48000',
          'channels': 2,
          'duration': '6.000000',
          'disposition': {'attached_pic': 0},
        },
    ],
    'format': {'format_name': 'mov,mp4', 'duration': '6.000000'},
  });
  return media.FfprobeParser.parseAsset(
    json,
    id: id,
    uri: uri,
    importedAt: DateTime.utc(2026),
  );
}

void main() {
  group('controller tool operations (undoable timeline state)', () {
    late EditorController controller;

    setUp(() {
      controller = EditorController(gateway: FakeGateway());
    });
    tearDown(() => controller.dispose());

    test('addTextClip at playhead, overlap shifts, undo/redo', () {
      final first = controller.addTextClip('Hello TongCut');
      expect(first, isNotNull);
      expect(first!.start, Duration.zero);
      expect(controller.clipsOfType(core.TrackType.text), hasLength(1));
      expect(controller.selectedClipId, first.id);
      // Second add at the same playhead lands after the first clip
      // instead of overlapping (tracks reject overlaps).
      final second = controller.addTextClip('Second line');
      expect(second!.start, const Duration(seconds: 3));
      controller.undo();
      expect(controller.clipsOfType(core.TrackType.text), hasLength(1));
      controller.redo();
      expect(controller.clipsOfType(core.TrackType.text), hasLength(2));
      // Empty text is rejected honestly, no clip, status explains.
      expect(controller.addTextClip('   '), isNull);
      expect(controller.status, contains('Type some text'));
      expect(controller.clipsOfType(core.TrackType.text), hasLength(2));
    });

    test('caption/sticker/effect clips create their tracks', () {
      final caption = controller.addCaptionClip('Manual caption');
      expect(caption, isNotNull);
      expect(caption!.properties['textBox'], isTrue);
      final sticker = controller.addStickerClip(
        stickerId: 'wow',
        content: 'WOW!',
        fontId: 'bebas-neue',
      );
      expect(sticker.text, 'WOW!');
      expect(sticker.properties['stickerId'], 'wow');
      final effect = controller.addEffectClip(effect: 'blur', strength: 8);
      expect(effect.properties['effect'], 'blur');
      expect(effect.properties['effectStrength'], 8);
      expect(controller.trackOfType(core.TrackType.caption), isNotNull);
      expect(controller.trackOfType(core.TrackType.sticker), isNotNull);
      expect(controller.trackOfType(core.TrackType.effect), isNotNull);
      expect(controller.addCaptionClip(''), isNull);
      controller.undo();
      controller.undo();
      controller.undo();
      expect(controller.clipsOfType(core.TrackType.caption), isEmpty);
      expect(controller.clipsOfType(core.TrackType.sticker), isEmpty);
      expect(controller.clipsOfType(core.TrackType.effect), isEmpty);
    });

    test('volume/fades/blur/denoise/delete/track flags undoable', () async {
      await controller.importFile('/media/clip.mp4');
      final clip = controller.videoTrack!.clips.single;
      controller.selectClip(clip.id);
      controller.setSelectedVolume(0.5);
      controller.setSelectedAudioFades(fadeInMs: 300, fadeOutMs: 400);
      controller.setSelectedEffectParams(blurSigma: 4, denoise: 2);
      var updated = controller.timeline.clipById(clip.id)!;
      expect(updated.baseValues[core.KeyframeProperty.volume], 0.5);
      expect(updated.properties['fadeInMs'], 300);
      expect(updated.properties['fadeOutMs'], 400);
      expect(updated.properties['blurSigma'], 4);
      expect(updated.properties['denoise'], 2);
      // Clearing removes the property keys.
      controller.setSelectedEffectParams(blurSigma: 0);
      updated = controller.timeline.clipById(clip.id)!;
      expect(updated.properties.containsKey('blurSigma'), isFalse);
      expect(updated.properties['denoise'], 2);
      // Track mute/solo flags.
      final trackId = controller.videoTrack!.id;
      controller.setTrackFlags(trackId, muted: true, solo: true);
      expect(controller.videoTrack!.muted, isTrue);
      expect(controller.videoTrack!.solo, isTrue);
      controller.undo();
      expect(controller.videoTrack!.muted, isFalse);
      // Delete + undo.
      controller.deleteClip(clip.id);
      expect(controller.videoTrack!.clips, isEmpty);
      controller.undo();
      expect(controller.videoTrack!.clips, hasLength(1));
    });

    test('audio import lands on audio track and can be re-added', () async {
      await controller.importFile('/media/song.mp3');
      expect(controller.clipsOfType(core.TrackType.audio), hasLength(1));
      final asset = controller.mediaBin.single;
      expect(asset.kind, media.MediaKind.audio);
      controller.addBinAssetToTimeline(asset.id);
      expect(controller.clipsOfType(core.TrackType.audio), hasLength(2));
    });

    test('edit selected text clip via updateClip', () {
      final clip = controller.addTextClip('Draft title')!;
      controller.updateClip(
        clip.id,
        text: 'Final title',
        label: 'Final title',
        properties: const {'fontBold': true, 'fontId': 'bebas-neue'},
        commandLabel: 'Edit text',
        status: 'Text updated (undoable).',
      );
      final updated = controller.timeline.clipById(clip.id)!;
      expect(updated.text, 'Final title');
      expect(updated.properties['fontBold'], isTrue);
      controller.undo();
      expect(controller.timeline.clipById(clip.id)!.text, 'Draft title');
    });
  });

  group('export planner L1 compositing', () {
    core.Project project() {
      final now = DateTime.utc(2026);
      core.Clip clip(
        String id,
        int start,
        int seconds, {
        String? mediaId,
        String label = '',
        String? text,
        Map<String, Object?> properties = const {},
        Map<core.KeyframeProperty, double> baseValues = const {},
      }) => core.Clip(
        id: id,
        start: Duration(seconds: start),
        duration: Duration(seconds: seconds),
        mediaId: mediaId,
        label: label,
        text: text,
        properties: properties,
        baseValues: baseValues,
      );
      return core.Project(
        id: 'l1',
        name: 'L1 tools',
        canvas: core.CanvasSettings(width: 320, height: 240),
        fps: 30,
        timeline: core.Timeline(
          tracks: [
            core.Track(
              id: 'v',
              type: core.TrackType.video,
              name: 'Video',
              clips: [
                clip(
                  'base1',
                  0,
                  6,
                  mediaId: 'base',
                  label: 'Base',
                  properties: const {'fadeInMs': 250, 'fadeOutMs': 500},
                  baseValues: const {core.KeyframeProperty.volume: 0.8},
                ),
              ],
            ),
            core.Track(
              id: 't',
              type: core.TrackType.text,
              name: 'Text',
              clips: [
                clip(
                  'tx1',
                  0,
                  3,
                  label: 'Title',
                  text: 'L1 Title',
                  properties: const {'textY': 0.08},
                ),
              ],
            ),
            core.Track(
              id: 'c',
              type: core.TrackType.caption,
              name: 'Captions',
              clips: [
                clip(
                  'cap1',
                  0,
                  3,
                  label: 'Caption',
                  text: 'Manual caption',
                  properties: const {'textBox': true, 'textY': 0.85},
                ),
              ],
            ),
            core.Track(
              id: 's',
              type: core.TrackType.sticker,
              name: 'Stickers',
              clips: [
                clip(
                  'st1',
                  1,
                  3,
                  label: 'WOW!',
                  text: 'WOW!',
                  properties: const {
                    'stickerId': 'wow',
                    'fontId': 'bebas-neue',
                    'fontSizeFraction': 0.09,
                    'textBox': true,
                  },
                ),
                clip('st2', 4, 1, label: 'Empty sticker'),
              ],
            ),
            core.Track(
              id: 'fx',
              type: core.TrackType.effect,
              name: 'Effects',
              clips: [
                clip(
                  'fx1',
                  0,
                  2,
                  label: 'blur',
                  properties: const {'effect': 'blur', 'effectStrength': 8},
                ),
                clip(
                  'fx2',
                  2,
                  2,
                  label: 'mono',
                  properties: const {'effect': 'mono'},
                ),
                clip(
                  'fx3',
                  4,
                  1,
                  label: 'mystery',
                  properties: const {'effect': 'sparkle-rain'},
                ),
              ],
            ),
            core.Track(
              id: 'a',
              type: core.TrackType.audio,
              name: 'Music',
              clips: [
                clip(
                  'au1',
                  0,
                  6,
                  mediaId: 'music',
                  label: 'Music',
                  properties: const {'fadeInMs': 200},
                  baseValues: const {core.KeyframeProperty.volume: 0.5},
                ),
              ],
            ),
          ],
        ),
        createdAt: now,
        modifiedAt: now,
      );
    }

    ExportPreset preset() => ExportPreset(
      id: 'l1-test',
      label: '320x240',
      size: PlatformSize.landscape169,
      fps: 30,
      widthOverride: 320,
      heightOverride: 240,
    );

    test('sticker/caption drawtext, range effects, base fades', () {
      final plan = planExport(
        project: project(),
        bin: {
          'base': _asset('base', '/media/base.mp4'),
          'music': _asset('music', '/media/music.mp4', video: false),
        },
        preset: preset(),
        tempOutputPath: '/tmp/l1.mp4.part',
        bundledFontPaths: const {
          'bebas-neue': '/fonts/BebasNeue-Regular.ttf',
          'noto-sans-bold': '/fonts/NotoSans-Bold.ttf',
          'noto-sans': '/fonts/NotoSans-Regular.ttf',
        },
      );
      final graph = plan.args[plan.args.indexOf('-filter_complex') + 1];
      expect(
        graph,
        contains("drawtext=fontfile='/fonts/BebasNeue-Regular.ttf'"),
      );
      expect(graph, contains("text='WOW!'"));
      expect(graph, contains("text='Manual caption'"));
      expect(graph, contains("text='L1 Title'"));
      // Range effects are timeline-enabled.
      expect(graph, contains("gblur=sigma=8:enable='between(t,0,2)'"));
      expect(graph, contains("enable='between(t,2,4)'"));
      // Base-clip audio fades + volume reach the graph.
      expect(graph, contains('afade=t=in:st=0:d=0.25'));
      expect(graph, contains('afade=t=out:st=5.5:d=0.5'));
      expect(graph, contains('volume=0.8'));
      expect(graph, contains('volume=0.5'));
      expect(
        plan.compositedClipIds,
        containsAll(['tx1', 'cap1', 'st1', 'fx1', 'fx2', 'au1']),
      );
      expect(plan.compositedClipIds, isNot(contains('fx3')));
      expect(plan.compositedClipIds, isNot(contains('st2')));
      // Unknown effect + content-less sticker warn, never drop silently.
      expect(plan.warnings.join(' '), contains('unknown effect'));
      expect(plan.warnings.join(' '), contains('no media or content'));
      for (final gpl in ['eq=', 'boxblur', 'hqdn3d']) {
        expect(graph, isNot(contains(gpl)), reason: 'GPL filter $gpl');
      }
    });

    test('preview layers include sticker/effect/caption at playhead', () {
      final layers = previewLayersAt(project(), const Duration(seconds: 1));
      expect(layers.map((l) => l.kind), [
        'base',
        'text',
        'caption',
        'sticker',
        'effect',
        'audio',
      ]);
      expect(layers.map((l) => l.clipId), [
        'base1',
        'tx1',
        'cap1',
        'st1',
        'fx1',
        'au1',
      ]);
    });
  });

  group('tool sheets (widget)', () {
    late EditorController controller;

    setUp(() {
      controller = EditorController(gateway: FakeGateway());
    });
    tearDown(() => controller.dispose());

    Future<void> pumpEditor(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: tongCutTheme(),
          home: EditorScreen(controller: controller),
        ),
      );
      await tester.pumpAndSettle();
      await tester.runAsync(() => controller.importFile('/media/clip.mp4'));
      await tester.pumpAndSettle();
    }

    // Pack sections load async from the bundled assets; wait for
    // them so layout does not shift under ensureVisible/tap.
    Future<void> waitForKey(WidgetTester tester, String key) async {
      for (var i = 0; i < 50 && find.byKey(Key(key)).evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        await tester.pump(const Duration(milliseconds: 100));
      }
      final err = find.byKey(const Key('pack-sticker-error'));
      if (err.evaluate().isNotEmpty) {}
      expect(find.byKey(Key(key)), findsOneWidget);
    }

    Future<void> openTool(WidgetTester tester, String label) async {
      final tile = find.descendant(
        of: find.byKey(const Key('side-inspector')),
        matching: find.text(label),
      );
      await tester.ensureVisible(tile);
      await tester.tap(tile);
      await tester.pumpAndSettle();
    }

    testWidgets('Text sheet adds clip + preview overlay, undo removes', (
      tester,
    ) async {
      await pumpEditor(tester);
      await openTool(tester, 'Text');
      expect(find.byKey(const Key('text-sheet')), findsOneWidget);
      await waitForKey(tester, 'text-style-punjabi-title');
      await tester.enterText(
        find.byKey(const Key('text-field')),
        'Sheet Title',
      );
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const Key('text-add')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('text-add')));
      await tester.pumpAndSettle();
      final clips = controller.clipsOfType(core.TrackType.text);
      expect(clips, hasLength(1), reason: 'TEXTSHEET');
      expect(clips.single.text, 'Sheet Title');
      expect(
        find.byKey(Key('preview-overlay-${clips.single.id}')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('undo-button')));
      await tester.pumpAndSettle();
      expect(controller.clipsOfType(core.TrackType.text), isEmpty);
    });

    testWidgets('Captions sheet adds manual caption clip', (tester) async {
      await pumpEditor(tester);
      await openTool(tester, 'Captions');
      expect(find.byKey(const Key('captions-sheet')), findsOneWidget);
      expect(find.textContaining('Manual captions only'), findsOneWidget);
      await tester.enterText(
        find.byKey(const Key('caption-field')),
        'Hello captions',
      );
      await tester.ensureVisible(find.byKey(const Key('caption-add')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('caption-add')));
      await tester.pumpAndSettle();
      final clips = controller.clipsOfType(core.TrackType.caption);
      expect(clips, hasLength(1), reason: 'CAPTIONSHEET');
      expect(clips.single.text, 'Hello captions');
      expect(
        find.byKey(Key('preview-overlay-${clips.single.id}')),
        findsOneWidget,
      );
    });

    testWidgets('Stickers sheet adds own sticker clip', (tester) async {
      await pumpEditor(tester);
      // Animated-sticker previews in the sheet animate live, so the
      // sheet never settles: open it with fixed pumps instead of
      // openTool's pumpAndSettle.
      final tile = find.descendant(
        of: find.byKey(const Key('side-inspector')),
        matching: find.text('Overlay'),
      );
      await tester.ensureVisible(tile);
      await tester.tap(tile);
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byKey(const Key('stickers-sheet')), findsOneWidget);
      await waitForKey(tester, 'pack-sticker-mubarak');
      // ensureVisible would pumpAndSettle (never settles with live
      // previews); jump the sheet scroll position instead.
      final sheetScrollable = tester.state<ScrollableState>(
        find.descendant(
          of: find.byKey(const Key('stickers-sheet')),
          matching: find.byType(Scrollable),
        ),
      );
      sheetScrollable.position.jumpTo(0);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.byKey(const Key('sticker-wow')));
      await tester.pumpAndSettle();
      final clips = controller.clipsOfType(core.TrackType.sticker);
      expect(clips, hasLength(1), reason: 'STICKERSHEET');
      expect(clips.single.text, 'WOW!');
      expect(clips.single.properties['fontId'], 'bebas-neue');
    });

    testWidgets('Effects sheet: clip blur slider + range effect', (
      tester,
    ) async {
      await pumpEditor(tester);
      final clip = controller.videoTrack!.clips.single;
      controller.selectClip(clip.id);
      await tester.pumpAndSettle();
      await openTool(tester, 'Effects');
      expect(find.byKey(const Key('effects-sheet')), findsOneWidget);
      await tester.ensureVisible(find.byKey(const Key('effects-blur')));
      await tester.drag(
        find.byKey(const Key('effects-blur')),
        const Offset(120, 0),
      );
      await tester.pumpAndSettle();
      final blur = controller.timeline
          .clipById(clip.id)!
          .properties['blurSigma'];
      expect(blur, isA<num>());
      expect((blur as num) > 0, isTrue);
      await tester.ensureVisible(find.byKey(const Key('effect-add')));
      await tester.tap(find.byKey(const Key('effect-add')));
      await tester.pumpAndSettle();
      final effects = controller.clipsOfType(core.TrackType.effect);
      expect(effects, hasLength(1));
      expect(effects.single.properties['effect'], 'blur');
    });

    testWidgets('Audio sheet: volume/fade sliders + track mute', (
      tester,
    ) async {
      await pumpEditor(tester);
      final clip = controller.videoTrack!.clips.single;
      controller.selectClip(clip.id);
      await tester.pumpAndSettle();
      await openTool(tester, 'Audio');
      expect(find.byKey(const Key('audio-sheet')), findsOneWidget);
      expect(find.textContaining('preview audio playback'), findsOneWidget);
      await tester.ensureVisible(find.byKey(const Key('audio-volume')));
      await tester.drag(
        find.byKey(const Key('audio-volume')),
        const Offset(-120, 0),
      );
      await tester.pumpAndSettle();
      final volume = controller.timeline
          .clipById(clip.id)!
          .baseValues[core.KeyframeProperty.volume]!;
      expect(volume < 1.0, isTrue, reason: 'volume $volume');
      await tester.ensureVisible(find.byKey(const Key('audio-fade-in')));
      await tester.drag(
        find.byKey(const Key('audio-fade-in')),
        const Offset(120, 0),
      );
      await tester.pumpAndSettle();
      final fadeIn = controller.timeline
          .clipById(clip.id)!
          .properties['fadeInMs'];
      expect(fadeIn, isA<num>());
      expect((fadeIn as num) > 0, isTrue);
      await tester.ensureVisible(find.byKey(const Key('audio-track-mute')));
      await tester.tap(find.byKey(const Key('audio-track-mute')));
      await tester.pumpAndSettle();
      expect(controller.videoTrack!.muted, isTrue);
    });
  });

  test(
    'synthetic export with sticker+caption+range effect (real FFmpeg)',
    () async {
      String? encoder;
      try {
        final enc = Process.runSync('ffmpeg', ['-hide_banner', '-encoders']);
        if (enc.exitCode == 0) {
          final out = enc.stdout.toString();
          for (final name in ['libopenh264', 'libx264']) {
            if (out.contains(name)) {
              encoder = name;
              break;
            }
          }
        }
      } catch (_) {
        encoder = null;
      }
      if (encoder == null) {
        markTestSkipped('no ffmpeg H.264 encoder on this host');
        return;
      }
      final dir = await Directory.systemTemp.createTemp('tongcut-l1');
      addTearDown(() => dir.delete(recursive: true));
      Future<void> gen(List<String> args) async {
        final r = await Process.run('ffmpeg', ['-y', '-v', 'error', ...args]);
        expect(r.exitCode, 0, reason: '${r.stderr}');
      }

      await gen([
        '-f',
        'lavfi',
        '-i',
        'color=c=red:s=320x240:r=30:d=3',
        '-f',
        'lavfi',
        '-i',
        'sine=frequency=440:sample_rate=48000:d=3',
        '-c:v',
        encoder,
        '-pix_fmt',
        'yuv420p',
        '-c:a',
        'aac',
        '-shortest',
        '${dir.path}/base.mp4',
      ]);
      final now = DateTime.utc(2026);
      final project = core.Project(
        id: 'l1-ffmpeg',
        name: 'L1 ffmpeg',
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
                  duration: const Duration(seconds: 3),
                  mediaId: 'base',
                  label: 'Base',
                  properties: const {'fadeInMs': 200, 'fadeOutMs': 200},
                ),
              ],
            ),
            core.Track(
              id: 's',
              type: core.TrackType.sticker,
              name: 'Stickers',
              clips: [
                core.Clip(
                  id: 'st1',
                  start: Duration.zero,
                  duration: const Duration(seconds: 3),
                  label: 'WOW!',
                  text: 'WOW!',
                  properties: const {
                    'stickerId': 'wow',
                    'fontId': 'bebas-neue',
                    'fontSizeFraction': 0.12,
                    'textX': 0.3,
                    'textY': 0.3,
                    'textColorArgb': 0xFFE8E277,
                    'textBox': true,
                  },
                ),
              ],
            ),
            core.Track(
              id: 'c',
              type: core.TrackType.caption,
              name: 'Captions',
              clips: [
                core.Clip(
                  id: 'cap1',
                  start: Duration.zero,
                  duration: const Duration(seconds: 3),
                  label: 'Caption',
                  text: 'L1 caption',
                  properties: const {
                    'fontSizeFraction': 0.06,
                    'textX': 0.05,
                    'textY': 0.85,
                    'textBox': true,
                    'fontBold': true,
                  },
                ),
              ],
            ),
            core.Track(
              id: 'fx',
              type: core.TrackType.effect,
              name: 'Effects',
              clips: [
                core.Clip(
                  id: 'fx1',
                  start: const Duration(seconds: 1),
                  duration: const Duration(seconds: 1),
                  label: 'blur',
                  properties: const {'effect': 'blur', 'effectStrength': 6},
                ),
              ],
            ),
          ],
        ),
        createdAt: now,
        modifiedAt: now,
      );
      final fontsDir = Directory('assets/fonts').absolute.path;
      final plan = planExport(
        project: project,
        bin: {'base': _asset('base', '${dir.path}/base.mp4')},
        preset: ExportPreset(
          id: 'l1-ffmpeg-test',
          label: '320x240',
          size: PlatformSize.landscape169,
          fps: 30,
          widthOverride: 320,
          heightOverride: 240,
        ),
        tempOutputPath: '${dir.path}/out.mp4.part',
        videoEncoder: encoder,
        bundledFontPaths: {
          'bebas-neue': '$fontsDir/BebasNeue-Regular.ttf',
          'noto-sans': '$fontsDir/NotoSans-Regular.ttf',
          'noto-sans-bold': '$fontsDir/NotoSans-Bold.ttf',
        },
      );
      expect(plan.compositedClipIds, containsAll(['st1', 'cap1', 'fx1']));
      final run = await Process.run('ffmpeg', plan.args);
      expect(run.exitCode, 0, reason: '${run.stderr}');
      final out = File('${dir.path}/out.mp4.part');
      expect(out.existsSync(), isTrue);
      expect(out.lengthSync(), greaterThan(1000));
      final probe = await Process.run('ffprobe', [
        '-v',
        'error',
        '-show_entries',
        'stream=codec_type',
        '-of',
        'csv=p=0',
        out.path,
      ]);
      expect(probe.exitCode, 0, reason: '${probe.stderr}');
      expect(probe.stdout.toString(), contains('video'));
      expect(probe.stdout.toString(), contains('audio'));
    },
  );
}
