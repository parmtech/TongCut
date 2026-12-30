import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tongcut/beauty/beauty_export_prerender.dart';
import 'package:tongcut/beauty/beauty_panel.dart';
import 'package:tongcut/beauty/beauty_preview.dart';
import 'package:tongcut/beauty/face_landmarker_service.dart';
import 'package:tongcut/design/theme.dart';
import 'package:tongcut/editor/export_planner.dart';
import 'package:tongcut/editor/media_gateway.dart';
import 'package:tongcut/photo/photo_exporter.dart';
import 'package:tongcut_assets/tongcut_assets.dart' as assets;
import 'package:tongcut_beauty/tongcut_beauty.dart';
import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_export/tongcut_export.dart';
import 'package:tongcut_media/tongcut_media.dart' as media;

/// Slice 18 beauty integration: bundled model integrity, planner
/// warning behaviour, photo export application, panel real-frame
/// preview, pre-render helpers. Synthetic faces only — real model
/// inference / real face / device proof NOT RUN here.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final face = convertMediaPipeFace(syntheticMediaPipeFace()).face;
  final settings = BeautySettings(
    strengths: const {
      BeautyParameter.skinSmooth: 80,
      BeautyParameter.faceSlim: 60,
    },
  );

  test('bundled model asset matches licence record SHA-256 + size', () async {
    final data = await rootBundle.load(kFaceLandmarkerAsset);
    final bytes = data.buffer.asUint8List(
      data.offsetInBytes,
      data.lengthInBytes,
    );
    expect(bytes.length, mediaPipeFaceLandmarkerRecord.expectedBytes);
    expect(
      assets.sha256Hex(bytes),
      mediaPipeFaceLandmarkerRecord.expectedSha256,
    );
    expect(mediaPipeFaceLandmarkerRecord.bundled, isTrue);
    expect(approvedBeautyGate().ready, isTrue);
    final notices = await rootBundle.loadString(
      'assets/mediapipe/licences/MODEL_NOTICES.md',
    );
    expect(notices, contains('Apache-2.0'));
    expect(notices, contains('metrics'));
  });

  core.Project project() {
    final now = DateTime.utc(2026);
    return core.Project(
      id: 's18',
      name: 'slice18',
      canvas: core.CanvasSettings(width: 320, height: 240),
      fps: 30,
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
                properties: {'beauty': settings.toJson()},
              ),
            ],
          ),
        ],
      ),
      createdAt: now,
      modifiedAt: now,
    );
  }

  media.ProbedMediaAsset asset() => media.FfprobeParser.parseAsset(
    jsonEncode({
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
          'duration': '4.000000',
          'disposition': {'attached_pic': 0},
        },
        {
          'index': 1,
          'codec_name': 'aac',
          'codec_type': 'audio',
          'sample_rate': '48000',
          'channels': 2,
          'duration': '4.000000',
          'disposition': {'attached_pic': 0},
        },
      ],
      'format': {'format_name': 'mov,mp4', 'duration': '4.000000'},
    }),
    id: 'base',
    uri: '/media/base.mp4',
    importedAt: DateTime.utc(2026),
  );

  ExportPreset preset() => ExportPreset(
    id: 's18-test',
    label: '320x240',
    size: PlatformSize.landscape169,
    fps: 30,
    widthOverride: 320,
    heightOverride: 240,
  );

  test('planner warns only when beauty was not pre-rendered', () {
    final warned = planExport(
      project: project(),
      bin: {'base': asset()},
      preset: preset(),
      tempOutputPath: '/tmp/s18.mp4.part',
    );
    expect(warned.warnings.join(' '), contains('not applied in export'));
    final applied = planExport(
      project: project(),
      bin: {'base': asset()},
      preset: preset(),
      tempOutputPath: '/tmp/s18.mp4.part',
      beautyPrerenderedClipIds: const {'base1'},
    );
    expect(
      applied.warnings.join(' '),
      isNot(contains('not applied in export')),
    );
  });

  test('photo export renders beauty; no-face warns labelled', () async {
    final dir = await Directory.systemTemp.createTemp('tc-beauty18-');
    addTearDown(() => dir.delete(recursive: true));
    final image = syntheticFaceImage(width: 96, height: 96);
    final src = File('${dir.path}/face.bmp');
    await src.writeAsBytes(encodeBmp(image));
    PhotoEditSession session() => PhotoEditSession(
      imageRef: src.path,
      imageWidth: 96,
      imageHeight: 96,
      beauty: settings,
    );
    final applied = await PhotoExporter(
      beautyDetector: FixedBeautyDetector(faces: [face]),
    ).export(session: session(), outputDir: dir);
    expect(applied.warnings, isEmpty);
    expect(await applied.file.length(), greaterThan(0));

    final noFace = await const PhotoExporter(
      beautyDetector: FixedBeautyDetector(),
    ).export(session: session(), outputDir: dir, displayName: 'noface');
    expect(noFace.warnings.join(' '), contains('No face detected'));

    final unavailable = await const PhotoExporter(
      beautyDetector: FixedBeautyDetector(unavailableReason: 'test floor'),
    ).export(session: session(), outputDir: dir, displayName: 'unavail');
    expect(unavailable.warnings.join(' '), contains('not applied'));
  });

  test('pre-render helpers: frame cap math + detection downscale', () {
    expect(beautyPrerenderFrameCount(const Duration(seconds: 4), 30), 120);
    expect(maxBeautyPrerenderFrames, 3600);
    final big = syntheticFaceImage(width: 1280, height: 720);
    final small = downscaleForDetection(big);
    expect(small.width, beautyDetectionMaxWidth);
    expect(small.height, 360);
  });

  test('pre-render unavailable detector keeps labelled warning', () async {
    final dir = await Directory.systemTemp.createTemp('tc-beauty18-pre-');
    addTearDown(() => dir.delete(recursive: true));
    // Gateway that writes one fake frame then succeeds encode:
    // detection is unavailable, so no override is produced.
    final gateway = _FakeGateway();
    final result = await prerenderBeautyClips(
      project: project(),
      bin: {'base': asset()},
      gateway: gateway,
      workDir: dir,
      detector: const FixedBeautyDetector(unavailableReason: 'test floor'),
    );
    expect(result.prerenderedClipIds, isEmpty);
    expect(result.warnings.join(' '), contains('not applied in export'));
    expect(result.warnings.join(' '), contains('unavailable'));
  });

  testWidgets('panel previews beauty on a real frame when face found', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(900, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: tongCutTheme(),
        home: Scaffold(
          body: BeautyPanel(
            initialSettings: settings,
            onCommit: (_) {},
            frameLoader: () async => syntheticFaceImage(width: 96, height: 96),
            detector: FixedBeautyDetector(faces: [face]),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.textContaining('your clip frame with on-device face detection'),
      findsOneWidget,
    );
    expect(find.byKey(const Key('beauty-preview-edited')), findsOneWidget);
  });

  testWidgets('panel labels synthetic fallback when no face', (tester) async {
    tester.view.physicalSize = const Size(900, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: tongCutTheme(),
        home: Scaffold(
          body: BeautyPanel(
            initialSettings: settings,
            onCommit: (_) {},
            frameLoader: () async => syntheticFaceImage(width: 96, height: 96),
            detector: const FixedBeautyDetector(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('No face detected'), findsOneWidget);
    expect(find.textContaining('synthetic face'), findsWidgets);
  });
}

/// Minimal gateway: frame extraction writes one real PNG frame
/// (encoded from the synthetic fixture via BMP->PNG is overkill;
/// the pre-render decodes PNG/BMP bytes through the ui codec,
/// which accepts BMP). Encode step is never reached when the
/// detector is unavailable.
class _FakeGateway extends MediaGateway {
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
  Future<EncoderProbeResult> probeEncoders() async =>
      const EncoderProbeResult.unknown();

  @override
  Future<String> pickH264Encoder() async => 'libopenh264';

  @override
  ExportRun runExport(
    List<String> args, {
    required Duration totalDuration,
    void Function(double progress)? onProgress,
  }) => throw UnimplementedError();

  @override
  Future<({int exitCode, String stderr})> runFfmpegCapture(
    List<String> args,
  ) async {
    final pattern = args.last;
    if (pattern.contains('frame-%05d')) {
      final first = pattern.replaceAll('%05d', '00001');
      await File(first)
          .writeAsBytes(encodeBmp(syntheticFaceImage(width: 96, height: 96)));
    }
    return (exitCode: 0, stderr: '');
  }
}
