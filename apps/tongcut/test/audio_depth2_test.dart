import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tongcut/design/theme.dart';
import 'package:tongcut/editor/audio_depth2.dart';
import 'package:tongcut/editor/audio_fx.dart';
import 'package:tongcut/editor/caption_io.dart';
import 'package:tongcut/editor/editor_controller.dart';
import 'package:tongcut/editor/export_planner.dart';
import 'package:tongcut/editor/media_gateway.dart';
import 'package:tongcut/editor/tool_sheets.dart';
import 'package:tongcut/editor/voice_recorder.dart';
import 'package:tongcut/preview/preview_audio.dart';
import 'package:tongcut/timeline/timeline_widget.dart';
import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_export/tongcut_export.dart';
import 'package:tongcut_media/tongcut_media.dart' as media;
import 'package:tongcut_text/tongcut_text.dart' as text;

/// Audio depth 2: waveform peaks (PCM maths, hash cache, timeline
/// paint + generating state), loudness normalisation (loudnorm
/// measurement -> exact measured gain, per clip + project, same
/// filter preview/export), extract audio to track/file, WebVTT
/// import/export alongside SRT, and fade-curve numeric verification
/// on real FFmpeg. Device runs are NOT RUN here.
class FakeGateway extends MediaGateway {
  int captureCalls = 0;
  int exportCalls = 0;

  @override
  String? get exportVideoEncoder => null;

  @override
  Future<String> probeJson(String path) async {
    final audioOnly = path.endsWith('.wav') || path.endsWith('.m4a');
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
  }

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
  Future<({int exitCode, String stderr})> runFfmpegCapture(
    List<String> args,
  ) async {
    captureCalls++;
    return (
      exitCode: 0,
      stderr:
          '[Parsed_loudnorm_0 @ 0x0] \n{\n'
          '\t"input_i" : "-23.50",\n'
          '\t"input_tp" : "-8.00",\n'
          '\t"input_lra" : "4.00",\n'
          '\t"input_thresh" : "-34.00",\n'
          '\t"output_i" : "-14.00"\n}\n',
    );
  }

  @override
  ExportRun runExport(
    List<String> args, {
    required Duration totalDuration,
    void Function(double progress)? onProgress,
  }) {
    exportCalls++;
    final output = args.last;
    final file = File(output);
    file.parent.createSync(recursive: true);
    if (args.contains('s16le')) {
      // 1s of mono 8kHz PCM at amplitude 0.5.
      final pcm = Uint8List(8000 * 2);
      final data = ByteData.sublistView(pcm);
      for (var i = 0; i < 8000; i++) {
        data.setInt16(
          i * 2,
          (16384 * math.sin(2 * math.pi * 440 * i / 8000)).round(),
          Endian.little,
        );
      }
      file.writeAsBytesSync(pcm);
    } else {
      file.writeAsBytesSync(List.filled(2048, 0));
    }
    return ExportRun(Future.value(0), () {});
  }
}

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

core.Project _project({Map<String, Object?> projectProps = const {}}) =>
    core.Project(
      id: 'audio2',
      name: 'Audio depth 2',
      canvas: core.CanvasSettings(width: 320, height: 240),
      fps: 30,
      properties: projectProps,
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
                properties: const {
                  'loudnessTargetLufs': -14,
                  'loudnessMeasuredLufs': -23.5,
                  'loudnessGainDb': 7,
                },
              ),
            ],
          ),
          core.Track(
            id: 'a',
            type: core.TrackType.audio,
            name: 'Audio',
            clips: [_clip('music1', 'music')],
          ),
        ],
      ),
      createdAt: DateTime.utc(2026),
      modifiedAt: DateTime.utc(2026),
    );

media.ProbedMediaAsset _asset(String id, String uri, {bool video = true}) =>
    media.FfprobeParser.parseAsset(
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
              'duration': '6.000000',
              'disposition': {'attached_pic': 0},
            },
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
      }),
      id: id,
      uri: uri,
      importedAt: DateTime.utc(2026),
    );

Map<String, media.ProbedMediaAsset> _bin() => {
  'base': _asset('base', '/media/base.mp4'),
  'music': _asset('music', '/media/music.m4a', video: false),
};

bool _hasFfmpeg() {
  try {
    return Process.runSync('ffmpeg', ['-version']).exitCode == 0 &&
        Process.runSync('ffprobe', ['-version']).exitCode == 0;
  } catch (_) {
    return false;
  }
}

Future<void> _ffmpeg(List<String> args) async {
  final r = await Process.run('ffmpeg', args);
  expect(r.exitCode, 0, reason: 'ffmpeg $args\n${r.stderr}');
}

void main() {
  test('peaksFromPcm16 numeric: amplitude, silence, slice, reverse', () {
    final pcm = Uint8List(8000 * 2);
    final data = ByteData.sublistView(pcm);
    for (var i = 0; i < 8000; i++) {
      // First half amplitude 0.25, second half 0.75.
      final amp = i < 4000 ? 8192 : 24576;
      data.setInt16(
        i * 2,
        (amp * math.sin(2 * math.pi * 440 * i / 8000)).round(),
        Endian.little,
      );
    }
    final peaks = peaksFromPcm16(pcm);
    expect(peaks.bucketCount, 50);
    expect(peaks.maxs.first, closeTo(0.25, 0.02));
    expect(peaks.mins.first, closeTo(-0.25, 0.02));
    expect(peaks.maxs.last, closeTo(0.75, 0.02));
    expect(peaks.peak, closeTo(0.75, 0.02));

    final silence = peaksFromPcm16(Uint8List(1600));
    expect(silence.peak, 0);

    final secondHalf = peaks.sliceForClip(
      sourceIn: const Duration(milliseconds: 500),
      sourceDuration: const Duration(milliseconds: 500),
    );
    expect(secondHalf.bucketCount, 25);
    expect(secondHalf.maxs.first, closeTo(0.75, 0.02));
    final reversed = peaks.sliceForClip(
      sourceIn: Duration.zero,
      sourceDuration: const Duration(seconds: 1),
      reversed: true,
    );
    expect(reversed.maxs.first, closeTo(0.75, 0.02));
    expect(reversed.maxs.last, closeTo(0.25, 0.02));
    // Freeze / empty window: no invented waveform.
    expect(
      peaks
          .sliceForClip(sourceIn: Duration.zero, sourceDuration: Duration.zero)
          .isEmpty,
      isTrue,
    );
    // Cache JSON round-trip + corrupt rejection.
    expect(WaveformPeaks.fromJson(peaks.toJson())!.peak, peaks.peak);
    expect(
      WaveformPeaks.fromJson({
        'mins': [2],
        'maxs': [0],
      }),
      isNull,
    );
    expect(WaveformPeaks.fromJson('junk'), isNull);
  });

  test('waveform store: generate, hash cache hit, corrupt regen, '
      'missing source fails honestly', () async {
    final dir = await Directory.systemTemp.createTemp('tc-wave-');
    addTearDown(() => dir.delete(recursive: true));
    final source = File('${dir.path}/clip.mp4');
    await source.writeAsBytes(List.filled(4096, 7));
    var runs = 0;
    Future<int> runner(List<String> args) async {
      runs++;
      final pcm = Uint8List(8000 * 2);
      final data = ByteData.sublistView(pcm);
      for (var i = 0; i < 8000; i++) {
        data.setInt16(i * 2, 16384, Endian.little);
      }
      await File(args.last).writeAsBytes(pcm);
      return 0;
    }

    final cacheDir = Directory('${dir.path}/cache');
    final store = WaveformStore(cacheDir: cacheDir, runFfmpeg: runner);
    final entry = await store.ensure('m1', source.path);
    expect(entry.isReady, isTrue);
    expect(entry.peaks!.peak, closeTo(0.5, 0.01));
    expect(runs, 1);

    // Fresh store, same cache dir: hash hit, no decode.
    final store2 = WaveformStore(cacheDir: cacheDir, runFfmpeg: runner);
    final cached = await store2.ensure('m1', source.path);
    expect(cached.isReady, isTrue);
    expect(cached.message, 'from cache');
    expect(runs, 1);

    // Corrupt the cache file: regenerate instead of painting it.
    final cacheFile = cacheDir.listSync().whereType<File>().firstWhere(
      (f) => f.path.endsWith('.wave.json'),
    );
    await cacheFile.writeAsString('{"mins":[9],"maxs":[9]}');
    final store3 = WaveformStore(cacheDir: cacheDir, runFfmpeg: runner);
    final regen = await store3.ensure('m1', source.path);
    expect(regen.isReady, isTrue);
    expect(runs, 2);

    // Changed source content -> different hash -> regenerate.
    await source.writeAsBytes(List.filled(4096, 9));
    final store4 = WaveformStore(cacheDir: cacheDir, runFfmpeg: runner);
    await store4.ensure('m1', source.path);
    expect(runs, 3);

    final missing = await store4.ensure('m2', '${dir.path}/nope.mp4');
    expect(missing.status, WaveformStatus.failed);
    expect(missing.message, contains('not found'));
  });

  test('loudness parse + gain: target, true-peak cap, clamp, silence', () {
    final m = parseLoudnormMeasurement(
      'noise\n{\n"input_i":"-23.50","input_tp":"-8.00",'
      '"input_lra":"4.0","input_thresh":"-34.0"}\n',
    )!;
    expect(m.integratedLufs, -23.5);
    expect(m.truePeakDb, -8);
    // Wanted +9.5, peak cap is -1 - (-8) = +7.
    expect(m.gainDbFor(-14), 7);
    expect(m.gainDbFor(-23), 0.5);
    const hot = LoudnessMeasurement(
      integratedLufs: -30,
      truePeakDb: -0.5,
      loudnessRange: 1,
      thresholdLufs: -40,
    );
    expect(hot.gainDbFor(-14), -0.5); // never push TP over -1
    const quiet = LoudnessMeasurement(
      integratedLufs: -70,
      truePeakDb: -60,
      loudnessRange: 1,
      thresholdLufs: -80,
    );
    expect(quiet.gainDbFor(-14), 24); // clamped
    expect(parseLoudnormMeasurement('no json here'), isNull);
    expect(
      parseLoudnormMeasurement('{"input_i":"-inf","input_tp":"-inf"}'),
      isNull,
    );
    final args = loudnormMeasureArgs(
      '/media/a.mp4',
      start: const Duration(seconds: 1),
      duration: const Duration(seconds: 2),
    );
    expect(args.join(' '), contains('loudnorm=I=-14:TP=-1.0'));
    expect(args.join(' '), contains('print_format=json'));
    expect(args.join(' '), contains('atrim=start=1:end=3'));
  });

  test('loudness filters identical in preview and export graphs; '
      'unmeasured warns in both', () {
    final project = _project(
      projectProps: const {
        'loudnessTargetLufs': -16,
        'loudnessMeasuredLufs': -20,
        'loudnessGainDb': 4,
      },
    );
    final plan = planExport(
      project: project,
      bin: _bin(),
      preset: presetForCanvas(project.canvas),
      tempOutputPath: '/tmp/out.mp4.part',
    );
    final exportGraph = plan.args[plan.args.indexOf('-filter_complex') + 1];
    expect(exportGraph, contains('volume=7dB')); // clip gain
    expect(exportGraph, contains('[amixout]volume=4dB[afinal]'));

    final preview = planPreviewAudio(
      project: project,
      bin: _bin(),
      from: Duration.zero,
      outputPath: '/tmp/preview.wav',
    );
    final previewGraph =
        preview.args[preview.args.indexOf('-filter_complex') + 1];
    expect(previewGraph, contains('volume=7dB'));
    expect(previewGraph, contains('[pamixout]volume=4dB[pafinal]'));
    // Preview gain maths includes the loudness gain (labelled).
    final clip = project.timeline.clipById('base1')!;
    expect(
      previewClipGainAt(clip, Duration.zero),
      closeTo(math.pow(10, 7 / 20).toDouble(), 0.001),
    );

    // Target without measurement: no gain anywhere + warnings.
    final unmeasured = core.Project(
      id: 'u',
      name: 'u',
      canvas: project.canvas,
      properties: const {'loudnessTargetLufs': -14},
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
                properties: const {'loudnessTargetLufs': -14},
              ),
            ],
          ),
        ],
      ),
      createdAt: DateTime.utc(2026),
      modifiedAt: DateTime.utc(2026),
    );
    final plan2 = planExport(
      project: unmeasured,
      bin: _bin(),
      preset: presetForCanvas(unmeasured.canvas),
      tempOutputPath: '/tmp/out.mp4.part',
    );
    final graph2 = plan2.args[plan2.args.indexOf('-filter_complex') + 1];
    expect(graph2.contains('dB'), isFalse);
    expect(plan2.warnings.join(' '), contains('has not been measured'));
    final preview2 = planPreviewAudio(
      project: unmeasured,
      bin: _bin(),
      from: Duration.zero,
      outputPath: '/tmp/preview.wav',
    );
    expect(preview2.warnings.join(' '), contains('not measured'));
  });

  test('controller loudness measure (clip + project) undoable; '
      'target change clears measurement', () async {
    final dir = await Directory.systemTemp.createTemp('tc-loud-');
    addTearDown(() => dir.delete(recursive: true));
    final gateway = FakeGateway();
    final controller = EditorController(
      gateway: gateway,
      voiceRecorder: UnsupportedVoiceRecorder('Linux'),
      waveformCacheDir: dir,
      project: _project(),
    );
    addTearDown(controller.dispose);
    // Bin is empty in this construction; import a real file path so
    // the selected clip resolves to a probed asset with audio.
    final mediaFile = File('${dir.path}/clip.mp4');
    await mediaFile.writeAsBytes(List.filled(1024, 3));
    expect(await controller.importFile(mediaFile.path), isTrue);
    final clipId = controller.selectedClipId!;
    controller.setSelectedLoudnessTarget(-14);
    expect(
      controller.timeline.clipById(clipId)!.properties['loudnessGainDb'],
      isNull,
    );
    expect(await controller.measureSelectedLoudness(), isTrue);
    final measured = controller.timeline.clipById(clipId)!;
    expect(measured.properties['loudnessMeasuredLufs'], -23.5);
    expect(measured.properties['loudnessGainDb'], 7); // TP-capped
    controller.undo();
    expect(
      controller.timeline.clipById(clipId)!.properties['loudnessGainDb'],
      isNull,
    );
    controller.redo();
    expect(
      controller.timeline.clipById(clipId)!.properties['loudnessGainDb'],
      7,
    );
    // Changing target clears the stale measurement.
    controller.setSelectedLoudnessTarget(-16);
    expect(
      controller.timeline.clipById(clipId)!.properties['loudnessGainDb'],
      isNull,
    );

    controller.setProjectLoudnessTarget(-16);
    expect(projectLoudnessNeedsMeasure(controller.project), isTrue);
    expect(await controller.measureProjectLoudness(), isTrue);
    expect(projectLoudnessGainDb(controller.project), 7);
    controller.undo();
    expect(projectLoudnessGainDb(controller.project), isNull);
  });

  test('extract to track mutes original, inherits audio props, '
      'undoable; extract to file writes WAV', () async {
    final dir = await Directory.systemTemp.createTemp('tc-extract-');
    addTearDown(() => dir.delete(recursive: true));
    final gateway = FakeGateway();
    final controller = EditorController(
      gateway: gateway,
      voiceRecorder: UnsupportedVoiceRecorder('Linux'),
      waveformCacheDir: dir,
      project: _project(),
    );
    addTearDown(controller.dispose);
    final mediaFile = File('${dir.path}/clip.mp4');
    await mediaFile.writeAsBytes(List.filled(1024, 3));
    expect(await controller.importFile(mediaFile.path), isTrue);
    final clipId = controller.selectedClipId!;
    controller.setSelectedAudioFades(fadeInMs: 300);
    controller.setSelectedEq(lowDb: 4);

    final outPath = '${dir.path}/out/extracted.wav';
    expect(await controller.extractSelectedAudioToFile(outPath), outPath);
    expect(File(outPath).existsSync(), isTrue);

    expect(await controller.extractSelectedAudioToTrack(), isTrue);
    final extracted = controller.selectedClip!;
    expect(extracted.label, contains('(audio)'));
    expect(extracted.properties['fadeInMs'], 300);
    expect(extracted.properties['eqLowDb'], 4);
    expect(extracted.properties['extractedFromClipId'], clipId);
    expect(controller.trackOfClip(extracted.id)!.type, core.TrackType.audio);
    final original = controller.timeline.clipById(clipId)!;
    expect(original.baseValues[core.KeyframeProperty.volume], 0);
    controller.undo();
    expect(controller.timeline.clipById(extracted.id), isNull);
    expect(
      controller.timeline
          .clipById(clipId)!
          .baseValues[core.KeyframeProperty.volume],
      isNot(0),
    );
    // Extracting an audio clip refuses honestly.
    controller.selectClip('music1');
    expect(await controller.extractSelectedAudioToTrack(), isFalse);
    expect(controller.status, contains('already an audio clip'));
  });

  test('WebVTT controller import/export round-trip + rejection', () async {
    final controller = EditorController(
      gateway: FakeGateway(),
      voiceRecorder: UnsupportedVoiceRecorder('Linux'),
    );
    addTearDown(controller.dispose);
    const vtt =
        'WEBVTT\n\n'
        'intro\n'
        '00:00:01.000 --> 00:00:03.000 align:center line:90%\n'
        '<v Raman>ਸਤਿ ਸ੍ਰੀ ਅਕਾਲ</v>\n\n'
        '00:00:04.000 --> 00:00:06.000\n'
        'Second line\n';
    expect(controller.importWebVtt(vtt), 2);
    final clips = controller.clipsOfType(core.TrackType.caption);
    expect(clips.length, 2);
    expect(clips.first.properties['captionCueId'], 'intro');
    expect(clips.first.properties['captionSpeaker'], 'Raman');
    final exported = controller.exportWebVtt();
    expect(exported, startsWith('WEBVTT'));
    expect(exported, contains('<v Raman>ਸਤਿ ਸ੍ਰੀ ਅਕਾਲ</v>'));
    // Re-import of the export into a fresh controller round-trips.
    final controller2 = EditorController(
      gateway: FakeGateway(),
      voiceRecorder: UnsupportedVoiceRecorder('Linux'),
    );
    addTearDown(controller2.dispose);
    expect(controller2.importWebVtt(exported), 2);
    expect(
      controller2.clipsOfType(core.TrackType.caption).first.text,
      'ਸਤਿ ਸ੍ਰੀ ਅਕਾਲ',
    );
    // SRT export of the same clips still works (settings not polluted).
    expect(controller.exportSrt(), contains('00:00:01,000 --> 00:00:03,000'));
    expect(controller.exportSrt(), isNot(contains('align:center')));
    // Malformed + overlap import nothing.
    expect(controller.importWebVtt('not vtt'), 0);
    expect(controller.status, contains('line 1'));
    expect(
      controller.importWebVtt(
        'WEBVTT\n\n00:00:02.000 --> 00:00:05.000\nclash\n',
      ),
      0,
    );
    expect(controller.status, contains('overlaps'));
    expect(controller.clipsOfType(core.TrackType.caption).length, 2);
    controller.undo();
    expect(controller.clipsOfType(core.TrackType.caption), isEmpty);

    // caption_io direct: preset style travels into the VTT block.
    final preset = text.captionPresetById(defaultCaptionStylePresetId)!;
    final result = captionClipsFromWebVtt(
      vtt,
      preset: preset,
      idFor: (i) => 'c$i',
    );
    expect(result.isOk, isTrue);
    expect(
      webVttFromCaptionClips(result.clips, preset: preset),
      contains('STYLE'),
    );
  });

  testWidgets('timeline paints waveform + generating label; '
      'audio sheet loudness/extract controls', (tester) async {
    final peaks = WaveformPeaks(
      mins: List.filled(100, -0.6),
      maxs: List.filled(100, 0.6),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: tongCutTheme(),
        home: Scaffold(
          body: TimelineWidget(
            initialTimeline: _project().timeline,
            waveformPeaksByClipId: {'base1': peaks},
            waveformStatusByClipId: const {'music1': 'waveform generating…'},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('waveform-base1')), findsOneWidget);
    expect(find.byKey(const Key('waveform-status-music1')), findsOneWidget);
    expect(find.text('waveform generating…'), findsOneWidget);

    final controller = EditorController(
      gateway: FakeGateway(),
      voiceRecorder: UnsupportedVoiceRecorder('Linux'),
      project: _project(),
    );
    addTearDown(controller.dispose);
    controller.selectClip('base1');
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
    Future<void> scrollTo(Key key) async {
      await tester.scrollUntilVisible(
        find.byKey(key),
        200,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.pumpAndSettle();
    }

    await scrollTo(const Key('audio-loudness--14'));
    await tester.tap(find.byKey(const Key('audio-loudness--16')));
    await tester.pumpAndSettle();
    expect(
      controller.timeline.clipById('base1')!.properties['loudnessTargetLufs'],
      -16,
    );
    await scrollTo(const Key('audio-project-loudness--14'));
    await scrollTo(const Key('audio-extract-track'));
    expect(find.byKey(const Key('audio-extract-file')), findsOneWidget);
  });

  testWidgets('captions sheet WebVTT paste import + preview', (tester) async {
    final controller = EditorController(
      gateway: FakeGateway(),
      voiceRecorder: UnsupportedVoiceRecorder('Linux'),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: tongCutTheme(),
        home: Scaffold(
          body: Builder(
            builder: (context) => FilledButton(
              onPressed: () => showCaptionsSheet(context, controller),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byKey(const Key('vtt-paste-field')),
      200,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.enterText(
      find.byKey(const Key('vtt-paste-field')),
      'WEBVTT\n\n00:00:00.000 --> 00:00:02.000\nHello VTT\n',
    );
    await tester.scrollUntilVisible(
      find.byKey(const Key('vtt-import-paste')),
      200,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.tap(find.byKey(const Key('vtt-import-paste')));
    await tester.pumpAndSettle();
    expect(controller.clipsOfType(core.TrackType.caption).length, 1);
    expect(
      controller.clipsOfType(core.TrackType.caption).first.text,
      'Hello VTT',
    );
  });

  test('real FFmpeg: loudnorm measure + gain lands near target; '
      'waveform peaks; extract; fade curves numeric', () async {
    if (!_hasFfmpeg()) {
      markTestSkipped('ffmpeg/ffprobe not on PATH');
      return;
    }
    final dir = await Directory.systemTemp.createTemp('tc-audio2-real-');
    addTearDown(() => dir.delete(recursive: true));
    // Quiet 440Hz tone (lavfi sine amp 1/8, scaled 0.5).
    final quiet = '${dir.path}/quiet.wav';
    await _ffmpeg([
      '-y',
      '-v',
      'error',
      '-f',
      'lavfi',
      '-i',
      'sine=frequency=440:sample_rate=48000:duration=3',
      '-af',
      'volume=0.5',
      '-ac',
      '2',
      quiet,
    ]);
    final gateway = ProcessMediaGateway();
    final capture = await gateway.runFfmpegCapture(loudnormMeasureArgs(quiet));
    expect(capture.exitCode, 0, reason: capture.stderr);
    final measurement = parseLoudnormMeasurement(capture.stderr);
    expect(measurement, isNotNull, reason: capture.stderr);
    // lavfi sine (amp 1/8) x 0.5: integrated ≈ -28 LUFS.
    expect(measurement!.integratedLufs, inInclusiveRange(-32, -26));
    final gain = measurement.gainDbFor(-14);
    expect(gain, greaterThan(5));
    // Apply the exact gain filter and re-measure: near -14 LUFS.
    final loud = '${dir.path}/loud.wav';
    await _ffmpeg([
      '-y',
      '-v',
      'error',
      '-i',
      quiet,
      '-af',
      'volume=${gain}dB',
      loud,
    ]);
    final capture2 = await gateway.runFfmpegCapture(loudnormMeasureArgs(loud));
    final after = parseLoudnormMeasurement(capture2.stderr)!;
    expect(
      after.integratedLufs,
      closeTo(-14, 1.5),
      reason: 'before ${measurement.integratedLufs} gain $gain',
    );
    expect(after.truePeakDb, lessThanOrEqualTo(-0.5));

    // Waveform decode of the loud file: peaks ≈ 0.05 * gain.
    final pcmPath = '${dir.path}/peaks.pcm';
    await _ffmpeg(waveformDecodeArgs(loud, pcmPath));
    final peaks = peaksFromPcm16(await File(pcmPath).readAsBytes());
    expect(peaks.bucketCount, closeTo(150, 2));
    final expectedAmp =
        math.pow(10, measurement.truePeakDb / 20) *
        math.pow(10, gain / 20);
    expect(peaks.peak, closeTo(expectedAmp, 0.05));

    // Extract from a synthetic video: audio-only WAV, right length.
    final video = '${dir.path}/clip.mp4';
    await _ffmpeg([
      '-y',
      '-v',
      'error',
      '-f',
      'lavfi',
      '-i',
      'testsrc2=size=320x240:rate=30:duration=4',
      '-f',
      'lavfi',
      '-i',
      'sine=frequency=660:sample_rate=48000:duration=4',
      '-c:v',
      'mpeg4',
      '-c:a',
      'aac',
      '-shortest',
      video,
    ]);
    final extracted = '${dir.path}/extracted.wav';
    await _ffmpeg(
      extractAudioArgs(
        source: video,
        outputWav: extracted,
        sourceIn: const Duration(seconds: 1),
        sourceDuration: const Duration(seconds: 2),
      ),
    );
    final probe = await Process.run('ffprobe', [
      '-v',
      'error',
      '-show_streams',
      '-show_format',
      '-of',
      'json',
      extracted,
    ]);
    final probeJson = jsonDecode(probe.stdout as String) as Map;
    final streams = probeJson['streams'] as List;
    expect(streams.length, 1);
    expect(streams.single['codec_type'], 'audio');
    final dur = double.parse(probeJson['format']['duration'] as String);
    expect(dur, closeTo(2, 0.15));

    // Fade curves: at the fade midpoint, qsin gain sin(pi/4)=0.707
    // vs tri 0.5. Measure RMS in a narrow window at t=1s of a 2s
    // fade-in over a constant tone.
    Future<double> fadeMidRms(String curve) async {
      final out = '${dir.path}/fade-$curve.wav';
      final clip = _clip(
        'f',
        'm',
        durMs: 4000,
        properties: {'fadeInMs': 2000, if (curve != 'tri') 'fadeCurve': curve},
      );
      await _ffmpeg([
        '-y',
        '-v',
        'error',
        '-f',
        'lavfi',
        '-i',
        'sine=frequency=440:sample_rate=48000:duration=4',
        '-af',
        fadeFilters(clip).join(','),
        '-ac',
        '1',
        '-c:a',
        'pcm_s16le',
        out,
      ]);
      final bytes = await File(out).readAsBytes();
      // Skip WAV header by finding the data chunk.
      var offset = 44;
      for (var i = 0; i + 8 < bytes.length; i++) {
        if (bytes[i] == 0x64 && bytes[i + 1] == 0x61 && bytes[i + 2] == 0x74) {
          offset = i + 8;
          break;
        }
      }
      const rate = 48000;
      final start = offset + (0.95 * rate).round() * 2;
      final end = offset + (1.05 * rate).round() * 2;
      var sum = 0.0;
      var n = 0;
      final data = ByteData.sublistView(bytes);
      for (var i = start; i + 1 < end && i + 1 < bytes.length; i += 2) {
        final v = data.getInt16(i, Endian.little) / 32768;
        sum += v * v;
        n++;
      }
      return math.sqrt(sum / n);
    }

    final triRms = await fadeMidRms('tri');
    final qsinRms = await fadeMidRms('qsin');
    // Unfaded sine RMS = 1/sqrt(2) ≈ 0.707 (sine source amp 1...
    // lavfi sine amplitude is 1/8 by default? ratio is what counts).
    expect(qsinRms / triRms, closeTo(0.7071 / 0.5, 0.12));
    expect(fadeCurveGain('qsin', 0.5), closeTo(0.7071, 0.001));
    expect(fadeCurveGain('tri', 0.5), 0.5);
  });
}
