import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tongcut/design/theme.dart';
import 'package:tongcut/editor/editor_controller.dart';
import 'package:tongcut/editor/media_gateway.dart';
import 'package:tongcut/editor/music_library.dart';
import 'package:tongcut/editor/tool_sheets.dart';
import 'package:tongcut/home/draft_store.dart';
import 'package:tongcut/home/user_template.dart';
import 'package:tongcut/preview/preview_audio.dart';
import 'package:tongcut/screens/templates_screen.dart';
import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_export/tongcut_export.dart';

/// Music browser/bundling + save-own-template slice: the 4 own
/// generated loops load from the licence manifest, install verified
/// (SHA-256 + WAV header), preview-play and add to the timeline as
/// music clips; a project saves as an own template (media becomes
/// placeholder slots, bundled music kept, no device paths), lists,
/// instantiates as a fresh draft, and exports/imports as a shareable
/// template file. Real FFmpeg renders the added loop when present.
/// Device playback/share sheet: NOT RUN here.
class _FakeGateway extends MediaGateway {
  @override
  String? get exportVideoEncoder => null;
  @override
  Future<String> probeJson(String path) async => '{}';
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

class _FakePlayer implements PreviewAudioPlayer {
  final List<String> played = [];
  int stops = 0;
  @override
  String get label => 'fake';
  @override
  Future<void> play(String path) async => played.add(path);
  @override
  Future<void> stop() async => stops++;
}

class _TamperBundle extends AssetBundle {
  @override
  Future<ByteData> load(String key) async =>
      ByteData.sublistView(Uint8List.fromList(List.filled(176444, 7)));
  @override
  Future<T> loadStructuredData<T>(
    String key,
    Future<T> Function(String value) parser,
  ) => throw UnimplementedError();
}

core.Project _project() {
  final now = DateTime.utc(2026, 12, 27);
  return core.Project(
    id: 'p1',
    name: 'Wedding reel',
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
              duration: const Duration(seconds: 4),
              mediaId: 'media-1',
              label: 'IMG_0001.mp4',
              properties: const {'lutPath': '/home/user/secret.cube'},
            ),
          ],
        ),
        core.Track(
          id: 'track-text',
          type: core.TrackType.text,
          name: 'Text',
          clips: [
            core.Clip(
              id: 't1',
              start: Duration.zero,
              duration: const Duration(seconds: 4),
              label: 'Names',
              text: 'Aman ♥ Simran',
            ),
          ],
        ),
        core.Track(
          id: 'track-audio',
          type: core.TrackType.audio,
          name: 'Audio',
        ),
      ],
    ),
    mediaAssets: [
      core.MediaAsset(
        id: 'media-1',
        uri: '/home/user/Videos/IMG_0001.mp4',
        kind: core.MediaKind.video,
        duration: const Duration(seconds: 4),
        displayName: 'IMG_0001.mp4',
      ),
    ],
    createdAt: now,
    modifiedAt: now,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('bundled own music', () {
    test('catalogue: 144 own loops with complete MIT licence records', () async {
      final tracks = await loadBundledMusic();
      expect(tracks, hasLength(144));
      expect(
        tracks.map((t) => t.id),
        containsAll([
          'music-celebration-day',
          'music-city-steps',
          'music-coastal-breeze',
          'music-deep-work',
          'music-festival-pulse',
          'music-forest-path',
          'music-garden-party-loop',
          'music-matte-morning',
          'music-midnight-city',
          'music-mountain-air',
          'music-night-drive',
          'music-rainy-window',
          'music-river-calm',
          'music-starlight',
          'music-study-focus',
          'music-sunrise-run',
        ]),
      );
      for (final track in tracks) {
        expect(track.licence, 'MIT', reason: track.id);
        expect(track.creator, contains('TongCut'), reason: track.id);
        expect(track.seconds, 4.0);
        expect(track.sampleRate, 22050);
        expect(track.channels, 1);
        expect(track.bpm, greaterThan(0));
      }
    });

    test('install verifies SHA-256 + WAV header, writes real file', () async {
      final dir = await Directory.systemTemp.createTemp('tongcut-music');
      addTearDown(() => dir.delete(recursive: true));
      final track = (await loadBundledMusic()).first;
      final installed = await installBundledMusic(track, musicDirectory: dir);
      final bytes = File(installed.path).readAsBytesSync();
      expect(bytes.length, track.bytes);
      expect(String.fromCharCodes(bytes.sublist(0, 4)), 'RIFF');
      // Reinstall over a corrupted copy rewrites it.
      File(installed.path).writeAsBytesSync(List.filled(track.bytes, 1));
      await installBundledMusic(track, musicDirectory: dir);
      expect(File(installed.path).readAsBytesSync(), bytes);
    });

    test('tampered bundled bytes are refused, nothing installed', () async {
      final dir = await Directory.systemTemp.createTemp('tongcut-music-bad');
      addTearDown(() => dir.delete(recursive: true));
      final track = (await loadBundledMusic()).first;
      await expectLater(
        installBundledMusic(
          track,
          musicDirectory: dir,
          bundle: _TamperBundle(),
        ),
        throwsFormatException,
      );
      expect(dir.listSync(), isEmpty);
    });

    test('add to timeline: music clip, bin asset, undoable', () async {
      final dir = await Directory.systemTemp.createTemp('tongcut-music-add');
      addTearDown(() => dir.delete(recursive: true));
      final track = (await loadBundledMusic())[1];
      final installed = await installBundledMusic(track, musicDirectory: dir);
      final controller = EditorController(
        gateway: _FakeGateway(),
        project: _project(),
      );
      addTearDown(controller.dispose);
      controller.addBundledMusic(track, installed.path);
      final audio = controller.timeline.tracks.firstWhere(
        (t) => t.type == core.TrackType.audio,
      );
      expect(audio.clips, hasLength(1));
      final clip = audio.clips.single;
      expect(clip.label, track.name);
      expect(clip.duration, track.duration);
      expect(clip.properties['bundledMusicId'], track.id);
      expect(clip.properties['audioRole'], 'music');
      expect(controller.binById[clip.mediaId]!.uri, installed.path);
      expect(controller.project.mediaById(clip.mediaId!)!.uri, installed.path);
      // Preview-audio plan includes the loop as a segment.
      final plan = planPreviewAudio(
        project: controller.project,
        bin: controller.binById,
        from: Duration.zero,
        outputPath: '${dir.path}/mix.wav',
      );
      expect(plan.segments.map((s) => s.clipId), contains(clip.id));
      expect(plan.args.join(' '), contains(installed.path));
      controller.undo();
      expect(
        controller.timeline.tracks
            .firstWhere((t) => t.type == core.TrackType.audio)
            .clips,
        isEmpty,
      );
    });

    test('real FFmpeg renders the added loop (non-silent mix)', () async {
      final ffmpeg = Platform.environment['TONGCUT_FFMPEG'] ?? 'ffmpeg';
      final probe = await Process.run(ffmpeg, ['-version']);
      if (probe.exitCode != 0) {
        markTestSkipped('ffmpeg not available on this host');
        return;
      }
      final dir = await Directory.systemTemp.createTemp('tongcut-music-ff');
      addTearDown(() => dir.delete(recursive: true));
      final track = (await loadBundledMusic()).first;
      final installed = await installBundledMusic(track, musicDirectory: dir);
      final controller = EditorController(
        gateway: _FakeGateway(),
        project: _project(),
      );
      addTearDown(controller.dispose);
      controller.addBundledMusic(track, installed.path);
      final plan = planPreviewAudio(
        project: controller.project,
        bin: controller.binById,
        from: Duration.zero,
        outputPath: '${dir.path}/mix.wav',
      );
      final run = await Process.run(ffmpeg, plan.args);
      expect(run.exitCode, 0, reason: '${run.stderr}');
      final bytes = File(plan.outputPath).readAsBytesSync();
      expect(bytes.length, greaterThan(44));
      // Non-silent: some PCM sample well above zero.
      final data = ByteData.sublistView(bytes);
      var peak = 0;
      for (var i = 44; i + 1 < bytes.length; i += 2) {
        final v = data.getInt16(i, Endian.little).abs();
        if (v > peak) peak = v;
      }
      expect(peak, greaterThan(1000));
    });

    testWidgets('audio sheet: preview play/stop + add from browser', (
      tester,
    ) async {
      final dir = Directory.systemTemp.createTempSync('tongcut-music-ui');
      addTearDown(() => dir.deleteSync(recursive: true));
      final tracks = (await tester.runAsync(loadBundledMusic))!;
      // Pre-install (real IO) so the sheet's installer can complete
      // in the fake-async zone.
      final installedPaths = (await tester.runAsync(() async {
        return {
          for (final track in tracks)
            track.id: (await installBundledMusic(
              track,
              musicDirectory: dir,
            )).path,
        };
      }))!;
      final player = _FakePlayer();
      final controller = EditorController(
        gateway: _FakeGateway(),
        project: _project(),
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
                  musicLoader: () async => tracks,
                  musicPlayer: player,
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
      expect(find.text('Own music library'), findsOneWidget);
      for (final track in tracks) {
        expect(find.byKey(Key('music-track-${track.id}')), findsOneWidget);
      }
      final first = tracks.first;
      await tester.tap(find.byKey(Key('music-preview-${first.id}')));
      await tester.pumpAndSettle();
      expect(player.played, hasLength(1));
      expect(player.played.single, endsWith(first.fileName));
      await tester.tap(find.byKey(Key('music-preview-${first.id}')));
      await tester.pumpAndSettle();
      expect(player.stops, greaterThan(0));
      await tester.tap(find.byKey(Key('music-add-${first.id}')));
      await tester.pumpAndSettle();
      final audio = controller.timeline.tracks.firstWhere(
        (t) => t.type == core.TrackType.audio,
      );
      expect(audio.clips.single.properties['bundledMusicId'], first.id);
    });
  });

  group('save own template', () {
    Future<(DraftStore, Directory, UserTemplate)> saved() async {
      final dir = await Directory.systemTemp.createTemp('tongcut-tpl');
      addTearDown(() => dir.delete(recursive: true));
      final store = DraftStore(dir);
      final controller = EditorController(
        gateway: _FakeGateway(),
        project: _project(),
      );
      addTearDown(controller.dispose);
      final track = (await loadBundledMusic()).firstWhere(
        (t) => t.id == 'music-festival-pulse',
      );
      final installed = await installBundledMusic(track, musicDirectory: dir);
      controller.addBundledMusic(track, installed.path);
      final template = userTemplateFromProject(
        controller.project,
        id: 'template-1',
        name: 'My wedding',
        now: DateTime.utc(2026, 12, 27),
      );
      store.saveUserTemplate(template);
      return (store, dir, template);
    }

    test('sanitised: slots, bundled music kept, no paths/media', () async {
      final (store, _, template) = await saved();
      expect(template.placeholderCount, 1);
      expect(template.bundledMusicIds, {'music-festival-pulse'});
      final encoded = template.encodeToString();
      expect(encoded, isNot(contains('/home/user')));
      expect(encoded, isNot(contains('IMG_0001.mp4')));
      expect(encoded, isNot(contains('secret.cube')));
      expect(encoded, contains('bundled-music:music-festival-pulse'));
      expect(encoded, contains('Aman'));
      final listed = store.listUserTemplates();
      expect(listed.templates.single.name, 'My wedding');
      expect(listed.corrupt, isEmpty);
    });

    test('instantiate: fresh draft, music re-pointed to install', () async {
      final (_, dir, template) = await saved();
      final project = template.instantiate(
        id: 'project-new',
        now: DateTime.utc(2026, 12, 28),
        installedMusicPaths: {
          'music-festival-pulse': '${dir.path}/festival-pulse.wav',
        },
      );
      expect(project.id, 'project-new');
      expect(project.name, 'My wedding project');
      expect(project.missingMediaIds, isEmpty);
      expect(project.mediaAssets.single.uri, '${dir.path}/festival-pulse.wav');
      final video = project.timeline.tracks.firstWhere(
        (t) => t.type == core.TrackType.video,
      );
      expect(video.clips.single.mediaId, isNull);
      expect(video.clips.single.properties['templatePlaceholder'], isTrue);
    });

    test('export/import template file round-trip; bad files refused', () async {
      final (store, dir, template) = await saved();
      final exported = store.exportUserTemplateFile(
        template,
        '${dir.path}/share/my-wedding${UserTemplate.fileExtension}',
      );
      expect(exported.existsSync(), isTrue);
      final imported = store.importUserTemplateFile(
        exported.path,
        newId: 'template-2',
      );
      expect(imported.name, 'My wedding');
      expect(store.listUserTemplates().templates, hasLength(2));
      // Not a template file.
      final junk = File('${dir.path}/junk.json')
        ..writeAsStringSync(jsonEncode({'kind': 'nope'}));
      expect(
        () => store.importUserTemplateFile(junk.path, newId: 'x'),
        throwsFormatException,
      );
      // Hand-edited snapshot smuggling a local path is refused.
      final smuggled = jsonDecode(template.encodeToString()) as Map;
      final project = (smuggled['project'] as Map)['project'] as Map;
      (project['mediaAssets'] as List).first['uri'] = '/etc/passwd';
      final evil = File('${dir.path}/evil${UserTemplate.fileExtension}')
        ..writeAsStringSync(jsonEncode(smuggled));
      expect(
        () => store.importUserTemplateFile(evil.path, newId: 'y'),
        throwsFormatException,
      );
      store.deleteUserTemplate('template-2');
      expect(store.listUserTemplates().templates, hasLength(1));
    });

    testWidgets('templates screen lists own template, Use fires', (
      tester,
    ) async {
      final (_, _, template) = (await tester.runAsync(saved))!;
      UserTemplate? used;
      await tester.pumpWidget(
        MaterialApp(
          theme: tongCutTheme(),
          home: TemplatesScreen(
            onUseTemplate: (_) {},
            loader: () async => const [],
            userTemplates: [template],
            onUseUserTemplate: (t) => used = t,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Your templates'), findsOneWidget);
      expect(find.byKey(const Key('user-template-template-1')), findsOneWidget);
      await tester.tap(find.byKey(const Key('use-user-template-template-1')));
      expect(used?.id, 'template-1');
    });
  });
}
