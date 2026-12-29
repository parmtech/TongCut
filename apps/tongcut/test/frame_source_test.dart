/// Decoder-texture frame-source selection tests: identity graphs
/// may use the Android/iOS/macOS decoder texture; effected graphs,
/// other platforms and failures fall back to the FFmpeg-still
/// shader path with the reason stated — never the raw texture
/// under effects.
library;

import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tongcut/editor/editor_controller.dart';
import 'package:tongcut/editor/media_gateway.dart';
import 'package:tongcut/preview/frame_source.dart';
import 'package:tongcut_export/tongcut_export.dart';
import 'package:tongcut_render/tongcut_render.dart';

RenderGraph _graph(
  List<EffectNode> nodes, {
  int sourceWidth = 1080,
  int sourceHeight = 1920,
  int canvasWidth = 1080,
  int canvasHeight = 1920,
}) => RenderGraph(
  source: SourceClip(
    inputPath: 'clip.mp4',
    width: sourceWidth,
    height: sourceHeight,
    duration: const Duration(seconds: 4),
    hasAudio: true,
  ),
  canvas: RenderCanvas(width: canvasWidth, height: canvasHeight),
  nodes: nodes,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('graphIsVisualIdentity', () {
    test('empty and audio-only graphs are identity', () {
      expect(graphIsVisualIdentity(_graph(const [])), isTrue);
      expect(
        graphIsVisualIdentity(_graph(const [AudioNode(volume: 0.5)])),
        isTrue,
      );
    });

    test('identity-valued visual nodes are identity', () {
      expect(
        graphIsVisualIdentity(
          _graph(const [
            TransformNode(),
            ColourEqNode(),
            BlurNode(),
            DenoiseNode(),
            CropNode(left: 0, top: 0, width: 1, height: 1),
          ]),
        ),
        isTrue,
      );
    });

    test('any real effect breaks identity', () {
      for (final node in <EffectNode>[
        const FilterPresetNode(preset: FilterPreset.warm),
        const TransformNode(scale: 0.9),
        const ColourEqNode(brightness: 0.1),
        const BlurNode(sigma: 2),
        const CropNode(left: 0.1, top: 0, width: 0.8, height: 1),
        const TextOverlayNode(text: 'hi'),
      ]) {
        expect(
          graphIsVisualIdentity(_graph([node])),
          isFalse,
          reason: node.type,
        );
      }
    });

    test('aspect mismatch breaks identity (export would pad)', () {
      expect(
        graphIsVisualIdentity(
          _graph(const [], sourceWidth: 1920, sourceHeight: 1080),
        ),
        isFalse,
      );
    });
  });

  group('selectPreviewFrameSource', () {
    test('Android identity graph uses decoder texture', () {
      final d = selectPreviewFrameSource(
        platform: PreviewPlatform.android,
        decoderTextureAvailable: true,
        graph: _graph(const []),
      );
      expect(d.kind, PreviewFrameSourceKind.decoderTexture);
      expect(d.reason, contains('NOT RUN'));
    });

    test('Android effected graph falls back with shader reason', () {
      final d = selectPreviewFrameSource(
        platform: PreviewPlatform.android,
        decoderTextureAvailable: true,
        graph: _graph(const [FilterPresetNode(preset: FilterPreset.vivid)]),
      );
      expect(d.kind, PreviewFrameSourceKind.ffmpegStillShader);
      expect(d.reason, contains('cannot'));
      expect(d.reason, contains('preview = export'));
    });

    test('effected graph with no still path is unsupported, not raw', () {
      final d = selectPreviewFrameSource(
        platform: PreviewPlatform.android,
        decoderTextureAvailable: true,
        graph: _graph(const [FilterPresetNode(preset: FilterPreset.vivid)]),
        stillFrameAvailable: false,
      );
      expect(d.kind, PreviewFrameSourceKind.unsupported);
    });

    test('iOS/macOS identity graph uses decoder texture', () {
      for (final platform in [PreviewPlatform.ios, PreviewPlatform.macos]) {
        final d = selectPreviewFrameSource(
          platform: platform,
          decoderTextureAvailable: true,
          graph: _graph(const []),
        );
        expect(d.kind, PreviewFrameSourceKind.decoderTexture);
        expect(d.reason, contains('NOT RUN'));
      }
    });

    test('iOS/macOS effected graph falls back, never raw', () {
      for (final platform in [PreviewPlatform.ios, PreviewPlatform.macos]) {
        final d = selectPreviewFrameSource(
          platform: platform,
          decoderTextureAvailable: true,
          graph: _graph(const [FilterPresetNode(preset: FilterPreset.vivid)]),
        );
        expect(d.kind, PreviewFrameSourceKind.ffmpegStillShader);
        expect(d.reason, contains('preview = export'));
      }
    });

    test('iOS/macOS without bridge fall back naming the gate', () {
      for (final platform in [PreviewPlatform.ios, PreviewPlatform.macos]) {
        final d = selectPreviewFrameSource(
          platform: platform,
          decoderTextureAvailable: false,
          graph: _graph(const []),
        );
        expect(d.kind, PreviewFrameSourceKind.ffmpegStillShader);
        expect(d.reason, contains('AVPlayerItemVideoOutput'));
      }
    });

    test('effected decoder texture only via compositor gate', () {
      // Seam only: no platform passes this today (no native
      // compositor, no measured parity — native_compositor.dart).
      final gated = selectPreviewFrameSource(
        platform: PreviewPlatform.ios,
        decoderTextureAvailable: true,
        graph: _graph(const [FilterPresetNode(preset: FilterPreset.vivid)]),
        nativeCompositorEffectedAvailable: true,
      );
      expect(gated.kind, PreviewFrameSourceKind.decoderTexture);
      expect(gated.reason, contains('native compositor'));
      // Desktop has no decoder texture even if the gate were set.
      final desktop = selectPreviewFrameSource(
        platform: PreviewPlatform.windows,
        decoderTextureAvailable: true,
        graph: _graph(const []),
        nativeCompositorEffectedAvailable: true,
      );
      expect(desktop.kind, PreviewFrameSourceKind.ffmpegStillShader);
    });

    test('desktop falls back honestly', () {
      for (final platform in [PreviewPlatform.windows, PreviewPlatform.linux]) {
        final d = selectPreviewFrameSource(
          platform: platform,
          decoderTextureAvailable: false,
          graph: _graph(const []),
        );
        expect(d.kind, PreviewFrameSourceKind.ffmpegStillShader);
        expect(d.reason, contains('desktop'));
      }
    });

    test('no source at all is unsupported', () {
      final d = selectPreviewFrameSource(
        platform: PreviewPlatform.linux,
        decoderTextureAvailable: false,
        graph: _graph(const []),
        stillFrameAvailable: false,
      );
      expect(d.kind, PreviewFrameSourceKind.unsupported);
    });

    test('Android/iOS/macOS claim decoder texture, desktop not', () {
      for (final platform in [
        PreviewPlatform.android,
        PreviewPlatform.ios,
        PreviewPlatform.macos,
      ]) {
        expect(decoderTextureImplementedFor(platform), isTrue);
      }
      for (final platform in [
        PreviewPlatform.windows,
        PreviewPlatform.linux,
        PreviewPlatform.other,
      ]) {
        expect(decoderTextureImplementedFor(platform), isFalse);
      }
    });
  });

  group('MethodChannelDecoderTextureSession', () {
    const channel = MethodChannel('test/decoder_texture');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <MethodCall>[];

    setUp(() {
      calls.clear();
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return switch (call.method) {
          'open' => {'textureId': 7, 'width': 1080, 'height': 1920},
          _ => null,
        };
      });
    });
    tearDown(() => messenger.setMockMethodCallHandler(channel, null));

    test('open/seek/dispose speak the channel contract', () async {
      final session = MethodChannelDecoderTextureSession(channel);
      final handle = await session.open(
        '/tmp/clip.mp4',
        const Duration(milliseconds: 1500),
      );
      expect(handle.textureId, 7);
      expect(handle.width, 1080);
      await session.seek(const Duration(seconds: 2));
      await session.dispose();
      expect(calls.map((c) => c.method), ['open', 'seek', 'dispose']);
      expect((calls[0].arguments as Map)['positionMs'], 1500);
      expect((calls[1].arguments as Map)['textureId'], 7);
      expect((calls[2].arguments as Map)['textureId'], 7);
    });

    test('platform error surfaces as DecoderTextureException', () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        throw PlatformException(code: 'decoder_texture', message: 'boom');
      });
      final session = MethodChannelDecoderTextureSession(channel);
      await expectLater(
        session.open('/tmp/clip.mp4', Duration.zero),
        throwsA(
          isA<DecoderTextureException>().having(
            (e) => e.message,
            'message',
            contains('boom'),
          ),
        ),
      );
    });

    test('missing native side surfaces, never fakes a texture', () async {
      messenger.setMockMethodCallHandler(channel, null);
      final session = MethodChannelDecoderTextureSession(channel);
      await expectLater(
        session.open('/tmp/clip.mp4', Duration.zero),
        throwsA(isA<DecoderTextureException>()),
      );
    });
  });

  group('EditorController wiring (fake session, Android/iOS)', () {
    test('iOS identity clip opens decoder texture too', () async {
      final gateway = _FakeGateway();
      final session = _FakeSession();
      final controller = EditorController(
        gateway: gateway,
        decoderTextureSession: session,
        previewPlatform: PreviewPlatform.ios,
      );
      addTearDown(controller.dispose);
      await controller.importFile('/media/a.mp4');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(controller.previewTextureId, 42);
      expect(
        controller.previewFrameSource?.kind,
        PreviewFrameSourceKind.decoderTexture,
      );
      expect(gateway.extractCalls, 0);
      expect(session.opens, ['/media/a.mp4']);
    });

    test('identity clip opens decoder texture, skips still extract', () async {
      final gateway = _FakeGateway();
      final session = _FakeSession();
      final controller = EditorController(
        gateway: gateway,
        decoderTextureSession: session,
        previewPlatform: PreviewPlatform.android,
      );
      addTearDown(controller.dispose);
      await controller.importFile('/media/a.mp4');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(controller.previewTextureId, 42);
      expect(
        controller.previewFrameSource?.kind,
        PreviewFrameSourceKind.decoderTexture,
      );
      expect(gateway.extractCalls, 0);
      expect(session.opens, ['/media/a.mp4']);
    });

    test(
      'applying a filter falls back to still path, disposes texture',
      () async {
        final gateway = _FakeGateway();
        final session = _FakeSession();
        final controller = EditorController(
          gateway: gateway,
          decoderTextureSession: session,
          previewPlatform: PreviewPlatform.android,
        );
        addTearDown(controller.dispose);
        await controller.importFile('/media/a.mp4');
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(controller.previewTextureId, 42);
        controller.selectClip(controller.videoTrack!.clips.first.id);
        controller.setSelectedFilter('vivid');
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(controller.previewTextureId, isNull);
        expect(
          controller.previewFrameSource?.kind,
          PreviewFrameSourceKind.ffmpegStillShader,
        );
        expect(controller.previewFrameSource?.reason, contains('cannot'));
        expect(gateway.extractCalls, greaterThan(0));
        expect(session.disposes, greaterThan(0));
      },
    );

    test('decoder failure falls back with reason, never fakes', () async {
      final gateway = _FakeGateway();
      final session = _FakeSession(fail: true);
      final controller = EditorController(
        gateway: gateway,
        decoderTextureSession: session,
        previewPlatform: PreviewPlatform.android,
      );
      addTearDown(controller.dispose);
      await controller.importFile('/media/a.mp4');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(controller.previewTextureId, isNull);
      expect(
        controller.previewFrameSource?.kind,
        PreviewFrameSourceKind.ffmpegStillShader,
      );
      expect(
        controller.previewFrameSource?.reason,
        contains('Decoder texture failed'),
      );
      expect(gateway.extractCalls, greaterThan(0));
    });
  });
}

class _FakeSession implements DecoderTextureSession {
  _FakeSession({this.fail = false});
  final bool fail;
  final List<String> opens = [];
  int seeks = 0;
  int disposes = 0;

  @override
  Future<DecoderTextureHandle> open(String path, Duration position) async {
    opens.add(path);
    if (fail) throw DecoderTextureException('fake decoder boom');
    return const DecoderTextureHandle(textureId: 42, width: 540, height: 960);
  }

  @override
  Future<void> seek(Duration position) async => seeks++;

  @override
  Future<void> dispose() async => disposes++;
}

class _FakeGateway extends MediaGateway {
  int extractCalls = 0;

  @override
  String? get exportVideoEncoder => null;

  @override
  Future<String> probeJson(String path) async => jsonEncode({
    'streams': [
      {
        'index': 0,
        'codec_name': 'h264',
        'codec_type': 'video',
        'width': 540,
        'height': 960,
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
  Future<Uint8List?> extractFrame(
    String path, {
    required Duration at,
    int maxWidth = 480,
  }) async {
    extractCalls++;
    return null;
  }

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
