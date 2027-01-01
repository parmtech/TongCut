import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tongcut/design/theme.dart';
import 'package:tongcut/editor/editor_controller.dart';
import 'package:tongcut/editor/media_gateway.dart';
import 'package:tongcut/l10n/app_locale.dart';
import 'package:tongcut/preview/proxy_media.dart';
import 'package:tongcut/screens/settings_screen.dart';
import 'package:tongcut/settings/app_settings.dart';
import 'package:tongcut_assets/tongcut_assets.dart' as assets;
import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_export/tongcut_export.dart';
import 'package:tongcut_media/tongcut_media.dart' as media;

/// Proxy slice: generated proxy files in-app. Synthetic media via
/// real FFmpeg (skipped honestly when ffmpeg/ffprobe are absent,
/// as in ffmpeg_integration_test); cancel/failure paths use a
/// fake gateway so they are deterministic.
bool _hasFfmpeg() {
  final ffmpeg = Platform.environment['TONGCUT_FFMPEG'] ?? 'ffmpeg';
  final ffprobe = Platform.environment['TONGCUT_FFPROBE'] ?? 'ffprobe';
  try {
    return Process.runSync(ffmpeg, ['-version']).exitCode == 0 &&
        Process.runSync(ffprobe, ['-version']).exitCode == 0;
  } catch (_) {
    return false;
  }
}

media.ProbedMediaAsset _asset({
  required String id,
  required String uri,
  int width = 3840,
  int height = 2160,
  double fps = 24,
  int? bitRate,
}) => media.ProbedMediaAsset(
  id: id,
  uri: uri,
  probe: media.MediaProbe(
    kind: media.MediaKind.video,
    duration: const Duration(seconds: 2),
    bitRate: bitRate,
    video: media.VideoStreamInfo(
      index: 0,
      codec: 'h264',
      width: width,
      height: height,
      fps: fps,
      bitRate: bitRate,
    ),
    audio: media.AudioStreamInfo(index: 1, codec: 'aac', sampleRate: 48000),
  ),
);

/// Gateway whose runExport never finishes until cancelled, or
/// fails immediately — for deterministic cancel/fail tests.
class _FakeGateway extends MediaGateway {
  _FakeGateway({this.fail = false});
  final bool fail;
  String? lastOutput;

  @override
  String? get exportVideoEncoder => null;
  @override
  Future<String> probeJson(String path) =>
      throw MediaGatewayException('no probe in fake');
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
  Future<String> pickH264Encoder() async => 'libx264'; // GPL: must refuse
  @override
  ExportRun runExport(
    List<String> args, {
    required Duration totalDuration,
    void Function(double progress)? onProgress,
  }) {
    lastOutput = args.last;
    // A partial file exists while encoding, like real FFmpeg.
    File(args.last).writeAsBytesSync(List.filled(64, 7));
    onProgress?.call(0.25);
    if (fail) {
      return ExportRun(
        Future.error(MediaGatewayException('FFmpeg export failed (exit 1).')),
        () {},
      );
    }
    final completer = Completer<int>();
    return ExportRun(completer.future, () {
      if (!completer.isCompleted) completer.complete(-1);
    });
  }
}

Future<void> _makeClip(
  String path, {
  required int width,
  required int height,
  int seconds = 2,
}) async {
  // Via the gateway so the encoder is the bundled LGPL pick
  // (libopenh264 in CI's pinned build; mpeg4 is not compiled in
  // there and raw Process ffmpeg failed exit 8 on the PR head).
  await ProcessMediaGateway().generateSampleClip(
    path,
    duration: Duration(seconds: seconds),
    width: width,
    height: height,
    fps: 24,
  );
}

void main() {
  final hasFfmpeg = _hasFfmpeg();
  final skipReason = hasFfmpeg ? null : 'ffmpeg/ffprobe not on PATH';

  group('eligibility', () {
    test('large/4K/high-fps/high-bitrate only', () {
      expect(proxyEligible(_asset(id: 'a', uri: '/x.mp4')), isTrue);
      expect(
        proxyEligible(
          _asset(id: 'b', uri: '/x.mp4', width: 2560, height: 1440),
        ),
        isTrue,
      );
      expect(
        proxyEligible(
          _asset(id: 'c', uri: '/x.mp4', width: 1920, height: 1080),
        ),
        isFalse,
      );
      expect(
        proxyEligible(
          _asset(id: 'd', uri: '/x.mp4', width: 1920, height: 1080, fps: 120),
        ),
        isTrue,
      );
      expect(
        proxyEligible(
          _asset(
            id: 'e',
            uri: '/x.mp4',
            width: 1920,
            height: 1080,
            bitRate: 80000000,
          ),
        ),
        isTrue,
      );
      expect(
        proxyEligible(_asset(id: 'f', uri: '/x.mp4', width: 1280, height: 720)),
        isFalse,
      );
    });
  });

  group('cancel / failure fail closed (fake gateway)', () {
    late Directory dir;
    late File source;
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('tongcut-proxy-fake');
      source = File('${dir.path}/big.mp4')
        ..writeAsBytesSync(List.filled(1024, 3));
    });
    tearDown(() async {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });

    test('cancel deletes partial, preview stays on original', () async {
      final gateway = _FakeGateway();
      final manager = ProxyManager(
        gateway: gateway,
        cacheDir: Directory('${dir.path}/cache/proxies'),
      );
      addTearDown(manager.dispose);
      final asset = _asset(id: 'media-1', uri: source.path);
      final future = manager.ensureProxy(asset);
      // Let hashing + runExport start.
      for (var i = 0; i < 100 && gateway.lastOutput == null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(manager.entryFor('media-1')!.isGenerating, isTrue);
      expect(manager.entryFor('media-1')!.progress, 0.25);
      manager.cancel('media-1');
      expect(await future, isNull);
      final entry = manager.entryFor('media-1')!;
      expect(entry.status, ProxyGenStatus.cancelled);
      expect(File(gateway.lastOutput!).existsSync(), isFalse);
      expect(manager.previewPathFor(asset, proxyEnabled: true), source.path);
      expect(manager.statusLine, contains('cancelled'));
    });

    test('failure deletes partial, records reason, no proxy used', () async {
      final gateway = _FakeGateway(fail: true);
      final manager = ProxyManager(
        gateway: gateway,
        cacheDir: Directory('${dir.path}/cache/proxies'),
      );
      addTearDown(manager.dispose);
      final asset = _asset(id: 'media-1', uri: source.path);
      expect(await manager.ensureProxy(asset), isNull);
      final entry = manager.entryFor('media-1')!;
      expect(entry.status, ProxyGenStatus.failed);
      expect(entry.message, contains('exit 1'));
      expect(File(gateway.lastOutput!).existsSync(), isFalse);
      expect(manager.previewPathFor(asset, proxyEnabled: true), source.path);
    });

    test('export guard refuses proxy-cache inputs, allows originals', () {
      final manager = ProxyManager(
        gateway: _FakeGateway(),
        cacheDir: Directory('${dir.path}/cache/proxies'),
      );
      addTearDown(manager.dispose);
      expect(
        () => manager.assertExportUsesOriginals([
          _asset(id: 'x', uri: '${dir.path}/cache/proxies/abc.mp4'),
        ]),
        throwsStateError,
      );
      manager.assertExportUsesOriginals([
        _asset(id: 'y', uri: source.path),
      ]); // no throw
    });
  });

  group('cache clear covers proxies', () {
    test('proxies under cache/ and temp fallback are cleared', () async {
      final dir = await Directory.systemTemp.createTemp('tongcut-proxy-clear');
      addTearDown(() => dir.delete(recursive: true));
      final drafts = Directory('${dir.path}/drafts')..createSync();
      File('${drafts.path}/keep.tongcut').writeAsBytesSync(List.filled(10, 1));
      final proxies = Directory('${dir.path}/cache/proxies')
        ..createSync(recursive: true);
      File('${proxies.path}/abc.mp4').writeAsBytesSync(List.filled(50, 1));
      File('${proxies.path}/abc.json').writeAsBytesSync(List.filled(5, 1));
      final temp = Directory('${dir.path}/temp')..createSync();
      final tempProxies = Directory('${temp.path}/tongcut-proxy-cache')
        ..createSync();
      File('${tempProxies.path}/def.mp4').writeAsBytesSync(List.filled(30, 1));
      expect(cacheSizeBytes(draftsRoot: drafts, systemTemp: temp), 85);
      expect(clearCache(draftsRoot: drafts, systemTemp: temp), 85);
      expect(proxies.existsSync(), isFalse);
      expect(tempProxies.existsSync(), isFalse);
      expect(File('${drafts.path}/keep.tongcut').existsSync(), isTrue);
    });
  });

  group('real FFmpeg synthetic proxy', () {
    late Directory dir;
    late String bigPath;
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('tongcut-proxy-real');
      bigPath = '${dir.path}/big-2560.mp4';
      if (hasFfmpeg) await _makeClip(bigPath, width: 2560, height: 1440);
    });
    tearDown(() async {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });

    test('generate hash-keyed proxy, preview uses it, reuse validates, '
        'corrupt cache regenerates, changed source rekeys', () async {
      final gateway = ProcessMediaGateway();
      final cacheDir = Directory('${dir.path}/cache/proxies');
      final progressSeen = <double>[];
      late final ProxyManager manager;
      manager = ProxyManager(
        gateway: gateway,
        cacheDir: cacheDir,
        policy: assets.ProxyPolicy.forDevice(assets.DeviceClass.desktop),
        onChanged: () {
          final entry = managerEntry(manager);
          if (entry != null) progressSeen.add(entry.progress);
        },
      );
      addTearDown(manager.dispose);
      final asset = media.FfprobeParser.parseAsset(
        await gateway.probeJson(bigPath),
        id: 'media-1',
        uri: bigPath,
      );
      expect(proxyEligible(asset), isTrue);

      final entry = await manager.ensureProxy(asset);
      expect(entry, isNotNull, reason: manager.statusLine);
      expect(entry!.status, ProxyGenStatus.ready);
      expect(entry.width, 1280);
      expect(entry.height, 720);
      expect(entry.cacheKey, matches(RegExp(r'^[0-9a-f]{64}$')));
      expect(entry.proxyPath, '${cacheDir.path}/${entry.cacheKey}.mp4');
      expect(File(entry.proxyPath!).existsSync(), isTrue);
      expect(
        File('${cacheDir.path}/${entry.cacheKey}.json').existsSync(),
        isTrue,
      );
      // No partial left behind.
      expect(
        cacheDir.listSync().where((e) => e.path.contains('.part.')).length,
        0,
      );
      expect(progressSeen, isNotEmpty);
      expect(entry.progress, 1);

      // Proxy really probes as 1280x720, same duration.
      final probed = media.FfprobeParser.parseAsset(
        await gateway.probeJson(entry.proxyPath!),
        id: 'proxy',
        uri: entry.proxyPath!,
      );
      expect(probed.probe.video!.displayWidth, 1280);
      expect(probed.probe.video!.displayHeight, 720);
      expect(
        probed.duration!.inMilliseconds,
        closeTo(asset.duration!.inMilliseconds, 200),
      );

      // Preview selection: proxy when on, original when off.
      expect(
        manager.previewPathFor(asset, proxyEnabled: true),
        entry.proxyPath,
      );
      expect(manager.previewPathFor(asset, proxyEnabled: false), bigPath);
      expect(manager.statusLine, contains('export uses the original'));

      // Reuse: a fresh manager validates and does not regenerate.
      final mtime = File(entry.proxyPath!).lastModifiedSync();
      final manager2 = ProxyManager(
        gateway: gateway,
        cacheDir: cacheDir,
        policy: assets.ProxyPolicy.forDevice(assets.DeviceClass.desktop),
      );
      addTearDown(manager2.dispose);
      final reused = await manager2.ensureProxy(asset);
      expect(reused!.status, ProxyGenStatus.ready);
      expect(reused.message, contains('Reused validated proxy'));
      expect(File(entry.proxyPath!).lastModifiedSync(), mtime);

      // Corrupt cache file: detected, deleted, regenerated valid.
      File(entry.proxyPath!).writeAsBytesSync(List.filled(128, 9));
      final manager3 = ProxyManager(
        gateway: gateway,
        cacheDir: cacheDir,
        policy: assets.ProxyPolicy.forDevice(assets.DeviceClass.desktop),
      );
      addTearDown(manager3.dispose);
      final regen = await manager3.ensureProxy(asset);
      expect(regen!.status, ProxyGenStatus.ready, reason: regen.message);
      final reprobed = media.FfprobeParser.parseAsset(
        await gateway.probeJson(regen.proxyPath!),
        id: 'proxy2',
        uri: regen.proxyPath!,
      );
      expect(reprobed.probe.video!.displayWidth, 1280);

      // Changed source content lands on a different key.
      final otherPath = '${dir.path}/big-other.mp4';
      await _makeClip(otherPath, width: 2560, height: 1440, seconds: 3);
      final other = media.FfprobeParser.parseAsset(
        await gateway.probeJson(otherPath),
        id: 'media-2',
        uri: otherPath,
      );
      expect(
        await manager.cacheKeyFor(other),
        isNot(await manager.cacheKeyFor(asset)),
      );
    },
        skip: skipReason,
        // 1440p sample + three 720p proxy encodes, software
        // encoder, loaded CI runner: exceeds 30s default
        // (exact evidence 2027-01-01 PR #156, three runs).
        // Assertions unchanged, hang cap only.
        timeout: const Timeout(Duration(minutes: 2)));

    test('controller: import generates proxy, toggle off stops it, '
        'export still succeeds from original', () async {
      final gateway = ProcessMediaGateway();
      final cacheDir = Directory('${dir.path}/cache/proxies');
      final controller = EditorController(
        gateway: gateway,
        proxyCacheDir: cacheDir,
      );
      addTearDown(controller.dispose);
      controller.setCanvas(core.CanvasSettings.horizontal16x9());

      // Toggle off first: import must not generate.
      controller.proxyEditingEnabled = false;
      expect(await controller.importFile(bigPath), isTrue);
      await controller.proxyIdle;
      expect(
        cacheDir.existsSync() &&
            cacheDir
                .listSync()
                .where((e) => e.path.endsWith('.mp4'))
                .isNotEmpty,
        isFalse,
      );

      // Toggle on: background generation for the bin asset.
      controller.proxyEditingEnabled = true;
      await controller.proxyIdle;
      final entry = controller.proxyManager.entries.values.single;
      expect(entry.status, ProxyGenStatus.ready, reason: entry.message);
      expect(controller.proxyStatusLine, contains('Preview proxy ready'));
      expect(File(entry.proxyPath!).existsSync(), isTrue);

      // Preview frame still extracts (now from the proxy).
      for (var i = 0; i < 50 && controller.previewFrame == null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      expect(controller.previewFrame, isNotNull);

      // Export succeeds; planner reads asset.uri (original) and
      // the guard passes because the bin holds the original.
      final outPath = '${dir.path}/exported.mp4';
      expect(
        await controller.exportTo(
          finalOutputPath: outPath,
          tier: ResolutionTier.p720,
        ),
        isTrue,
        reason: controller.status,
      );
      expect(File(outPath).existsSync(), isTrue);
    },
        skip: skipReason,
        // 1440p sample + three 720p proxy encodes with the
        // software encoder on a loaded CI runner exceeds the
        // 30s default (exact evidence 2027-01-01, PR #156);
        // assertions unchanged, hang cap only.
        timeout: const Timeout(Duration(minutes: 2)));
  });

  testWidgets('settings text says proxies are generated', (tester) async {
    tester.view.physicalSize = const Size(390, 3000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final locale = AppLocaleController();
    final settings = AppSettingsController();
    addTearDown(locale.dispose);
    addTearDown(settings.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: tongCutTheme(),
        home: SettingsScreen(
          localeController: locale,
          settingsController: settings,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('generated low-resolution'), findsOneWidget);
    expect(find.textContaining('not created by the app yet'), findsNothing);
    expect(
      find.textContaining('Export always uses the original'),
      findsOneWidget,
    );
  });
}

ProxyEntry? managerEntry(ProxyManager manager) =>
    manager.entries.values.isEmpty ? null : manager.entries.values.first;
