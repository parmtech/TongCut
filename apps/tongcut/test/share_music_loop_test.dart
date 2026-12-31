import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tongcut/design/theme.dart';
import 'package:tongcut/editor/editor_controller.dart';
import 'package:tongcut/editor/media_gateway.dart';
import 'package:tongcut/editor/music_library.dart';
import 'package:tongcut/editor/music_loop.dart';
import 'package:tongcut/editor/tool_sheets.dart';
import 'package:tongcut/home/user_template.dart';
import 'package:tongcut/preview/preview_audio.dart';
import 'package:tongcut/screens/editor_screen.dart';
import 'package:tongcut/screens/templates_screen.dart';
import 'package:tongcut/share/share_sheet.dart';
import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_export/tongcut_export.dart';

/// Share sheet + music auto-loop/beat-trim slice.
///
/// Proven here: beat-grid maths, loop planning, controller loop/
/// beat-trim as undoable timeline edits (incl. real-FFmpeg preview
/// mix over the repeats when ffmpeg is present), the share service
/// contract per platform (native channel args, Windows/Linux
/// folder+clipboard fallback, fail-closed on missing files), and
/// the Audio-sheet / Templates / Editor share UI wiring with fakes.
/// NOT RUN: the real Android chooser, iOS activity sheet and macOS
/// sharing picker on devices (native code is CI compile evidence
/// only), and any real share destination.
class _FakeGateway extends MediaGateway {
  @override
  String? get exportVideoEncoder => null;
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
        'duration': '10.000000',
        'disposition': {'attached_pic': 0},
      },
      {
        'index': 1,
        'codec_name': 'aac',
        'codec_type': 'audio',
        'sample_rate': '48000',
        'channels': 2,
        'duration': '10.000000',
        'disposition': {'attached_pic': 0},
      },
    ],
    'format': {'format_name': 'mov,mp4', 'duration': '10.000000', 'size': '1'},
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
  }) {
    final done = () async {
      File(args.last).writeAsBytesSync(List.filled(1024, 7));
      onProgress?.call(1.0);
      return 0;
    }();
    return ExportRun(done, () {});
  }
}

class _FakePlayer implements PreviewAudioPlayer {
  @override
  String get label => 'fake';
  @override
  Future<void> play(String path) async {}
  @override
  Future<void> stop() async {}
}

class _RecordingShareService implements ShareService {
  _RecordingShareService(this.platform);
  @override
  final SharePlatform platform;
  final List<String> shared = [];
  @override
  bool get hasNativeShareSheet => platform.hasNativeShareSheet;
  @override
  Future<ShareResult> shareFile(
    String path, {
    String? subject,
    String? text,
  }) async {
    shared.add(path);
    return ShareResult(
      outcome: ShareOutcome.nativeSheetShown,
      path: path,
      message: 'Share sheet opened for $path.',
    );
  }
}

core.Project _project({
  Duration videoDuration = const Duration(seconds: 10),
  List<core.Clip> audioClips = const [],
}) {
  final now = DateTime.utc(2026, 12, 27);
  return core.Project(
    id: 'p1',
    name: 'Share loop reel',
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
              duration: videoDuration,
              mediaId: 'media-1',
              label: 'clip.mp4',
            ),
          ],
        ),
        core.Track(
          id: 'track-audio',
          type: core.TrackType.audio,
          name: 'Audio',
          clips: audioClips,
        ),
      ],
    ),
    mediaAssets: [
      core.MediaAsset(
        id: 'media-1',
        uri: '/tmp/clip.mp4',
        kind: core.MediaKind.video,
        duration: videoDuration,
        displayName: 'clip.mp4',
      ),
    ],
    createdAt: now,
    modifiedAt: now,
  );
}

List<core.Clip> _audioClips(EditorController controller) => controller
    .timeline
    .tracks
    .firstWhere((t) => t.type == core.TrackType.audio)
    .clips;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('beat grid maths', () {
    test('beat duration and whole beats', () {
      expect(beatDuration(120), const Duration(milliseconds: 500));
      expect(beatDuration(60), const Duration(seconds: 1));
      expect(wholeBeatsIn(const Duration(seconds: 4), 124), 8);
      expect(wholeBeatsIn(Duration.zero, 120), 0);
      expect(() => beatDuration(10), throwsArgumentError);
      expect(() => beatDuration(1000), throwsArgumentError);
      expect(isUsableBpm(null), isFalse);
      expect(isUsableBpm(96), isTrue);
    });

    test('snap floor/nearest/ceil, at least one beat', () {
      // 124 BPM: beat = 483871us. 4s = 8.27 beats.
      const four = Duration(seconds: 4);
      expect(
        snapDurationToBeatGrid(four, 124, mode: BeatSnap.floor),
        beatDuration(124) * 8,
      );
      expect(snapDurationToBeatGrid(four, 124), beatDuration(124) * 8);
      expect(
        snapDurationToBeatGrid(four, 124, mode: BeatSnap.ceil),
        beatDuration(124) * 9,
      );
      expect(
        snapDurationToBeatGrid(const Duration(milliseconds: 100), 60),
        const Duration(seconds: 1),
      );
      expect(snapDurationToBeatGrid(Duration.zero, 120), Duration.zero);
    });
  });

  group('loop planning', () {
    test('tiles exactly to target, last segment trimmed', () {
      final plan = planMusicLoop(
        start: Duration.zero,
        segmentDuration: const Duration(seconds: 4),
        targetEnd: const Duration(seconds: 10),
      );
      expect(plan.segments.map((s) => s.duration.inSeconds), [4, 4, 2]);
      expect(plan.end, const Duration(seconds: 10));
      expect(plan.beatTrimApplied, isFalse);
    });

    test('beat trim snaps end down to whole beats', () {
      final plan = planMusicLoop(
        start: const Duration(seconds: 1),
        segmentDuration: const Duration(seconds: 4),
        targetEnd: const Duration(seconds: 11),
        bpm: 120,
        beatTrim: true,
      );
      // 10s covered = 20 beats exactly at 120 BPM.
      expect(plan.beats, 20);
      final plan2 = planMusicLoop(
        start: Duration.zero,
        segmentDuration: const Duration(seconds: 4),
        targetEnd: const Duration(milliseconds: 10200),
        bpm: 124,
        beatTrim: true,
      );
      expect(plan2.beatTrimApplied, isTrue);
      expect(plan2.end, beatDuration(124) * 21);
      expect(plan2.end < const Duration(milliseconds: 10200), isTrue);
    });

    test('beat trim keeps exact end when under one beat', () {
      final plan = planMusicLoop(
        start: Duration.zero,
        segmentDuration: const Duration(seconds: 4),
        targetEnd: const Duration(milliseconds: 300),
        bpm: 72,
        beatTrim: true,
      );
      expect(plan.beatTrimApplied, isFalse);
      expect(plan.end, const Duration(milliseconds: 300));
      expect(plan.segments.single.duration, const Duration(milliseconds: 300));
    });

    test('refuses nonsense and runaway loops', () {
      expect(
        () => planMusicLoop(
          start: Duration.zero,
          segmentDuration: Duration.zero,
          targetEnd: const Duration(seconds: 4),
        ),
        throwsArgumentError,
      );
      expect(
        () => planMusicLoop(
          start: const Duration(seconds: 4),
          segmentDuration: const Duration(seconds: 4),
          targetEnd: const Duration(seconds: 4),
        ),
        throwsArgumentError,
      );
      expect(
        () => planMusicLoop(
          start: Duration.zero,
          segmentDuration: const Duration(seconds: 4),
          targetEnd: const Duration(seconds: 10),
          beatTrim: true,
        ),
        throwsArgumentError,
      );
      expect(
        () => planMusicLoop(
          start: Duration.zero,
          segmentDuration: const Duration(milliseconds: 100),
          targetEnd: const Duration(hours: 1),
        ),
        throwsArgumentError,
      );
    });
  });

  group('controller music loop + beat trim', () {
    test('addBundledMusic loops to timeline end, one undo', () async {
      final dir = await Directory.systemTemp.createTemp('tongcut-loop-add');
      addTearDown(() => dir.delete(recursive: true));
      final track = (await loadBundledMusic()).firstWhere(
        (t) => t.id == 'music-festival-pulse',
      ); // 124 BPM, 4s
      final installed = await installBundledMusic(track, musicDirectory: dir);
      final controller = EditorController(
        gateway: _FakeGateway(),
        project: _project(),
      );
      addTearDown(controller.dispose);
      controller.addBundledMusic(
        track,
        installed.path,
        loopToTimelineEnd: true,
      );
      final clips = _audioClips(controller);
      expect(clips.map((c) => c.duration.inSeconds), [4, 4, 2]);
      expect(clips.last.end, const Duration(seconds: 10));
      expect(clips.map((c) => c.properties['musicLoopIndex']), [0, 1, 2]);
      expect(controller.status, contains('looped 3x'));
      controller.undo();
      expect(_audioClips(controller), isEmpty);
      controller.redo();
      expect(_audioClips(controller), hasLength(3));
    });

    test('addBundledMusic loop + beat trim ends on the grid', () async {
      final dir = await Directory.systemTemp.createTemp('tongcut-loop-beat');
      addTearDown(() => dir.delete(recursive: true));
      final track = (await loadBundledMusic()).firstWhere(
        (t) => t.id == 'music-festival-pulse',
      ); // 124 BPM
      final installed = await installBundledMusic(track, musicDirectory: dir);
      final controller = EditorController(
        gateway: _FakeGateway(),
        project: _project(),
      );
      addTearDown(controller.dispose);
      controller.addBundledMusic(
        track,
        installed.path,
        loopToTimelineEnd: true,
        beatTrim: true,
      );
      final clips = _audioClips(controller);
      // 10s at 124 BPM floors to 20 beats = 9.677s.
      expect(clips.last.end, beatDuration(124) * 20);
      expect(controller.status, contains('20 beats'));
    });

    test('beat trim alone snaps single clip, never past source', () async {
      final dir = await Directory.systemTemp.createTemp('tongcut-beat-one');
      addTearDown(() => dir.delete(recursive: true));
      final tracks = await loadBundledMusic();
      final river = tracks.firstWhere(
        (t) => t.id == 'music-river-calm',
      ); // 72 BPM: 4s = 4.8 beats
      final installed = await installBundledMusic(river, musicDirectory: dir);
      final controller = EditorController(
        gateway: _FakeGateway(),
        project: _project(),
      );
      addTearDown(controller.dispose);
      controller.addBundledMusic(river, installed.path, beatTrim: true);
      final clip = _audioClips(controller).single;
      // Nearest would be 5 beats (4.167s > 4s source): floors to 4.
      expect(clip.duration, beatDuration(72) * 4);
      expect(clip.duration <= river.duration, isTrue);
    });

    test('loop stops before the next audio clip', () async {
      final dir = await Directory.systemTemp.createTemp('tongcut-loop-next');
      addTearDown(() => dir.delete(recursive: true));
      final track = (await loadBundledMusic()).firstWhere(
        (t) => t.id == 'music-festival-pulse',
      );
      final installed = await installBundledMusic(track, musicDirectory: dir);
      final controller = EditorController(
        gateway: _FakeGateway(),
        project: _project(
          audioClips: [
            core.Clip(
              id: 'a-next',
              start: const Duration(seconds: 6),
              duration: const Duration(seconds: 2),
              mediaId: 'media-2',
              label: 'voice.m4a',
              properties: const {'audioRole': 'voice'},
            ),
          ],
        ),
      );
      addTearDown(controller.dispose);
      controller.addBundledMusic(
        track,
        installed.path,
        loopToTimelineEnd: true,
      );
      final music = _audioClips(controller)
          .where((c) => c.properties['bundledMusicId'] == track.id)
          .toList();
      expect(music.map((c) => c.duration.inSeconds), [4, 2]);
      expect(music.last.end, const Duration(seconds: 6));
    });

    test('selected clip: set BPM, beat-trim, loop to end', () {
      final controller = EditorController(
        gateway: _FakeGateway(),
        project: _project(
          audioClips: [
            core.Clip(
              id: 'a1',
              start: Duration.zero,
              duration: const Duration(milliseconds: 4100),
              mediaId: 'media-2',
              label: 'song.mp3',
              properties: const {'audioRole': 'music'},
            ),
          ],
        ),
      );
      addTearDown(controller.dispose);
      controller.selectClip('a1');
      // No BPM yet: beat trim refuses honestly, clip unchanged.
      controller.beatTrimSelectedMusic();
      expect(controller.status, contains('needs a BPM'));
      expect(_audioClips(controller).single.duration.inMilliseconds, 4100);
      controller.setSelectedMusicBpm(120);
      expect(controller.musicBpmOf(_audioClips(controller).single), 120);
      controller.beatTrimSelectedMusic();
      // 4.1s at 120 BPM -> 8 beats = 4.0s.
      expect(
        _audioClips(controller).single.duration,
        const Duration(seconds: 4),
      );
      controller.loopSelectedMusicToTimelineEnd(beatTrim: true);
      final clips = _audioClips(controller);
      expect(clips.map((c) => c.duration.inSeconds), [4, 4, 2]);
      expect(clips.last.end, const Duration(seconds: 10));
      expect(controller.status, contains('looped 3x'));
      controller.undo();
      expect(_audioClips(controller), hasLength(1));
    });

    test('invalid BPM refused; already-at-end loop is a no-op status', () {
      final controller = EditorController(
        gateway: _FakeGateway(),
        project: _project(
          audioClips: [
            core.Clip(
              id: 'a1',
              start: Duration.zero,
              duration: const Duration(seconds: 10),
              mediaId: 'media-2',
              label: 'song.mp3',
              properties: const {'audioRole': 'music', 'musicBpm': 100},
            ),
          ],
        ),
      );
      addTearDown(controller.dispose);
      controller.selectClip('a1');
      controller.setSelectedMusicBpm(999);
      expect(controller.status, contains('BPM must be between'));
      expect(controller.musicBpmOf(_audioClips(controller).single), 100);
      controller.loopSelectedMusicToTimelineEnd();
      expect(controller.status, contains('already reaches'));
      expect(_audioClips(controller), hasLength(1));
    });

    test('real FFmpeg preview mix covers looped repeats', () async {
      final ffmpeg = Platform.environment['TONGCUT_FFMPEG'] ?? 'ffmpeg';
      final probe = await Process.run(ffmpeg, ['-version']);
      if (probe.exitCode != 0) {
        markTestSkipped('ffmpeg not available on this host');
        return;
      }
      final dir = await Directory.systemTemp.createTemp('tongcut-loop-ff');
      addTearDown(() => dir.delete(recursive: true));
      final track = (await loadBundledMusic()).firstWhere(
        (t) => t.id == 'music-festival-pulse',
      );
      final installed = await installBundledMusic(track, musicDirectory: dir);
      final controller = EditorController(
        gateway: _FakeGateway(),
        project: _project(),
      );
      addTearDown(controller.dispose);
      controller.addBundledMusic(
        track,
        installed.path,
        loopToTimelineEnd: true,
      );
      final plan = planPreviewAudio(
        project: controller.project,
        bin: controller.binById,
        from: Duration.zero,
        outputPath: '${dir.path}/mix.wav',
      );
      expect(plan.segments, hasLength(3));
      final run = await Process.run(ffmpeg, plan.args);
      expect(run.exitCode, 0, reason: '${run.stderr}');
      // 10s of 48kHz stereo 16-bit PCM plus header, non-silent in
      // the last repeat too (samples past 8s).
      final bytes = File(plan.outputPath).readAsBytesSync();
      expect(bytes.length, greaterThan(10 * 48000 * 2 * 2 - 48000));
      final data = ByteData.sublistView(bytes);
      var peakLate = 0;
      for (var i = 44 + 8 * 48000 * 4; i + 1 < bytes.length; i += 2) {
        final v = data.getInt16(i, Endian.little).abs();
        if (v > peakLate) peakLate = v;
      }
      expect(peakLate, greaterThan(1000));
    });
  });

  group('share service', () {
    late Directory dir;
    late File exported;
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('tongcut-share');
      exported = File('${dir.path}/reel.mp4')
        ..writeAsBytesSync(List.filled(2048, 3));
    });
    tearDown(() => dir.delete(recursive: true));

    test('mime types by extension, template JSON', () {
      expect(mimeTypeForSharePath('/x/reel.mp4'), 'video/mp4');
      expect(mimeTypeForSharePath('/x/reel.mov'), 'video/quicktime');
      expect(
        mimeTypeForSharePath('/x/a.tongcut-template.json'),
        'application/json',
      );
      expect(mimeTypeForSharePath('/x/a.bin'), 'application/octet-stream');
      expect(mimeTypeForSharePath('/x/noext'), 'application/octet-stream');
    });

    test('native platforms call the share channel with mime', () async {
      for (final platform in [
        SharePlatform.android,
        SharePlatform.ios,
        SharePlatform.macos,
        SharePlatform.windows,
      ]) {
        MethodCall? call;
        final channel = MethodChannel('test-share-${platform.name}');
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (c) async {
              call = c;
              return true;
            });
        addTearDown(
          () => TestDefaultBinaryMessengerBinding
              .instance
              .defaultBinaryMessenger
              .setMockMethodCallHandler(channel, null),
        );
        final service = PlatformShareService(
          platform: platform,
          channel: channel,
        );
        expect(service.hasNativeShareSheet, isTrue);
        final result = await service.shareFile(
          exported.path,
          subject: 'Reel',
          text: 'Made with TongCut',
        );
        expect(result.outcome, ShareOutcome.nativeSheetShown);
        expect(call!.method, 'shareFile');
        final args = call!.arguments as Map;
        expect(args['path'], exported.path);
        expect(args['mimeType'], 'video/mp4');
        expect(args['subject'], 'Reel');
      }
    });

    test('native failure and missing plugin are honest failures', () async {
      final channel = MethodChannel('test-share-fail');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            channel,
            (c) async =>
                throw PlatformException(code: 'share', message: 'nope'),
          );
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );
      final service = PlatformShareService(
        platform: SharePlatform.android,
        channel: channel,
      );
      final result = await service.shareFile(exported.path);
      expect(result.outcome, ShareOutcome.failed);
      expect(result.message, contains('nope'));
      expect(result.message, contains(exported.path));

      final unwired = PlatformShareService(
        platform: SharePlatform.ios,
        channel: const MethodChannel('test-share-unwired'),
      );
      final missing = await unwired.shareFile(exported.path);
      expect(missing.outcome, ShareOutcome.failed);
      expect(missing.message, contains('No share sheet is wired'));
    });

    test('missing/empty file refused before any platform call', () async {
      var called = false;
      final service = PlatformShareService(
        platform: SharePlatform.linux,
        processRunner: (e, a) async {
          called = true;
          return 1;
        },
        clipboardWriter: (t) async => called = true,
      );
      final missing = await service.shareFile('${dir.path}/nope.mp4');
      expect(missing.outcome, ShareOutcome.failed);
      final empty = File('${dir.path}/empty.mp4')..writeAsBytesSync([]);
      final emptyResult = await service.shareFile(empty.path);
      expect(emptyResult.outcome, ShareOutcome.failed);
      expect(called, isFalse);
    });

    test('Windows native sheet failure falls back honestly', () async {
      // Slice 15: Windows has a real WinRT share UI; when it
      // cannot be shown (channel returns false / is unwired) the
      // Explorer-select + clipboard fallback runs and the message
      // says the sheet did not open -- never that it did.
      for (final wired in [true, false]) {
        final commands = <(String, List<String>)>[];
        String? copied;
        final channel = MethodChannel('test-share-windows-$wired');
        if (wired) {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(channel, (c) async => false);
          addTearDown(
            () => TestDefaultBinaryMessengerBinding
                .instance
                .defaultBinaryMessenger
                .setMockMethodCallHandler(channel, null),
          );
        }
        final service = PlatformShareService(
          platform: SharePlatform.windows,
          channel: channel,
          processRunner: (e, a) async {
            commands.add((e, a));
            return 1;
          },
          clipboardWriter: (t) async => copied = t,
        );
        expect(service.hasNativeShareSheet, isTrue);
        final result = await service.shareFile(exported.path);
        expect(result.outcome, ShareOutcome.fallbackFolderOpened);
        expect(commands.single.$1, 'explorer.exe');
        expect(commands.single.$2, ['/select,', exported.path]);
        expect(copied, exported.path);
        expect(
          result.message,
          contains(
            wired
                ? 'The Windows share sheet did not open'
                : 'No share sheet is wired in this Windows build',
          ),
        );
        expect(result.message, isNot(contains('Share sheet opened')));
      }
      expect(SharePlatform.linux.hasNativeShareSheet, isFalse);
    });

    test('Linux fallback: xdg-open folder; failure still copies', () async {
      final commands = <(String, List<String>)>[];
      final service = PlatformShareService(
        platform: SharePlatform.linux,
        processRunner: (e, a) async {
          commands.add((e, a));
          return 1;
        },
        clipboardWriter: (t) async {},
      );
      final result = await service.shareFile(exported.path);
      expect(result.outcome, ShareOutcome.fallbackFolderOpened);
      expect(commands.single.$1, 'xdg-open');
      expect(commands.single.$2, [dir.path]);
      expect(result.message, contains('no native share sheet on Linux'));

      final broken = PlatformShareService(
        platform: SharePlatform.linux,
        processRunner: (e, a) async => throw const ProcessException('x', []),
        clipboardWriter: (t) async {},
      );
      final copiedOnly = await broken.shareFile(exported.path);
      expect(copiedOnly.outcome, ShareOutcome.fallbackPathCopied);
    });

    test('export records lastExportedFilePath for sharing', () async {
      final controller = EditorController(gateway: _FakeGateway());
      addTearDown(controller.dispose);
      expect(controller.lastExportedFilePath, isNull);
      final src = File('${dir.path}/src.mp4')
        ..writeAsBytesSync(List.filled(64, 1));
      expect(await controller.importFile(src.path), isTrue);
      final out = '${dir.path}/final.mp4';
      expect(
        await controller.exportTo(finalOutputPath: out),
        isTrue,
        reason: controller.status,
      );
      expect(controller.lastExportedFilePath, out);
      expect(File(out).existsSync(), isTrue);
    });
  });

  group('share + loop UI', () {
    testWidgets('audio sheet loop/beat toggles drive the add', (tester) async {
      final dir = Directory.systemTemp.createTempSync('tongcut-loop-ui');
      addTearDown(() => dir.deleteSync(recursive: true));
      final tracks = (await tester.runAsync(loadBundledMusic))!;
      final installedPaths = (await tester.runAsync(() async {
        return {
          for (final track in tracks)
            track.id: (await installBundledMusic(
              track,
              musicDirectory: dir,
            )).path,
        };
      }))!;
      final controller = EditorController(
        gateway: _FakeGateway(),
        project: _project().copyWith(
          timeline: core.Timeline.empty(),
          mediaAssets: const [],
        ),
      );
      addTearDown(controller.dispose);
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: tongCutTheme(),
          home: Scaffold(
            body: Builder(
              builder: (context) => FilledButton(
                onPressed: () => showAudioSheet(
                  context,
                  controller,
                  musicLoader: () async => tracks,
                  musicPlayer: _FakePlayer(),
                  musicInstaller: (track) async => InstalledMusic(
                    track: track,
                    path: installedPaths[track.id]!,
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('music-loop-toggle')), findsOneWidget);
      expect(find.byKey(const Key('music-beat-trim-toggle')), findsOneWidget);
      // Loop defaults on; turn beat trim on, then add the 124 BPM loop.
      await tester.tap(find.byKey(const Key('music-beat-trim-toggle')));
      await tester.pumpAndSettle();
      final first = tracks.firstWhere((t) => t.id == 'music-festival-pulse');
      await tester.ensureVisible(find.byKey(Key('music-add-${first.id}')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(Key('music-add-${first.id}')));
      await tester.pumpAndSettle();
      final clips = _audioClips(controller);
      expect(clips.length, greaterThan(1));
      expect(clips.last.end, beatDuration(first.bpm) * 20);
    });

    testWidgets('templates screen Share button shares the file', (
      tester,
    ) async {
      final template = userTemplateFromProject(
        _project(),
        id: 'template-1',
        name: 'My wedding',
        now: DateTime.utc(2026, 12, 27),
      );
      String? notice;
      await tester.pumpWidget(
        MaterialApp(
          theme: tongCutTheme(),
          home: TemplatesScreen(
            onUseTemplate: (_) {},
            loader: () async => const [],
            userTemplates: [template],
            onShareUserTemplate: (t) async {
              notice = 'shared ${t.id}';
              return 'Share sheet opened for My-wedding.tongcut-template.json.';
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('share-user-template-template-1')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('share-user-template-template-1')));
      await tester.pumpAndSettle();
      expect(notice, 'shared template-1');
      expect(find.byKey(const Key('user-template-notice')), findsOneWidget);
    });

    testWidgets('editor share button disabled until export, then shares', (
      tester,
    ) async {
      final dir = Directory.systemTemp.createTempSync('tongcut-share-ui');
      addTearDown(() => dir.deleteSync(recursive: true));
      final share = _RecordingShareService(SharePlatform.android);
      final controller = EditorController(
        gateway: _FakeGateway(),
        project: _project().copyWith(
          timeline: core.Timeline.empty(),
          mediaAssets: const [],
        ),
      );
      addTearDown(controller.dispose);
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: tongCutTheme(),
          home: EditorScreen(controller: controller, shareService: share),
        ),
      );
      await tester.pumpAndSettle();
      final button = tester.widget<IconButton>(
        find.byKey(const Key('share-export-button')),
      );
      expect(button.onPressed, isNull);
      // Complete a real (fake-gateway) export, then share it.
      final src = File('${dir.path}/src.mp4')
        ..writeAsBytesSync(List.filled(64, 1));
      await tester.runAsync(() async {
        await controller.importFile(src.path);
        await controller.exportTo(finalOutputPath: '${dir.path}/out.mp4');
      });
      for (var i = 0; i < 50 && controller.lastExportedFilePath == null; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.pumpAndSettle();
      expect(controller.lastExportedFilePath, '${dir.path}/out.mp4', reason: controller.status);
      await tester.tap(find.byKey(const Key('share-export-button')));
      await tester.pumpAndSettle();
      expect(share.shared, ['${dir.path}/out.mp4']);
    });
  });
}
