import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tongcut/design/theme.dart';
import 'package:tongcut/editor/audio_fx.dart';
import 'package:tongcut/editor/editor_controller.dart';
import 'package:tongcut/editor/export_planner.dart';
import 'package:tongcut/editor/media_gateway.dart';
import 'package:tongcut/editor/tool_sheets.dart';
import 'package:tongcut/editor/voice_recorder.dart';
import 'package:tongcut/preview/preview_audio.dart';
import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_export/tongcut_export.dart';
import 'package:tongcut_media/tongcut_media.dart' as media;

/// N4e audio depth: EQ bands, afftdn noise reduction, own voice
/// effects, sidechain ducking, fade curve + crossfade, and
/// voiceover recording — wired into the Audio sheet, compiled by
/// one audio_fx.dart for preview mix AND export filtergraph
/// (parity asserted string-for-string), undoable through the
/// controller, and proven on synthetic FFmpeg audio (Goertzel band
/// levels + ffprobe) when ffmpeg is present. Real microphone /
/// device capture is NOT RUN here: the recorder is faked, and the
/// unsupported-platform refusal is asserted instead.
class FakeGateway extends MediaGateway {
  @override
  String? get exportVideoEncoder => null;

  @override
  Future<String> probeJson(String path) async => jsonEncode({
    'streams': [
      {
        'index': 0,
        'codec_name': 'aac',
        'codec_type': 'audio',
        'sample_rate': '48000',
        'channels': 1,
        'duration': '2.500000',
        'disposition': {'attached_pic': 0},
      },
    ],
    'format': {'format_name': 'mov,mp4,m4a', 'duration': '2.500000'},
  });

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
  }) => ExportRun(Future.value(0), () {});
}

class FakeRecorder implements VoiceRecorder {
  FakeRecorder(this.path);
  final String path;
  bool started = false;
  bool cancelled = false;

  @override
  bool get isSupported => true;
  @override
  String get label => 'fake microphone';
  @override
  Future<void> start() async => started = true;
  @override
  Future<VoiceRecording> stop() async =>
      VoiceRecording(path: path, duration: const Duration(milliseconds: 2500));
  @override
  Future<void> cancel() async => cancelled = true;
}

media.ProbedMediaAsset _asset(
  String id,
  String uri, {
  bool video = true,
  bool audio = true,
  double durSec = 6,
}) => media.FfprobeParser.parseAsset(
  jsonEncode({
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
          'duration': '$durSec',
          'disposition': {'attached_pic': 0},
        },
      if (audio)
        {
          'index': video ? 1 : 0,
          'codec_name': 'aac',
          'codec_type': 'audio',
          'sample_rate': '48000',
          'channels': 2,
          'duration': '$durSec',
          'disposition': {'attached_pic': 0},
        },
    ],
    'format': {'format_name': 'mov,mp4', 'duration': '$durSec'},
  }),
  id: id,
  uri: uri,
  importedAt: DateTime.utc(2026),
);

core.Clip _clip(
  String id,
  String? mediaId, {
  int startMs = 0,
  int durMs = 6000,
  Map<String, Object?> properties = const {},
}) => core.Clip(
  id: id,
  start: Duration(milliseconds: startMs),
  duration: Duration(milliseconds: durMs),
  mediaId: mediaId,
  label: id,
  properties: properties,
);

/// Base video (silent in bin) + music (ducking, EQ, noise, echo)
/// + voice clip: the shape preview/export parity is checked on.
core.Project _project() => core.Project(
  id: 'n4e',
  name: 'N4e audio',
  canvas: core.CanvasSettings(width: 320, height: 240),
  fps: 30,
  timeline: core.Timeline(
    tracks: [
      core.Track(
        id: 'v',
        type: core.TrackType.video,
        name: 'Video',
        clips: [_clip('base1', 'base')],
      ),
      core.Track(
        id: 'a1',
        type: core.TrackType.audio,
        name: 'Music',
        clips: [
          _clip(
            'music1',
            'music',
            properties: const {
              'audioRole': 'music',
              'duckAmountDb': 12,
              'eqLowDb': 6,
              'eqMidDb': -3,
              'eqHighDb': 4,
              'noiseReduction': 0.5,
              'voiceFx': 'echo',
              'fadeInMs': 500,
              'fadeOutMs': 500,
              'fadeCurve': 'qsin',
            },
          ),
        ],
      ),
      core.Track(
        id: 'a2',
        type: core.TrackType.audio,
        name: 'Voice',
        clips: [
          _clip(
            'voice1',
            'voice',
            startMs: 2000,
            durMs: 2000,
            properties: const {'audioRole': 'voice', 'voiceover': true},
          ),
        ],
      ),
    ],
  ),
  createdAt: DateTime.utc(2026),
  modifiedAt: DateTime.utc(2026),
);

Map<String, media.ProbedMediaAsset> _bin() => {
  'base': _asset('base', '/media/base.mp4', audio: false),
  'music': _asset('music', '/media/music.m4a', video: false),
  'voice': _asset('voice', '/media/voice.m4a', video: false),
};

String _graphOf(List<String> args) => args[args.indexOf('-filter_complex') + 1];

bool _hasFfmpeg() {
  try {
    return Process.runSync('ffmpeg', ['-version']).exitCode == 0 &&
        Process.runSync('ffprobe', ['-version']).exitCode == 0;
  } catch (_) {
    return false;
  }
}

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

/// Goertzel band level (dBFS-ish) of a mono PCM16 WAV window.
double _bandDb(List<int> wav, double freq, double fromSec, double toSec) {
  var offset = 44;
  for (var i = 0; i + 8 < wav.length; i++) {
    if (wav[i] == 0x64 && wav[i + 1] == 0x61 && wav[i + 2] == 0x74) {
      offset = i + 8;
      break;
    }
  }
  const rate = 48000;
  final start = offset + (fromSec * rate).round() * 2;
  final end = math.min(wav.length, offset + (toSec * rate).round() * 2);
  final n = (end - start) ~/ 2;
  if (n <= 0) return -99;
  final w = 2 * math.pi * freq / rate;
  final coeff = 2 * math.cos(w);
  var s0 = 0.0, s1 = 0.0, s2 = 0.0;
  for (var i = 0; i < n; i++) {
    var v = wav[start + 2 * i] | (wav[start + 2 * i + 1] << 8);
    if (v >= 32768) v -= 65536;
    s0 = v / 32768 + coeff * s1 - s2;
    s2 = s1;
    s1 = s0;
  }
  final power = (s1 * s1 + s2 * s2 - coeff * s1 * s2) / (n * n / 4);
  return power <= 0 ? -99 : 10 * math.log(power) / math.ln10;
}

Future<List<int>> _decodeMonoWav(String path) async {
  final r = await Process.run('ffmpeg', [
    '-v',
    'error',
    '-i',
    path,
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
  return r.stdout as List<int>;
}

void main() {
  test('audio_fx compiles EQ/noise/voice/fades, clamps, fails closed', () {
    final clip = _clip(
      'c',
      'm',
      properties: const {
        'eqLowDb': 99,
        'eqHighDb': -6,
        'noiseReduction': 1,
        'voiceFx': 'deep',
        'fadeInMs': 1000,
        'fadeCurve': 'qsin',
      },
    );
    final filters = audioFxFilters(clip);
    expect(filters, contains('afftdn=nr=30:nf=-20'));
    expect(filters, contains('equalizer=f=100:width_type=o:width=2:g=12'));
    expect(filters, contains('equalizer=f=8000:width_type=o:width=2:g=-6'));
    expect(filters, contains('asetrate=36000'));
    expect(filters, contains('atempo=1.333333'));
    expect(fadeFilters(clip), ['afade=t=in:st=0:d=1:curve=qsin']);
    expect(fadeCurveGain('qsin', 0.5), closeTo(0.7071, 0.001));
    expect(fadeCurveGain('tri', 0.5), 0.5);
    // Voice clips never duck; music duck amount clamps to 24.
    expect(
      duckAmountDbOf(
        _clip(
          'v',
          'm',
          properties: const {'audioRole': 'voice', 'duckAmountDb': 12},
        ),
      ),
      0,
    );
    expect(
      duckAmountDbOf(_clip('m', 'm', properties: const {'duckAmountDb': 99})),
      24,
    );
    expect(
      () => audioFxFilters(
        _clip('x', 'm', properties: const {'voiceFx': 'nope'}),
      ),
      throwsFormatException,
    );
    for (final preset in voiceFxPresets) {
      expect(preset.filters, isNotEmpty, reason: preset.id);
    }
  });

  test('preview and export graphs carry identical fx + ducking', () {
    final project = _project();
    final bin = _bin();
    final export = planExport(
      project: project,
      bin: bin,
      preset: ExportPreset(
        id: 'n4e-test',
        label: '320x240',
        size: PlatformSize.landscape169,
        fps: 30,
        widthOverride: 320,
        heightOverride: 240,
      ),
      tempOutputPath: '/tmp/n4e.mp4.part',
    );
    final preview = planPreviewAudio(
      project: project,
      bin: bin,
      from: Duration.zero,
      outputPath: '/tmp/n4e-preview.wav',
    );
    final exportGraph = _graphOf(export.args);
    final previewGraph = _graphOf(preview.args);
    // Identical per-clip processing chain in both graphs.
    final music = project.timeline.clipById('music1')!;
    for (final filter in audioFxFilters(music)) {
      expect(exportGraph, contains(filter), reason: 'export $filter');
      expect(previewGraph, contains(filter), reason: 'preview $filter');
    }
    // Fades: export afade curve, preview sin() volume expression.
    expect(exportGraph, contains('afade=t=in:st=0:d=0.5:curve=qsin'));
    expect(previewGraph, contains('sin(clip('));
    expect(
      previewClipGainAt(music, const Duration(milliseconds: 250)),
      closeTo(0.7071, 0.001),
    );
    // Ducking: sidechaincompress in both, same ratio for 12 dB.
    for (final graph in [exportGraph, previewGraph]) {
      expect(graph, contains('sidechaincompress=threshold=0.02:ratio=10'));
      expect(graph, contains('asplit=2'));
      expect(graph, contains('amix=inputs=2'));
    }
    expect(export.warnings.join(' '), isNot(contains('ducking is set')));
  });

  test('ducking with no trigger warns in export and preview', () {
    final project = core.Project(
      id: 'n4e-solo',
      name: 'solo duck',
      canvas: core.CanvasSettings(width: 320, height: 240),
      fps: 30,
      timeline: core.Timeline(
        tracks: [
          core.Track(
            id: 'v',
            type: core.TrackType.video,
            name: 'Video',
            clips: [
              _clip('base1', 'base', properties: const {'duckAmountDb': 12}),
            ],
          ),
        ],
      ),
      createdAt: DateTime.utc(2026),
      modifiedAt: DateTime.utc(2026),
    );
    final bin = {'base': _asset('base', '/media/base.mp4')};
    final export = planExport(
      project: project,
      bin: bin,
      preset: ExportPreset(
        id: 'n4e-test',
        label: '320x240',
        size: PlatformSize.landscape169,
        fps: 30,
        widthOverride: 320,
        heightOverride: 240,
      ),
      tempOutputPath: '/tmp/n4e.mp4.part',
    );
    expect(export.warnings.join(' '), contains('no other audible audio'));
    final preview = planPreviewAudio(
      project: project,
      bin: bin,
      from: Duration.zero,
      outputPath: '/tmp/n4e-preview.wav',
    );
    expect(preview.warnings.join(' '), contains('ducking is set'));
  });

  test('unknown voiceFx refuses export honestly', () {
    final project = _project();
    final tracks = [
      for (final t in project.timeline.tracks)
        if (t.id == 'a1')
          t.copyWith(
            clips: [
              t.clips.single.copyWith(
                properties: const {'voiceFx': 'alien-9000'},
              ),
            ],
          )
        else
          t,
    ];
    expect(
      () => planExport(
        project: project.copyWith(timeline: core.Timeline(tracks: tracks)),
        bin: _bin(),
        preset: ExportPreset(
          id: 'n4e-test',
          label: '320x240',
          size: PlatformSize.landscape169,
          fps: 30,
          widthOverride: 320,
          heightOverride: 240,
        ),
        tempOutputPath: '/tmp/n4e.mp4.part',
      ),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          contains('Audio > Voice effect'),
        ),
      ),
    );
  });

  test('controller setters + crossfade + reset are undoable', () {
    final controller = EditorController(
      gateway: FakeGateway(),
      voiceRecorder: UnsupportedVoiceRecorder('Linux'),
      project: core.Project(
        id: 'n4e-ctrl',
        name: 'ctrl',
        canvas: core.CanvasSettings.vertical9x16(),
        timeline: core.Timeline(
          tracks: [
            core.Track(
              id: 'v',
              type: core.TrackType.video,
              name: 'Video',
              clips: [_clip('base1', 'base', durMs: 8000)],
            ),
            core.Track(
              id: 'a',
              type: core.TrackType.audio,
              name: 'Audio',
              clips: [
                _clip('m1', 'music', durMs: 4000),
                _clip('m2', 'music', startMs: 4000, durMs: 4000),
              ],
            ),
          ],
        ),
        createdAt: DateTime.utc(2026),
        modifiedAt: DateTime.utc(2026),
      ),
    );
    addTearDown(controller.dispose);
    controller.selectClip('m1');
    controller.setSelectedEq(lowDb: 6, midDb: -3, highDb: 4);
    controller.setSelectedNoiseReduction(0.5);
    controller.setSelectedVoiceFx('robot');
    controller.setSelectedAudioRole('music');
    controller.setSelectedDucking(12);
    controller.setSelectedFadeCurve('qsin');
    var clip = controller.timeline.clipById('m1')!;
    expect(clip.properties['eqLowDb'], 6);
    expect(clip.properties['noiseReduction'], 0.5);
    expect(clip.properties['voiceFx'], 'robot');
    expect(clip.properties['duckAmountDb'], 12);
    expect(clip.properties['fadeCurve'], 'qsin');
    expect(controller.crossfadeSelectedWithNext(), isTrue);
    clip = controller.timeline.clipById('m1')!;
    expect(clip.properties['fadeOutMs'], 1000);
    expect(controller.timeline.clipById('m2')!.properties['fadeInMs'], 1000);
    controller.undo(); // crossfade is one command
    expect(controller.timeline.clipById('m1')!.properties['fadeOutMs'], isNull);
    expect(controller.timeline.clipById('m2')!.properties['fadeInMs'], isNull);
    controller.resetSelectedAudioFx();
    clip = controller.timeline.clipById('m1')!;
    expect(clip.properties['eqLowDb'], isNull);
    expect(clip.properties['voiceFx'], isNull);
    expect(clip.properties['duckAmountDb'], isNull);
    expect(clip.properties['audioRole'], 'music'); // role stays
    controller.undo();
    expect(controller.timeline.clipById('m1')!.properties['voiceFx'], 'robot');
    // Unknown preset is refused, state untouched.
    controller.setSelectedVoiceFx('nope');
    expect(controller.timeline.clipById('m1')!.properties['voiceFx'], 'robot');
    expect(controller.status, contains('Unknown voice effect'));
  });

  test('voiceover record places a voice clip at the playhead', () async {
    final recorder = FakeRecorder('/tmp/voiceover-take.m4a');
    final controller = EditorController(
      gateway: FakeGateway(),
      voiceRecorder: recorder,
      project: core.Project(
        id: 'n4e-vo',
        name: 'vo',
        canvas: core.CanvasSettings.vertical9x16(),
        timeline: core.Timeline(
          tracks: [
            core.Track(
              id: 'v',
              type: core.TrackType.video,
              name: 'Video',
              clips: [_clip('base1', 'base', durMs: 8000)],
            ),
            core.Track(id: 'a', type: core.TrackType.audio, name: 'Audio'),
          ],
        ),
        createdAt: DateTime.utc(2026),
        modifiedAt: DateTime.utc(2026),
      ),
    );
    addTearDown(controller.dispose);
    controller.setPlayhead(const Duration(seconds: 3));
    expect(await controller.startVoiceover(), isTrue);
    expect(controller.recordingVoiceover, isTrue);
    expect(await controller.stopVoiceover(), isTrue);
    expect(controller.recordingVoiceover, isFalse);
    final placed = controller.clipsOfType(core.TrackType.audio).single;
    expect(placed.label, 'Voiceover');
    expect(placed.start, const Duration(seconds: 3));
    expect(placed.duration, const Duration(milliseconds: 2500));
    expect(placed.properties['voiceover'], true);
    expect(placed.properties['audioRole'], 'voice');
    expect(duckAmountDbOf(placed), 0);
    controller.undo();
    expect(controller.clipsOfType(core.TrackType.audio), isEmpty);
  });

  test('unsupported platform refuses voiceover honestly', () async {
    final controller = EditorController(
      gateway: FakeGateway(),
      voiceRecorder: UnsupportedVoiceRecorder('Linux'),
    );
    addTearDown(controller.dispose);
    expect(controller.voiceRecorder.isSupported, isFalse);
    expect(await controller.startVoiceover(), isFalse);
    expect(controller.recordingVoiceover, isFalse);
    expect(controller.status, contains('not available in this'));
    expect(controller.status, contains('Linux'));
    expect(controller.status, contains('Import a voice file'));
  });

  testWidgets('audio sheet shows depth controls and refusal', (tester) async {
    final controller = EditorController(
      gateway: FakeGateway(),
      voiceRecorder: UnsupportedVoiceRecorder('Linux'),
      project: core.Project(
        id: 'n4e-ui',
        name: 'ui',
        canvas: core.CanvasSettings.vertical9x16(),
        timeline: core.Timeline(
          tracks: [
            core.Track(
              id: 'v',
              type: core.TrackType.video,
              name: 'Video',
              clips: [_clip('base1', 'base', durMs: 8000)],
            ),
            core.Track(
              id: 'a',
              type: core.TrackType.audio,
              name: 'Audio',
              clips: [_clip('m1', 'music', durMs: 8000)],
            ),
          ],
        ),
        createdAt: DateTime.utc(2026),
        modifiedAt: DateTime.utc(2026),
      ),
    );
    addTearDown(controller.dispose);
    controller.selectClip('m1');
    await tester.pumpWidget(
      MaterialApp(
        theme: tongCutTheme(),
        home: Scaffold(
          body: Builder(
            builder: (context) => FilledButton(
              onPressed: () => showAudioSheet(context, controller),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('audio-sheet')), findsOneWidget);
    expect(find.byKey(const Key('audio-voiceover-record')), findsOneWidget);
    expect(find.textContaining('not available on Linux'), findsOneWidget);
    Future<void> scrollTo(Key key) async {
      await tester.scrollUntilVisible(
        find.byKey(key),
        200,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.pumpAndSettle();
    }

    await scrollTo(const Key('audio-eq-low'));
    expect(find.byKey(const Key('audio-eq-mid')), findsOneWidget);
    expect(find.byKey(const Key('audio-eq-high')), findsOneWidget);
    await scrollTo(const Key('audio-noise-reduction'));
    await scrollTo(const Key('audio-voice-fx-echo'));
    await tester.tap(find.byKey(const Key('audio-voice-fx-echo')));
    await tester.pumpAndSettle();
    expect(controller.timeline.clipById('m1')!.properties['voiceFx'], 'echo');
    await scrollTo(const Key('audio-role-music'));
    await tester.tap(find.byKey(const Key('audio-role-music')));
    await tester.pumpAndSettle();
    expect(
      controller.timeline.clipById('m1')!.properties['audioRole'],
      'music',
    );
    await scrollTo(const Key('audio-ducking'));
    expect(find.byKey(const Key('audio-ducking')), findsOneWidget);
    await scrollTo(const Key('audio-fx-reset'));
    await tester.tap(find.byKey(const Key('audio-fx-reset')));
    await tester.pumpAndSettle();
    expect(controller.timeline.clipById('m1')!.properties['voiceFx'], isNull);
  });

  test(
    'synthetic FFmpeg: ducking/EQ/noise/pitch measured, export ffprobe',
    () async {
      final dir = await Directory.systemTemp.createTemp('tongcut-n4e');
      addTearDown(() => dir.delete(recursive: true));
      Future<void> gen(List<String> args) async {
        final r = await Process.run('ffmpeg', ['-y', '-v', 'error', ...args]);
        expect(r.exitCode, 0, reason: '${r.stderr}');
      }

      // Music 200Hz, voice 1000Hz, bass 100Hz, tone+noise, 440Hz.
      await gen([
        '-f',
        'lavfi',
        '-i',
        'sine=frequency=200:sample_rate=48000:duration=6',
        '-af',
        'volume=0.5',
        '${dir.path}/music.wav',
      ]);
      await gen([
        '-f',
        'lavfi',
        '-i',
        'sine=frequency=1000:sample_rate=48000:duration=2',
        '-af',
        'volume=0.8',
        '${dir.path}/voice.wav',
      ]);
      await gen([
        '-f',
        'lavfi',
        '-i',
        'sine=frequency=100:sample_rate=48000:duration=3',
        '-af',
        'volume=0.4',
        '${dir.path}/bass.wav',
      ]);
      await gen([
        '-f',
        'lavfi',
        '-i',
        'sine=frequency=1000:sample_rate=48000:duration=4',
        '-f',
        'lavfi',
        '-i',
        'anoisesrc=color=white:amplitude=0.15:sample_rate=48000:duration=4:seed=7',
        '-filter_complex',
        '[0:a]volume=0.6[t];[1:a][t]amix=inputs=2:normalize=0',
        '${dir.path}/noisy.wav',
      ]);
      await gen([
        '-f',
        'lavfi',
        '-i',
        'sine=frequency=440:sample_rate=48000:duration=3',
        '-af',
        'volume=0.5',
        '${dir.path}/tone.wav',
      ]);

      core.Project singleClipProject(
        String mediaId,
        int durMs,
        Map<String, Object?> properties,
      ) => core.Project(
        id: 'n4e-single',
        name: 'single',
        canvas: core.CanvasSettings(width: 320, height: 240),
        fps: 30,
        timeline: core.Timeline(
          tracks: [
            core.Track(
              id: 'a',
              type: core.TrackType.audio,
              name: 'Audio',
              clips: [
                _clip('c1', mediaId, durMs: durMs, properties: properties),
              ],
            ),
          ],
        ),
        createdAt: DateTime.utc(2026),
        modifiedAt: DateTime.utc(2026),
      );

      Future<List<int>> renderPreview(
        core.Project project,
        Map<String, media.ProbedMediaAsset> bin,
        String name,
      ) async {
        final out = '${dir.path}/$name.wav';
        final plan = planPreviewAudio(
          project: project,
          bin: bin,
          from: Duration.zero,
          outputPath: out,
        );
        final r = await Process.run('ffmpeg', plan.args);
        expect(r.exitCode, 0, reason: '$name: ${r.stderr}');
        return _decodeMonoWav(out);
      }

      // Ducking: music band dips while the voice clip plays.
      final duckProject = core.Project(
        id: 'n4e-duck',
        name: 'duck',
        canvas: core.CanvasSettings(width: 320, height: 240),
        fps: 30,
        timeline: core.Timeline(
          tracks: [
            core.Track(
              id: 'a1',
              type: core.TrackType.audio,
              name: 'Music',
              clips: [
                _clip(
                  'music1',
                  'music',
                  properties: const {'audioRole': 'music', 'duckAmountDb': 12},
                ),
              ],
            ),
            core.Track(
              id: 'a2',
              type: core.TrackType.audio,
              name: 'Voice',
              clips: [
                _clip(
                  'voice1',
                  'voice',
                  startMs: 2000,
                  durMs: 2000,
                  properties: const {'audioRole': 'voice'},
                ),
              ],
            ),
          ],
        ),
        createdAt: DateTime.utc(2026),
        modifiedAt: DateTime.utc(2026),
      );
      final duckWav = await renderPreview(duckProject, {
        'music': _asset('music', '${dir.path}/music.wav', video: false),
        'voice': _asset('voice', '${dir.path}/voice.wav', video: false),
      }, 'duck');
      final before = _bandDb(duckWav, 200, 0.5, 1.5);
      final during = _bandDb(duckWav, 200, 2.5, 3.5);
      final after = _bandDb(duckWav, 200, 5, 5.9);
      expect(
        during,
        lessThan(before - 4),
        reason: 'music 200Hz before $before during voice $during',
      );
      expect(after, closeTo(before, 2), reason: 'recovers after voice');

      // EQ: +12 dB bass lifts the 100Hz band vs flat.
      final bassBin = {
        'bass': _asset('bass', '${dir.path}/bass.wav', video: false),
      };
      final flat = await renderPreview(
        singleClipProject('bass', 3000, const {}),
        bassBin,
        'eq-flat',
      );
      final boosted = await renderPreview(
        singleClipProject('bass', 3000, const {'eqLowDb': 12}),
        bassBin,
        'eq-boost',
      );
      expect(
        _bandDb(boosted, 100, 1, 2.5),
        greaterThan(_bandDb(flat, 100, 1, 2.5) + 6),
        reason: 'EQ bass boost measured',
      );

      // Noise reduction: high noise band drops, tone band holds.
      final noisyBin = {
        'noisy': _asset('noisy', '${dir.path}/noisy.wav', video: false),
      };
      final rawNoisy = await renderPreview(
        singleClipProject('noisy', 4000, const {}),
        noisyBin,
        'nr-raw',
      );
      final cleaned = await renderPreview(
        singleClipProject('noisy', 4000, const {'noiseReduction': 1}),
        noisyBin,
        'nr-clean',
      );
      expect(
        _bandDb(cleaned, 6000, 2, 3.8),
        lessThan(_bandDb(rawNoisy, 6000, 2, 3.8) - 6),
        reason: 'afftdn noise band drops',
      );
      expect(
        _bandDb(cleaned, 1000, 2, 3.8),
        closeTo(_bandDb(rawNoisy, 1000, 2, 3.8), 3),
        reason: 'tone survives noise reduction',
      );

      // Voice pitch: deep preset moves 440Hz energy to ~330Hz,
      // duration preserved (ffprobe on the rendered mix).
      final deepWav = await renderPreview(
        singleClipProject('tone', 3000, const {'voiceFx': 'deep'}),
        {'tone': _asset('tone', '${dir.path}/tone.wav', video: false)},
        'deep',
      );
      expect(
        _bandDb(deepWav, 330, 0.5, 2.5),
        greaterThan(_bandDb(deepWav, 440, 0.5, 2.5) + 3),
        reason: 'deep pitch shift measured',
      );
      final probe = await Process.run('ffprobe', [
        '-v',
        'error',
        '-show_entries',
        'format=duration',
        '-of',
        'csv=p=0',
        '${dir.path}/deep.wav',
      ]);
      expect(
        double.parse((probe.stdout as String).trim()),
        closeTo(3.0, 0.2),
        reason: 'pitch keeps duration',
      );

      // Export: same ducking in a real MP4, ffprobe-verified.
      final encoder = _h264Encoder();
      if (encoder != null) {
        await gen([
          '-f',
          'lavfi',
          '-i',
          'color=c=black:s=320x240:r=30:d=6',
          '-f',
          'lavfi',
          '-i',
          'sine=frequency=1000:sample_rate=48000:duration=6',
          '-filter_complex',
          '[1:a]volume=0.8,adelay=2000|2000,apad,atrim=0:6[a]',
          '-map',
          '0:v',
          '-map',
          '[a]',
          '-c:v',
          encoder,
          '-pix_fmt',
          'yuv420p',
          '-c:a',
          'aac',
          '-shortest',
          '${dir.path}/base.mp4',
        ]);
        final exportProject = core.Project(
          id: 'n4e-export',
          name: 'export',
          canvas: core.CanvasSettings(width: 320, height: 240),
          fps: 30,
          timeline: core.Timeline(
            tracks: [
              core.Track(
                id: 'v',
                type: core.TrackType.video,
                name: 'Video',
                clips: [
                  _clip(
                    'base1',
                    'base',
                    properties: const {'audioRole': 'voice'},
                  ),
                ],
              ),
              core.Track(
                id: 'a',
                type: core.TrackType.audio,
                name: 'Music',
                clips: [
                  _clip(
                    'music1',
                    'music',
                    properties: const {
                      'audioRole': 'music',
                      'duckAmountDb': 12,
                      'eqLowDb': 3,
                      'fadeInMs': 300,
                      'fadeCurve': 'qsin',
                    },
                  ),
                ],
              ),
            ],
          ),
          createdAt: DateTime.utc(2026),
          modifiedAt: DateTime.utc(2026),
        );
        final out = '${dir.path}/export.mp4';
        final plan = planExport(
          project: exportProject,
          bin: {
            'base': _asset('base', '${dir.path}/base.mp4'),
            'music': _asset('music', '${dir.path}/music.wav', video: false),
          },
          preset: ExportPreset(
            id: 'n4e-test',
            label: '320x240',
            size: PlatformSize.landscape169,
            fps: 30,
            widthOverride: 320,
            heightOverride: 240,
          ),
          tempOutputPath: out,
          videoEncoder: encoder,
        );
        final run = await Process.run('ffmpeg', plan.args);
        expect(run.exitCode, 0, reason: '${run.stderr}');
        final probeOut = await Process.run('ffprobe', [
          '-v',
          'error',
          '-show_entries',
          'stream=codec_type',
          '-show_entries',
          'format=duration',
          '-of',
          'json',
          out,
        ]);
        final probeJson = jsonDecode(probeOut.stdout as String) as Map;
        final types = [
          for (final s in probeJson['streams'] as List) s['codec_type'],
        ];
        expect(types, containsAll(['video', 'audio']));
        expect(
          double.parse(probeJson['format']['duration'] as String),
          closeTo(6.0, 0.3),
        );
        final exportWav = await _decodeMonoWav(out);
        expect(
          _bandDb(exportWav, 200, 2.5, 3.5),
          lessThan(_bandDb(exportWav, 200, 0.6, 1.5) - 3),
          reason: 'export music ducks under base voice',
        );
      }
    },
    skip: _hasFfmpeg() ? false : 'ffmpeg/ffprobe not on PATH',
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
