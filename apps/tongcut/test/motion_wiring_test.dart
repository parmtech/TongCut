import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tongcut/design/theme.dart';
import 'package:tongcut/editor/editor_controller.dart';
import 'package:tongcut/editor/export_planner.dart';
import 'package:tongcut/editor/media_gateway.dart';
import 'package:tongcut/editor/motion_edit.dart';
import 'package:tongcut/screens/editor_screen.dart';
import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_export/tongcut_export.dart';
import 'package:tongcut_media/tongcut_media.dart' as media;
import 'package:tongcut_motion/tongcut_motion.dart' as motion;
import 'package:tongcut_render/tongcut_render.dart';

/// N4b motion wiring: tongcut_motion keyframes / speed curves /
/// transitions in the Edit sheet, stored undoably, round-tripping
/// `.tongcut`, compiled into the shared preview/export graph and
/// the export filtergraph (xfade/acrossfade), plus a real-FFmpeg
/// synthetic export when an encoder is present.
class _FakeGateway extends MediaGateway {
  @override
  String? get exportVideoEncoder => null;

  static final png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGN48aj8PwAIOANBjJBr7AAAAABJRU5ErkJggg==',
  );

  @override
  Future<String> probeJson(String path) async => jsonEncode({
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
        'duration': '4.000000',
        'disposition': {'attached_pic': 0},
      },
      {
        'index': 1,
        'codec_name': 'aac',
        'codec_type': 'audio',
        'sample_rate': '48000',
        'channels': 2,
        'duration': '4.000000',
        'disposition': {'attached_pic': 0},
      },
    ],
    'format': {'format_name': 'mov,mp4', 'duration': '4.000000'},
  });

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
            'duration': '4.000000',
            'disposition': {'attached_pic': 0},
          },
          {
            'index': 1,
            'codec_name': 'aac',
            'codec_type': 'audio',
            'sample_rate': '48000',
            'channels': 2,
            'duration': '4.000000',
            'disposition': {'attached_pic': 0},
          },
        ],
        'format': {'format_name': 'mov,mp4', 'duration': '4.000000'},
      }),
      id: id,
      uri: uri,
      importedAt: DateTime.utc(2026),
    );

core.Project _project() {
  final now = DateTime.utc(2026);
  return core.Project(
    id: 'n4b',
    name: 'N4b motion',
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
              id: 'clip1',
              start: Duration.zero,
              duration: const Duration(seconds: 4),
              mediaId: 'm1',
              label: 'First',
            ),
            core.Clip(
              id: 'clip2',
              start: const Duration(seconds: 4),
              duration: const Duration(seconds: 4),
              mediaId: 'm2',
              label: 'Second',
            ),
          ],
        ),
        core.Track(id: 't', type: core.TrackType.text, name: 'Text'),
        core.Track(id: 'a', type: core.TrackType.audio, name: 'Audio'),
      ],
    ),
    createdAt: now,
    modifiedAt: now,
  );
}

ExportPreset _preset() => ExportPreset(
  id: 'n4b-test',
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

  group('keyframes + speed + transition storage', () {
    late EditorController controller;
    setUp(() {
      controller = EditorController(
        gateway: _FakeGateway(),
        project: _project(),
      );
      controller.selectClip('clip1');
    });
    tearDown(() => controller.dispose());

    test('keyframes undoable and round-trip .tongcut', () {
      controller.setPlayhead(Duration.zero);
      controller.upsertSelectedKeyframe(core.KeyframeProperty.scale, 0.5);
      controller.upsertSelectedKeyframe(core.KeyframeProperty.opacity, 0.2);
      controller.setPlayhead(const Duration(seconds: 4));
      controller.upsertSelectedKeyframe(core.KeyframeProperty.scale, 1.5);
      controller.upsertSelectedKeyframe(core.KeyframeProperty.positionX, 0.25);
      controller.upsertSelectedKeyframe(core.KeyframeProperty.rotation, 45);

      final clip = controller.timeline.clipById('clip1')!;
      expect(clip.keyframeTracks.length, 4);
      final state = motionStateAt(clip, const Duration(seconds: 2));
      expect(state.scale, closeTo(1, 0.01));
      expect(state.opacity, closeTo(0.2, 0.001));

      final format = core.TongcutFormat();
      final restored = format.decodeString(
        format.encodeToString(controller.project),
      );
      final restoredClip = restored.timeline.clipById('clip1')!;
      expect(restoredClip.keyframeTracks, clip.keyframeTracks);
      expect(motionNodeForClip(restoredClip), motionNodeForClip(clip));

      controller.undo();
      expect(
        controller.timeline
            .clipById('clip1')!
            .keyframeTracks
            .containsKey(core.KeyframeProperty.rotation),
        isFalse,
      );
      controller.redo();
      expect(
        controller.timeline
            .clipById('clip1')!
            .keyframeTracks
            .containsKey(core.KeyframeProperty.rotation),
        isTrue,
      );
      controller.clearSelectedKeyframes();
      expect(controller.timeline.clipById('clip1')!.keyframeTracks, isEmpty);
    });

    test('speed curve retimes, ripples next clip, undoable', () {
      final preset = motion.speedCurvePresetById('hero-middle');
      controller.setSelectedSpeedCurve(preset.curve, presetId: preset.id);
      final clip = controller.timeline.clipById('clip1')!;
      final next = controller.timeline.clipById('clip2')!;
      final expected = preset.curve.timelineDuration(4);
      expect(clip.duration.inMicroseconds / 1e6, closeTo(expected, 0.001));
      expect(next.start, clip.end, reason: 'ripple keeps adjacency');
      expect(controller.selectedSpeedCurve?.presetId, 'hero-middle');
      expect(clip.speed, closeTo(preset.curve.averageSpeed(4), 0.001));

      final format = core.TongcutFormat();
      final restored = format.decodeString(
        format.encodeToString(controller.project),
      );
      expect(
        speedCurveForClip(restored.timeline.clipById('clip1')!)?.presetId,
        'hero-middle',
      );

      controller.undo();
      expect(
        controller.timeline.clipById('clip1')!.duration,
        const Duration(seconds: 4),
      );
      expect(
        controller.timeline.clipById('clip2')!.start,
        const Duration(seconds: 4),
      );

      // Constant 1x clears the stored curve.
      controller.setSelectedSpeedCurve(motion.SpeedCurve.constant(2));
      expect(controller.timeline.clipById('clip1')!.duration.inSeconds, 2);
      controller.setSelectedSpeedCurve(motion.SpeedCurve.constant(1));
      expect(controller.selectedSpeedCurve, isNull);
      expect(
        controller.timeline.clipById('clip1')!.duration,
        const Duration(seconds: 4),
      );
    });

    test('transition stored, round-trips, refuses too-long', () {
      final preset = motion.transitionPresetById('tong-fade');
      controller.setSelectedTransition(preset.instantiate());
      expect(controller.selectedTransition?.presetId, 'tong-fade');
      expect(
        controller.timeline.transitions.single.duration.inMilliseconds,
        500,
      );

      final format = core.TongcutFormat();
      final restored = format.decodeString(
        format.encodeToString(controller.project),
      );
      expect(
        transitionInstanceFor(restored.timeline.transitions.single)?.presetId,
        'tong-fade',
      );

      controller.setSelectedTransition(preset.instantiate(durationSeconds: 9));
      expect(controller.status, contains('longer than the shorter clip'));
      expect(controller.selectedTransition?.durationSeconds, 0.5);

      controller.undo();
      expect(controller.selectedTransition, isNull);
      controller.redo();
      controller.setSelectedTransition(null);
      expect(controller.timeline.transitions, isEmpty);
    });

    test('transition preview window matches xfade offset', () {
      controller.setSelectedTransition(
        motion.transitionPresetById('tong-fade').instantiate(),
      );
      controller.setPlayhead(const Duration(milliseconds: 3750));
      final active = controller.transitionAtPlayhead;
      expect(active, isNotNull);
      expect(active!.progress, closeTo(0.5, 0.01));
      expect(active.from.id, 'clip1');
      expect(active.to.id, 'clip2');
      controller.setPlayhead(const Duration(seconds: 2));
      expect(controller.transitionAtPlayhead, isNull);
    });
  });

  group('export planner motion', () {
    test('graph + filtergraph carry keyframes, curve, xfade', () {
      final controller = EditorController(
        gateway: _FakeGateway(),
        project: _project(),
      );
      addTearDown(controller.dispose);
      controller.selectClip('clip1');
      controller.setSelectedSpeedCurve(
        motion.speedCurvePresetById('ramp-up').curve,
        presetId: 'ramp-up',
      );
      final clip = controller.timeline.clipById('clip1')!;
      controller.setPlayhead(Duration.zero);
      controller.upsertSelectedKeyframe(core.KeyframeProperty.scale, 0.5);
      controller.upsertSelectedKeyframe(core.KeyframeProperty.opacity, 0.2);
      controller.setPlayhead(clip.end);
      controller.upsertSelectedKeyframe(core.KeyframeProperty.scale, 1.2);
      controller.upsertSelectedKeyframe(core.KeyframeProperty.opacity, 1);
      controller.upsertSelectedKeyframe(core.KeyframeProperty.rotation, 30);
      controller.setSelectedTransition(
        motion.transitionPresetById('slide-left').instantiate(),
      );

      final project = controller.project;
      final updatedClip = project.timeline.clipById('clip1')!;
      final graph = graphForClip(
        project: project,
        clip: updatedClip,
        asset: _asset('m1', '/media/one.mp4'),
        canvasWidth: 320,
        canvasHeight: 240,
      );
      expect(graph.nodes.whereType<MotionTransformNode>(), hasLength(1));
      final preview = buildPreviewDescriptor(graph, proxyScale: 0.5);

      final plan = planExport(
        project: project,
        bin: {
          'm1': _asset('m1', '/media/one.mp4'),
          'm2': _asset('m2', '/media/two.mp4'),
        },
        preset: _preset(),
        tempOutputPath: '/tmp/n4b.mp4.part',
        videoEncoder: 'libopenh264',
      );
      final filter = plan.args[plan.args.indexOf('-filter_complex') + 1];
      expect(filter, contains('xfade=transition=slideleft'));
      expect(filter, contains('acrossfade=d=0.5'));
      expect(filter, contains('eval=frame'));
      expect(filter, contains('geq='));
      expect(filter, contains("setpts='("), reason: 'speed curve retime');
      expect(plan.graphHashes.first, preview.graphHash);
      expect(
        plan.duration,
        project.timeline.duration - const Duration(milliseconds: 500),
      );
      // Variable-speed audio is segmented atempo now, not an
      // average-speed warning.
      expect(filter, contains('asplit='));
      expect(filter, contains('atempo='));
      expect(plan.warnings.join(' '), isNot(contains('average speed')));
    });

    test('unreadable speed curve refuses export; legacy transition warns', () {
      final base = _project();
      final badClip = base.timeline
          .clipById('clip1')!
          .copyWith(properties: {speedCurveProperty: 'nope'});
      final badProject = base.copyWith(
        timeline: core.Timeline(
          tracks: [
            base.timeline.tracks.first.copyWith(
              clips: [badClip, base.timeline.clipById('clip2')!],
            ),
          ],
        ),
      );
      expect(
        () => planExport(
          project: badProject,
          bin: {
            'm1': _asset('m1', '/media/one.mp4'),
            'm2': _asset('m2', '/media/two.mp4'),
          },
          preset: _preset(),
          tempOutputPath: '/tmp/n4b.mp4.part',
        ),
        throwsStateError,
      );

      final legacy = base.copyWith(
        timeline: base.timeline.addTransition(
          core.Transition(id: 'legacy', fromClipId: 'clip1', toClipId: 'clip2'),
        ),
      );
      final plan = planExport(
        project: legacy,
        bin: {
          'm1': _asset('m1', '/media/one.mp4'),
          'm2': _asset('m2', '/media/two.mp4'),
        },
        preset: _preset(),
        tempOutputPath: '/tmp/n4b.mp4.part',
      );
      expect(plan.warnings.join(' '), contains('hard cut'));
      expect(plan.duration, const Duration(seconds: 8));
    });

    test('offered transitions all have direct xfade', () {
      expect(offeredTransitionPresets.length, greaterThan(10));
      for (final preset in offeredTransitionPresets) {
        expect(preset.instantiate().hasDirectXfade, isTrue, reason: preset.id);
      }
      expect(
        offeredTransitionPresets.map((p) => p.id),
        isNot(contains('spin-clockwise')),
      );
    });
  });

  testWidgets('Edit sheet: keyframes, speed, transitions tabs', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final controller = EditorController(
      gateway: _FakeGateway(),
      project: _project(),
    );
    addTearDown(controller.dispose);
    controller.selectClip('clip1');
    await tester.pumpWidget(
      MaterialApp(
        theme: tongCutTheme(),
        home: EditorScreen(controller: controller),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Edit').first);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('motion-sheet')), findsOneWidget);
    expect(find.byKey(const Key('motion-keyframe-graph')), findsOneWidget);

    await tester.ensureVisible(find.byKey(const Key('motion-add-keyframe')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('motion-add-keyframe')));
    await tester.pumpAndSettle();
    expect(controller.timeline.clipById('clip1')!.keyframeTracks, isNotEmpty);

    await tester.ensureVisible(find.byKey(const Key('motion-tab-speed')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('motion-tab-speed')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const Key('motion-speed-preset-ramp-up')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('motion-speed-preset-ramp-up')));
    await tester.pumpAndSettle();
    expect(controller.selectedSpeedCurve?.presetId, 'ramp-up');

    await tester.ensureVisible(find.byKey(const Key('motion-tab-transitions')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('motion-tab-transitions')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const Key('motion-transition-tong-fade')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('motion-transition-tong-fade')));
    await tester.pumpAndSettle();
    expect(controller.selectedTransition?.presetId, 'tong-fade');
  });

  test(
    'synthetic motion export (real FFmpeg, ffprobe + pixels)',
    () async {
      final dir = Directory.systemTemp.createTempSync('n4b-export');
      addTearDown(() => dir.deleteSync(recursive: true));
      Future<String> makeClip(String name, String color, int freq) async {
        final path = '${dir.path}/$name.mp4';
        final r = await Process.run('ffmpeg', [
          '-y',
          '-v',
          'error',
          '-f',
          'lavfi',
          '-i',
          'color=c=$color:s=320x240:r=30:d=2',
          '-f',
          'lavfi',
          '-i',
          'sine=frequency=$freq:d=2',
          '-shortest',
          '-c:v',
          _h264Encoder()!,
          '-pix_fmt',
          'yuv420p',
          '-c:a',
          'aac',
          path,
        ]);
        expect(r.exitCode, 0, reason: '${r.stderr}');
        return path;
      }

      final red = await makeClip('red', '0xFF0000', 440);
      final blue = await makeClip('blue', '0x0000FF', 880);

      final now = DateTime.utc(2026);
      final project = core.Project(
        id: 'n4b-ffmpeg',
        name: 'N4b synthetic',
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
                  id: 'clip1',
                  start: Duration.zero,
                  duration: const Duration(seconds: 2),
                  mediaId: 'm1',
                  label: 'Red',
                ),
                core.Clip(
                  id: 'clip2',
                  start: const Duration(seconds: 2),
                  duration: const Duration(seconds: 2),
                  mediaId: 'm2',
                  label: 'Blue',
                ),
              ],
            ),
          ],
        ),
        createdAt: now,
        modifiedAt: now,
      );
      final controller = EditorController(
        gateway: _FakeGateway(),
        project: project,
      );
      addTearDown(controller.dispose);
      controller.selectClip('clip1');
      // Variable speed: fast in, slow out (source span stays 2s).
      controller.setSelectedSpeedCurve(
        motion.SpeedCurve(const [
          motion.SpeedPoint(0, 2),
          motion.SpeedPoint(1, 0.5),
        ]),
      );
      final clip1 = controller.timeline.clipById('clip1')!;
      controller.setPlayhead(Duration.zero);
      controller.upsertSelectedKeyframe(core.KeyframeProperty.scale, 0.5);
      controller.upsertSelectedKeyframe(core.KeyframeProperty.opacity, 0.3);
      controller.upsertSelectedKeyframe(core.KeyframeProperty.positionX, -0.2);
      controller.setPlayhead(clip1.end);
      controller.upsertSelectedKeyframe(core.KeyframeProperty.scale, 1);
      controller.upsertSelectedKeyframe(core.KeyframeProperty.opacity, 1);
      controller.upsertSelectedKeyframe(core.KeyframeProperty.positionX, 0);
      controller.upsertSelectedKeyframe(core.KeyframeProperty.rotation, 20);
      controller.setSelectedTransition(
        motion.transitionPresetById('tong-fade').instantiate(),
      );

      final out = '${dir.path}/out.mp4';
      final plan = planExport(
        project: controller.project,
        bin: {'m1': _asset('m1', red), 'm2': _asset('m2', blue)},
        preset: _preset(),
        tempOutputPath: out,
        videoEncoder: _h264Encoder(),
      );
      final r = await Process.run('ffmpeg', plan.args);
      expect(r.exitCode, 0, reason: '${r.stderr}');

      final probe = await Process.run('ffprobe', [
        '-v',
        'error',
        '-select_streams',
        'v:0',
        '-show_entries',
        'stream=width,height,duration',
        '-of',
        'csv=p=0',
        out,
      ]);
      final parts = probe.stdout.toString().trim().split(',');
      expect(parts[0], '320');
      expect(parts[1], '240');
      expect(
        double.parse(parts[2]),
        closeTo(plan.duration.inMicroseconds / 1e6, 0.15),
      );

      Future<List<int>> centrePixel(double atSeconds) async {
        final frame = await Process.run('ffmpeg', [
          '-v',
          'error',
          '-ss',
          '$atSeconds',
          '-i',
          out,
          '-frames:v',
          '1',
          '-f',
          'rawvideo',
          '-pix_fmt',
          'rgb24',
          '-',
        ], stdoutEncoding: null);
        final bytes = frame.stdout as List<int>;
        expect(bytes.length, greaterThanOrEqualTo(320 * 240 * 3));
        final centre = (120 * 320 + 160) * 3;
        return bytes.sublist(centre, centre + 3);
      }

      // Late in clip1 (before the fade): mostly red, little blue.
      final clip1Seconds = clip1.duration.inMicroseconds / 1e6;
      final redPixel = await centrePixel(clip1Seconds - 0.75);
      expect(redPixel[0], greaterThan(120), reason: 'red $redPixel');
      expect(redPixel[2], lessThan(80), reason: 'red $redPixel');
      // Mid-transition: red and blue both present (xfade blend).
      final blend = await centrePixel(clip1Seconds - 0.25);
      expect(blend[0], greaterThan(50), reason: 'blend $blend');
      expect(blend[2], greaterThan(50), reason: 'blend $blend');
      // After the transition: blue.
      final bluePixel = await centrePixel(clip1Seconds + 0.5);
      expect(bluePixel[2], greaterThan(120), reason: 'blue $bluePixel');
      expect(bluePixel[0], lessThan(80), reason: 'blue $bluePixel');
    },
    skip: _h264Encoder() != null ? false : 'no H.264 encoder / ffprobe on PATH',
  );
}
