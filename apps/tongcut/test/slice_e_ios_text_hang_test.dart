import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:tongcut/editor/export_planner.dart';
import 'package:tongcut/editor/ios_media.dart';
import 'package:tongcut/editor/text_overlay_raster.dart';
import 'package:tongcut_beauty/tongcut_beauty.dart';
import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_export/tongcut_export.dart';
import 'package:tongcut_media/tongcut_media.dart' as media;

/// Slice E: iOS in-process complex-timeline export hang +
/// text burn-in without drawtext + macOS 9.5 arm64 gate.
///
/// Host evidence only: the iOS simulator proof is the extended
/// RunnerTests XCTest + binary-e2e complex timeline in CI
/// (docs/SLICE_E_IOS_TEXT_HANG.md); real device NOT RUN.
String _probeJson() => jsonEncode({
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
});

media.ProbedMediaAsset _asset(String id, String uri) =>
    media.FfprobeParser.parseAsset(
      _probeJson(),
      id: id,
      uri: uri,
      importedAt: DateTime.utc(2026),
    );

/// Complex timeline: base + late overlay (starts at 4s of 6s) +
/// text + caption + word sticker, all timed late — the shape
/// that queued framesync / hung the in-process encoder.
core.Project _complexProject() {
  final now = DateTime.utc(2026);
  core.Clip clip(
    String id,
    int startSec,
    int durSec, {
    String? mediaId,
    String? text,
    Map<String, Object?> properties = const {},
  }) => core.Clip(
    id: id,
    start: Duration(seconds: startSec),
    duration: Duration(seconds: durSec),
    mediaId: mediaId,
    label: id,
    text: text,
    properties: properties,
  );
  return core.Project(
    id: 'slice-e',
    name: 'Slice E complex',
    canvas: core.CanvasSettings(width: 320, height: 240),
    fps: 30,
    timeline: core.Timeline(
      tracks: [
        core.Track(
          id: 'v',
          type: core.TrackType.video,
          name: 'Video',
          clips: [clip('base1', 0, 6, mediaId: 'base')],
        ),
        core.Track(
          id: 'o',
          type: core.TrackType.overlay,
          name: 'Overlay',
          clips: [clip('ov1', 4, 2, mediaId: 'ov')],
        ),
        core.Track(
          id: 't',
          type: core.TrackType.text,
          name: 'Text',
          clips: [
            clip(
              'tx1',
              1,
              3,
              text: 'ਸਤਿ ਸ੍ਰੀ ਅਕਾਲ',
              properties: const {
                'textX': 0.05,
                'textY': 0.08,
                'fontSizeFraction': 0.09,
                'fontBold': true,
                'textBox': true,
              },
            ),
          ],
        ),
        core.Track(
          id: 'c',
          type: core.TrackType.caption,
          name: 'Captions',
          clips: [clip('cap1', 4, 2, text: 'Late caption')],
        ),
        core.Track(
          id: 's',
          type: core.TrackType.sticker,
          name: 'Stickers',
          clips: [
            clip(
              'st1',
              5,
              1,
              text: 'WOW',
              properties: const {'textX': 0.6, 'textY': 0.6},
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
  id: 'slice-e-test',
  label: '320x240',
  size: PlatformSize.landscape169,
  fps: 30,
  widthOverride: 320,
  heightOverride: 240,
);

class _FakeBridge extends IosNativeBridge {
  _FakeBridge(this.handler);
  final Future<IosFfmpegResult> Function(
    String id,
    List<String> args,
    void Function(int)? onProgressUs,
  )
  handler;
  final List<String> cancelled = [];
  final List<List<String>> runs = [];

  @override
  Future<IosFfmpegResult> runFfmpeg(
    String id,
    List<String> args, {
    bool ffprobe = false,
    void Function(int outTimeUs)? onProgressUs,
  }) {
    runs.add(args);
    return handler(id, args, onProgressUs);
  }

  @override
  Future<void> cancelFfmpeg(String id) async {
    cancelled.add(id);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('overlay text mode: no drawtext, segments planned, tpad '
      'secondaries, bounded loop inputs', () {
    final plan = planExport(
      project: _complexProject(),
      bin: {
        'base': _asset('base', '/m/base.mp4'),
        'ov': _asset('ov', '/m/ov.mp4'),
      },
      preset: _preset(),
      tempOutputPath: '/tmp/slice-e.mp4.part',
      textBurnInMode: TextBurnInMode.prerenderedOverlay,
      textOverlayDir: '/tmp/slice-e-text',
    );
    final graph = plan.args[plan.args.indexOf('-filter_complex') + 1];
    expect(graph, isNot(contains('drawtext')));
    expect(graph, isNot(contains('subtitles=')));
    // One segment per text/caption/word-sticker line.
    expect(plan.textOverlaySegments, hasLength(3));
    expect(
      plan.textOverlaySegments.map((s) => s.clipId),
      containsAll(['tx1', 'cap1', 'st1']),
    );
    // Gurmukhi text resolves the Gurmukhi bold font.
    final tx = plan.textOverlaySegments.firstWhere((s) => s.clipId == 'tx1');
    expect(tx.fontId, 'noto-sans-gurmukhi-bold');
    expect(tx.path, startsWith('/tmp/slice-e-text/text-'));
    // Segment inputs loop bounded to the timeline, from t=0.
    final argsJoined = plan.args.join(' ');
    expect(argsJoined, contains('-loop 1 -t 6'));
    // Late overlay secondary is tpad-ed from t=0 (framesync).
    expect(
      graph,
      contains('setpts=PTS-4/TB,tpad=start_mode=add:start_duration=4'),
    );
    expect(graph, contains('ovpad'));
    // Drawtext mode unchanged for other platforms.
    final drawtextPlan = planExport(
      project: _complexProject(),
      bin: {
        'base': _asset('base', '/m/base.mp4'),
        'ov': _asset('ov', '/m/ov.mp4'),
      },
      preset: _preset(),
      tempOutputPath: '/tmp/slice-e.mp4.part',
    );
    final drawtextGraph =
        drawtextPlan.args[drawtextPlan.args.indexOf('-filter_complex') + 1];
    expect(drawtextGraph, contains('drawtext='));
    expect(drawtextPlan.textOverlaySegments, isEmpty);
    // Overlay mode without a dir refuses by name.
    expect(
      () => planExport(
        project: _complexProject(),
        bin: {
          'base': _asset('base', '/m/base.mp4'),
          'ov': _asset('ov', '/m/ov.mp4'),
        },
        preset: _preset(),
        tempOutputPath: '/tmp/slice-e.mp4.part',
        textBurnInMode: TextBurnInMode.prerenderedOverlay,
      ),
      throwsArgumentError,
    );
  });

  test('rasteriser paints Gurmukhi segment PNG with real pixels', () async {
    final plan = planExport(
      project: _complexProject(),
      bin: {
        'base': _asset('base', '/m/base.mp4'),
        'ov': _asset('ov', '/m/ov.mp4'),
      },
      preset: _preset(),
      tempOutputPath: '/tmp/slice-e.mp4.part',
      textBurnInMode: TextBurnInMode.prerenderedOverlay,
      textOverlayDir: '/tmp/slice-e-text',
    );
    final segment = plan.textOverlaySegments.firstWhere(
      (s) => s.clipId == 'tx1',
    );
    final png = await rasterizeTextOverlayPng(segment);
    expect(png.sublist(0, 4), [0x89, 0x50, 0x4E, 0x47]);
    final codec = await ui.instantiateImageCodec(png);
    final frame = await codec.getNextFrame();
    final bytes = await frame.image.toByteData(
      format: ui.ImageByteFormat.rawRgba,
    );
    var opaque = 0;
    for (var i = 3; i < bytes!.lengthInBytes; i += 4) {
      if (bytes.getUint8(i) > 200) opaque++;
    }
    expect(opaque, greaterThan(200), reason: 'text PNG is blank');
    expect(frame.image.width, greaterThan(50));
  });

  test('real FFmpeg complex export with overlay text completes '
      '(host encoder; graph has no drawtext)', () async {
    final ProcessResult enc;
    try {
      enc = Process.runSync('ffmpeg', ['-hide_banner', '-encoders']);
    } on ProcessException {
      // Shard runners without ffmpeg on PATH: skip like the
      // other real-FFmpeg suites (binary e2e jobs prove export).
      markTestSkipped('host ffmpeg unavailable');
      return;
    }
    if (enc.exitCode != 0) {
      markTestSkipped('host ffmpeg unavailable');
      return;
    }
    final out = enc.stdout.toString();
    final encoder = out.contains('libopenh264')
        ? 'libopenh264'
        : out.contains('libx264')
        ? 'libx264'
        : null;
    if (encoder == null) {
      markTestSkipped('no host h264 encoder');
      return;
    }
    final dir = await Directory.systemTemp.createTemp('slice-e-');
    addTearDown(() => dir.delete(recursive: true));
    for (final name in ['base', 'ov']) {
      final gen = Process.runSync('ffmpeg', [
        '-y',
        '-v',
        'error',
        '-f',
        'lavfi',
        '-i',
        // Solid colours: black base, blue late overlay — the 5s
        // frame must be blue (tpad must not shift content late).
        name == 'ov'
            ? 'color=blue:size=320x240:rate=30:duration=6'
            : 'color=black:size=320x240:rate=30:duration=6',
        '-f',
        'lavfi',
        '-i',
        'sine=frequency=440:sample_rate=48000:duration=6',
        '-c:v',
        encoder,
        '-pix_fmt',
        'yuv420p',
        '-c:a',
        'aac',
        '-shortest',
        '${dir.path}/$name.mp4',
      ]);
      expect(gen.exitCode, 0, reason: '${gen.stderr}');
    }
    final plan = planExport(
      project: _complexProject(),
      bin: {
        'base': _asset('base', '${dir.path}/base.mp4'),
        'ov': _asset('ov', '${dir.path}/ov.mp4'),
      },
      preset: _preset(),
      tempOutputPath: '${dir.path}/out.mp4.part',
      videoEncoder: encoder,
      textBurnInMode: TextBurnInMode.prerenderedOverlay,
      textOverlayDir: '${dir.path}/text',
    );
    await rasterizeTextOverlaySegments(plan.textOverlaySegments);
    final watch = Stopwatch()..start();
    final result = await Process.run('ffmpeg', [
      '-nostdin',
      ...iosBoundedThreadArgs(plan.args),
    ]).timeout(const Duration(seconds: 90));
    expect(
      result.exitCode,
      0,
      reason:
          'stderr tail: ${result.stderr.toString().split('\n').reversed.take(8).join('\n')}',
    );
    expect(watch.elapsed, lessThan(const Duration(seconds: 90)));
    final probe = Process.runSync('ffprobe', [
      '-v',
      'error',
      '-show_entries',
      'stream=codec_name,width,height',
      '-of',
      'json',
      '${dir.path}/out.mp4.part',
    ]);
    expect(probe.exitCode, 0);
    expect(probe.stdout.toString(), contains('"codec_name": "h264"'));
    // Text actually burned: frame at 2s differs from frame at
    // 0.2s in the text region (top-left), beyond testsrc motion
    // alone is not asserted — instead check the 2s frame has
    // near-white text pixels in the top band.
    final framePng = '${dir.path}/frame.png';
    final extract = Process.runSync('ffmpeg', [
      '-y',
      '-v',
      'error',
      '-ss',
      '2',
      '-i',
      '${dir.path}/out.mp4.part',
      '-frames:v',
      '1',
      framePng,
    ]);
    expect(extract.exitCode, 0, reason: '${extract.stderr}');
    final codec = await ui.instantiateImageCodec(
      await File(framePng).readAsBytes(),
    );
    final frame = await codec.getNextFrame();
    final bytes = await frame.image.toByteData(
      format: ui.ImageByteFormat.rawRgba,
    );
    var white = 0;
    for (var y = 0; y < 60; y++) {
      for (var x = 0; x < frame.image.width; x++) {
        final i = (y * frame.image.width + x) * 4;
        if (bytes!.getUint8(i) > 235 &&
            bytes.getUint8(i + 1) > 235 &&
            bytes.getUint8(i + 2) > 235) {
          white++;
        }
      }
    }
    expect(white, greaterThan(50), reason: 'no burned text pixels');
    // Late overlay actually visible at 5s (blue), not shifted
    // past the end by tpad re-basing.
    final latePng = '${dir.path}/late.png';
    final lateExtract = Process.runSync('ffmpeg', [
      '-y',
      '-v',
      'error',
      '-ss',
      '5',
      '-i',
      '${dir.path}/out.mp4.part',
      '-frames:v',
      '1',
      latePng,
    ]);
    expect(lateExtract.exitCode, 0, reason: '${lateExtract.stderr}');
    final lateCodec = await ui.instantiateImageCodec(
      await File(latePng).readAsBytes(),
    );
    final lateFrame = await lateCodec.getNextFrame();
    final lateBytes = await lateFrame.image.toByteData(
      format: ui.ImageByteFormat.rawRgba,
    );
    var blue = 0;
    for (var y = 0; y < lateFrame.image.height; y++) {
      for (var x = 0; x < lateFrame.image.width; x++) {
        final i = (y * lateFrame.image.width + x) * 4;
        if (lateBytes!.getUint8(i + 2) > 150 && lateBytes.getUint8(i) < 80) {
          blue++;
        }
      }
    }
    expect(blue, greaterThan(1000), reason: 'late overlay not visible');
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('ios gateway: no drawtext, thread caps, stall watchdog '
      'cancels once and wedges honestly', () async {
    expect(iosBoundedThreadArgs(['-i', 'a.mp4', '-i', 'b.png', 'out.mp4']), [
      '-filter_threads',
      '2',
      '-filter_complex_threads',
      '2',
      '-threads',
      '2',
      '-i',
      'a.mp4',
      '-threads',
      '2',
      '-i',
      'b.png',
      'out.mp4',
    ]);
    // Native run that never progresses and ignores cancel.
    final bridge = _FakeBridge((id, args, onProgress) {
      return Completer<IosFfmpegResult>().future;
    });
    final gateway = IosMediaGateway(
      bridge: bridge,
      stallTimeout: const Duration(milliseconds: 300),
      cancelGrace: const Duration(milliseconds: 200),
    );
    expect(gateway.supportsDrawtext, isFalse);
    final run = gateway.runExport([
      '-i',
      'a.mp4',
      'out.mp4',
    ], totalDuration: const Duration(seconds: 6));
    await expectLater(
      run.done,
      throwsA(
        isA<Exception>().having(
          (e) => e.toString(),
          'message',
          contains('stalled'),
        ),
      ),
    );
    expect(bridge.cancelled, hasLength(1));
    expect(gateway.isWedged, isTrue);
    // Later calls fail fast with the restart message, not hang.
    await expectLater(
      gateway.probeJson('/m/a.mp4'),
      throwsA(
        isA<Exception>().having(
          (e) => e.toString(),
          'message',
          contains('Restart TongCut'),
        ),
      ),
    );
  });

  test('ios gateway: progressing export completes, no cancel', () async {
    final bridge = _FakeBridge((id, args, onProgress) async {
      onProgress?.call(3000000);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      onProgress?.call(6000000);
      return IosFfmpegResult(exitCode: 0, stdout: Uint8List(0), stderr: '');
    });
    final gateway = IosMediaGateway(
      bridge: bridge,
      stallTimeout: const Duration(seconds: 5),
    );
    final progress = <double>[];
    final code = await gateway
        .runExport(
          ['-i', 'a.mp4', 'out.mp4'],
          totalDuration: const Duration(seconds: 6),
          onProgress: progress.add,
        )
        .done;
    expect(code, 0);
    expect(progress.last, 1.0);
    expect(bridge.cancelled, isEmpty);
    // Thread caps reached the native args.
    expect(bridge.runs.single, contains('-filter_complex_threads'));
  });

  test('ios gateway: VideoToolbox allow_sw fallback inserted '
      'once, after the encoder selection (K2)', () {
    expect(
      iosVideoToolboxArgs([
        '-i',
        'a.mp4',
        '-c:v',
        'h264_videotoolbox',
        '-b:v',
        '5000k',
        'out.mp4',
      ]),
      [
        '-i',
        'a.mp4',
        '-c:v',
        'h264_videotoolbox',
        '-allow_sw',
        '1',
        '-b:v',
        '5000k',
        'out.mp4',
      ],
    );
    expect(iosVideoToolboxArgs(['-c:v', 'hevc_videotoolbox', 'out.mp4']), [
      '-c:v',
      'hevc_videotoolbox',
      '-allow_sw',
      '1',
      'out.mp4',
    ]);
    // Never duplicated, never added to non-VideoToolbox runs.
    final already = ['-c:v', 'h264_videotoolbox', '-allow_sw', '1', 'o.mp4'];
    expect(iosVideoToolboxArgs(already), already);
    expect(iosVideoToolboxArgs(['-i', 'a.mp4', '-c:a', 'aac', 'out.m4a']), [
      '-i',
      'a.mp4',
      '-c:a',
      'aac',
      'out.m4a',
    ]);
  });

  test('ios gateway: non-advancing progress does not reset the '
      'stall watchdog (K2 overall=0.0 hang)', () async {
    Timer? timer;
    final bridge = _FakeBridge((id, args, onProgress) {
      // FFmpeg progress blocks keep arriving, out_time stuck
      // at 0: the PR #163 simulator shape. The old watchdog
      // reset on every callback and never fired.
      timer = Timer.periodic(const Duration(milliseconds: 50), (_) {
        onProgress?.call(0);
      });
      return Completer<IosFfmpegResult>().future;
    });
    addTearDown(() => timer?.cancel());
    final gateway = IosMediaGateway(
      bridge: bridge,
      stallTimeout: const Duration(milliseconds: 300),
      cancelGrace: const Duration(milliseconds: 100),
    );
    final run = gateway.runExport([
      '-i',
      'a.mp4',
      '-c:v',
      'h264_videotoolbox',
      'out.mp4',
    ], totalDuration: const Duration(seconds: 5));
    await expectLater(
      run.done,
      throwsA(
        isA<Exception>().having(
          (e) => e.toString(),
          'message',
          allOf(contains('did not advance'), contains('max out_time 0.00s')),
        ),
      ),
    );
    expect(bridge.cancelled, hasLength(1));
    // The native args carried the allow_sw fallback.
    final exportArgs = bridge.runs.single;
    final encoderAt = exportArgs.indexOf('h264_videotoolbox');
    expect(exportArgs.sublist(encoderAt, encoderAt + 3), [
      'h264_videotoolbox',
      '-allow_sw',
      '1',
    ]);
  });

  test('ios gateway: advancing progress resets the stall '
      'watchdog (K2)', () async {
    final bridge = _FakeBridge((id, args, onProgress) async {
      // Advance 1s of out_time every 100ms for 600ms total:
      // longer than the 300ms stall window, never stalled.
      for (var i = 1; i <= 6; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        onProgress?.call(i * 1000000);
      }
      return IosFfmpegResult(exitCode: 0, stdout: Uint8List(0), stderr: '');
    });
    final gateway = IosMediaGateway(
      bridge: bridge,
      stallTimeout: const Duration(milliseconds: 300),
      cancelGrace: const Duration(milliseconds: 100),
    );
    final code = await gateway.runExport([
      '-i',
      'a.mp4',
      '-c:v',
      'h264_videotoolbox',
      'out.mp4',
    ], totalDuration: const Duration(seconds: 6)).done;
    expect(code, 0);
    expect(bridge.cancelled, isEmpty);
  });

  test('ios gateway: export jumps queued background runs, '
      'zero-duration decode stays background (K2)', () async {
    final gate = Completer<void>();
    final order = <String>[];
    final bridge = _FakeBridge((id, args, onProgress) async {
      final joined = args.join(' ');
      final label = joined.contains('block-a')
          ? 'probe-a'
          : joined.contains('probe-b')
          ? 'probe-b'
          : joined.contains('waveform.pcm')
          ? 'waveform'
          : 'export';
      order.add(label);
      if (label == 'probe-a') await gate.future;
      return IosFfmpegResult(
        exitCode: 0,
        stdout: Uint8List.fromList(utf8.encode(_probeJson())),
        stderr: '',
      );
    });
    final gateway = IosMediaGateway(bridge: bridge);
    // probe-a starts and blocks; probe-b + waveform queue as
    // background; the export must run before both.
    final probeA = gateway.probeJson('/m/block-a.mp4');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    final probeB = gateway.probeJson('/m/probe-b.mp4');
    final waveform = gateway.runExport([
      '-i',
      '/m/a.mp4',
      '-map',
      '0:a:0',
      '/tmp/waveform.pcm',
    ], totalDuration: Duration.zero).done;
    final export = gateway.runExport([
      '-i',
      '/m/a.mp4',
      '-c:v',
      'h264_videotoolbox',
      '/tmp/out.mp4',
    ], totalDuration: const Duration(seconds: 5)).done;
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(order, ['probe-a']);
    gate.complete();
    await Future.wait([probeA, probeB, waveform, export]);
    expect(order, ['probe-a', 'export', 'probe-b', 'waveform']);
  });

  test('planner: shape-sticker loop input is CFR at project '
      'fps (K2)', () async {
    final dir = await Directory.systemTemp.createTemp('slice-k2-');
    addTearDown(() => dir.delete(recursive: true));
    final shapePng = File('${dir.path}/burst.png')
      ..writeAsBytesSync([0x89, 0x50, 0x4E, 0x47]);
    final now = DateTime.utc(2026);
    final project = core.Project(
      id: 'slice-k2',
      name: 'Slice K2 shape',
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
                label: 'base1',
              ),
            ],
          ),
          core.Track(
            id: 's',
            type: core.TrackType.sticker,
            name: 'Stickers',
            clips: [
              core.Clip(
                id: 'shape1',
                start: const Duration(milliseconds: 2800),
                duration: const Duration(seconds: 1),
                label: 'burst',
                properties: const {
                  'stickerId': 'shape-burst',
                  'stickerShapeId': 'burst',
                  'stickerSizeFraction': 0.27,
                  'textX': 0.35,
                  'textY': 0.3,
                },
              ),
            ],
          ),
        ],
      ),
      createdAt: now,
      modifiedAt: now,
    );
    final plan = planExport(
      project: project,
      bin: {'base': _asset('base', '/m/base.mp4')},
      preset: _preset(),
      tempOutputPath: '/tmp/slice-k2.mp4.part',
      stickerPngPaths: {'shape1': shapePng.path},
      textBurnInMode: TextBurnInMode.prerenderedOverlay,
      textOverlayDir: '/tmp/slice-k2-text',
    );
    final pngAt = plan.args.indexOf(shapePng.path);
    expect(pngAt, greaterThan(0));
    expect(plan.args.sublist(pngAt - 7, pngAt - 1), [
      '-loop',
      '1',
      '-t',
      '1',
      '-framerate',
      '30',
    ]);
    // -i immediately precedes the PNG path.
    expect(plan.args[pngAt - 1], '-i');
  });

  test('beauty eligibility: Intel Mac labelled unavailable', () {
    final intel = beautyPlatformEligibility(
      platform: BeautyPlatform.macos,
      macosMajorVersion: 14,
      macosAppleSilicon: false,
    );
    expect(intel.eligible, isFalse);
    expect(intel.reason, contains('Intel Macs'));
    expect(intel.reason, contains('Editing and export still work'));
    final silicon = beautyPlatformEligibility(
      platform: BeautyPlatform.macos,
      macosMajorVersion: 14,
      macosAppleSilicon: true,
    );
    expect(silicon.eligible, isTrue);
  });
}
