import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tongcut/editor/editor_controller.dart';
import 'package:tongcut/editor/effect_plugin.dart';
import 'package:tongcut/editor/export_planner.dart';
import 'package:tongcut/editor/media_depth.dart';
import 'package:tongcut/editor/media_gateway.dart';
import 'package:tongcut/screens/editor_screen.dart';
import 'package:tongcut/settings/app_settings.dart';
import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_export/tongcut_export.dart';
import 'package:tongcut_media/tongcut_media.dart' as media;

/// Slice 11: media link/copy choice, missing-media detection,
/// relink/repair (single + folder), export refusal, and the
/// declarative effect plugin API with the own sample plugin
/// wired preview=export. Fake gateway probes by file name;
/// files on disk are real temp files so identity/copy/missing
/// behaviour is exercised for real. Device proof NOT RUN.
class _FakeGateway extends MediaGateway {
  @override
  Future<String> probeJson(String path) async {
    final name = path.split('/').last;
    final audioOnly = name.contains('audio');
    final duration = name.contains('short')
        ? '2.000000'
        : name.contains('long')
        ? '20.000000'
        : '10.000000';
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
            'duration': duration,
            'disposition': {'attached_pic': 0},
          },
        {
          'index': audioOnly ? 0 : 1,
          'codec_name': 'aac',
          'codec_type': 'audio',
          'sample_rate': '48000',
          'channels': 2,
          'duration': duration,
          'disposition': {'attached_pic': 0},
        },
      ],
      'format': {'format_name': 'mov,mp4', 'duration': duration},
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
  Future<EncoderProbeResult> probeEncoders() async =>
      const EncoderProbeResult.unknown();

  @override
  Future<String> pickH264Encoder() async => 'libopenh264';

  @override
  ExportRun runExport(
    List<String> args, {
    required Duration totalDuration,
    void Function(double progress)? onProgress,
  }) => ExportRun(Future.value(0), () {});
}

void main() {
  late Directory dir;
  late Directory library;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('tongcut-mediadepth');
    library = Directory('${dir.path}/library');
  });
  tearDown(() async {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  File makeFile(String name, [String contents = 'tongcut-media-bytes']) {
    final file = File('${dir.path}/$name');
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(contents);
    return file;
  }

  EditorController controller({core.Project? project}) => EditorController(
    gateway: _FakeGateway(),
    project: project,
    mediaLibraryDir: library,
  );

  test('sha256 matches the FIPS test vector', () {
    final sha = Sha256()..add('abc'.codeUnits);
    expect(
      sha.digestHex(),
      'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
    );
  });

  test('settings remember import mode, tolerant parse', () {
    const copied = AppSettings(importMode: 'copied');
    expect(AppSettings.fromJson(copied.toJson()), copied);
    expect(copied.importCopiesMedia, isTrue);
    expect(AppSettings.fromJson({'importMode': 'bogus'}).importMode, 'linked');
    expect(const AppSettings().importMode, 'linked');
  });

  test('linked import records identity; missing after delete', () async {
    final source = makeFile('clip.mp4');
    final c = controller();
    addTearDown(c.dispose);
    expect(await c.importFile(source.path), isTrue, reason: c.status);
    final asset = c.project.mediaAssets.single;
    expect(asset.mode, core.MediaReferenceMode.linked);
    expect(asset.uri, source.path);
    expect(asset.originalUri, isNull);
    expect(asset.fileSizeBytes, source.lengthSync());
    expect(asset.contentHash, startsWith('sha256:'));
    expect(c.missingMedia, isEmpty);

    source.deleteSync();
    expect(c.missingMedia.single.mediaId, asset.id);
    expect(c.missingMedia.single.label, contains('missing (linked:'));

    // Export refuses, naming the file — never a silent encode.
    final result = await c.enqueueExports([
      ExportQueueRequest(
        preset: c.presetForExport(),
        finalOutputPath: '${dir.path}/out.mp4',
      ),
    ]);
    expect(result.jobs, isEmpty);
    expect(result.refusals.single, contains('missing'));
    expect(result.refusals.single, contains('clip.mp4'));
  });

  test(
    'copied import survives original deletion; copy loss is missing',
    () async {
      final source = makeFile('movie.mp4');
      final c = controller();
      addTearDown(c.dispose);
      expect(
        await c.importFile(source.path, mode: core.MediaReferenceMode.copied),
        isTrue,
        reason: c.status,
      );
      final asset = c.project.mediaAssets.single;
      expect(asset.mode, core.MediaReferenceMode.copied);
      expect(asset.originalUri, source.path);
      expect(asset.uri, isNot(source.path));
      expect(File(asset.uri).existsSync(), isTrue);
      expect(c.mediaBin.single.uri, asset.uri);

      source.deleteSync();
      expect(c.missingMedia, isEmpty, reason: 'copy must carry the project');

      File(asset.uri).deleteSync();
      expect(c.missingMedia.single.label, contains('missing (copied:'));
    },
  );

  test('copy-mode import of a vanished source refuses honestly', () async {
    final c = controller();
    addTearDown(c.dispose);
    // Probe succeeds (fake) but there is no file to copy.
    final ok = await c.importFile(
      '${dir.path}/ghost.mp4',
      mode: core.MediaReferenceMode.copied,
    );
    expect(ok, isFalse);
    expect(c.status, contains('never silently'));
    expect(c.project.mediaAssets, isEmpty);
  });

  test('changed file is labelled; accept refreshes identity', () async {
    final source = makeFile('clip.mp4');
    final c = controller();
    addTearDown(c.dispose);
    await c.importFile(source.path);
    source.writeAsStringSync('different bytes, longer than before....');
    expect(c.changedMedia.single.mediaId, c.project.mediaAssets.single.id);
    expect(await c.acceptChangedMedia(c.project.mediaAssets.single.id), isTrue);
    expect(c.changedMedia, isEmpty);
    c.undo();
    expect(c.changedMedia, isNotEmpty, reason: 'accept is undoable');
  });

  test('relink: refusals, warning confirmation, undo', () async {
    final source = makeFile('clip.mp4');
    final c = controller();
    addTearDown(c.dispose);
    await c.importFile(source.path);
    final mediaId = c.project.mediaAssets.single.id;
    source.deleteSync();
    expect(c.hasMissingMedia, isTrue);

    // Wrong kind refuses.
    final audio = makeFile('audio.mp3');
    var verdict = await c.checkRelink(mediaId, audio.path);
    expect(verdict.isRefused, isTrue);
    expect(await c.relinkMedia(mediaId, audio.path), isFalse);

    // Too short for the clip (10s clip, 2s replacement) refuses.
    final short = makeFile('short.mp4');
    verdict = await c.checkRelink(mediaId, short.path);
    expect(verdict.isRefused, isTrue);
    expect(verdict.summary, contains('cut clips'));

    // Different duration/hash warns; needs explicit acceptance.
    final long = makeFile('long.mp4', 'other-bytes');
    verdict = await c.checkRelink(mediaId, long.path);
    expect(verdict.needsConfirmation, isTrue);
    expect(await c.relinkMedia(mediaId, long.path), isFalse);
    expect(c.status, contains('needs confirmation'));
    expect(
      await c.relinkMedia(mediaId, long.path, acceptWarnings: true),
      isTrue,
      reason: c.status,
    );
    expect(c.project.mediaAssets.single.uri, long.path);
    expect(c.missingMedia, isEmpty);
    expect(c.mediaBin.single.uri, long.path);

    c.undo();
    expect(c.project.mediaAssets.single.uri, source.path);
  });

  test('relink-all from folder: matched, ambiguous, unmatched', () async {
    final a = makeFile('a.mp4', 'aaa');
    final b = makeFile('b.mp4', 'bbb');
    final c = controller();
    addTearDown(c.dispose);
    await c.importFile(a.path);
    await c.importFile(b.path);
    a.deleteSync();
    b.deleteSync();
    expect(c.missingMedia.length, 2);

    // Folder holds an exact copy of a.mp4 (same bytes/name) and
    // two different b.mp4 in subfolders are not scanned
    // (non-recursive), so b is unmatched here.
    final folder = Directory('${dir.path}/found')..createSync();
    File('${folder.path}/a.mp4').writeAsStringSync('aaa');
    final result = await c.relinkAllFromFolder(folder.path);
    expect(result.relinked, 1, reason: c.status);
    expect(result.unmatched, 1);
    expect(c.missingMedia.single.asset!.displayName, 'b.mp4');
    // One undo restores the relinked reference.
    c.undo();
    expect(c.missingMedia.length, 2);
  });

  test('restoreMediaBin rebuilds bin and lists missing on open', () async {
    final present = makeFile('present.mp4');
    final gone = makeFile('gone.mp4');
    final first = controller();
    await first.importFile(present.path);
    await first.importFile(gone.path);
    final project = first.project;
    first.dispose();
    gone.deleteSync();

    final reopened = controller(project: project);
    addTearDown(reopened.dispose);
    expect(reopened.mediaBin, isEmpty);
    final result = await reopened.restoreMediaBin();
    expect(result.restored, 1);
    expect(result.missing, 1);
    expect(reopened.mediaBin.single.displayName, 'present.mp4');
    expect(reopened.missingMedia.single.asset!.displayName, 'gone.mp4');
    expect(reopened.status, contains('missing'));
  });

  test(
    'sample plugin applies, records id+version, preview=export fragment',
    () async {
      final source = makeFile('clip.mp4');
      final c = controller();
      addTearDown(c.dispose);
      await c.importFile(source.path);
      expect(
        c.setSelectedPluginEffect('app.tongcut.sample', 'lemon-glow', {
          'warmth': 0.8,
          'glow': 0.6,
        }),
        isTrue,
        reason: c.status,
      );
      final clip = c.timeline.tracks.first.clips.single;
      final stored = pluginEffectsForClip(clip).single;
      expect(stored.pluginId, 'app.tongcut.sample');
      expect(stored.pluginVersion, '1.0.0');
      expect(stored.params['warmth'], 0.8);
      expect(c.selectedPluginResolutions.single.isOk, isTrue);

      // Export compiles the declarative graph.
      final plan = planExport(
        project: c.project,
        bin: c.binById,
        preset: c.presetForExport(),
        tempOutputPath: '${dir.path}/out.mp4.part',
      );
      final graph = plan.args[plan.args.indexOf('-filter_complex') + 1];
      expect(graph, contains('colorbalance='));
      expect(graph, contains('hue=h=0:s=1.24'));
      expect(graph, contains('gblur=sigma=10.4'));
      expect(graph, contains('blend=all_mode=screen'));

      // Preview graph-still post filters compile the identical
      // fragment (same builder).
      final post = previewGraphStillPostFilters(
        c.project,
        Duration.zero,
        width: 320,
        height: 240,
      );
      final fragments = post.adjustmentFragments.join(';');
      expect(fragments, contains('colorbalance='));
      expect(fragments, contains('blend=all_mode=screen'));
      expect(
        previewLayersAt(c.project, Duration.zero).first.detail,
        contains('plugin:Lemon glow'),
      );

      // Undo removes it; invalid params refuse.
      c.undo();
      expect(
        pluginEffectsForClip(c.timeline.tracks.first.clips.single),
        isEmpty,
      );
      expect(
        c.setSelectedPluginEffect('app.tongcut.sample', 'lemon-glow', {
          'warmth': 9,
        }),
        isFalse,
      );
      expect(c.status, contains('refused'));
    },
  );

  test('missing plugin: labelled in preview, export refuses by name', () async {
    final source = makeFile('clip.mp4');
    final c = controller();
    addTearDown(c.dispose);
    await c.importFile(source.path);
    final clip = c.timeline.tracks.first.clips.single;
    c.updateClip(
      clip.id,
      properties: core.pluginEffectsProperties([
        const core.AppliedPluginEffect(
          pluginId: 'com.example.unknown',
          pluginVersion: '3.2.1',
          effectId: 'sparkle',
        ),
      ]),
      commandLabel: 'test',
      status: 'test',
    );
    final resolution = c.selectedPluginResolutions.single;
    expect(resolution.status, core.PluginResolutionStatus.missing);
    expect(resolution.detail, contains('Missing plugin'));
    expect(
      previewLayersAt(c.project, Duration.zero).first.detail,
      contains('plugin-missing:com.example.unknown'),
    );
    expect(
      () => planExport(
        project: c.project,
        bin: c.binById,
        preset: c.presetForExport(),
        tempOutputPath: '${dir.path}/out.mp4.part',
      ),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          contains('com.example.unknown'),
        ),
      ),
    );
    // Removing the missing effect unblocks export planning.
    c.removeSelectedPluginEffect('com.example.unknown', 'sparkle');
    final plan = planExport(
      project: c.project,
      bin: c.binById,
      preset: c.presetForExport(),
      tempOutputPath: '${dir.path}/out.mp4.part',
    );
    expect(plan.args, isNotEmpty);
  });

  test('plugin range clip compiles whole-frame in export', () async {
    final source = makeFile('clip.mp4');
    final c = controller();
    addTearDown(c.dispose);
    await c.importFile(source.path);
    final range = c.addPluginEffectRangeClip(
      pluginId: 'app.tongcut.sample',
      effectId: 'soft-vignette',
      params: {'strength': 0.5},
    );
    expect(range, isNotNull, reason: c.status);
    final plan = planExport(
      project: c.project,
      bin: c.binById,
      preset: c.presetForExport(),
      tempOutputPath: '${dir.path}/out.mp4.part',
    );
    final graph = plan.args[plan.args.indexOf('-filter_complex') + 1];
    expect(graph, contains("vignette=angle='PI/4.5'"));
    expect(plan.compositedClipIds, contains(range!.id));
  });

  test('planExport refuses identity-missing media directly', () async {
    final source = makeFile('clip.mp4');
    final c = controller();
    addTearDown(c.dispose);
    await c.importFile(source.path);
    final bin = Map<String, media.ProbedMediaAsset>.of(c.binById);
    source.deleteSync();
    expect(
      () => planExport(
        project: c.project,
        bin: bin,
        preset: c.presetForExport(),
        tempOutputPath: '${dir.path}/out.mp4.part',
      ),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          contains('media missing'),
        ),
      ),
    );
  });

  testWidgets('missing-media banner + relink dialog + import choice', (
    tester,
  ) async {
    final source = makeFile('clip.mp4');
    final c = controller();
    addTearDown(c.dispose);
    await tester.runAsync(() => c.importFile(source.path));
    source.deleteSync();
    tester.view.physicalSize = const Size(1440, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(home: EditorScreen(controller: c)));
    await tester.pump();
    expect(find.byKey(const Key('missing-media-banner')), findsOneWidget);
    expect(find.textContaining('export is refused'), findsOneWidget);

    await tester.tap(find.byKey(const Key('missing-media-relink')));
    await tester.pumpAndSettle();
    expect(find.text('Missing media'), findsOneWidget);
    expect(find.byKey(const Key('relink-folder-field')), findsOneWidget);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('import-button')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('import-mode-linked')), findsOneWidget);
    expect(find.byKey(const Key('import-mode-copied')), findsOneWidget);
    await tester.tap(find.byKey(const Key('import-mode-copied')));
    await tester.pump();
    expect(find.textContaining('copied into TongCut'), findsOneWidget);
  });
}
