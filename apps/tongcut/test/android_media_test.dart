import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tongcut/editor/android_media.dart';
import 'package:tongcut/editor/editor_controller.dart';
import 'package:tongcut/editor/media_gateway.dart';
import 'package:tongcut_export/tongcut_export.dart';

/// J2 Android wiring tests: bundled-FFmpeg gateway path selection,
/// picker import, and gallery publish. The native side itself
/// (picker UI, MediaStore, real .so execution) is proven by the
/// Kotlin unit tests + emulator instrumented test in CI; here the
/// channel contract and Dart behaviour are pinned down.
class FakeBridge extends AndroidNativeBridge {
  FakeBridge(this.paths, {this.picked = const []});

  final AndroidNativePaths paths;
  final List<String> picked;
  final List<bool> pickRequests = [];
  final List<(String, String)> published = [];

  @override
  Future<AndroidNativePaths> nativePaths() async => paths;

  @override
  Future<List<String>> pickMedia({required bool gallery}) async {
    pickRequests.add(gallery);
    return picked;
  }

  @override
  Future<String> publishExport(String path, String displayName) async {
    published.add((path, displayName));
    return 'content://media/external/video/media/42';
  }
}

class FakeGateway extends MediaGateway {
  @override
  String? get exportVideoEncoder => 'h264_mediacodec';

  @override
  Future<String> pickH264Encoder() async => 'h264_mediacodec';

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
    encoders: {EncoderKind.h264, EncoderKind.aac},
    hardwareAccelerated: true,
    source: 'fake mediacodec probe',
  );

  @override
  ExportRun runExport(
    List<String> args, {
    required Duration totalDuration,
    void Function(double progress)? onProgress,
  }) {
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
    tempDir = await Directory.systemTemp.createTemp('tongcut-j2-test');
  });

  tearDown(() async {
    await tempDir.delete(recursive: true);
  });

  AndroidNativePaths pathsIn(Directory dir) => AndroidNativePaths(
    nativeLibraryDir: '${dir.path}/lib',
    filesDir: '${dir.path}/files',
    cacheDir: '${dir.path}/cache',
    sdkInt: 35,
  );

  test('native paths derive bundled ffmpeg locations', () {
    final paths = pathsIn(tempDir);
    expect(paths.ffmpegPath, '${tempDir.path}/lib/libffmpeg.so');
    expect(paths.ffprobePath, '${tempDir.path}/lib/libffprobe.so');
    expect(paths.exportsDir, '${tempDir.path}/files/exports');
    expect(paths.importsDir, '${tempDir.path}/files/imports');
    // M2: app-support is filesDir (persistent internal storage),
    // drafts live inside it — never cache/temp.
    expect(paths.appSupportDir, '${tempDir.path}/files');
    expect(paths.draftsDir, '${tempDir.path}/files/drafts');
    expect(paths.draftsDir, isNot(contains('cache')));
    expect(
      () => AndroidNativePaths.fromMap({'filesDir': '/x'}),
      throwsA(isA<MediaGatewayException>()),
    );
  });

  test('channel contract: bridge sends/receives documented shapes', () async {
    const channel = MethodChannel(AndroidNativeBridge.channelName);
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          return switch (call.method) {
            'nativePaths' => {
              'nativeLibraryDir': '/data/app/lib/arm64',
              'filesDir': '/data/data/au.parmtech.tongcut/files',
              'cacheDir': '/data/data/au.parmtech.tongcut/cache',
              'sdkInt': 35,
              'appSupportDir': '/data/data/au.parmtech.tongcut/files',
              'draftsDir': '/data/data/au.parmtech.tongcut/files/drafts',
            },
            'pickMedia' => ['/imports/a.mp4', '/imports/b.jpg'],
            'publishExport' => 'content://media/external/video/media/7',
            'publishPhoto' => 'content://media/external/images/media/9',
            _ => null,
          };
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );

    final bridge = AndroidNativeBridge(channel);
    final paths = await bridge.nativePaths();
    expect(paths.ffmpegPath, '/data/app/lib/arm64/libffmpeg.so');
    expect(await bridge.pickMedia(gallery: true), [
      '/imports/a.mp4',
      '/imports/b.jpg',
    ]);
    expect(calls.last.arguments, {'gallery': true});
    expect(
      await bridge.publishExport('/exports/x.mp4', 'x.mp4'),
      'content://media/external/video/media/7',
    );
    expect(calls.last.arguments, {
      'path': '/exports/x.mp4',
      'displayName': 'x.mp4',
    });
    // M2: app-support drafts + photo publish over the same channel.
    expect(
      await bridge.appSupportDir(),
      '/data/data/au.parmtech.tongcut/files',
    );
    expect(
      await bridge.draftsDir(),
      '/data/data/au.parmtech.tongcut/files/drafts',
    );
    expect(
      await bridge.publishPhoto('/exports/photo.png', 'photo.png'),
      'content://media/external/images/media/9',
    );
    expect(calls.last.method, 'publishPhoto');
    expect(calls.last.arguments, {
      'path': '/exports/photo.png',
      'displayName': 'photo.png',
    });
  });

  test('android gateway runs bundled executables, never PATH ffmpeg', () async {
    // Fake bundled executables: shell scripts standing in for
    // libffmpeg.so/libffprobe.so. If the gateway used a PATH
    // ffmpeg instead, these markers would never appear.
    final libDir = Directory('${tempDir.path}/lib')..createSync();
    final marker = File('${tempDir.path}/marker.txt');
    File('${libDir.path}/libffmpeg.so').writeAsStringSync('''
#!/bin/sh
echo "ffmpeg \$LD_LIBRARY_PATH \$@" >> ${marker.path}
for a in "\$@"; do
  if [ "\$a" = "-encoders" ]; then
    echo " V..... h264_mediacodec  Android MediaCodec H.264"
    echo " A..... aac              AAC"
    exit 0
  fi
done
# Export: last argument is the output path.
for last; do :; done
printf 'fake-mp4' > "\$last"
echo "out_time_ms=1000000"
exit 0
''');
    File('${libDir.path}/libffprobe.so').writeAsStringSync('''
#!/bin/sh
echo "ffprobe \$LD_LIBRARY_PATH \$@" >> ${marker.path}
echo '{"streams":[],"format":{}}'
exit 0
''');
    await Process.run('chmod', [
      '+x',
      '${libDir.path}/libffmpeg.so',
      '${libDir.path}/libffprobe.so',
    ]);

    final gateway = AndroidMediaGateway(bridge: FakeBridge(pathsIn(tempDir)));
    expect(gateway.exportVideoEncoder, 'h264_mediacodec');

    final probe = await gateway.probeEncoders();
    expect(probe.encoders, contains(EncoderKind.h264));
    expect(probe.encoders, contains(EncoderKind.aac));
    expect(probe.hardwareAccelerated, isTrue);
    expect(probe.source, contains('bundled LGPL FFmpeg'));

    final json = await gateway.probeJson('/imports/clip.mp4');
    expect(json, contains('"streams"'));

    final outPath = '${tempDir.path}/out.mp4';
    var progress = 0.0;
    final run = gateway.runExport(
      ['-i', '/imports/clip.mp4', outPath],
      totalDuration: const Duration(seconds: 1),
      onProgress: (p) => progress = p,
    );
    expect(await run.done, 0);
    expect(File(outPath).readAsStringSync(), 'fake-mp4');
    expect(progress, 1.0);

    final log = marker.readAsStringSync();
    // Both bundled binaries ran, with LD_LIBRARY_PATH set to the
    // native library directory holding the LGPL libraries.
    expect(log, contains('ffmpeg ${libDir.path} -hide_banner -encoders'));
    expect(log, contains('ffprobe ${libDir.path}'));
  });

  test('broken listed MediaCodec falls back to bundled libopenh264 '
      'for sample + export encoder pick', () async {
    // Regression: on the CI emulator h264_mediacodec is listed
    // and exits 0 while writing an audio-only MP4; the gateway
    // must probe the output and fall back to the bundled LGPL
    // libopenh264 instead of failing the whole import flow.
    final libDir = Directory('${tempDir.path}/lib')..createSync();
    File('${libDir.path}/libffmpeg.so').writeAsStringSync(r'''
#!/bin/sh
for a in "$@"; do
  if [ "$a" = "-encoders" ]; then
    echo " V..... libopenh264  OpenH264"
    echo " V..... h264_mediacodec  Android MediaCodec H.264"
    echo " A..... aac              AAC"
    exit 0
  fi
done
for last; do :; done
# h264_mediacodec: exit 0, audio-only output (emulator behaviour).
for a in "$@"; do
  if [ "$a" = "h264_mediacodec" ]; then
    printf 'audio-only' > "$last"
    exit 0
  fi
done
if [ "$last" != "-" ]; then printf 'fake-mp4' > "$last"; fi
exit 0
''');
    File('${libDir.path}/libffprobe.so').writeAsStringSync(r'''
#!/bin/sh
for last; do :; done
if grep -q 'audio-only' "$last" 2>/dev/null; then
  echo '{"streams":[{"codec_name":"aac","codec_type":"audio"}],"format":{}}'
else
  echo '{"streams":[{"codec_name":"h264","codec_type":"video"}],"format":{}}'
fi
exit 0
''');
    await Process.run('chmod', [
      '+x',
      '${libDir.path}/libffmpeg.so',
      '${libDir.path}/libffprobe.so',
    ]);
    final gateway = AndroidMediaGateway(bridge: FakeBridge(pathsIn(tempDir)));
    final samplePath = '${tempDir.path}/sample.mp4';
    expect(await gateway.generateSampleClip(samplePath), samplePath);
    expect(File(samplePath).readAsStringSync(), 'fake-mp4');
    expect(await gateway.pickVideoEncoder(VideoCodec.h264), 'libopenh264');
  });

  test('hanging listed MediaCodec trial times out and falls back '
      'to libopenh264', () async {
    // Regression PR #156: a listed-but-broken hardware encoder
    // can hang instead of failing; one uncapped trial encode
    // hung the emulator full-flow job to its 60-minute timeout.
    // The trial cap must kill it and fall back, fast.
    final libDir = Directory('${tempDir.path}/lib')..createSync();
    File('${libDir.path}/libffmpeg.so').writeAsStringSync(r'''
#!/bin/sh
for a in "$@"; do
  if [ "$a" = "-encoders" ]; then
    echo " V..... libopenh264  OpenH264"
    echo " V..... h264_mediacodec  Android MediaCodec H.264"
    echo " A..... aac              AAC"
    exit 0
  fi
done
for last; do :; done
for a in "$@"; do
  if [ "$a" = "h264_mediacodec" ]; then
    sleep 30
    exit 0
  fi
done
if [ "$last" != "-" ]; then printf 'fake-mp4' > "$last"; fi
exit 0
''');
    File('${libDir.path}/libffprobe.so').writeAsStringSync(r'''
#!/bin/sh
echo '{"streams":[{"codec_name":"h264","codec_type":"video"}],"format":{}}'
exit 0
''');
    await Process.run('chmod', [
      '+x',
      '${libDir.path}/libffmpeg.so',
      '${libDir.path}/libffprobe.so',
    ]);
    final gateway = ProcessMediaGateway(
      ffmpeg: '${libDir.path}/libffmpeg.so',
      ffprobe: '${libDir.path}/libffprobe.so',
      exportVideoEncoder: 'h264_mediacodec',
      trialTimeout: const Duration(seconds: 1),
      processTimeout: const Duration(seconds: 5),
    );
    final watch = Stopwatch()..start();
    expect(await gateway.pickVideoEncoder(VideoCodec.h264), 'libopenh264');
    expect(watch.elapsed, lessThan(const Duration(seconds: 10)));
  });

  test('picker import + gallery export through the controller', () async {
    final pickedFile = File('${tempDir.path}/picked.mp4')
      ..writeAsBytesSync([1, 2, 3]);
    final bridge = FakeBridge(pathsIn(tempDir), picked: [pickedFile.path]);
    final gateway = FakeGateway();
    final controller = EditorController(
      gateway: gateway,
      androidBridge: bridge,
    );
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
    // Android export must select the MediaCodec encoder, not the
    // preset's libopenh264 software fallback (absent from the
    // bundled LGPL build).
    expect(gateway.lastExportArgs, contains('h264_mediacodec'));
    expect(gateway.lastExportArgs, isNot(contains('libopenh264')));
    // Finished export was published to the gallery exactly once.
    expect(bridge.published, hasLength(1));
    expect(bridge.published.single.$2, endsWith('.mp4'));
    expect(controller.status, contains('saved to gallery'));
  });

  test('picker cancel is honest, not an error or a fake import', () async {
    final bridge = FakeBridge(pathsIn(tempDir), picked: const []);
    final controller = EditorController(
      gateway: FakeGateway(),
      androidBridge: bridge,
    );
    addTearDown(controller.dispose);
    expect(await controller.importFromPicker(gallery: false), 0);
    expect(controller.status, contains('cancelled'));
    expect(controller.mediaBin, isEmpty);
  });
}
