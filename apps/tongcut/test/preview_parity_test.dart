/// Shader-preview parity slice (app side): preview effects are
/// resolved from the identical stored state export compiles
/// (base mask/chroma + active range effect), blue despill
/// routes to the labelled FFmpeg graph still with the exact
/// post filters, and shader-carried mask/chroma/green-despill
/// stay on the
/// shader still path. Pixel parity numbers: docs/PREVIEW_PARITY.md
/// (render package tool). Device GPU execution NOT RUN.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tongcut/editor/editor_controller.dart';
import 'package:tongcut/editor/export_planner.dart';
import 'package:tongcut/editor/media_gateway.dart';
import 'package:tongcut/editor/track_effects.dart';
import 'package:tongcut_colour/tongcut_colour.dart' as colour;
import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_export/tongcut_export.dart';
import 'package:tongcut_render/tongcut_render.dart';

core.Project _project({
  Map<String, Object?> baseProperties = const {},
  Map<String, Object?>? effectProperties,
}) => core.Project(
  id: 'parity',
  name: 'Preview parity',
  canvas: core.CanvasSettings(width: 320, height: 240),
  fps: 30,
  createdAt: DateTime.utc(2026),
  modifiedAt: DateTime.utc(2026),
  timeline: core.Timeline(
    tracks: [
      core.Track(
        id: 'v',
        type: core.TrackType.video,
        name: 'Video',
        clips: [
          core.Clip(
            id: 'base1',
            start: Duration.zero,
            duration: const Duration(seconds: 4),
            mediaId: 'base',
            label: 'Base',
            properties: baseProperties,
          ),
        ],
      ),
      if (effectProperties != null)
        core.Track(
          id: 'fx',
          type: core.TrackType.effect,
          name: 'Effects',
          clips: [
            core.Clip(
              id: 'fx1',
              start: const Duration(seconds: 1),
              duration: const Duration(seconds: 2),
              label: 'Range',
              properties: effectProperties,
            ),
          ],
        ),
    ],
  ),
);

class _FakeGateway extends MediaGateway {
  int extractCalls = 0;
  final List<List<String>> graphFrameArgs = [];

  static final _png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGN48aj8PwAIOANBjJBr7AAAAABJRU5ErkJggg==',
  );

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
    return Uint8List.fromList(_png);
  }

  @override
  Future<Uint8List?> extractGraphFrame(List<String> args) async {
    graphFrameArgs.add(args);
    return Uint8List.fromList(_png);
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('preview effects resolve mask/chroma + range blur', () {
    final mask = colour.CircleMask(radiusX: 0.35, radiusY: 0.35);
    final key = colour.ChromaKey(
      keyColor: const colour.RgbColor(0, 255, 0),
      spill: 0,
    );
    final project = _project(
      baseProperties: {'mask': mask.toJson(), 'chromaKey': key.toJson()},
      effectProperties: const {'effect': 'blur', 'effectStrength': 4},
    );
    final atRange = previewShaderEffectsAt(project, const Duration(seconds: 2));
    expect(atRange.mask, mask);
    expect(atRange.chromaKey, key);
    expect(atRange.rangeBlurSigma, 4);
    expect(atRange.isIdentity, isFalse);
    // Outside the range clip: mask/chroma only.
    final before = previewShaderEffectsAt(project, Duration.zero);
    expect(before.rangeBlurSigma, 0);
    expect(before.mask, mask);
  });

  test('preview effects resolve range preset and denoise', () {
    final preset = previewShaderEffectsAt(
      _project(effectProperties: const {'effect': 'warm'}),
      const Duration(seconds: 2),
    );
    expect(preset.rangePreset, FilterPreset.warm);
    final denoise = previewShaderEffectsAt(
      _project(
        effectProperties: const {'effect': 'denoise', 'effectStrength': 3},
      ),
      const Duration(seconds: 2),
    );
    expect(denoise.rangeDenoise, isTrue);
  });

  test('graph-still post filters carry despill/mask/range in order', () {
    final key = colour.ChromaKey(
      keyColor: const colour.RgbColor(0, 255, 0),
      spill: 0.5,
    );
    final project = _project(
      baseProperties: {
        'chromaKey': key.toJson(),
        'mask': colour.RectMask(width: 0.7, height: 0.7).toJson(),
      },
      effectProperties: const {'effect': 'denoise', 'effectStrength': 3},
    );
    final post = previewGraphStillPostFilters(
      project,
      const Duration(seconds: 2),
    );
    expect(post.revealBackground, isTrue);
    final joined = post.filters.join(',');
    expect(joined, contains('chromakey='));
    expect(joined, contains('despill=type=green'));
    expect(joined, contains('geq='));
    expect(joined, contains('nlmeans=s=3'));
    expect(joined.indexOf('chromakey'), lessThan(joined.indexOf('geq')));
    expect(joined.indexOf('geq'), lessThan(joined.indexOf('nlmeans')));
  });

  test('green despill shader path; blue despill graph still', () async {
    final gateway = _FakeGateway();
    final controller = EditorController(gateway: gateway);
    addTearDown(controller.dispose);
    await controller.importFile('/media/a.mp4');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    controller.selectClip(controller.videoTrack!.clips.first.id);
    // Green despill (expand 0) is shader-carried now.
    controller.setSelectedTrackEffects(
      ClipTrackEffects(chromaKey: defaultChromaKey()),
    );
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(controller.previewGraph, isNotNull);
    expect(
      controller.previewFrameSource?.reason,
      isNot(contains('graph still')),
    );
    // Blue despill does not fit the shader model: graph still.
    controller.setSelectedTrackEffects(
      ClipTrackEffects(
        chromaKey: colour.ChromaKey(
          keyColor: const colour.RgbColor(0, 0, 255),
          similarity: 0.15,
          blend: 0.1,
          spill: 0.5,
        ),
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(gateway.graphFrameArgs, isNotEmpty);
    final filter = gateway.graphFrameArgs.last.join(' ');
    expect(filter, contains('chromakey='));
    expect(filter, contains('despill='));
    expect(filter, contains('overlay=0:0'));
    expect(controller.previewFrameSource?.reason, contains('graph still'));
    expect(controller.previewFrameSource?.reason, contains('despill'));
    expect(controller.previewGraph, isNull);
  });

  test('mask-only clip stays on shader still path', () async {
    final gateway = _FakeGateway();
    final controller = EditorController(gateway: gateway);
    addTearDown(controller.dispose);
    await controller.importFile('/media/a.mp4');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    final graphCallsBefore = gateway.graphFrameArgs.length;
    controller.selectClip(controller.videoTrack!.clips.first.id);
    controller.setSelectedTrackEffects(
      ClipTrackEffects(mask: defaultMask('circle')),
    );
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(gateway.graphFrameArgs.length, graphCallsBefore);
    expect(controller.previewGraph, isNotNull);
    expect(controller.previewShaderEffects.mask, isNotNull);
    expect(
      controller.previewFrameSource?.reason,
      isNot(contains('graph still')),
    );
  });
}
