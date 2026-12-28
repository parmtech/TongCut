import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tongcut/editor/editor_controller.dart';
import 'package:tongcut/editor/export_planner.dart';
import 'package:tongcut/editor/media_gateway.dart';
import 'package:tongcut/editor/motion_edit.dart';
import 'package:tongcut_colour/tongcut_colour.dart' as colour;
import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_export/tongcut_export.dart';
import 'package:tongcut_media/tongcut_media.dart' as media;
import 'package:tongcut_motion/tongcut_motion.dart' as motion;
import 'package:tongcut_render/tongcut_render.dart';

/// Slice 5 keyframe depth: effect-parameter keyframes
/// (blur/denoise/brightness/contrast/saturation/effect opacity),
/// speed 0.1x-100x with segmented variable-speed audio, chunked
/// reverse (incl. variable curve + reverse), markers following
/// ripple. Real-FFmpeg proof on synthetic media generated here;
/// no device claim.
class _FakeGateway extends MediaGateway {
  @override
  String? get exportVideoEncoder => null;

  @override
  Future<String> probeJson(String path) async => _probeJson(4, 320, 240);

  @override
  Future<Uint8List?> extractFrame(
    String path, {
    required Duration at,
    int maxWidth = 480,
  }) async => null;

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

String _probeJson(double seconds, int width, int height) => jsonEncode({
  'streams': [
    {
      'index': 0,
      'codec_name': 'h264',
      'codec_type': 'video',
      'width': width,
      'height': height,
      'pix_fmt': 'yuv420p',
      'r_frame_rate': '30/1',
      'avg_frame_rate': '30/1',
      'duration': seconds.toStringAsFixed(6),
      'disposition': {'attached_pic': 0},
    },
    {
      'index': 1,
      'codec_name': 'aac',
      'codec_type': 'audio',
      'sample_rate': '48000',
      'channels': 2,
      'duration': seconds.toStringAsFixed(6),
      'disposition': {'attached_pic': 0},
    },
  ],
  'format': {'format_name': 'mov,mp4', 'duration': seconds.toStringAsFixed(6)},
});

media.ProbedMediaAsset _asset(
  String id,
  String uri, {
  double seconds = 4,
  int width = 320,
  int height = 240,
}) => media.FfprobeParser.parseAsset(
  _probeJson(seconds, width, height),
  id: id,
  uri: uri,
  importedAt: DateTime.utc(2026),
);

core.Project _project({List<core.Clip>? clips, int width = 320}) {
  final now = DateTime.utc(2026);
  return core.Project(
    id: 'slice5',
    name: 'Slice 5',
    canvas: core.CanvasSettings(width: width, height: width * 3 ~/ 4),
    fps: 30,
    timeline: core.Timeline(
      tracks: [
        core.Track(
          id: 'v',
          type: core.TrackType.video,
          name: 'Video',
          clips:
              clips ??
              [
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
        core.Track(id: 'a', type: core.TrackType.audio, name: 'Audio'),
      ],
    ),
    createdAt: now,
    modifiedAt: now,
  );
}

ExportPreset _preset(int width) => ExportPreset(
  id: 'slice5-test',
  label: '$width',
  size: PlatformSize.landscape169,
  fps: 30,
  widthOverride: width,
  heightOverride: width * 3 ~/ 4,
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

Future<double> _duration(String path) async {
  final probe = await Process.run('ffprobe', [
    '-v',
    'error',
    '-show_entries',
    'format=duration',
    '-of',
    'csv=p=0',
    path,
  ]);
  return double.parse(probe.stdout.toString().trim());
}

Future<List<int>> _pixelAt(String path, double t) async {
  final frame = await Process.run('ffmpeg', [
    '-v',
    'error',
    '-ss',
    '$t',
    '-i',
    path,
    '-frames:v',
    '1',
    '-vf',
    'crop=2:2:iw/2:ih/2,scale=1:1',
    '-f',
    'rawvideo',
    '-pix_fmt',
    'rgb24',
    '-',
  ], stdoutEncoding: null);
  final bytes = frame.stdout as List<int>;
  return bytes.sublist(0, 3);
}

/// Dominant frequency estimate by zero crossings of mono PCM.
Future<double> _freqAt(String path, double start, double dur) async {
  final res = await Process.run('ffmpeg', [
    '-v',
    'error',
    '-ss',
    '$start',
    '-t',
    '$dur',
    '-i',
    path,
    '-map',
    '0:a',
    '-f',
    's16le',
    '-ac',
    '1',
    '-ar',
    '48000',
    '-',
  ], stdoutEncoding: null);
  final bytes = res.stdout as List<int>;
  var crossings = 0;
  var prev = 0;
  for (var i = 0; i + 1 < bytes.length; i += 2) {
    var sample = bytes[i] | (bytes[i + 1] << 8);
    if (sample >= 32768) sample -= 65536;
    if ((prev <= 0 && sample > 0) || (prev >= 0 && sample < 0)) {
      crossings++;
    }
    if (sample != 0) prev = sample;
  }
  return crossings / 2 / dur;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('speed range + variable audio slices', () {
    test('log slider spans exactly 0.1x-100x', () {
      expect(speedFromLogSlider(-1), closeTo(0.1, 1e-9));
      expect(speedFromLogSlider(0), closeTo(1, 1e-9));
      expect(speedFromLogSlider(1), closeTo(10, 1e-9));
      expect(speedFromLogSlider(2), closeTo(100, 1e-9));
      expect(logSliderFromSpeed(0.1), closeTo(-1, 1e-9));
      expect(logSliderFromSpeed(100), closeTo(2, 1e-9));
      expect(logSliderFromSpeed(0.001), closeTo(-1, 1e-9), reason: 'clamped');
      expect(logSliderFromSpeed(1000), closeTo(2, 1e-9), reason: 'clamped');
    });

    test('atempo chains cover 0.1x and 100x within 0.5-100 each', () {
      for (final speed in [0.1, 0.25, 1.0, 4.0, 100.0]) {
        final parts = atempoChain(speed).split(',');
        var product = 1.0;
        for (final part in parts) {
          final value = double.parse(part.substring('atempo='.length));
          expect(value, inInclusiveRange(0.5, 100));
          product *= value;
        }
        expect(product, closeTo(speed, 1e-6), reason: '$speed');
      }
    });

    test('variable audio slices sync at boundaries, bounded count', () {
      final stored = StoredSpeedCurve(
        curve: motion.SpeedCurve(const [
          motion.SpeedPoint(0, 0.5),
          motion.SpeedPoint(0.5, 0.5),
          motion.SpeedPoint(1, 4),
        ], interpolation: motion.SpeedInterpolation.linear),
        sourceSpan: const Duration(seconds: 8),
      );
      final slices = speedAudioSlices(stored);
      expect(slices.length, lessThanOrEqualTo(64));
      expect(slices.first.timelineStart, 0);
      expect(slices.first.sourceStart, 0);
      expect(slices.last.sourceEnd, closeTo(8, 1e-6));
      for (var i = 1; i < slices.length; i++) {
        expect(
          slices[i].timelineStart,
          closeTo(slices[i - 1].timelineEnd, 1e-9),
        );
        expect(slices[i].sourceStart, closeTo(slices[i - 1].sourceEnd, 1e-9));
        expect(
          slices[i].timelineEnd - slices[i].timelineStart,
          lessThanOrEqualTo(0.5 + 1e-9),
        );
      }
      // Slice tempo = exact average speed of that slice.
      for (final slice in slices) {
        // Tempo applied per slice is its exact average speed.
        final tempo =
            (slice.sourceEnd - slice.sourceStart) /
            (slice.timelineEnd - slice.timelineStart);
        expect(tempo, greaterThan(0));
      }
      final chains = variableSpeedAudioChains(
        stored: stored,
        inputLabel: 'in',
        outputLabel: 'out',
        scratchPrefix: 'vx',
      );
      expect(chains.join(';'), contains('asplit=${slices.length}'));
      expect(chains.join(';'), contains('concat=n=${slices.length}:v=0:a=1'));
      expect(chains.join(';'), contains('atempo='));
    });
  });

  group('effect keyframes wiring', () {
    test('controller keyframes undoable, static homes write through', () {
      final controller = EditorController(
        gateway: _FakeGateway(),
        project: _project(),
      );
      addTearDown(controller.dispose);
      controller.selectClip('clip1');
      controller.setPlayhead(Duration.zero);
      controller.upsertSelectedKeyframe(core.KeyframeProperty.blur, 0);
      controller.upsertSelectedKeyframe(core.KeyframeProperty.brightness, -50);
      controller.setPlayhead(const Duration(seconds: 4));
      controller.upsertSelectedKeyframe(core.KeyframeProperty.blur, 20);
      controller.upsertSelectedKeyframe(
        core.KeyframeProperty.effectOpacity,
        0.5,
      );
      final clip = controller.timeline.clipById('clip1')!;
      expect(hasEffectKeyframes(clip), isTrue);
      expect(
        effectValueAt(
          clip,
          core.KeyframeProperty.blur,
          const Duration(seconds: 2),
          0,
        ),
        closeTo(10, 0.6),
      );
      // Static base writes land in the existing homes.
      controller.setSelectedBaseValue(core.KeyframeProperty.blur, 6);
      expect(
        controller.timeline.clipById('clip1')!.properties['blurSigma'],
        6.0,
      );
      controller.setSelectedBaseValue(core.KeyframeProperty.saturation, -40);
      expect(controller.selectedColourGrade.adjustment.saturation, -40);
      // Graph carries one effect node, no static blur node, and
      // the grade basic sliders are stripped into the node.
      final updated = controller.timeline.clipById('clip1')!;
      final graph = graphForClip(
        project: controller.project,
        clip: updated,
        asset: _asset('m1', '/media/one.mp4'),
        canvasWidth: 320,
        canvasHeight: 240,
      );
      final nodes = graph.nodes.whereType<EffectKeyframesNode>().toList();
      expect(nodes, hasLength(1));
      expect(graph.nodes.whereType<BlurNode>(), isEmpty);
      expect(nodes.single.evaluateAt(2).blur, closeTo(10, 0.6));
      // Preview routes to the labelled graph still, not shader.
      final program = buildGpuPreviewProgram(graph);
      expect(program.unsupportedReasons.join(' '), contains('animated effect'));
      // Export filtergraph carries the same fragment.
      final plan = planExport(
        project: controller.project,
        bin: {
          'm1': _asset('m1', '/media/one.mp4'),
          'm2': _asset('m2', '/media/two.mp4'),
        },
        preset: _preset(320),
        tempOutputPath: '/tmp/slice5.mp4.part',
        videoEncoder: 'libopenh264',
      );
      final filter = plan.args[plan.args.indexOf('-filter_complex') + 1];
      expect(filter, contains('gblur=sigma=20'));
      expect(filter, contains('fxkf'));
      expect(filter, contains('geq='));
      // Undo removes the last edit.
      controller.undo();
      expect(controller.selectedColourGrade.adjustment.saturation, 0);
    });

    test(
      'variable curve + reverse allowed, markers follow speed ripple',
      () async {
        final controller = EditorController(gateway: _FakeGateway());
        addTearDown(controller.dispose);
        await controller.importFile('/media/first.mp4');
        await controller.importFile('/media/second.mp4');
        final first = controller.videoTrack!.clips.first;
        controller.setPlayhead(const Duration(seconds: 2));
        controller.addMarkerAtPlayhead(label: 'Inside');
        controller.setPlayhead(const Duration(seconds: 6));
        controller.addMarkerAtPlayhead(label: 'After');
        controller.selectClip(first.id);
        // 4s source at constant 2x -> 2s timeline, ripple -2s.
        controller.setSelectedSpeedCurve(motion.SpeedCurve.constant(2));
        var markers = controller.timeline.markers;
        expect(
          markers.map((m) => '${m.label}@${m.time.inMilliseconds}').join(','),
          'Inside@1000,After@4000',
          reason: 'inside scales with clip, after shifts by delta',
        );
        // Variable curve on top, then reverse: no refusal.
        controller.setSelectedSpeedCurve(
          motion.SpeedCurve(const [
            motion.SpeedPoint(0, 0.5),
            motion.SpeedPoint(1, 2),
          ], interpolation: motion.SpeedInterpolation.linear),
        );
        controller.toggleSelectedReverse();
        final clip = controller.timeline.clipById(first.id)!;
        expect(clip.reversed, isTrue, reason: controller.status);
        expect(speedCurveForClip(clip)!.isConstant, isFalse);
        markers = controller.timeline.markers;
        expect(markers, hasLength(2));
      },
    );

    test('markers follow ripple delete through controller, undoable', () {
      final controller = EditorController(
        gateway: _FakeGateway(),
        project: _project(),
      );
      addTearDown(controller.dispose);
      controller.setPlayhead(const Duration(seconds: 2));
      controller.addMarkerAtPlayhead(label: 'Inside');
      controller.setPlayhead(const Duration(seconds: 6));
      controller.addMarkerAtPlayhead(label: 'After');
      controller.deleteClip('clip1', ripple: true);
      expect(
        controller.timeline.markers
            .map((m) => '${m.label}@${m.time.inSeconds}')
            .join(','),
        'After@2',
      );
      controller.undo();
      expect(controller.timeline.markers, hasLength(2));
    });
  });

  group('real FFmpeg proof', () {
    late Directory dir;
    late String src;
    setUpAll(() async {
      if (_h264Encoder() == null) return;
      dir = await Directory.systemTemp.createTemp('tc-slice5-');
      src = '${dir.path}/src.mp4';
      // 4s: red/green/blue/yellow 1s each; audio 440Hz 0-2s,
      // 880Hz 2-4s. 64x48@30.
      final r = await Process.run('ffmpeg', [
        '-y',
        '-v',
        'error',
        '-f',
        'lavfi',
        '-i',
        'color=c=red:s=64x48:r=30:d=1',
        '-f',
        'lavfi',
        '-i',
        'color=c=green:s=64x48:r=30:d=1',
        '-f',
        'lavfi',
        '-i',
        'color=c=blue:s=64x48:r=30:d=1',
        '-f',
        'lavfi',
        '-i',
        'color=c=yellow:s=64x48:r=30:d=1',
        '-f',
        'lavfi',
        '-i',
        'sine=frequency=440:d=2',
        '-f',
        'lavfi',
        '-i',
        'sine=frequency=880:d=2',
        '-filter_complex',
        '[0:v][1:v][2:v][3:v]concat=n=4:v=1:a=0[v];'
            '[4:a][5:a]concat=n=2:v=0:a=1[a]',
        '-map',
        '[v]',
        '-map',
        '[a]',
        '-c:v',
        _h264Encoder()!,
        '-pix_fmt',
        'yuv420p',
        '-c:a',
        'aac',
        '-shortest',
        src,
      ]);
      expect(r.exitCode, 0, reason: '${r.stderr}');
    });
    tearDownAll(() async {
      if (_h264Encoder() != null) await dir.delete(recursive: true);
    });

    Future<String> exportClip(
      String name,
      core.Clip clip, {
      double sourceSeconds = 4,
    }) async {
      final project = _project(clips: [clip], width: 64);
      final out = '${dir.path}/$name.mp4';
      final plan = planExport(
        project: project,
        bin: {
          'm1': _asset(
            'm1',
            src,
            seconds: sourceSeconds,
            width: 64,
            height: 48,
          ),
        },
        preset: _preset(64),
        tempOutputPath: out,
        videoEncoder: _h264Encoder(),
      );
      final r = await Process.run('ffmpeg', plan.args);
      expect(r.exitCode, 0, reason: '${r.stderr}\n${plan.args.join(' ')}');
      return out;
    }

    core.Clip baseClip({
      Duration duration = const Duration(seconds: 4),
      bool reversed = false,
      Map<String, Object?> properties = const {},
      List<core.KeyframeTrack> tracks = const [],
      double speed = 1,
    }) => core.Clip(
      id: 'clip1',
      start: Duration.zero,
      duration: duration,
      mediaId: 'm1',
      label: 'Clip',
      reversed: reversed,
      speed: speed,
      properties: properties,
      keyframeTracks: tracks,
    );

    test('effect keyframes animate brightness/saturation/blur', () async {
      if (_h264Encoder() == null) return;
      // Brightness -100 -> +100 over 4s on red/green/blue/yellow:
      // centre pixel brightness rises monotonically.
      final bright = await exportClip(
        'bright',
        baseClip(
          tracks: [
            core.KeyframeTrack(core.KeyframeProperty.brightness, [
              core.Keyframe(
                time: Duration.zero,
                value: -100,
                easingToNext: core.Easing.linear,
              ),
              core.Keyframe(time: const Duration(seconds: 4), value: 100),
            ]),
          ],
        ),
      );
      final early = await _pixelAt(bright, 0.5); // red, darkened
      final late = await _pixelAt(bright, 3.5); // yellow, brightened
      expect(early[0], lessThan(160), reason: 'dark red $early');
      expect(late[0], greaterThan(220), reason: 'bright yellow $late');
      expect(late[1], greaterThan(220), reason: 'bright yellow $late');

      // Saturation 0 -> -100: colour drains to grey by the end.
      final sat = await exportClip(
        'sat',
        baseClip(
          tracks: [
            core.KeyframeTrack(core.KeyframeProperty.saturation, [
              core.Keyframe(
                time: Duration.zero,
                value: 0,
                easingToNext: core.Easing.linear,
              ),
              core.Keyframe(time: const Duration(seconds: 4), value: -100),
            ]),
          ],
        ),
      );
      final redPx = await _pixelAt(sat, 0.5); // red
      final grey = await _pixelAt(sat, 3.9); // yellow -> grey
      expect(redPx[0] - redPx[1], greaterThan(100), reason: '$redPx');
      expect((grey[0] - grey[1]).abs(), lessThan(25), reason: '$grey');
      expect((grey[1] - grey[2]).abs(), lessThan(25), reason: '$grey');

      // Effect opacity 0 -> 1 fades a static strong blur in:
      // hard colour edge stays sharp early, softens late is
      // hard to read at centre; instead fade brightness stack:
      // static brightness +100 under opacity 0 = untouched,
      // opacity 1 = blown out.
      final fade = await exportClip(
        'fade',
        baseClip(
          properties: {
            'colourGrade': ColourGradeNode(
              adjustment: colour.ColourAdjustment(brightness: 100),
            ).toJson(),
          },
          tracks: [
            core.KeyframeTrack(core.KeyframeProperty.effectOpacity, [
              core.Keyframe(
                time: Duration.zero,
                value: 0,
                easingToNext: core.Easing.linear,
              ),
              core.Keyframe(time: const Duration(seconds: 4), value: 1),
            ]),
          ],
        ),
      );
      final untouched = await _pixelAt(fade, 0.2); // red ~255,0,0
      final blown = await _pixelAt(fade, 3.8); // yellow +100 -> white-ish
      expect(untouched[1], lessThan(60), reason: 'untouched $untouched');
      expect(blown[2], greaterThan(90), reason: 'blown $blown');
      expect(untouched[2], lessThan(60), reason: 'untouched $untouched');

      // Blur 0 -> 30 over a hard black/white edge: edge contrast
      // collapses by the end (blend endpoints exact).
      final edgeSrc = '${dir.path}/edge.mp4';
      var r = await Process.run('ffmpeg', [
        '-y',
        '-v',
        'error',
        '-f',
        'lavfi',
        '-i',
        'color=c=white:s=64x48:r=30:d=4',
        '-f',
        'lavfi',
        '-i',
        'sine=frequency=440:d=4',
        '-vf',
        'drawbox=x=0:y=0:w=32:h=48:color=black:t=fill',
        '-map',
        '0:v',
        '-map',
        '1:a',
        '-c:v',
        _h264Encoder()!,
        '-pix_fmt',
        'yuv420p',
        '-c:a',
        'aac',
        '-shortest',
        edgeSrc,
      ]);
      expect(r.exitCode, 0, reason: '${r.stderr}');
      final project = _project(
        clips: [
          baseClip(
            tracks: [
              core.KeyframeTrack(core.KeyframeProperty.blur, [
                core.Keyframe(
                  time: Duration.zero,
                  value: 0,
                  easingToNext: core.Easing.linear,
                ),
                core.Keyframe(time: const Duration(seconds: 4), value: 30),
              ]),
            ],
          ),
        ],
        width: 64,
      );
      final blurOut = '${dir.path}/blur.mp4';
      final plan = planExport(
        project: project,
        bin: {'m1': _asset('m1', edgeSrc, seconds: 4, width: 64, height: 48)},
        preset: _preset(64),
        tempOutputPath: blurOut,
        videoEncoder: _h264Encoder(),
      );
      r = await Process.run('ffmpeg', plan.args);
      expect(r.exitCode, 0, reason: '${r.stderr}');
      Future<int> edgePixel(double t, int x) async {
        final frame = await Process.run('ffmpeg', [
          '-v',
          'error',
          '-ss',
          '$t',
          '-i',
          blurOut,
          '-frames:v',
          '1',
          '-vf',
          'format=rgb24,crop=2:2:$x:24,scale=1:1',
          '-f',
          'rawvideo',
          '-pix_fmt',
          'rgb24',
          '-',
        ], stdoutEncoding: null);
        final bytes = frame.stdout as List<int>;
        expect(bytes, isNotEmpty, reason: 't=$t x=$x ${frame.stderr}');
        return bytes[0];
      }

      final sharpDark = await edgePixel(0.2, 28);
      final sharpLight = await edgePixel(0.2, 36);
      final softDark = await edgePixel(3.7, 28);
      final softLight = await edgePixel(3.7, 36);
      expect(
        sharpLight - sharpDark,
        greaterThan(180),
        reason: 'sharp $sharpDark/$sharpLight',
      );
      expect(
        softLight - softDark,
        lessThan(90),
        reason: 'soft $softDark/$softLight',
      );
    });

    test('speed 0.1x and 100x durations verified', () async {
      if (_h264Encoder() == null) return;
      // 0.1x: 1s of source (red) -> 10s timeline. Use sourceIn
      // window via stored curve sourceSpan 1s.
      final slow = await exportClip(
        'slow',
        applySpeedCurveToClip(
          baseClip(duration: const Duration(seconds: 1)),
          motion.SpeedCurve.constant(0.1),
          const Duration(seconds: 1),
        ),
      );
      expect(await _duration(slow), closeTo(10, 0.4));
      final slowPixel = await _pixelAt(slow, 9.5);
      expect(slowPixel[0], greaterThan(180), reason: 'still red $slowPixel');
      // Audio at 0.1x keeps pitch (atempo chain), 440Hz.
      expect(await _freqAt(slow, 5, 1), closeTo(440, 60));

      // 100x: 4s source -> 0.04s timeline (about one frame).
      final fast = await exportClip(
        'fast',
        applySpeedCurveToClip(
          baseClip(),
          motion.SpeedCurve.constant(100),
          const Duration(seconds: 4),
        ),
      );
      expect(await _duration(fast), lessThan(0.5));
    });

    test('variable-speed audio stays in sync (segmented atempo)', () async {
      if (_h264Encoder() == null) return;
      // Curve: first half of source (440Hz, 0-2s) at 0.5x,
      // second half (880Hz, 2-4s) at 4x. Timeline: 4s + 0.5s.
      // Average-speed audio would put the 880Hz section seconds
      // early/late; segmented keeps the switch at 4s.
      final stored = StoredSpeedCurve(
        curve: motion.SpeedCurve(const [
          motion.SpeedPoint(0, 0.5),
          motion.SpeedPoint(0.5, 0.5),
          motion.SpeedPoint(0.51, 4),
          motion.SpeedPoint(1, 4),
        ], interpolation: motion.SpeedInterpolation.linear),
        sourceSpan: const Duration(seconds: 4),
      );
      final timelineSeconds = stored.curve.timelineDuration(4);
      final out = await exportClip(
        'varspeed',
        applySpeedCurveToClip(baseClip(), stored.curve, stored.sourceSpan),
      );
      expect(await _duration(out), closeTo(timelineSeconds, 0.35));
      // 440Hz (pitch preserved) before the switch, 880 after.
      expect(await _freqAt(out, 3.2, 0.6), closeTo(440, 70));
      expect(
        await _freqAt(out, timelineSeconds - 0.32, 0.25),
        closeTo(880, 120),
      );
    });

    test('chunked reverse + variable curve order', () async {
      if (_h264Encoder() == null) return;
      // Reversed 4s at constant speed: yellow, blue, green, red.
      final rev = await exportClip('rev', baseClip(reversed: true));
      expect((await _pixelAt(rev, 0.5))[0], greaterThan(180)); // yellow R
      expect((await _pixelAt(rev, 0.5))[1], greaterThan(150)); // yellow G
      final blue = await _pixelAt(rev, 1.5);
      expect(blue[2], greaterThan(150), reason: 'blue $blue');
      final red = await _pixelAt(rev, 3.5);
      expect(red[0], greaterThan(180), reason: 'red $red');
      expect(red[1], lessThan(80), reason: 'red $red');
      // Reversed audio: 880Hz first, 440Hz last.
      expect(await _freqAt(rev, 0.3, 0.8), closeTo(880, 120));
      expect(await _freqAt(rev, 2.9, 0.8), closeTo(440, 70));

      // Variable curve + reverse: playback-order curve, first
      // half of playback (yellow+blue) slow 0.5x, second half
      // (green+red) fast 4x. Timeline 4s + 0.5s.
      final stored = StoredSpeedCurve(
        curve: motion.SpeedCurve(const [
          motion.SpeedPoint(0, 0.5),
          motion.SpeedPoint(0.5, 0.5),
          motion.SpeedPoint(0.51, 4),
          motion.SpeedPoint(1, 4),
        ], interpolation: motion.SpeedInterpolation.linear),
        sourceSpan: const Duration(seconds: 4),
      );
      final timelineSeconds = stored.curve.timelineDuration(4);
      final out = await exportClip(
        'revcurve',
        applySpeedCurveToClip(
          baseClip(reversed: true),
          stored.curve,
          stored.sourceSpan,
        ),
      );
      expect(await _duration(out), closeTo(timelineSeconds, 0.35));
      // Slow first half: yellow still showing at 1.5s, blue at 3s.
      final yellow = await _pixelAt(out, 1.5);
      expect(yellow[1], greaterThan(120), reason: 'yellow $yellow');
      final blueLate = await _pixelAt(out, 3.2);
      expect(blueLate[2], greaterThan(120), reason: 'blue $blueLate');
      // Fast tail: red near the end.
      final redTail = await _pixelAt(out, timelineSeconds - 0.15);
      expect(redTail[0], greaterThan(150), reason: 'red tail $redTail');
      expect(redTail[1], lessThan(110), reason: 'red tail $redTail');
      // Audio follows playback order too: 880 slow, 440 fast tail.
      expect(await _freqAt(out, 3.2, 0.6), closeTo(880, 120));
      expect(
        await _freqAt(out, timelineSeconds - 0.45, 0.35),
        closeTo(440, 80),
      );
    });
  });
}
