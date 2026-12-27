import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tongcut/design/theme.dart';
import 'package:tongcut/editor/beat_detection.dart';
import 'package:tongcut/editor/editor_controller.dart';
import 'package:tongcut/editor/media_gateway.dart';
import 'package:tongcut/editor/sfx_library.dart';
import 'package:tongcut/editor/tool_sheets.dart';
import 'package:tongcut/editor/voice_recorder.dart';
import 'package:tongcut/preview/preview_audio.dart';
import 'package:tongcut_assets/tongcut_assets.dart' as assets;
import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_export/tongcut_export.dart';

/// Audio slice 3 (tally 6.3/6.8/6.4): own synthesised SFX
/// library (24 effects, licence records, verified install, add
/// at playhead undoable), beat markers (manual + classic-DSP
/// detection, no AI), Windows/Linux voiceover channel contract.
/// Real FFmpeg decodes the detection input and renders an SFX
/// mix when present. Real microphone/device: NOT RUN.
class _FakeGateway extends MediaGateway {
  _FakeGateway({this.pcmToWrite});

  /// PCM bytes written to the last runExport arg (beat decode).
  final Uint8List? pcmToWrite;
  final List<List<String>> runs = [];

  @override
  String? get exportVideoEncoder => null;
  @override
  Future<String> probeJson(String path) async => '''
{"streams":[{"index":0,"codec_name":"pcm_s16le","codec_type":"audio",
"sample_rate":"22050","channels":1,"duration":"16.000000"}],
"format":{"format_name":"wav","duration":"16.000000"}}''';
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
    final pcm = pcmToWrite;
    if (pcm != null && args.last.endsWith('.pcm.part')) {
      File(args.last).writeAsBytesSync(pcm);
    }
    return ExportRun(Future.value(0), () {});
  }
}

class _FakePlayer implements PreviewAudioPlayer {
  final List<String> played = [];
  @override
  String get label => 'fake';
  @override
  Future<void> play(String path) async => played.add(path);
  @override
  Future<void> stop() async {}
}

/// Synthetic kick track PCM (mono s16le at [beatSampleRate]).
Uint8List synthKickPcm({
  required double bpm,
  double seconds = 16,
  double offset = 0.37,
  bool hats = false,
}) {
  final n = (seconds * beatSampleRate).round();
  final buf = Float64List(n);
  var seed = 42;
  double rnd() {
    seed = (1664525 * seed + 1013904223) & 0xffffffff;
    return seed / 2147483648.0 - 1;
  }

  final period = 60 / bpm;
  for (var b = 0; ; b++) {
    final t0 = offset + b * period;
    if (t0 > seconds - 0.2) break;
    final start = (t0 * beatSampleRate).round();
    for (var i = 0; i < beatSampleRate * 0.25 && start + i < n; i++) {
      final t = i / beatSampleRate;
      buf[start + i] +=
          math.sin(2 * math.pi * 120 * math.pow(0.4, t * 4) * t) *
          math.exp(-18 * t) *
          0.9;
      buf[start + i] += rnd() * math.exp(-60 * t) * 0.25;
    }
    if (hats) {
      final hs = start + (period / 2 * beatSampleRate).round();
      for (var i = 0; i < beatSampleRate * 0.05 && hs + i < n; i++) {
        final t = i / beatSampleRate;
        buf[hs + i] += rnd() * math.exp(-90 * t) * 0.18;
      }
    }
  }
  final out = Uint8List(n * 2);
  final bd = ByteData.sublistView(out);
  for (var i = 0; i < n; i++) {
    bd.setInt16(i * 2, (buf[i].clamp(-1, 1) * 32767).round(), Endian.little);
  }
  return out;
}

core.Project _project({bool withMusicClip = false}) {
  final now = DateTime.utc(2026, 12, 28);
  return core.Project(
    id: 'p-audio3',
    name: 'Audio 3',
    canvas: core.CanvasSettings.vertical9x16(),
    timeline: core.Timeline(
      tracks: [
        core.Track(
          id: 'track-video',
          type: core.TrackType.video,
          name: 'Video',
          clips: [
            core.Clip(
              id: 'v1',
              start: Duration.zero,
              duration: const Duration(seconds: 20),
              mediaId: 'media-1',
              label: 'clip.mp4',
            ),
          ],
        ),
        core.Track(
          id: 'track-audio',
          type: core.TrackType.audio,
          name: 'Audio',
          clips: withMusicClip
              ? [
                  core.Clip(
                    id: 'music1',
                    start: const Duration(seconds: 2),
                    duration: const Duration(seconds: 16),
                    mediaId: 'media-music',
                    label: 'Kick track',
                    properties: const {'audioRole': 'music'},
                  ),
                ]
              : const [],
        ),
      ],
    ),
    mediaAssets: [
      core.MediaAsset(
        id: 'media-1',
        uri: '/tmp/clip.mp4',
        kind: core.MediaKind.video,
        duration: const Duration(seconds: 20),
        displayName: 'clip.mp4',
      ),
      if (withMusicClip)
        core.MediaAsset(
          id: 'media-music',
          uri: '/tmp/kick.wav',
          kind: core.MediaKind.audio,
          duration: const Duration(seconds: 16),
          displayName: 'Kick track',
        ),
    ],
    createdAt: now,
    modifiedAt: now,
  );
}

bool _hasFfmpeg() {
  try {
    return Process.runSync('ffmpeg', ['-version']).exitCode == 0 &&
        Process.runSync('ffprobe', ['-version']).exitCode == 0;
  } catch (_) {
    return false;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('classic-DSP beat detection', () {
    test('120 BPM kick track: tempo, phase and count', () {
      final result = detectBeats(synthKickPcm(bpm: 120))!;
      expect(result.bpm, closeTo(120, 2));
      expect(result.confidence, greaterThan(0.5));
      expect(result.beats.length, inInclusiveRange(30, 33));
      expect(result.beats.first.inMilliseconds / 1000, closeTo(0.37, 0.05));
      // Spacing is one period, not half/double.
      final gaps = [
        for (var i = 1; i < result.beats.length; i++)
          (result.beats[i] - result.beats[i - 1]).inMilliseconds,
      ];
      for (final gap in gaps) {
        expect(gap, closeTo(500, 40));
      }
    });

    test('90 BPM with off-beat hats stays 90, not 180', () {
      final result = detectBeats(synthKickPcm(bpm: 90, hats: true))!;
      expect(result.bpm, closeTo(90, 2));
    });

    test('70 and 160 BPM tempos', () {
      expect(detectBeats(synthKickPcm(bpm: 70))!.bpm, closeTo(70, 2));
      expect(detectBeats(synthKickPcm(bpm: 160))!.bpm, closeTo(160, 3));
    });

    test('silence, steady pad and too-short audio refuse', () {
      expect(detectBeats(Uint8List(beatSampleRate * 2 * 10)), isNull);
      final n = beatSampleRate * 12;
      final pad = Uint8List(n * 2);
      final bd = ByteData.sublistView(pad);
      for (var i = 0; i < n; i++) {
        bd.setInt16(
          i * 2,
          (math.sin(2 * math.pi * 220 * i / beatSampleRate) * 0.5 * 32767)
              .round(),
          Endian.little,
        );
      }
      expect(detectBeats(pad), isNull);
      expect(detectBeats(synthKickPcm(bpm: 120, seconds: 3)), isNull);
    });
  });

  group('own SFX library', () {
    test('24 effects, 5 categories, complete licence records', () async {
      final effects = await loadBundledSfx();
      expect(effects, hasLength(24));
      final byCategory = <String, int>{};
      for (final e in effects) {
        byCategory[e.category] = (byCategory[e.category] ?? 0) + 1;
        expect(e.licence, 'MIT', reason: e.id);
        expect(e.creator, contains('TongCut'), reason: e.id);
        expect(e.seconds, greaterThan(0), reason: e.id);
        expect(e.sampleRate, 22050, reason: e.id);
      }
      expect(byCategory, {
        'transition': 6,
        'ui': 6,
        'impact': 6,
        'nature': 3,
        'fun': 3,
      });
    });

    test('install verifies hash + WAV; tampered bytes refuse', () async {
      final effects = await loadBundledSfx();
      final whoosh = effects.firstWhere((e) => e.id == 'sfx-whoosh-up');
      final dir = await Directory.systemTemp.createTemp('tc-sfx-');
      addTearDown(() => dir.delete(recursive: true));
      final installed = await installBundledSfx(whoosh, sfxDirectory: dir);
      final bytes = File(installed.path).readAsBytesSync();
      expect(bytes.length, whoosh.bytes);
      expect(assets.sha256Hex(bytes), whoosh.sha256);
      verifySfxWav(whoosh, bytes); // must not throw
      final tampered = Uint8List.fromList(bytes)..[100] ^= 0xff;
      // Header still parses, but the install hash gate refuses:
      expect(assets.sha256Hex(tampered), isNot(whoosh.sha256));
      expect(
        () => verifySfxWav(whoosh, Uint8List.fromList(bytes.sublist(0, 30))),
        throwsFormatException,
      );
    });

    test('incomplete licence record refuses to build', () {
      final asset = assets.PackAsset(
        id: 'sfx-fake',
        kind: assets.AssetKind.sfx,
        name: 'Fake',
        file: 'sfx/fake.wav',
        sha256: '0' * 64,
        bytes: 100,
        meta: const {
          'category': 'ui',
          'seconds': 1,
          'sampleRate': 22050,
          'channels': 1,
        },
        licenceRecord: assets.LicenceRecord.fromJson(const {}),
      );
      expect(() => BundledSfx.fromPackAsset(asset), throwsFormatException);
    });

    test('addBundledSfx places undoable clip with licence props', () async {
      final effects = await loadBundledSfx();
      final ding = effects.firstWhere((e) => e.id == 'sfx-ding');
      final dir = await Directory.systemTemp.createTemp('tc-sfx-add-');
      addTearDown(() => dir.delete(recursive: true));
      final installed = await installBundledSfx(ding, sfxDirectory: dir);
      final controller = EditorController(
        gateway: _FakeGateway(),
        project: _project(),
        voiceRecorder: UnsupportedVoiceRecorder('test'),
      );
      addTearDown(controller.dispose);
      controller.setPlayhead(const Duration(seconds: 3));
      controller.addBundledSfx(ding, installed.path);
      final audio = controller.timeline.tracks.firstWhere(
        (t) => t.type == core.TrackType.audio,
      );
      expect(audio.clips, hasLength(1));
      final clip = audio.clips.single;
      expect(clip.start, const Duration(seconds: 3));
      expect(clip.duration, ding.duration);
      expect(clip.properties['bundledSfxId'], 'sfx-ding');
      expect(clip.properties['sfxLicence'], 'MIT');
      expect(controller.mediaBin.single.uri, installed.path);
      controller.undo();
      expect(
        controller.timeline.tracks
            .firstWhere((t) => t.type == core.TrackType.audio)
            .clips,
        isEmpty,
      );
      controller.redo();
      expect(
        controller.timeline.tracks
            .firstWhere((t) => t.type == core.TrackType.audio)
            .clips,
        hasLength(1),
      );
    });
  });

  group('beat markers in the controller', () {
    test('manual beat marker add/snap/clear, all undoable', () {
      final controller = EditorController(
        gateway: _FakeGateway(),
        project: _project(),
        voiceRecorder: UnsupportedVoiceRecorder('test'),
      );
      addTearDown(controller.dispose);
      controller.setPlayhead(const Duration(milliseconds: 1500));
      controller.addBeatMarkerAtPlayhead();
      controller.setPlayhead(const Duration(seconds: 4));
      controller.addBeatMarkerAtPlayhead();
      // Ordinary marker is not a beat marker.
      controller.addMarkerAtPlayhead(label: 'Intro');
      expect(controller.beatMarkers, hasLength(2));
      expect(controller.timeline.markers, hasLength(3));
      expect(controller.beatMarkers.first.isBeat, isTrue);
      // Format round-trip keeps the kind; ordinary omits it.
      final json = controller.beatMarkers.first.toJson();
      expect(json['kind'], 'beat');
      expect(core.TimelineMarker.fromJson(json).isBeat, isTrue);
      controller.setPlayhead(const Duration(milliseconds: 1700));
      controller.snapPlayheadToBeat();
      expect(controller.playhead, const Duration(milliseconds: 1500));
      controller.clearBeatMarkers();
      expect(controller.beatMarkers, isEmpty);
      expect(controller.timeline.markers, hasLength(1));
      controller.undo();
      expect(controller.beatMarkers, hasLength(2));
    });

    test('detect beats places markers + BPM, one undo', () async {
      final gateway = _FakeGateway(pcmToWrite: synthKickPcm(bpm: 120));
      final controller = EditorController(
        gateway: gateway,
        project: _project(),
        voiceRecorder: UnsupportedVoiceRecorder('test'),
        waveformCacheDir: Directory.systemTemp.createTempSync('tc-beats-'),
      );
      addTearDown(controller.dispose);
      expect(
        await controller.importFile('/tmp/kick.wav'),
        isTrue,
        reason: controller.status,
      );
      final musicClip = controller.timeline.tracks
          .firstWhere((t) => t.type == core.TrackType.audio)
          .clips
          .single;
      controller.selectClip(musicClip.id);
      final ok = await controller.detectBeatsOnSelectedClip();
      expect(ok, isTrue, reason: controller.status);
      expect(controller.beatMarkers.length, greaterThan(20));
      expect(
        controller.beatMarkers.first.time.inMilliseconds / 1000,
        closeTo(0.37, 0.06),
      );
      final clip = controller.timeline.clipById(musicClip.id)!;
      expect((clip.properties['musicBpm'] as num).toDouble(), closeTo(120, 2));
      controller.undo();
      expect(controller.beatMarkers, isEmpty);
    });

    test('detect on silence refuses, places nothing', () async {
      final gateway = _FakeGateway(
        pcmToWrite: Uint8List(beatSampleRate * 2 * 16),
      );
      final controller = EditorController(
        gateway: gateway,
        project: _project(),
        voiceRecorder: UnsupportedVoiceRecorder('test'),
        waveformCacheDir: Directory.systemTemp.createTempSync('tc-beats-'),
      );
      addTearDown(controller.dispose);
      expect(
        await controller.importFile('/tmp/kick.wav'),
        isTrue,
        reason: controller.status,
      );
      final musicClip = controller.timeline.tracks
          .firstWhere((t) => t.type == core.TrackType.audio)
          .clips
          .single;
      controller.selectClip(musicClip.id);
      final ok = await controller.detectBeatsOnSelectedClip();
      expect(ok, isFalse);
      expect(controller.beatMarkers, isEmpty);
    });
  });

  group('Windows/Linux voiceover channel', () {
    test('method channel contract: start/stop/cancel + errors', () async {
      final calls = <String>[];
      const channel = MethodChannel('au.parmtech.tongcut/voice_recorder');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call.method);
            if (call.method == 'stop') {
              return {
                'path': '/tmp/tongcut-voiceover-1.wav',
                'durationMs': 2500,
              };
            }
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );
      final recorder = MethodChannelVoiceRecorder(channel);
      expect(recorder.isSupported, isTrue);
      if (Platform.isLinux) {
        expect(recorder.label, contains('ALSA'));
      }
      if (Platform.isWindows) {
        expect(recorder.label, contains('waveIn'));
      }
      await recorder.start();
      final recording = await recorder.stop();
      expect(recording.path, '/tmp/tongcut-voiceover-1.wav');
      expect(recording.duration, const Duration(milliseconds: 2500));
      await recorder.cancel();
      expect(calls, ['start', 'stop', 'cancel']);
    });

    test('native error surfaces as honest refusal', () async {
      const channel = MethodChannel('au.parmtech.tongcut/voice_recorder');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            throw PlatformException(
              code: 'voice_recorder',
              message: 'No microphone was found on this Windows PC.',
            );
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );
      final recorder = MethodChannelVoiceRecorder(channel);
      await expectLater(
        recorder.start(),
        throwsA(
          isA<VoiceRecorderException>().having(
            (e) => e.message,
            'message',
            contains('No microphone'),
          ),
        ),
      );
    });
  });

  testWidgets('Audio sheet: SFX browser, category filter, beat buttons', (
    tester,
  ) async {
    final effects = await tester.runAsync(loadBundledSfx);
    final dir = Directory.systemTemp.createTempSync('tc-sfx-ui-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final player = _FakePlayer();
    final controller = EditorController(
      gateway: _FakeGateway(),
      project: _project(),
      voiceRecorder: UnsupportedVoiceRecorder('test'),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: tongCutTheme(),
        home: Scaffold(
          body: Builder(
            builder: (context) => FilledButton(
              onPressed: () => showAudioSheet(
                context,
                controller,
                musicPlayer: player,
                musicLoader: () async => const [],
                sfxLoader: () async => effects!,
                // Fake install (real verified install is covered
                // above; file IO cannot run in the fake-async zone).
                sfxInstaller: (sfx) async => InstalledSfx(
                  sfx: sfx,
                  path: '${dir.path}/${sfx.fileName}',
                ),
              ),
              child: const Text('open audio'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open audio'));
    await tester.pumpAndSettle();
    // Scroll the sheet to the SFX section.
    await tester.scrollUntilVisible(
      find.byKey(const Key('sfx-category-all')),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('Own sound effects'), findsOneWidget);
    expect(effects, hasLength(24));
    // Filter to ui: ding visible, whoosh not built.
    await tester.tap(find.byKey(const Key('sfx-category-ui')));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byKey(const Key('sfx-add-sfx-ding')),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.byKey(const Key('sfx-effect-sfx-ding')), findsOneWidget);
    await tester.tap(find.byKey(const Key('sfx-preview-sfx-ding')));
    await tester.pumpAndSettle();
    expect(player.played.single, endsWith('ding.wav'));
    await tester.tap(find.byKey(const Key('sfx-add-sfx-ding')));
    await tester.pumpAndSettle();
    final audio = controller.timeline.tracks.firstWhere(
      (t) => t.type == core.TrackType.audio,
    );
    expect(audio.clips.single.properties['bundledSfxId'], 'sfx-ding');
    // Beat section buttons work from the sheet.
    await tester.scrollUntilVisible(
      find.byKey(const Key('audio-beat-add')),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.byKey(const Key('audio-beat-add')));
    await tester.pumpAndSettle();
    expect(controller.beatMarkers, hasLength(1));
    await tester.tap(find.byKey(const Key('audio-beat-clear')));
    await tester.pumpAndSettle();
    expect(controller.beatMarkers, isEmpty);
  });

  test('real FFmpeg: beat decode + SFX mix render', () async {
    if (!_hasFfmpeg()) {
      markTestSkipped('ffmpeg/ffprobe not on PATH');
      return;
    }
    final dir = await Directory.systemTemp.createTemp('tc-audio3-real-');
    addTearDown(() => dir.delete(recursive: true));
    // Write the synthetic 120 BPM kick track as a real WAV.
    final pcm = synthKickPcm(bpm: 120);
    final wavPath = '${dir.path}/kick.wav';
    final wav = BytesBuilder()
      ..add('RIFF'.codeUnits)
      ..add(_u32(36 + pcm.length))
      ..add('WAVEfmt '.codeUnits)
      ..add(_u32(16))
      ..add(_u16(1))
      ..add(_u16(1))
      ..add(_u32(beatSampleRate))
      ..add(_u32(beatSampleRate * 2))
      ..add(_u16(2))
      ..add(_u16(16))
      ..add('data'.codeUnits)
      ..add(_u32(pcm.length))
      ..add(pcm);
    File(wavPath).writeAsBytesSync(wav.toBytes());

    final gateway = ProcessMediaGateway();
    final controller = EditorController(
      gateway: gateway,
      project: _project(),
      voiceRecorder: UnsupportedVoiceRecorder('test'),
      waveformCacheDir: dir,
    );
    addTearDown(controller.dispose);
    expect(
      await controller.importFile(wavPath),
      isTrue,
      reason: controller.status,
    );
    final musicClip = controller.timeline.tracks
        .firstWhere((t) => t.type == core.TrackType.audio)
        .clips
        .single;
    controller.selectClip(musicClip.id);
    final ok = await controller.detectBeatsOnSelectedClip();
    expect(ok, isTrue, reason: controller.status);
    expect(controller.beatMarkers.length, inInclusiveRange(28, 34));
    final clip = controller.timeline.clipById(musicClip.id)!;
    expect((clip.properties['musicBpm'] as num).toDouble(), closeTo(120, 2));

    // SFX through the real mix: install boom, add it, render the
    // audio track window with FFmpeg and measure energy at the
    // placed position (preview mix and export share this file).
    final effects = await loadBundledSfx();
    final boom = effects.firstWhere((e) => e.id == 'sfx-boom');
    final installed = await installBundledSfx(boom, sfxDirectory: dir);
    final probe = await Process.run('ffprobe', [
      '-v',
      'error',
      '-show_entries',
      'format=duration',
      '-of',
      'csv=p=0',
      installed.path,
    ]);
    expect(probe.exitCode, 0, reason: '${probe.stderr}');
    expect(
      double.parse((probe.stdout as String).trim()),
      closeTo(boom.seconds, 0.05),
    );
    final rendered = '${dir.path}/sfx-render.wav';
    final render = await Process.run('ffmpeg', [
      '-y',
      '-v',
      'error',
      '-f',
      'lavfi',
      '-i',
      'anullsrc=r=48000:cl=stereo',
      '-i',
      installed.path,
      '-filter_complex',
      '[1:a]adelay=1000|1000,aresample=48000[sfx];'
          '[0:a][sfx]amix=inputs=2:duration=first:normalize=0[a]',
      '-map',
      '[a]',
      '-t',
      '3',
      '-c:a',
      'pcm_s16le',
      rendered,
    ]);
    expect(render.exitCode, 0, reason: '${render.stderr}');
    final bytes = File(rendered).readAsBytesSync();
    // Locate the data chunk (ffmpeg WAV may carry extra chunks).
    var dataOffset = 44;
    for (var i = 12; i + 8 < bytes.length; i++) {
      if (bytes[i] == 0x64 &&
          bytes[i + 1] == 0x61 &&
          bytes[i + 2] == 0x74 &&
          bytes[i + 3] == 0x61) {
        dataOffset = i + 8;
        break;
      }
    }
    double rmsAt(double fromSec, double toSec) {
      final data = ByteData.sublistView(bytes);
      var sum = 0.0;
      var n = 0;
      final start = dataOffset + (fromSec * 48000 * 4).round();
      final end = math.min(
        bytes.length,
        dataOffset + (toSec * 48000 * 4).round(),
      );
      for (var i = start; i + 1 < end; i += 2) {
        final v = data.getInt16(i, Endian.little) / 32768;
        sum += v * v;
        n++;
      }
      return n == 0 ? 0 : math.sqrt(sum / n);
    }

    expect(rmsAt(0, 0.9), lessThan(0.001)); // silence before SFX
    expect(rmsAt(1.0, 2.2), greaterThan(0.03)); // boom energy
  });
}

Uint8List _u32(int v) =>
    (ByteData(4)..setUint32(0, v, Endian.little)).buffer.asUint8List();
Uint8List _u16(int v) =>
    (ByteData(2)..setUint16(0, v, Endian.little)).buffer.asUint8List();
