import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tongcut/editor/editor_controller.dart';
import 'package:tongcut/editor/media_gateway.dart';
import 'package:tongcut/preview/preview_audio.dart';
import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_export/tongcut_export.dart';
import 'package:tongcut_media/tongcut_media.dart' as media;

/// M1 preview audio: planner rules (mute/solo/hidden, volume +
/// keyframes, fades, trim/speed/reverse, delay+amix), controller
/// play/pause/seek/edit sync with a fake player + fake FFmpeg, and
/// a real-FFmpeg rendered-mix check (RMS) when ffmpeg is present.
class FakeGateway implements MediaGateway {
  @override
  String? get exportVideoEncoder => null;
  final List<List<String>> runs = [];

  static String probeJsonFor(String path) => jsonEncode({
    'streams': [
      if (!path.endsWith('.mp3'))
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
        'index': path.endsWith('.mp3') ? 0 : 1,
        'codec_name': path.endsWith('.mp3') ? 'mp3' : 'aac',
        'codec_type': 'audio',
        'sample_rate': '48000',
        'channels': 2,
        'duration': '6.000000',
        'disposition': {'attached_pic': 0},
      },
    ],
    'format': {'format_name': 'mov,mp4', 'duration': '6.000000'},
  });

  @override
  Future<String> probeJson(String path) async => probeJsonFor(path);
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
  }) async => outputPath;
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
    runs.add(args);
    final done = () async {
      File(args.last).writeAsBytesSync(List.filled(512, 1));
      onProgress?.call(1.0);
      return 0;
    }();
    return ExportRun(done, () {});
  }
}

class FakePlayer implements PreviewAudioPlayer {
  final List<String> played = [];
  int stops = 0;
  bool fail = false;
  @override
  String get label => 'fake player';
  @override
  Future<void> play(String path) async {
    if (fail) throw PreviewAudioException('no player in test');
    played.add(path);
  }

  @override
  Future<void> stop() async => stops++;
}

media.ProbedMediaAsset asset(String id, String uri, {bool audio = true}) {
  final json = jsonEncode({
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
      if (audio)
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
  });
  return media.FfprobeParser.parseAsset(
    json,
    id: id,
    uri: uri,
    importedAt: DateTime.utc(2026),
  );
}

core.Project projectWith(List<core.Track> tracks) => core.Project(
  id: 'p1',
  name: 'Test',
  canvas: core.CanvasSettings.vertical9x16(),
  timeline: core.Timeline(tracks: tracks),
  createdAt: DateTime.utc(2026),
  modifiedAt: DateTime.utc(2026),
);

core.Clip clip(
  String id,
  String mediaId, {
  int startSec = 0,
  int durSec = 4,
  double volume = 1.0,
  Map<String, Object?> properties = const {},
  double speed = 1.0,
  bool reversed = false,
  bool freezeFrame = false,
  Duration sourceIn = Duration.zero,
  List<core.Keyframe> volumeKeyframes = const [],
}) => core.Clip(
  id: id,
  start: Duration(seconds: startSec),
  duration: Duration(seconds: durSec),
  mediaId: mediaId,
  label: id,
  sourceIn: sourceIn,
  speed: speed,
  reversed: reversed,
  freezeFrame: freezeFrame,
  baseValues: {core.KeyframeProperty.volume: volume},
  keyframeTracks: volumeKeyframes.isEmpty
      ? const []
      : [core.KeyframeTrack(core.KeyframeProperty.volume, volumeKeyframes)],
  properties: properties,
);

void main() {
  group('planPreviewAudio', () {
    test('video + audio clips mix with delay, volume and fades', () {
      final project = projectWith([
        core.Track(
          id: 'v',
          type: core.TrackType.video,
          clips: [
            clip(
              'v1',
              'm1',
              volume: 0.5,
              properties: const {'fadeInMs': 1000, 'fadeOutMs': 500},
            ),
          ],
        ),
        core.Track(
          id: 'a',
          type: core.TrackType.audio,
          clips: [clip('a1', 'm2', startSec: 2, durSec: 2)],
        ),
      ]);
      final plan = planPreviewAudio(
        project: project,
        bin: {
          'm1': asset('m1', '/media/v.mp4'),
          'm2': asset('m2', '/media/a.mp3'),
        },
        from: Duration.zero,
        outputPath: '/tmp/out.wav',
      );
      expect(plan.isSilent, isFalse);
      expect(plan.segments.map((s) => s.clipId), ['v1', 'a1']);
      expect(plan.duration, const Duration(seconds: 4));
      final joined = plan.args.join(' ');
      expect(joined, contains('amix=inputs=2:normalize=0'));
      expect(joined, contains('adelay=2000|2000'));
      expect(joined, contains('pcm_s16le'));
      // Fade+volume become a per-frame gain expression.
      expect(joined, contains("volume='"));
      expect(joined, contains('eval=frame'));
      // Gain at clip start is 0 (fade-in), mid-clip is base volume.
      expect(plan.segments.first.gainAtStart, 0);
      expect(
        previewClipGainAt(
          project.timeline.tracks.first.clips.single,
          const Duration(seconds: 2),
        ),
        0.5,
      );
      expect(
        previewClipGainAt(
          project.timeline.tracks.first.clips.single,
          const Duration(milliseconds: 3750),
        ),
        closeTo(0.25, 1e-9),
      );
    });

    test('mute, hidden and solo rules match export', () {
      core.Project build({
        bool muted = false,
        bool hidden = false,
        bool soloAudio = false,
      }) => projectWith([
        core.Track(
          id: 'v',
          type: core.TrackType.video,
          muted: muted,
          hidden: hidden,
          clips: [clip('v1', 'm1')],
        ),
        core.Track(
          id: 'a',
          type: core.TrackType.audio,
          solo: soloAudio,
          clips: [clip('a1', 'm2')],
        ),
      ]);
      final bin = {'m1': asset('m1', '/v.mp4'), 'm2': asset('m2', '/a.mp3')};
      PreviewAudioPlan plan(core.Project p) => planPreviewAudio(
        project: p,
        bin: bin,
        from: Duration.zero,
        outputPath: '/tmp/o.wav',
      );
      expect(plan(build()).segments.map((s) => s.clipId), ['v1', 'a1']);
      expect(plan(build(muted: true)).segments.map((s) => s.clipId), ['a1']);
      expect(plan(build(hidden: true)).segments.map((s) => s.clipId), ['a1']);
      // Solo on audio excludes the (non-solo) video track audio.
      expect(plan(build(soloAudio: true)).segments.map((s) => s.clipId), [
        'a1',
      ]);
    });

    test('playhead inside clip trims source; past clips excluded', () {
      final project = projectWith([
        core.Track(
          id: 'v',
          type: core.TrackType.video,
          clips: [
            clip('v1', 'm1', durSec: 2),
            clip(
              'v2',
              'm1',
              startSec: 2,
              durSec: 4,
              sourceIn: const Duration(seconds: 1),
              speed: 2,
            ),
          ],
        ),
      ]);
      final plan = planPreviewAudio(
        project: project,
        bin: {'m1': asset('m1', '/v.mp4')},
        from: const Duration(seconds: 3),
        outputPath: '/tmp/o.wav',
      );
      expect(plan.segments.single.clipId, 'v2');
      expect(plan.segments.single.clipLocalStart, const Duration(seconds: 1));
      expect(plan.duration, const Duration(seconds: 3));
      final joined = plan.args.join(' ');
      // sourceIn 1s + 1s local * 2x speed = 3s source start.
      expect(joined, contains('atrim=start=3'));
      expect(joined, contains('atempo=2'));
    });

    test('volume keyframes with easing drive gain + expression', () {
      final c = clip(
        'v1',
        'm1',
        volumeKeyframes: [
          core.Keyframe(
            time: Duration.zero,
            value: 0,
            easingToNext: core.Easing.easeIn,
          ),
          core.Keyframe(time: const Duration(seconds: 2), value: 1),
        ],
      );
      expect(previewClipGainAt(c, const Duration(seconds: 1)), 0.25);
      final plan = planPreviewAudio(
        project: projectWith([
          core.Track(id: 'v', type: core.TrackType.video, clips: [c]),
        ]),
        bin: {'m1': asset('m1', '/v.mp4')},
        from: Duration.zero,
        outputPath: '/tmp/o.wav',
      );
      expect(plan.args.join(' '), contains('eval=frame'));
    });

    test('reversed uses areverse; freeze/missing/no-audio warn or skip', () {
      final project = projectWith([
        core.Track(
          id: 'v',
          type: core.TrackType.video,
          clips: [clip('v1', 'm1', reversed: true)],
        ),
        core.Track(
          id: 'a',
          type: core.TrackType.audio,
          clips: [
            clip('a1', 'gone', durSec: 2),
            clip('a2', 'm3', startSec: 2, durSec: 2, freezeFrame: true),
          ],
        ),
      ]);
      final plan = planPreviewAudio(
        project: project,
        bin: {'m1': asset('m1', '/v.mp4'), 'm3': asset('m3', '/x.mp4')},
        from: Duration.zero,
        outputPath: '/tmp/o.wav',
      );
      expect(plan.segments.map((s) => s.clipId), ['v1']);
      expect(plan.args.join(' '), contains('areverse'));
      expect(plan.warnings.join(' '), contains('not in the bin'));
      expect(plan.warnings.join(' '), contains('freeze-frame'));
      // No-audio asset alone is silent, not an error.
      final silent = planPreviewAudio(
        project: projectWith([
          core.Track(
            id: 'v',
            type: core.TrackType.video,
            clips: [clip('v1', 'm9')],
          ),
        ]),
        bin: {'m9': asset('m9', '/silent.mp4', audio: false)},
        from: Duration.zero,
        outputPath: '/tmp/o.wav',
      );
      expect(silent.isSilent, isTrue);
      expect(silent.args, isEmpty);
    });
  });

  group('controller preview audio sync', () {
    late FakeGateway gateway;
    late FakePlayer player;
    late EditorController controller;

    setUp(() {
      gateway = FakeGateway();
      player = FakePlayer();
      controller = EditorController(
        gateway: gateway,
        previewAudioPlayer: player,
      );
    });
    tearDown(() => controller.dispose());

    Future<void> settle() =>
        Future<void>.delayed(const Duration(milliseconds: 50));

    test('play renders mix, starts player, pause stops it', () async {
      await controller.importFile('/media/a.mp4');
      controller.play();
      await settle();
      expect(controller.playing, isTrue);
      expect(controller.previewAudioState, PreviewAudioState.playing);
      expect(controller.previewAudioStatus, contains('playing via fake'));
      expect(player.played, hasLength(1));
      expect(gateway.runs.single.join(' '), contains('pcm_s16le'));
      final stopsBefore = player.stops;
      controller.pause();
      expect(controller.playing, isFalse);
      expect(controller.previewAudioState, PreviewAudioState.idle);
      expect(player.stops, greaterThan(stopsBefore));
    });

    test('seek while playing re-renders from new playhead', () async {
      await controller.importFile('/media/a.mp4');
      controller.play();
      await settle();
      expect(player.played, hasLength(1));
      controller.setPlayhead(const Duration(seconds: 3));
      // Debounced restart (300 ms) then render+play again.
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(controller.playing, isTrue);
      expect(player.played, hasLength(2));
      expect(controller.previewAudioState, PreviewAudioState.playing);
      // Second render starts at 3s into the 6s clip.
      expect(gateway.runs.last.join(' '), contains('atrim=start=3'));
      controller.pause();
    });

    test('edit while playing re-renders the mix', () async {
      await controller.importFile('/media/a.mp4');
      controller.play();
      await settle();
      expect(player.played, hasLength(1));
      controller.setTrackFlags(controller.videoTrack!.id, muted: true);
      // Timer detects the timeline change, debounces, re-renders:
      // muted video track = silent preview, player not restarted.
      await Future<void>.delayed(const Duration(milliseconds: 900));
      expect(controller.previewAudioState, PreviewAudioState.silent);
      expect(controller.previewAudioStatus, contains('Preview silent'));
      expect(player.played, hasLength(1));
      controller.pause();
    });

    test('player failure is honest; playhead still plays', () async {
      await controller.importFile('/media/a.mp4');
      player.fail = true;
      controller.play();
      await settle();
      expect(controller.playing, isTrue);
      expect(controller.previewAudioState, PreviewAudioState.unavailable);
      expect(controller.previewAudioStatus, contains('unavailable'));
      expect(controller.previewAudioStatus, contains('silently'));
      controller.pause();
    });

    test('muted timeline plays silently with status, no render', () async {
      await controller.importFile('/media/a.mp4');
      controller.setTrackFlags(controller.videoTrack!.id, muted: true);
      controller.play();
      await settle();
      expect(controller.playing, isTrue);
      expect(controller.previewAudioState, PreviewAudioState.silent);
      expect(player.played, isEmpty);
      expect(gateway.runs, isEmpty);
      controller.pause();
    });
  });

  test('real FFmpeg renders preview mix at expected level', () async {
    final ffmpeg = Platform.environment['TONGCUT_FFMPEG'] ?? 'ffmpeg';
    final probe = await Process.run(ffmpeg, [
      '-version',
    ]).catchError((_) => ProcessResult(0, 1, '', ''));
    if (probe.exitCode != 0) {
      markTestSkipped('ffmpeg not available on this host');
      return;
    }
    // The pinned LGPL build CI points TONGCUT_FFMPEG at has no
    // mpeg4 encoder (decoder only; see native/ffmpeg/scripts/
    // common.sh) — it encodes H.264 via libopenh264. Probe like
    // editor_tools_test.dart instead of assuming mpeg4 exists.
    String? videoEncoder;
    final enc = await Process.run(ffmpeg, ['-hide_banner', '-encoders']);
    if (enc.exitCode == 0) {
      for (final name in ['libopenh264', 'libx264', 'mpeg4']) {
        if (enc.stdout.toString().contains(' $name ')) {
          videoEncoder = name;
          break;
        }
      }
    }
    if (videoEncoder == null) {
      markTestSkipped('no usable video encoder in ffmpeg on this host');
      return;
    }
    final dir = await Directory.systemTemp.createTemp('tongcut-m1');
    addTearDown(() => dir.delete(recursive: true));
    final src = '${dir.path}/tone.mp4';
    var result = await Process.run(ffmpeg, [
      '-y',
      '-v',
      'error',
      '-f',
      'lavfi',
      '-i',
      'testsrc2=size=320x240:rate=10:duration=4',
      '-f',
      'lavfi',
      '-i',
      'sine=frequency=440:sample_rate=48000:duration=4',
      '-c:v',
      videoEncoder,
      '-pix_fmt',
      'yuv420p',
      '-c:a',
      'aac',
      '-shortest',
      src,
    ]);
    expect(result.exitCode, 0, reason: '${result.stderr}');

    Future<double> rmsOf(String wav) async {
      final bytes = await File(wav).readAsBytes();
      // Skip WAV header (44 bytes for pcm_s16le from FFmpeg here;
      // scan for the data chunk to be safe).
      var offset = 12;
      while (offset + 8 <= bytes.length) {
        final id = String.fromCharCodes(bytes.sublist(offset, offset + 4));
        final size = ByteData.sublistView(
          bytes,
          offset + 4,
          offset + 8,
        ).getUint32(0, Endian.little);
        if (id == 'data') {
          offset += 8;
          final data = ByteData.sublistView(bytes, offset, offset + size);
          var sum = 0.0;
          final count = size ~/ 2;
          for (var i = 0; i < count; i++) {
            final v = data.getInt16(i * 2, Endian.little) / 32768;
            sum += v * v;
          }
          return math.sqrt(sum / count);
        }
        offset += 8 + size + (size.isOdd ? 1 : 0);
      }
      fail('no data chunk in $wav');
    }

    Future<double> renderRms(double volume, {bool muted = false}) async {
      final out = '${dir.path}/mix-$volume-$muted.wav';
      final plan = planPreviewAudio(
        project: projectWith([
          core.Track(
            id: 'v',
            type: core.TrackType.video,
            muted: muted,
            clips: [clip('v1', 'm1', volume: volume)],
          ),
        ]),
        bin: {'m1': asset('m1', src)},
        from: Duration.zero,
        outputPath: out,
      );
      if (plan.isSilent) return 0;
      result = await Process.run(ffmpeg, plan.args);
      expect(result.exitCode, 0, reason: '${result.stderr}');
      return rmsOf(out);
    }

    final full = await renderRms(1.0);
    final half = await renderRms(0.5);
    expect(full, greaterThan(0.03));
    expect(half / full, closeTo(0.5, 0.05));
    expect(await renderRms(1.0, muted: true), 0);
  });
}
