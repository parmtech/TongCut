import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tongcut/editor/export_planner.dart';
import 'package:tongcut/editor/media_gateway.dart';
import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_export/tongcut_export.dart';
import 'package:tongcut_media/tongcut_media.dart' as media;

/// J1 multi-track compositing: overlay video + text + audio mix in
/// the export planner, LGPL filter chain (colorbalance/curves/hue,
/// gblur, nlmeans — never GPL eq/boxblur/hqdn3d), preview-layer
/// parity, and a real-FFmpeg synthetic export verified with
/// ffprobe + raw frame pixels + audio level.
String _probeJson({required bool video, required bool audio}) => jsonEncode({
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
        'duration': '4.000000',
        'disposition': {'attached_pic': 0},
      },
    if (audio)
      {
        'index': video ? 1 : 0,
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

media.ProbedMediaAsset _asset(
  String id,
  String uri, {
  bool video = true,
  bool audio = true,
}) => media.FfprobeParser.parseAsset(
  _probeJson(video: video, audio: audio),
  id: id,
  uri: uri,
  importedAt: DateTime.utc(2026),
);

core.Project _project() {
  final now = DateTime.utc(2026);
  return core.Project(
    id: 'j1',
    name: 'J1 compositing',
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
              duration: const Duration(seconds: 4),
              mediaId: 'base',
              label: 'Base',
              properties: const {'filter': 'vivid', 'blurSigma': 1.5},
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
              label: 'PiP',
              baseValues: const {
                core.KeyframeProperty.scale: 0.5,
                core.KeyframeProperty.positionX: 0.25,
                core.KeyframeProperty.positionY: -0.25,
                core.KeyframeProperty.opacity: 0.9,
              },
              properties: const {'denoise': 2},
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
              start: const Duration(seconds: 1),
              duration: const Duration(seconds: 2),
              label: 'Title',
              text: 'TongCut J1',
              properties: const {'textX': 0.05, 'textY': 0.8},
            ),
          ],
        ),
        core.Track(
          id: 'a',
          type: core.TrackType.audio,
          name: 'Music',
          clips: [
            core.Clip(
              id: 'au1',
              start: const Duration(seconds: 1),
              duration: const Duration(seconds: 3),
              mediaId: 'music',
              label: 'Music',
              baseValues: const {core.KeyframeProperty.volume: 0.5},
              properties: const {'fadeInMs': 200, 'fadeOutMs': 300},
            ),
          ],
        ),
        core.Track(
          id: 'fx',
          type: core.TrackType.effect,
          name: 'Effect',
          clips: [
            core.Clip(
              id: 'fx1',
              start: Duration.zero,
              duration: const Duration(seconds: 1),
              label: 'Glow',
            ),
          ],
        ),
        core.Track(
          id: 'h',
          type: core.TrackType.overlay,
          name: 'Hidden',
          hidden: true,
          clips: [
            core.Clip(
              id: 'h1',
              start: Duration.zero,
              duration: const Duration(seconds: 1),
              mediaId: 'ov',
              label: 'Hidden PiP',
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
  id: 'j1-test',
  label: '320x240',
  size: PlatformSize.landscape169,
  fps: 30,
  widthOverride: 320,
  heightOverride: 240,
);

/// H.264 encoder available on this host, LGPL first. The pinned
/// LGPL build has libopenh264; distro CI FFmpeg may only have
/// libx264. Either proves the compositing graph; the LGPL-encoder
/// proof is the local LGPL-build run recorded in docs/STATUS.md.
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
  test('planner composites overlay + text + audio, LGPL filters only', () {
    final bin = {
      'base': _asset('base', '/media/base.mp4'),
      'ov': _asset('ov', '/media/ov.mp4'),
      'music': _asset('music', '/media/music.mp4', video: false),
    };
    final plan = planExport(
      project: _project(),
      bin: bin,
      preset: _preset(),
      tempOutputPath: '/tmp/j1.mp4.part',
    );
    final graph = plan.args[plan.args.indexOf('-filter_complex') + 1];
    // Compositing structure.
    expect(graph, contains('concat=n=1:v=1:a=1[vbase][abase]'));
    expect(graph, contains('overlay=x=(main_w-overlay_w)/2+80'));
    expect(graph, contains("enable='between(t,1,3)'"));
    expect(graph, contains("drawtext=text='TongCut J1'"));
    expect(graph, contains('amix=inputs=3')); // base + overlay + music
    expect(graph, contains('adelay=1000|1000'));
    expect(graph, contains('afade=t=in'));
    expect(graph, contains('volume=0.5'));
    // LGPL colour/blur/denoise chain, never GPL names.
    expect(graph, contains('colorbalance='));
    expect(graph, contains('curves='));
    expect(graph, contains('gblur=sigma=1.5'));
    expect(graph, contains('nlmeans=s=2'));
    for (final gpl in ['eq=', 'boxblur', 'hqdn3d']) {
      expect(graph, isNot(contains(gpl)), reason: 'GPL filter $gpl emitted');
    }
    expect(plan.compositedClipIds, ['ov1', 'tx1', 'au1']);
    expect(plan.duration, const Duration(seconds: 4));
    // Honest warnings: the fx clip names no known effect (L1
    // composites known effect-range clips; unknown ones warn
    // per clip) + hidden track, nothing else dropped.
    expect(plan.warnings.join(' '), contains('unknown effect'));
    expect(plan.warnings.join(' '), contains('Hidden track'));
    expect(plan.graphHashes, hasLength(1));
  });

  test('preview layers match export compositing at the playhead', () {
    final project = _project();
    final at2 = previewLayersAt(project, const Duration(seconds: 2));
    expect(at2.map((l) => l.kind), ['base', 'overlay', 'text', 'audio']);
    expect(at2.map((l) => l.clipId), ['base1', 'ov1', 'tx1', 'au1']);
    final at0 = previewLayersAt(project, Duration.zero);
    // L1: the effect-range clip at t=0 is listed as a layer too.
    expect(at0.map((l) => l.kind), ['base', 'effect']);
  });

  test('muted/solo audio rules reach the mix', () {
    final project = _project();
    final tracks = [
      for (final t in project.timeline.tracks)
        if (t.id == 'a') t.copyWith(muted: true) else t,
    ];
    final muted = project.copyWith(timeline: core.Timeline(tracks: tracks));
    final bin = {
      'base': _asset('base', '/media/base.mp4'),
      'ov': _asset('ov', '/media/ov.mp4'),
      'music': _asset('music', '/media/music.mp4', video: false),
    };
    final plan = planExport(
      project: muted,
      bin: bin,
      preset: _preset(),
      tempOutputPath: '/tmp/j1.mp4.part',
    );
    expect(plan.compositedClipIds, isNot(contains('au1')));
    expect(plan.warnings.join(' '), contains('muted'));
    final graph = plan.args[plan.args.indexOf('-filter_complex') + 1];
    expect(graph, contains('amix=inputs=2')); // base + overlay audio
  });

  test(
    'synthetic base+overlay+text+music export (real FFmpeg, ffprobe)',
    () async {
      final dir = await Directory.systemTemp.createTemp('tongcut-j1');
      addTearDown(() => dir.delete(recursive: true));
      Future<void> gen(List<String> args) async {
        final r = await Process.run('ffmpeg', ['-y', '-v', 'error', ...args]);
        expect(r.exitCode, 0, reason: '${r.stderr}');
      }

      // Base: red video + 440 Hz tone. Overlay: green + 880 Hz.
      // Music: 660 Hz audio-only.
      await gen([
        '-f',
        'lavfi',
        '-i',
        'color=c=red:s=320x240:r=30:d=4',
        '-f',
        'lavfi',
        '-i',
        'sine=frequency=440:sample_rate=48000:d=4',
        '-c:v',
        _h264Encoder()!,
        '-pix_fmt',
        'yuv420p',
        '-c:a',
        'aac',
        '-shortest',
        '${dir.path}/base.mp4',
      ]);
      await gen([
        '-f',
        'lavfi',
        '-i',
        'color=c=green:s=320x240:r=30:d=4',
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
      await gen([
        '-f',
        'lavfi',
        '-i',
        'sine=frequency=660:sample_rate=48000:d=4',
        '-c:a',
        'aac',
        '${dir.path}/music.mp4',
      ]);

      final gateway = ProcessMediaGateway();
      Future<media.ProbedMediaAsset> probe(String id, String path) async =>
          media.FfprobeParser.parseAsset(
            await gateway.probeJson(path),
            id: id,
            uri: path,
            importedAt: DateTime.utc(2026),
          );
      final bin = {
        'base': await probe('base', '${dir.path}/base.mp4'),
        'ov': await probe('ov', '${dir.path}/ov.mp4'),
        'music': await probe('music', '${dir.path}/music.mp4'),
      };
      // No blur on the base here: pixel checks want clean colours.
      final project = _project();
      final tracks = [
        for (final t in project.timeline.tracks)
          if (t.id == 'v')
            t.copyWith(clips: [t.clips.single.copyWith(properties: const {})])
          else if (t.id == 'o')
            t.copyWith(
              clips: [
                t.clips.single.copyWith(
                  properties: const {},
                  baseValues: const {
                    core.KeyframeProperty.scale: 0.5,
                    core.KeyframeProperty.positionX: 0.25,
                    core.KeyframeProperty.positionY: -0.25,
                  },
                ),
              ],
            )
          else
            t,
      ];
      // drawtext needs a real font file on hosts without a working
      // fontconfig default (e.g. the pinned LGPL build); the app
      // will bundle its own font (STATUS asset-pack item).
      const fontCandidates = [
        '/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf',
        '/usr/share/fonts/truetype/noto/NotoSans-Regular.ttf',
        '/System/Library/Fonts/Helvetica.ttc',
      ];
      final font = fontCandidates.where((f) => File(f).existsSync());
      final withFont = [
        for (final t in tracks)
          if (t.id == 't' && font.isNotEmpty)
            t.copyWith(
              clips: [
                t.clips.single.copyWith(
                  properties: {
                    'textX': 0.05,
                    'textY': 0.8,
                    'fontFile': font.first,
                  },
                ),
              ],
            )
          else
            t,
      ];
      final clean = project.copyWith(timeline: core.Timeline(tracks: withFont));
      final out = '${dir.path}/out.mp4';
      final plan = planExport(
        project: clean,
        bin: bin,
        preset: _preset(),
        tempOutputPath: out,
        videoEncoder: _h264Encoder(),
      );
      final run = await Process.run('ffmpeg', plan.args);
      expect(run.exitCode, 0, reason: '${run.stderr}');
      expect(File(out).lengthSync(), greaterThan(10000));

      final probeOut = media.FfprobeParser.parse(await gateway.probeJson(out));
      expect(probeOut.displayWidth, 320);
      expect(probeOut.displayHeight, 240);
      expect(probeOut.hasAudio, isTrue);
      expect(probeOut.duration!.inMicroseconds / 1e6, closeTo(4.0, 0.3));

      // Frame at 2s: overlay (green, top-right PiP) over base (red),
      // white text pixels near the bottom. PNG via image2 + dart:ui
      // decode (rawvideo muxer absent from the LGPL build).
      Future<List<int>> frameRgba(String ss) async {
        final r = await Process.run('ffmpeg', [
          '-v',
          'error',
          '-ss',
          ss,
          '-i',
          out,
          '-frames:v',
          '1',
          '-f',
          'image2',
          '-vcodec',
          'png',
          '-',
        ], stdoutEncoding: null);
        expect(r.exitCode, 0, reason: '${r.stderr}');
        final codec = await ui.instantiateImageCodec(
          Uint8List.fromList(r.stdout as List<int>),
        );
        final frame = await codec.getNextFrame();
        final data = await frame.image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        );
        expect(frame.image.width, 320);
        expect(frame.image.height, 240);
        return data!.buffer.asUint8List();
      }

      final px = await frameRgba('2');
      List<int> at(int x, int y) {
        final i = (y * 320 + x) * 4;
        return [px[i], px[i + 1], px[i + 2]];
      }

      final basePx = at(10, 120); // left middle: base red
      expect(basePx[0], greaterThan(150), reason: 'base red $basePx');
      expect(basePx[1], lessThan(90));
      final ovPx = at(240, 60); // PiP centre: overlay green
      expect(ovPx[1], greaterThan(120), reason: 'overlay green $ovPx');
      expect(ovPx[0], lessThan(110));
      // Text: some near-white pixels in the bottom band at 2s.
      var white = 0;
      for (var y = 180; y < 240; y++) {
        for (var x = 0; x < 320; x++) {
          final p = at(x, y);
          if (p[0] > 200 && p[1] > 200 && p[2] > 200) white++;
        }
      }
      expect(white, greaterThan(20), reason: 'drawtext pixels present');
      // Frame at 0.5s: no overlay yet (top-right stays red).
      final epx = await frameRgba('0.5');
      final ei = (60 * 320 + 240) * 4;
      expect(epx[ei], greaterThan(150), reason: 'no overlay before 1s');
      expect(epx[ei + 1], lessThan(90));

      // Audio mix level at 2-3s (base+overlay+music) vs 0-0.9s
      // (base only): mixed segment must be louder. RMS computed
      // from raw PCM in Dart (volumedetect is absent from the
      // pinned LGPL build's filter allowlist).
      Future<double> rmsDb(String ss, String t) async {
        final r = await Process.run('ffmpeg', [
          '-v',
          'error',
          '-ss',
          ss,
          '-t',
          t,
          '-i',
          out,
          '-ac',
          '1',
          '-ar',
          '48000',
          '-c:a',
          'pcm_s16le',
          '-f',
          'wav',
          '-',
        ], stdoutEncoding: null);
        expect(r.exitCode, 0, reason: '${r.stderr}');
        final bytes = r.stdout as List<int>;
        // Skip the WAV header: samples start after the data chunk.
        var offset = 44;
        for (var i = 0; i + 8 < bytes.length; i++) {
          if (bytes[i] == 0x64 && // d
              bytes[i + 1] == 0x61 && // a
              bytes[i + 2] == 0x74 && // t
              bytes[i + 3] == 0x61) {
            offset = i + 8;
            break;
          }
        }
        var sumSq = 0.0;
        final n = (bytes.length - offset) ~/ 2;
        for (var i = 0; i < n; i++) {
          var v = bytes[offset + 2 * i] | (bytes[offset + 2 * i + 1] << 8);
          if (v >= 32768) v -= 65536;
          sumSq += (v / 32768) * (v / 32768);
        }
        final rms = n == 0 ? 0.0 : (sumSq / n);
        return rms <= 0 ? -99 : 10 * math.log(rms) / math.ln10;
      }

      final solo = await rmsDb('0', '0.9');
      final mixed = await rmsDb('2', '1');
      expect(
        mixed,
        greaterThan(solo + 1),
        reason: 'mix $mixed dB vs base-only $solo dB',
      );
    },
    skip: _h264Encoder() != null
        ? false
        : 'ffmpeg with an H.264 encoder/ffprobe not on PATH',
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
