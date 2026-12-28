import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tongcut/design/theme.dart';
import 'package:tongcut/editor/clip_sheet.dart';
import 'package:tongcut/editor/editor_controller.dart';
import 'package:tongcut/editor/export_planner.dart';
import 'package:tongcut/editor/media_gateway.dart';
import 'package:tongcut/preview/preview_audio.dart';
import 'package:tongcut/timeline/timeline_widget.dart';
import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_export/tongcut_export.dart';
import 'package:tongcut_media/tongcut_media.dart' as media;

/// Timeline completeness: ripple delete/trim, duplicate, replace
/// media, freeze frame, reverse, markers — controller commands
/// (undoable, fail-closed), timeline-widget + clip-sheet UI, and a
/// real-FFmpeg export proving reversed/frozen pixels + duration.
/// Only FFmpeg process execution is faked in controller tests.
class FakeGateway extends MediaGateway {
  @override
  String? get exportVideoEncoder => null;

  static String probeJsonFor(String path) {
    final audioOnly = path.endsWith('.mp3');
    final short = path.contains('short');
    final dur = short ? '1.000000' : '6.000000';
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
            'duration': dur,
            'disposition': {'attached_pic': 0},
          },
        {
          'index': audioOnly ? 0 : 1,
          'codec_name': audioOnly ? 'mp3' : 'aac',
          'codec_type': 'audio',
          'sample_rate': '48000',
          'channels': 2,
          'duration': dur,
          'disposition': {'attached_pic': 0},
        },
      ],
      'format': {
        'format_name': audioOnly ? 'mp3' : 'mov,mp4',
        'duration': dur,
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

Future<EditorController> _controllerWithTwoClips() async {
  final controller = EditorController(gateway: FakeGateway());
  await controller.importFile('/media/first.mp4');
  await controller.importFile('/media/second.mp4');
  return controller;
}

void main() {
  group('controller timeline ops', () {
    test('duplicate ripples, ripple delete closes, undo restores', () async {
      final c = await _controllerWithTwoClips();
      addTearDown(c.dispose);
      final clips = c.videoTrack!.clips;
      expect(clips, hasLength(2));
      c.selectClip(clips.first.id);
      c.duplicateSelectedClip();
      expect(c.videoTrack!.clips, hasLength(3));
      expect(c.videoTrack!.clips[1].start, const Duration(seconds: 6));
      expect(c.videoTrack!.clips[2].start, const Duration(seconds: 12));
      expect(c.selectedClip!.id, c.videoTrack!.clips[1].id);
      c.deleteClip(c.selectedClip!.id, ripple: true);
      expect(c.videoTrack!.clips, hasLength(2));
      expect(c.videoTrack!.clips[1].start, const Duration(seconds: 6));
      c.undo();
      expect(c.videoTrack!.clips, hasLength(3));
      c.undo();
      expect(c.videoTrack!.clips, hasLength(2));
    });

    test('replace media keeps timing/effects; short/audio refused', () async {
      final c = await _controllerWithTwoClips();
      addTearDown(c.dispose);
      await c.importFile('/media/short.mp4');
      await c.importFile('/media/song.mp3');
      final first = c.videoTrack!.clips.first;
      c.selectClip(first.id);
      c.updateClip(
        first.id,
        properties: const {'filter': 'warm'},
        commandLabel: 'Filter',
        status: 'filter set',
      );
      final secondAsset = c.mediaBin[1];
      c.replaceSelectedClipMedia(secondAsset.id);
      final replaced = c.timeline.clipById(first.id)!;
      expect(replaced.mediaId, secondAsset.id);
      expect(replaced.start, first.start);
      expect(replaced.duration, first.duration);
      expect(replaced.properties['filter'], 'warm');
      expect(c.status, contains('timing and effects kept'));
      // Too short for the 6s source window: refused, unchanged.
      final shortAsset = c.mediaBin.firstWhere(
        (a) => a.displayName.contains('short'),
      );
      c.replaceSelectedClipMedia(shortAsset.id);
      expect(c.timeline.clipById(first.id)!.mediaId, secondAsset.id);
      expect(c.status, contains('Replace rejected'));
      // Audio-only into a video clip: refused.
      final audioAsset = c.mediaBin.firstWhere((a) => a.kind.name == 'audio');
      c.replaceSelectedClipMedia(audioAsset.id);
      expect(c.timeline.clipById(first.id)!.mediaId, secondAsset.id);
      expect(c.status, contains('audio-only'));
      // Missing bin asset: honest broken-link refusal.
      c.replaceSelectedClipMedia('ghost');
      expect(c.status, contains('not in the bin'));
      c.undo();
      expect(c.timeline.clipById(first.id)!.mediaId, first.mediaId);
    });

    test('reverse + freeze at playhead, exclusive, undoable', () async {
      final c = await _controllerWithTwoClips();
      addTearDown(c.dispose);
      final first = c.videoTrack!.clips.first;
      c.selectClip(first.id);
      c.setPlayhead(const Duration(seconds: 2));
      c.toggleSelectedReverse();
      expect(c.timeline.clipById(first.id)!.reversed, isTrue);
      // Preview still mapping: local 2s of reversed 0..6 window
      // shows source ~4s (one frame back from 6-2).
      final instant = c.sourceInstantAt(
        c.timeline.clipById(first.id)!,
        const Duration(seconds: 2),
      );
      expect(instant.inMilliseconds, inInclusiveRange(3900, 4000));
      // Freeze at playhead clears reverse, holds that instant.
      c.toggleSelectedFreeze();
      final frozen = c.timeline.clipById(first.id)!;
      expect(frozen.freezeFrame, isTrue);
      expect(frozen.reversed, isFalse);
      expect(frozen.sourceIn, instant);
      expect(frozen.duration, first.duration);
      // Reverse while frozen refused honestly.
      c.toggleSelectedReverse();
      expect(c.timeline.clipById(first.id)!.freezeFrame, isTrue);
      expect(c.status, contains('unfreeze'));
      c.toggleSelectedFreeze();
      expect(c.timeline.clipById(first.id)!.freezeFrame, isFalse);
      // Freeze with playhead outside the clip refused.
      c.setPlayhead(const Duration(seconds: 9));
      c.toggleSelectedFreeze();
      expect(c.timeline.clipById(first.id)!.freezeFrame, isFalse);
      expect(c.status, contains('Move the playhead inside'));
    });

    test('markers add/name/jump/delete, undoable', () async {
      final c = await _controllerWithTwoClips();
      addTearDown(c.dispose);
      c.setPlayhead(const Duration(seconds: 3));
      c.addMarkerAtPlayhead(label: 'Hook');
      c.setPlayhead(const Duration(seconds: 9));
      c.addMarkerAtPlayhead(label: 'Drop');
      expect(c.timeline.markers.map((m) => m.label), ['Hook', 'Drop']);
      c.setPlayhead(Duration.zero);
      c.jumpToNextMarker();
      expect(c.playhead, const Duration(seconds: 3));
      c.jumpToNextMarker();
      expect(c.playhead, const Duration(seconds: 9));
      c.jumpToNextMarker(); // wraps
      expect(c.playhead, const Duration(seconds: 3));
      c.jumpToPreviousMarker(); // wraps back
      expect(c.playhead, const Duration(seconds: 9));
      final hook = c.timeline.markers.first;
      c.renameMarker(hook.id, 'Intro hook');
      expect(c.timeline.markers.first.label, 'Intro hook');
      c.renameMarker(hook.id, '  ');
      expect(c.timeline.markers.first.label, 'Intro hook');
      c.deleteMarker(hook.id);
      expect(c.timeline.markers, hasLength(1));
      c.undo();
      expect(c.timeline.markers, hasLength(2));
    });
  });

  group('timeline widget + clip sheet UI', () {
    core.Timeline timeline() => core.Timeline(
      tracks: [
        core.Track(
          id: 'v',
          type: core.TrackType.video,
          name: 'Video',
          clips: [
            core.Clip(
              id: 'a',
              mediaId: 'm1',
              label: 'A',
              start: Duration.zero,
              duration: const Duration(seconds: 4),
              sourceIn: const Duration(seconds: 2),
            ),
            core.Clip(
              id: 'b',
              mediaId: 'm1',
              label: 'B',
              start: const Duration(seconds: 4),
              duration: const Duration(seconds: 4),
              sourceIn: const Duration(seconds: 2),
            ),
          ],
        ),
      ],
      markers: [
        core.TimelineMarker(
          id: 'mk1',
          time: const Duration(seconds: 2),
          label: 'Hook',
        ),
      ],
    );

    testWidgets('duplicate/reverse/freeze/marker actions from toolbar', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1100, 700);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      var latest = timeline();
      Duration? playhead;
      await tester.pumpWidget(
        MaterialApp(
          theme: tongCutTheme(),
          home: Scaffold(
            body: TimelineWidget(
              initialTimeline: latest,
              initialPlayhead: const Duration(seconds: 2),
              onChanged: (t) => latest = t,
              onPlayheadChanged: (t) => playhead = t,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('marker-mk1')), findsOneWidget);
      expect(find.byKey(const Key('marker-tick-mk1')), findsOneWidget);
      await tester.tap(find.byKey(const Key('clip-a')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('duplicate-button')));
      await tester.pumpAndSettle();
      expect(latest.clipCount, 3);
      expect(latest.clipById('b')!.start, const Duration(seconds: 8));
      // Copy is selected; reverse it, then freeze at playhead.
      await tester.tap(find.byKey(const Key('reverse-button')));
      await tester.pumpAndSettle();
      expect(latest.clipById('a-copy-1')!.reversed, isTrue);
      await tester.tap(find.byKey(const Key('freeze-button')));
      await tester.pumpAndSettle();
      // Playhead 2s is outside the copy (4-8s): honest refusal.
      expect(latest.clipById('a-copy-1')!.freezeFrame, isFalse);
      // Marker chip jumps the playhead.
      await tester.tap(find.byKey(const Key('marker-mk1')));
      await tester.pumpAndSettle();
      expect(playhead, const Duration(seconds: 2));
      // Ripple delete the copy closes the gap.
      await tester.tap(find.byKey(const Key('ripple-delete-button')));
      await tester.pumpAndSettle();
      expect(latest.clipCount, 2);
      expect(latest.clipById('b')!.start, const Duration(seconds: 4));
    });

    testWidgets('clip sheet replace media + markers', (tester) async {
      tester.view.physicalSize = const Size(500, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final c = await _controllerWithTwoClips();
      addTearDown(c.dispose);
      final first = c.videoTrack!.clips.first;
      c.selectClip(first.id);
      await tester.pumpWidget(
        MaterialApp(
          theme: tongCutTheme(),
          home: Scaffold(
            body: Builder(
              builder: (context) => FilledButton(
                onPressed: () => showClipSheet(context, c),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('clip-sheet')), findsOneWidget);
      final secondAsset = c.mediaBin[1];
      await tester.tap(
        find.byKey(Key('replace-media-button-${secondAsset.id}')),
      );
      await tester.pumpAndSettle();
      expect(c.timeline.clipById(first.id)!.mediaId, secondAsset.id);
      await tester.enterText(
        find.byKey(const Key('clip-sheet-marker-field')),
        'Chorus',
      );
      await tester.tap(find.byKey(const Key('clip-sheet-add-marker')));
      await tester.pumpAndSettle();
      expect(c.timeline.markers.single.label, 'Chorus');
    });
  });

  test('preview audio reversed seek segment maps correctly', () {
    final now = DateTime.utc(2026);
    final project = core.Project(
      id: 'p',
      name: 'P',
      canvas: core.CanvasSettings(width: 320, height: 240),
      fps: 30,
      timeline: core.Timeline(
        tracks: [
          core.Track(
            id: 'v',
            type: core.TrackType.video,
            clips: [
              core.Clip(
                id: 'a',
                mediaId: 'm1',
                label: 'A',
                start: Duration.zero,
                duration: const Duration(seconds: 6),
                reversed: true,
              ),
            ],
          ),
        ],
      ),
      createdAt: now,
      modifiedAt: now,
    );
    final asset = media.FfprobeParser.parseAsset(
      FakeGateway.probeJsonFor('/media/first.mp4'),
      id: 'm1',
      uri: '/media/first.mp4',
      importedAt: now,
    );
    final plan = planPreviewAudio(
      project: project,
      bin: {'m1': asset},
      from: const Duration(seconds: 2),
      outputPath: '/tmp/preview.wav',
    );
    final args = plan.args.join(' ');
    expect(args, contains('areverse'));
    expect(args, contains('asplit='), reason: 'chunked areverse');
    // Seek to local 2s: reversed-span segment is 2..6, not 0..4.
    expect(args, contains('atrim=start=2:end=6'));
  });

  test(
    'real FFmpeg export: reversed + frozen pixels and duration',
    () async {
      final dir = await Directory.systemTemp.createTemp('tc-timeline-');
      addTearDown(() => dir.delete(recursive: true));
      final src = '${dir.path}/rgb.mp4';
      // 1s red, 1s green, 1s blue + 440Hz tone, 64x64@30fps.
      var r = await Process.run('ffmpeg', [
        '-y',
        '-v',
        'error',
        '-f',
        'lavfi',
        '-i',
        'color=c=red:s=64x64:r=30:d=1',
        '-f',
        'lavfi',
        '-i',
        'color=c=green:s=64x64:r=30:d=1',
        '-f',
        'lavfi',
        '-i',
        'color=c=blue:s=64x64:r=30:d=1',
        '-f',
        'lavfi',
        '-i',
        'sine=frequency=440:d=3',
        '-filter_complex',
        '[0:v][1:v][2:v]concat=n=3:v=1:a=0[v]',
        '-map',
        '[v]',
        '-map',
        '3:a',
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
      final probeJson = jsonEncode({
        'streams': [
          {
            'index': 0,
            'codec_name': 'h264',
            'codec_type': 'video',
            'width': 64,
            'height': 64,
            'pix_fmt': 'yuv420p',
            'r_frame_rate': '30/1',
            'avg_frame_rate': '30/1',
            'duration': '3.000000',
            'disposition': {'attached_pic': 0},
          },
          {
            'index': 1,
            'codec_name': 'aac',
            'codec_type': 'audio',
            'sample_rate': '48000',
            'channels': 2,
            'duration': '3.000000',
            'disposition': {'attached_pic': 0},
          },
        ],
        'format': {'format_name': 'mov,mp4', 'duration': '3.000000'},
      });
      final asset = media.FfprobeParser.parseAsset(
        probeJson,
        id: 'm1',
        uri: src,
        importedAt: DateTime.utc(2026),
      );
      final now = DateTime.utc(2026);
      // Timeline: reversed 3s (blue,green,red) + freeze green 2s.
      final project = core.Project(
        id: 'p',
        name: 'P',
        canvas: core.CanvasSettings(width: 64, height: 64),
        fps: 30,
        timeline: core.Timeline(
          tracks: [
            core.Track(
              id: 'v',
              type: core.TrackType.video,
              name: 'Video',
              clips: [
                core.Clip(
                  id: 'rev',
                  mediaId: 'm1',
                  label: 'Reversed',
                  start: Duration.zero,
                  duration: const Duration(seconds: 3),
                  reversed: true,
                ),
                core.Clip(
                  id: 'frz',
                  mediaId: 'm1',
                  label: 'Frozen green',
                  start: const Duration(seconds: 3),
                  duration: const Duration(seconds: 2),
                  sourceIn: const Duration(milliseconds: 1500),
                  freezeFrame: true,
                ),
              ],
            ),
          ],
        ),
        createdAt: now,
        modifiedAt: now,
      );
      final out = '${dir.path}/out.mp4';
      final plan = planExport(
        project: project,
        bin: {'m1': asset},
        preset: ExportPreset(
          id: 'tl-test',
          label: '64x64',
          size: PlatformSize.landscape169,
          fps: 30,
          widthOverride: 64,
          heightOverride: 64,
        ),
        tempOutputPath: out,
        videoEncoder: _h264Encoder(),
      );
      final graph = plan.args[plan.args.indexOf('-filter_complex') + 1];
      expect(graph, contains('reverse'), reason: 'chunked reverse');
      expect(graph, contains('areverse'), reason: 'chunked areverse');
      expect(graph, contains('split='), reason: 'reverse chunks');
      expect(graph, contains('loop=loop=59:size=1:start=0'));
      expect(plan.duration, const Duration(seconds: 5));
      r = await Process.run('ffmpeg', plan.args);
      expect(r.exitCode, 0, reason: '${r.stderr}\n$graph');
      final probe = await Process.run('ffprobe', [
        '-v',
        'error',
        '-show_entries',
        'format=duration',
        '-of',
        'csv=p=0',
        out,
      ]);
      final duration = double.parse(probe.stdout.toString().trim());
      expect(duration, closeTo(5.0, 0.25));
      Future<List<int>> pixelAt(double t) async {
        final frame = await Process.run('ffmpeg', [
          '-v',
          'error',
          '-ss',
          '$t',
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
        return bytes.sublist(0, 3);
      }

      final at0 = await pixelAt(0.2); // reversed: blue first
      expect(at0[2], greaterThan(180), reason: 'blue first: $at0');
      expect(at0[0], lessThan(80));
      final at2 = await pixelAt(2.2); // reversed: red last
      expect(at2[0], greaterThan(180), reason: 'red last: $at2');
      final at4 = await pixelAt(4.2); // frozen green held
      expect(at4[1], greaterThan(80), reason: 'green held: $at4');
      expect(at4[0], lessThan(80));
      expect(at4[2], lessThan(80));
      // Frozen segment audio is silent (RMS near zero), reversed
      // segment carries the tone.
      Future<double> rms(double start, double dur) async {
        final res = await Process.run('ffmpeg', [
          '-v',
          'error',
          '-ss',
          '$start',
          '-t',
          '$dur',
          '-i',
          out,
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
        var sum = 0.0;
        var n = 0;
        for (var i = 0; i + 1 < bytes.length; i += 2) {
          var v = bytes[i] | (bytes[i + 1] << 8);
          if (v > 32767) v -= 65536;
          sum += v * v;
          n++;
        }
        return n == 0 ? 0 : (sum / n);
      }

      expect(await rms(0.2, 1), greaterThan(1000), reason: 'tone audible');
      expect(await rms(3.6, 1), lessThan(100), reason: 'freeze silent');
    },
    skip: _h264Encoder() != null
        ? false
        : 'ffmpeg with an H.264 encoder/ffprobe not on PATH',
  );
}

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
