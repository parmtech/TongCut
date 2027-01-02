import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tongcut/editor/editor_controller.dart';
import 'package:tongcut/editor/ios_media.dart';
import 'package:tongcut/editor/media_gateway.dart';
import 'package:tongcut/preview/frame_source.dart';
import 'package:tongcut_export/tongcut_export.dart';

/// K1 iOS wiring tests: bundled in-process FFmpeg gateway
/// (VideoToolbox), Photos picker import, and Photos export save.
/// The native side itself (dlopen of TongCutFFmpeg.framework, real
/// VideoToolbox encode, PHPicker, PHPhotoLibrary) is proven by the
/// RunnerTests XCTest suite in the ios-ffmpeg CI workflow on a
/// simulator; real iPhone is NOT RUN. Here the channel contract
/// and Dart behaviour are pinned down.
class FakeIosBridge extends IosNativeBridge {
  FakeIosBridge(this.paths, {this.picked = const []});

  final IosNativePaths paths;
  final List<String> picked;
  final List<bool> pickRequests = [];
  final List<(String, String)> published = [];

  @override
  Future<IosNativePaths> nativePaths() async => paths;

  @override
  Future<List<String>> pickMedia({required bool gallery}) async {
    pickRequests.add(gallery);
    return picked;
  }

  @override
  Future<String> publishExport(String path, String displayName) async {
    published.add((path, displayName));
    return 'photos-local-id-42';
  }
}

class FakeDecoderSession implements DecoderTextureSession {
  FakeDecoderSession(this.order);
  final List<String> order;

  @override
  Future<DecoderTextureHandle> open(String path, Duration position) async {
    order.add('texture-open');
    return const DecoderTextureHandle(textureId: 7, width: 320, height: 240);
  }

  @override
  Future<void> seek(Duration position) async {}

  @override
  Future<void> dispose() async {
    order.add('texture-dispose');
  }
}

class FakeGateway extends MediaGateway {
  FakeGateway([this.order]);
  final List<String>? order;
  @override
  String? get exportVideoEncoder => 'h264_videotoolbox';

  @override
  Future<String> pickH264Encoder() async => 'h264_videotoolbox';

  List<String>? lastExportArgs;

  static String probeJsonText() => jsonEncode({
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

  @override
  Future<String> probeJson(String path) async => probeJsonText();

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
    encoders: {EncoderKind.h264, EncoderKind.h265, EncoderKind.aac},
    hardwareAccelerated: true,
    source: 'fake videotoolbox probe',
  );

  @override
  ExportRun runExport(
    List<String> args, {
    required Duration totalDuration,
    void Function(double progress)? onProgress,
  }) {
    order?.add('export');
    lastExportArgs = args;
    final done = () async {
      File(args.last).writeAsBytesSync(List.filled(2048, 7));
      onProgress?.call(1.0);
      return 0;
    }();
    return ExportRun(done, () {});
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('tongcut-k1-test');
  });

  tearDown(() async {
    await tempDir.delete(recursive: true);
  });

  IosNativePaths pathsIn(Directory dir) => IosNativePaths(
    documentsDir: '${dir.path}/Documents',
    cacheDir: '${dir.path}/Library/Caches',
    importsDir: '${dir.path}/Documents/imports',
    exportsDir: '${dir.path}/Documents/exports',
    appSupportDir: '${dir.path}/Library/Application Support',
    draftsDir: '${dir.path}/Library/Application Support/drafts',
    bundledFfmpeg: true,
  );

  test('native paths parse and fail closed on missing keys', () {
    final paths = IosNativePaths.fromMap({
      'documentsDir': '/var/mobile/Documents',
      'cacheDir': '/var/mobile/Library/Caches',
      'importsDir': '/var/mobile/Documents/imports',
      'exportsDir': '/var/mobile/Documents/exports',
      'appSupportDir': '/var/mobile/Library/Application Support',
      'draftsDir': '/var/mobile/Library/Application Support/drafts',
      'bundledFfmpeg': true,
    });
    expect(paths.importsDir, endsWith('/imports'));
    // M2: drafts in Application Support, never Documents/Caches/tmp.
    expect(paths.draftsDir, contains('Application Support'));
    expect(paths.draftsDir, isNot(contains('Caches')));
    expect(paths.bundledFfmpeg, isTrue);
    expect(
      () => IosNativePaths.fromMap({'documentsDir': '/x'}),
      throwsA(isA<MediaGatewayException>()),
    );
    // Missing app-support keys fail closed (no derived fallback).
    expect(
      () => IosNativePaths.fromMap({
        'documentsDir': '/var/mobile/Documents',
        'cacheDir': '/var/mobile/Library/Caches',
        'importsDir': '/var/mobile/Documents/imports',
        'exportsDir': '/var/mobile/Documents/exports',
        'bundledFfmpeg': true,
      }),
      throwsA(isA<MediaGatewayException>()),
    );
  });

  test('channel contract: bridge sends/receives documented shapes', () async {
    const channel = MethodChannel(IosNativeBridge.channelName);
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          return switch (call.method) {
            'nativePaths' => {
              'documentsDir': '/docs',
              'cacheDir': '/caches',
              'importsDir': '/docs/imports',
              'exportsDir': '/docs/exports',
              'appSupportDir': '/library/Application Support',
              'draftsDir': '/library/Application Support/drafts',
              'bundledFfmpeg': true,
            },
            'pickMedia' => ['/docs/imports/a.mp4'],
            'publishExport' => 'photos-id-7',
            'publishPhoto' => 'photos-image-id-8',
            'runFfmpeg' => {
              'exitCode': 0,
              'stdout': Uint8List.fromList(utf8.encode('encoders')),
              'stderr': '',
            },
            _ => null,
          };
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );

    final bridge = IosNativeBridge(channel);
    expect((await bridge.nativePaths()).bundledFfmpeg, isTrue);
    expect(await bridge.pickMedia(gallery: true), ['/docs/imports/a.mp4']);
    expect(calls.last.arguments, {'gallery': true});
    expect(
      await bridge.publishExport('/docs/exports/x.mp4', 'x.mp4'),
      'photos-id-7',
    );
    expect(calls.last.arguments, {
      'path': '/docs/exports/x.mp4',
      'displayName': 'x.mp4',
    });
    // M2: app-support drafts + photo publish over the same channel.
    expect(await bridge.appSupportDir(), '/library/Application Support');
    expect(await bridge.draftsDir(), '/library/Application Support/drafts');
    expect(
      await bridge.publishPhoto('/docs/exports/photo.png', 'photo.png'),
      'photos-image-id-8',
    );
    expect(calls.last.method, 'publishPhoto');
    expect(calls.last.arguments, {
      'path': '/docs/exports/photo.png',
      'displayName': 'photo.png',
    });
    final run = await bridge.runFfmpeg('id-1', ['-encoders']);
    expect(run.exitCode, 0);
    expect(run.stdoutText, 'encoders');
  });

  test('ios gateway uses VideoToolbox and in-process channel runs', () async {
    const channel = MethodChannel(IosNativeBridge.channelName);
    final runs = <(String, List<Object?>)>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          final args = call.arguments as Map<Object?, Object?>;
          final argv = (args['args'] as List).cast<Object?>();
          runs.add((call.method, argv));
          if (argv.contains('-encoders')) {
            return {
              'exitCode': 0,
              'stdout': Uint8List.fromList(
                utf8.encode(
                  ' V..... h264_videotoolbox VideoToolbox H.264\n'
                  ' V..... hevc_videotoolbox VideoToolbox HEVC\n'
                  ' A..... aac               AAC\n',
                ),
              ),
              'stderr': '',
            };
          }
          if (call.method == 'runFfprobe') {
            return {
              'exitCode': 0,
              'stdout': Uint8List.fromList(
                utf8.encode('{"streams":[],"format":{}}'),
              ),
              'stderr': '',
            };
          }
          // Export/sample: write the output file like FFmpeg would.
          File(argv.last as String).writeAsStringSync('fake-mp4');
          return {'exitCode': 0, 'stdout': Uint8List(0), 'stderr': ''};
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );

    final gateway = IosMediaGateway(bridge: IosNativeBridge(channel));
    expect(gateway.exportVideoEncoder, 'h264_videotoolbox');
    expect(await gateway.pickH264Encoder(), 'h264_videotoolbox');

    final probe = await gateway.probeEncoders();
    expect(probe.encoders, contains(EncoderKind.h264));
    expect(probe.encoders, contains(EncoderKind.h265));
    expect(probe.encoders, contains(EncoderKind.aac));
    expect(probe.hardwareAccelerated, isTrue);
    expect(probe.source, contains('bundled iOS FFmpeg build configuration'));

    expect(await gateway.probeJson('/imports/clip.mp4'), contains('"streams"'));

    final sample = '${tempDir.path}/sample.mp4';
    await gateway.generateSampleClip(sample);
    expect(File(sample).existsSync(), isTrue);

    var progress = 0.0;
    final outPath = '${tempDir.path}/out.mp4';
    final run = gateway.runExport(
      ['-i', '/imports/clip.mp4', '-c:v', 'h264_videotoolbox', outPath],
      totalDuration: const Duration(seconds: 1),
      onProgress: (p) => progress = p,
    );
    expect(await run.done, 0);
    expect(progress, 1.0);

    // Every run is in-process via the channel and no GPL encoder
    // is ever requested. FFmpeg runs get -nostdin first; ffprobe
    // has no such option and must not receive it.
    for (final (method, argv) in runs) {
      if (method == 'runFfprobe') {
        expect(argv, isNot(contains('-nostdin')));
      } else {
        expect(argv.first, '-nostdin');
      }
      expect(argv, isNot(contains('libx264')));
      expect(argv, isNot(contains('libopenh264')));
    }
    final sampleRun = runs.firstWhere(
      (r) => r.$2.contains('testsrc2=size=320x240:rate=30:duration=6.0'),
    );
    expect(sampleRun.$2, contains('h264_videotoolbox'));
  });

  test('ios gateway surfaces native failure honestly', () async {
    const channel = MethodChannel(IosNativeBridge.channelName);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          throw PlatformException(
            code: 'ffmpeg_unavailable',
            message: 'Bundled FFmpeg framework is not embedded',
          );
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );
    final gateway = IosMediaGateway(bridge: IosNativeBridge(channel));
    await expectLater(
      gateway.probeJson('/imports/clip.mp4'),
      throwsA(isA<MediaGatewayException>()),
    );
    // Encoder probe reports the fixed bundled-build configuration
    // (build-ios.sh; -encoders list CI-XCTest-verified) without a
    // runtime native invocation -- the in-process -encoders run
    // hangs after a prior encode in the simulator (PR #152), so
    // it must not be on the export path. VP9/AV1/Opus/MP3 are
    // not in the iOS build and stay capability-refused.
    final probe = await gateway.probeEncoders();
    expect(probe.encoders, contains(EncoderKind.h264));
    expect(probe.encoders, contains(EncoderKind.h265));
    expect(probe.encoders, isNot(contains(EncoderKind.vp9)));
    expect(probe.encoders, isNot(contains(EncoderKind.av1)));
    expect(probe.encoders, isNot(contains(EncoderKind.opus)));
    expect(probe.encoders, isNot(contains(EncoderKind.mp3)));
    expect(probe.source, contains('build configuration'));
  });

  test('photos picker import + photos export through controller', () async {
    final pickedFile = File('${tempDir.path}/picked.mp4')
      ..writeAsBytesSync([1, 2, 3]);
    final bridge = FakeIosBridge(pathsIn(tempDir), picked: [pickedFile.path]);
    final gateway = FakeGateway();
    final controller = EditorController(gateway: gateway, nativeBridge: bridge);
    addTearDown(controller.dispose);

    expect(controller.canPickMedia, isTrue);
    expect(controller.canPublishToGallery, isTrue);

    final imported = await controller.importFromPicker(gallery: true);
    expect(imported, 1);
    expect(bridge.pickRequests, [true]);
    expect(controller.mediaBin, hasLength(1));
    expect(controller.videoTrack!.clips, hasLength(1));

    final ok = await controller.exportToGallery();
    expect(ok, isTrue);
    // iOS export must select VideoToolbox, not the preset's
    // libopenh264 software fallback (absent from the bundled
    // LGPL build).
    expect(gateway.lastExportArgs, contains('h264_videotoolbox'));
    expect(gateway.lastExportArgs, isNot(contains('libopenh264')));
    expect(bridge.published, hasLength(1));
    expect(bridge.published.single.$2, endsWith('.mp4'));
    expect(controller.status, contains('saved to gallery'));
  });

  test('export releases the preview decoder texture before '
      'encoding (K2 hardware-session hang)', () async {
    final pickedFile = File('${tempDir.path}/picked2.mp4')
      ..writeAsBytesSync([1, 2, 3]);
    final bridge = FakeIosBridge(pathsIn(tempDir), picked: [pickedFile.path]);
    final order = <String>[];
    final controller = EditorController(
      gateway: FakeGateway(order),
      nativeBridge: bridge,
      decoderTextureSession: FakeDecoderSession(order),
      // Host test runner is not iOS: select the iOS preview
      // path explicitly so the decoder texture is used.
      previewPlatform: PreviewPlatform.ios,
    );
    addTearDown(controller.dispose);
    // Identity preview graph (canvas aspect == source aspect)
    // is what selects the decoder texture.
    controller.setCanvasCustom(320, 240);
    expect(await controller.importFromPicker(gallery: true), 1);
    // Preview refresh opens the decoder texture asynchronously.
    for (var i = 0; i < 50 && controller.previewTextureId == null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(controller.previewTextureId, 7, reason: 'order=$order');
    expect(await controller.exportToGallery(), isTrue);
    expect(
      order.indexOf('texture-dispose'),
      lessThan(order.indexOf('export')),
      reason: 'decoder texture must be released before encode: $order',
    );
    expect(controller.previewTextureId, isNull);
  });

  test('picker cancel is honest, not an error or a fake import', () async {
    final bridge = FakeIosBridge(pathsIn(tempDir), picked: const []);
    final controller = EditorController(
      gateway: FakeGateway(),
      nativeBridge: bridge,
    );
    addTearDown(controller.dispose);
    expect(await controller.importFromPicker(gallery: true), 0);
    expect(controller.status, contains('cancelled'));
    expect(controller.mediaBin, isEmpty);
  });
}
