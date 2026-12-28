import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tongcut/editor/editor_controller.dart';
import 'package:tongcut/editor/export_planner.dart';
import 'package:tongcut/editor/media_gateway.dart';
import 'package:tongcut/editor/motion_tracking.dart';
import 'package:tongcut/editor/track_effects.dart';
import 'package:tongcut_colour/tongcut_colour.dart' as colour;
import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_export/tongcut_export.dart';
import 'package:tongcut_media/tongcut_media.dart' as media;
import 'package:tongcut_track/tongcut_track.dart' as track;

/// Slice 4: point/object motion tracking + layer attach (classic
/// CV NCC, no AI), custom-shape (polygon) mask, brush cutout —
/// stored undoably, preview = export, real-FFmpeg proof on a
/// synthetic moving target. Device NOT RUN.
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

MotionAttach _attach({bool followScale = true}) => MotionAttach(
  mode: MotionTrackMode.object,
  sourceClipId: 'base1',
  followScale: followScale,
  track: track.MotionTrack(
    samples: const [
      track.TrackSample(
        time: Duration(seconds: 1),
        position: track.Vec2(0.25, 0.5),
        confidence: 0.95,
      ),
      track.TrackSample(
        time: Duration(seconds: 2),
        position: track.Vec2(0.5, 0.5),
        scale: 1.2,
        confidence: 0.93,
      ),
      track.TrackSample(
        time: Duration(seconds: 3),
        position: track.Vec2(0.75, 0.5),
        scale: 1.4,
        confidence: 0.9,
      ),
    ],
  ),
);

core.Project _project({
  Map<String, Object?> baseProps = const {},
  Map<String, Object?> overlayProps = const {},
  Map<String, Object?> textProps = const {},
  bool withText = false,
}) {
  final now = DateTime.utc(2026);
  return core.Project(
    id: 'track1',
    name: 'Tracking slice',
    canvas: core.CanvasSettings(
      width: 320,
      height: 240,
      backgroundColorArgb: 0xFF000000,
    ),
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
              duration: const Duration(seconds: 4),
              mediaId: 'base',
              label: 'Base',
              properties: baseProps,
            ),
          ],
        ),
        core.Track(
          id: 'o',
          type: core.TrackType.overlay,
          name: 'Overlay',
          clips: [
            core.Clip(
              id: 'ov1',
              start: const Duration(seconds: 1),
              duration: const Duration(seconds: 2),
              mediaId: 'ov',
              label: 'Overlay',
              properties: overlayProps,
            ),
          ],
        ),
        if (withText)
          core.Track(
            id: 't',
            type: core.TrackType.text,
            name: 'Text',
            clips: [
              core.Clip(
                id: 'tx1',
                start: const Duration(seconds: 1),
                duration: const Duration(seconds: 2),
                label: 'Tracked',
                text: 'Tracked',
                properties: textProps,
              ),
            ],
          ),
      ],
    ),
    createdAt: now,
    modifiedAt: now,
  );
}

ExportPreset _preset() => ExportPreset(
  id: 'track-test',
  label: '320x240',
  size: PlatformSize.landscape169,
  fps: 30,
  widthOverride: 320,
  heightOverride: 240,
);

String _graph(ExportPlan plan) =>
    plan.args[plan.args.indexOf('-filter_complex') + 1];

ExportPlan _plan(
  core.Project project, {
  Map<String, media.ProbedMediaAsset>? bin,
  String? out,
  String? encoder,
}) => planExport(
  project: project,
  bin:
      bin ??
      {
        'base': _asset('base', '/media/base.mp4'),
        'ov': _asset('ov', '/media/ov.mp4'),
      },
  preset: _preset(),
  tempOutputPath: out ?? '/tmp/track1.mp4.part',
  videoEncoder: encoder,
);

String? _h264Encoder() {
  try {
    final enc = Process.runSync('ffmpeg', ['-hide_banner', '-encoders']);
    if (enc.exitCode != 0) return null;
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

  group('attach model + expressions', () {
    test('json round-trip, evaluate, correction survives', () {
      final attach = _attach();
      final clip = core.Clip(
        id: 'x',
        start: Duration.zero,
        duration: const Duration(seconds: 3),
        label: 'X',
        properties: {motionAttachProperty: attach.toJson()},
      );
      final back = motionAttachForClip(clip)!;
      expect(back.mode, MotionTrackMode.object);
      expect(back.track.samples.length, 3);
      final mid = back.evaluateAt(const Duration(seconds: 2));
      expect(mid.centreX, closeTo(0.5, 1e-9));
      expect(mid.scale, closeTo(1.2, 1e-9));
      final corrected = back.copyWith(
        track: back.track.withManualPosition(
          const Duration(seconds: 2),
          const track.Vec2(0.55, 0.45),
        ),
      );
      expect(
        corrected.evaluateAt(const Duration(seconds: 2)).centreX,
        closeTo(0.55, 1e-9),
      );
      expect(
        () => motionAttachForClip(
          core.Clip(
            id: 'y',
            start: Duration.zero,
            duration: const Duration(seconds: 1),
            label: 'Y',
            properties: const {
              motionAttachProperty: {'mode': 'sparkle'},
            },
          ),
        ),
        throwsFormatException,
      );
    });

    test('expressions encode the same knots preview evaluates', () {
      final expr = motionAttachExpressions(_attach(), exportTimeOf: (t) => t);
      expect(expr.centreX, contains('if(lt(t,2)'));
      expect(expr.centreX, contains('0.25'));
      expect(expr.scale, contains('1.4'));
    });

    test('sample plan maps layer range to source times, capped', () {
      final layer = core.Clip(
        id: 'l',
        start: const Duration(seconds: 1),
        duration: const Duration(seconds: 2),
        label: 'L',
      );
      final source = core.Clip(
        id: 's',
        start: Duration.zero,
        duration: const Duration(seconds: 4),
        label: 'S',
        sourceIn: const Duration(milliseconds: 500),
      );
      final plan = trackingSamplePlan(
        layer: layer,
        source: source,
        projectFps: 30,
      );
      expect(plan.timelineTimes.first, const Duration(seconds: 1));
      expect(plan.timelineTimes.last, lessThan(const Duration(seconds: 3)));
      expect(plan.sourceTimes.first, const Duration(milliseconds: 1500));
      expect(plan.samplesPerSecond, 15);
    });
  });

  group('export planner', () {
    test('overlay attach compiles centre + follow-scale expressions', () {
      final plan = _plan(
        _project(overlayProps: {motionAttachProperty: _attach().toJson()}),
      );
      final graph = _graph(plan);
      expect(graph, contains('overlay_w/2'));
      expect(graph, contains('if(lt(t,2)'));
      expect(graph, contains('eval=frame'));
      final layers = previewLayersAt(
        _project(overlayProps: {motionAttachProperty: _attach().toJson()}),
        const Duration(seconds: 2),
      );
      expect(layers.last.detail, contains('track-object'));
    });

    test('text attach compiles drawtext centre + fontsize scale', () {
      final plan = _plan(
        _project(
          withText: true,
          textProps: {motionAttachProperty: _attach().toJson()},
        ),
      );
      final graph = _graph(plan);
      expect(graph, contains('drawtext='));
      expect(graph, contains('text_w/2'));
      expect(graph, contains('fontsize='));
    });

    test('polygon + brush masks compile geq on base and overlay', () {
      final polygon = colour.PolygonMask(
        points: const [(x: 0.2, y: 0.2), (x: 0.8, y: 0.2), (x: 0.5, y: 0.8)],
        feather: 0.02,
      );
      final brush = colour.BrushMask(
        strokes: [
          colour.BrushStroke(
            points: const [(x: 0.3, y: 0.5), (x: 0.7, y: 0.5)],
            radius: 0.12,
          ),
        ],
        feather: 0.02,
      );
      for (final mask in [polygon, brush]) {
        final graph = _graph(
          _plan(
            _project(overlayProps: ClipTrackEffects(mask: mask).toProperties()),
          ),
        );
        expect(graph, contains("geq=r='r(X,Y)'"), reason: '$mask');
      }
      final layers = previewLayersAt(
        _project(overlayProps: ClipTrackEffects(mask: polygon).toProperties()),
        const Duration(seconds: 2),
      );
      expect(layers.last.detail, contains('mask-polygon'));
    });

    test('honest refusals: unreadable attach, pip+attach, text rotation', () {
      expect(
        () => _plan(
          _project(
            overlayProps: const {
              motionAttachProperty: {'mode': 'sparkle'},
            },
          ),
        ),
        throwsStateError,
      );
      expect(
        () => _plan(
          _project(
            overlayProps: {
              motionAttachProperty: _attach().toJson(),
              ...ClipTrackEffects(
                pip: colour.PipTransform.inCorner(colour.PipCorner.topLeft),
              ).toProperties(),
            },
          ),
        ),
        throwsStateError,
      );
      final rotating = MotionAttach(
        mode: MotionTrackMode.point,
        followRotation: true,
        track: track.MotionTrack(
          samples: const [
            track.TrackSample(
              time: Duration(seconds: 1),
              position: track.Vec2(0.5, 0.5),
            ),
            track.TrackSample(
              time: Duration(seconds: 3),
              position: track.Vec2(0.6, 0.5),
              rotationRad: 0.4,
            ),
          ],
        ),
      );
      expect(
        () => _plan(
          _project(
            withText: true,
            textProps: {motionAttachProperty: rotating.toJson()},
          ),
        ),
        throwsStateError,
      );
    });
  });

  group('real FFmpeg synthetic moving target', () {
    Future<Directory> genMovingTarget() async {
      final dir = await Directory.systemTemp.createTemp('tongcut-track1');
      addTearDown(() => dir.delete(recursive: true));
      // Dark background; textured box (white + inner pattern boxes)
      // overlaid moving right 40px/s, down 15px/s from (50,60).
      final r = await Process.run('ffmpeg', [
        '-y',
        '-v',
        'error',
        '-f',
        'lavfi',
        '-i',
        'color=c=0x202020:s=320x240:r=30:d=4',
        '-f',
        'lavfi',
        '-i',
        'color=c=white:s=44x36:r=30:d=4,'
            'drawbox=x=6:y=5:w=12:h=10:color=black:t=fill,'
            'drawbox=x=26:y=18:w=12:h=10:color=red:t=fill,'
            'drawbox=x=8:y=22:w=10:h=8:color=blue:t=fill',
        '-f',
        'lavfi',
        '-i',
        'sine=frequency=440:sample_rate=48000:d=4',
        '-filter_complex',
        "[0][1]overlay=x='50+40*t':y='60+15*t'[v]",
        '-map',
        '[v]',
        '-map',
        '2:a',
        '-c:v',
        _h264Encoder()!,
        '-pix_fmt',
        'yuv420p',
        '-c:a',
        'aac',
        '-shortest',
        '${dir.path}/base.mp4',
      ]);
      expect(r.exitCode, 0, reason: '${r.stderr}');
      // Solid blue overlay clip.
      final r2 = await Process.run('ffmpeg', [
        '-y',
        '-v',
        'error',
        '-f',
        'lavfi',
        '-i',
        'color=c=blue:s=320x240:r=30:d=4',
        '-f',
        'lavfi',
        '-i',
        'sine=frequency=880:sample_rate=48000:d=4',
        '-c:v',
        _h264Encoder()!,
        '-pix_fmt',
        'yuv420p',
        '-c:a',
        'aac',
        '-shortest',
        '${dir.path}/ov.mp4',
      ]);
      expect(r2.exitCode, 0, reason: '${r2.stderr}');
      return dir;
    }

    Future<List<int>> pixelAt(String path, String ss, int x, int y) async {
      final r = await Process.run('ffmpeg', [
        '-v',
        'error',
        '-ss',
        ss,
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
      final bytes = r.stdout as List<int>;
      final i = (y * 320 + x) * 3;
      return [bytes[i], bytes[i + 1], bytes[i + 2]];
    }

    test(
      'controller tracks moving target, attach exports following it',
      () async {
        final dir = await genMovingTarget();
        final controller = EditorController(gateway: ProcessMediaGateway());
        addTearDown(controller.dispose);
        expect(
          await controller.importFile('${dir.path}/base.mp4'),
          isTrue,
          reason: controller.status,
        );
        expect(
          await controller.importFile('${dir.path}/ov.mp4'),
          isTrue,
          reason: controller.status,
        );
        final blueId = controller.mediaBin
            .firstWhere((a) => a.uri.endsWith('ov.mp4'))
            .id;
        final overlay = controller.addOverlayClipFromBin(blueId);
        expect(overlay, isNotNull);
        // Seed at the box centre at layer start (t=0): (72,78)/320x240.
        final ok = await controller.trackSelectedLayer(
          mode: MotionTrackMode.object,
          seedX: 72 / 320,
          seedY: 78 / 240,
          objectWidthFraction: 44 / 320,
          objectHeightFraction: 36 / 240,
        );
        expect(ok, isTrue, reason: controller.status);
        final attach = controller.selectedMotionAttach;
        expect(attach, isNotNull);
        expect(attach!.track.samples.length, greaterThan(20));
        expect(
          attach.track.meanConfidence,
          greaterThan(0.6),
          reason: controller.status,
        );
        // Track follows the known motion: centre x grows ~40px/s.
        final first = attach.track.samples.first.position;
        final last = attach.track.samples.last.position;
        expect(
          last.x - first.x,
          greaterThan(0.25),
          reason: 'first $first last $last',
        );
        // Undoable.
        controller.undo();
        expect(controller.selectedMotionAttach, isNull);
        controller.redo();
        expect(controller.selectedMotionAttach, isNotNull);

        // Export the attached project: the blue overlay layer centre
        // must sit on the tracked box late in the clip.
        final bin = <String, media.ProbedMediaAsset>{
          for (final asset in controller.mediaBin) asset.id: asset,
        };
        expect(bin, isNotEmpty);
        final out = '${dir.path}/out.mp4';
        final plan = planExport(
          project: controller.project,
          bin: bin,
          preset: _preset(),
          tempOutputPath: out,
          videoEncoder: _h264Encoder(),
        );
        final run = await Process.run('ffmpeg', plan.args);
        expect(run.exitCode, 0, reason: '${run.stderr}');
        // At t=3s tracked centre ~ ((72+120)/320, (78+45)/240).
        final pose = attach.evaluateAt(const Duration(seconds: 3));
        final px = (pose.centreX * 320).round();
        final py = (pose.centreY * 240).round();
        final centre = await pixelAt(out, '3', px, py);
        expect(
          centre[2],
          greaterThan(150),
          reason: 'blue overlay at tracked centre $centre at $px,$py',
        );
        expect(centre[0], lessThan(90), reason: 'centre $centre');
        // Far corner stays the dark base background.
        final corner = await pixelAt(out, '3', 8, 8);
        expect(corner[2], lessThan(90), reason: 'corner $corner');
      },
      skip: _h264Encoder() == null ? 'no H.264 encoder on this host' : false,
      timeout: const Timeout(Duration(minutes: 3)),
    );

    test(
      'polygon + brush mask export pixels (base reveals background)',
      () async {
        final dir = await genMovingTarget();
        final gateway = ProcessMediaGateway();
        final bin = {
          'base': media.FfprobeParser.parseAsset(
            await gateway.probeJson('${dir.path}/ov.mp4'),
            id: 'base',
            uri: '${dir.path}/ov.mp4',
            importedAt: DateTime.utc(2026),
          ),
          'ov': media.FfprobeParser.parseAsset(
            await gateway.probeJson('${dir.path}/ov.mp4'),
            id: 'ov',
            uri: '${dir.path}/ov.mp4',
            importedAt: DateTime.utc(2026),
          ),
        };
        // Blue base, black canvas background.
        final polygon = colour.PolygonMask(
          points: const [(x: 0.3, y: 0.3), (x: 0.7, y: 0.3), (x: 0.5, y: 0.75)],
          feather: 0.01,
        );
        final out = '${dir.path}/poly.mp4';
        final plan = _plan(
          _project(baseProps: ClipTrackEffects(mask: polygon).toProperties()),
          bin: bin,
          out: out,
          encoder: _h264Encoder(),
        );
        var run = await Process.run('ffmpeg', plan.args);
        expect(run.exitCode, 0, reason: '${run.stderr}');
        final inside = await pixelAt(out, '0.5', 160, 100);
        expect(inside[2], greaterThan(150), reason: 'inside $inside');
        final outside = await pixelAt(out, '0.5', 20, 20);
        expect(outside[2], lessThan(60), reason: 'outside $outside');

        final brush = colour.BrushMask(
          strokes: [
            colour.BrushStroke(
              points: const [(x: 0.3, y: 0.5), (x: 0.7, y: 0.5)],
              radius: 0.1,
            ),
            colour.BrushStroke(
              points: const [(x: 0.5, y: 0.5)],
              radius: 0.04,
              erase: true,
            ),
          ],
          feather: 0.01,
        );
        final out2 = '${dir.path}/brush.mp4';
        final plan2 = _plan(
          _project(baseProps: ClipTrackEffects(mask: brush).toProperties()),
          bin: bin,
          out: out2,
          encoder: _h264Encoder(),
        );
        run = await Process.run('ffmpeg', plan2.args);
        expect(run.exitCode, 0, reason: '${run.stderr}');
        final painted = await pixelAt(out2, '0.5', 110, 120);
        expect(painted[2], greaterThan(150), reason: 'painted $painted');
        final erased = await pixelAt(out2, '0.5', 160, 120);
        expect(erased[2], lessThan(60), reason: 'erased $erased');
        final unpainted = await pixelAt(out2, '0.5', 160, 30);
        expect(unpainted[2], lessThan(60), reason: 'unpainted $unpainted');
      },
      skip: _h264Encoder() == null ? 'no H.264 encoder on this host' : false,
      timeout: const Timeout(Duration(minutes: 3)),
    );
  });
}
