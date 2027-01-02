import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:tongcut/beauty/beauty_preview.dart';
import 'package:tongcut/beauty/body_cutout_prerender.dart';
import 'package:tongcut/beauty/face_landmarker_service.dart';
import 'package:tongcut/editor/effect_library.dart';
import 'package:tongcut/editor/export_planner.dart';
import 'package:tongcut/editor/media_gateway.dart';
import 'package:tongcut/photo/photo_exporter.dart';
import 'package:tongcut_beauty/tongcut_beauty.dart';
import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_export/tongcut_export.dart';
import 'package:tongcut_media/tongcut_media.dart' as media;

/// Slice I app wiring: cutout presets + planner refusal/
/// strip, photo-export body reshape (shared path), cutout
/// export pre-render on a synthetic moving-subject video
/// (real FFmpeg when present). Synthetic only; real face/
/// footage/device NOT RUN.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  core.Project project({
    Map<String, Object?> properties = const {},
    int fps = 10,
    Duration duration = const Duration(seconds: 3),
  }) {
    final now = DateTime.utc(2026);
    return core.Project(
      id: 'slice-i',
      name: 'slice-i',
      canvas: core.CanvasSettings(width: 160, height: 120),
      fps: fps,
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
                duration: duration,
                mediaId: 'base',
                label: 'Base',
                properties: properties,
              ),
            ],
          ),
        ],
      ),
      createdAt: now,
      modifiedAt: now,
    );
  }

  media.ProbedMediaAsset asset(String uri) => media.FfprobeParser.parseAsset(
    jsonEncode({
      'streams': [
        {
          'index': 0,
          'codec_name': 'mpeg4',
          'codec_type': 'video',
          'width': 160,
          'height': 120,
          'pix_fmt': 'yuv420p',
          'r_frame_rate': '10/1',
          'avg_frame_rate': '10/1',
          'duration': '3.000000',
          'disposition': {'attached_pic': 0},
        },
      ],
      'format': {'format_name': 'mov,mp4', 'duration': '3.000000'},
    }),
    id: 'base',
    uri: uri,
    importedAt: DateTime.utc(2026),
  );

  ExportPreset preset() => ExportPreset(
    id: 'slice-i-test',
    label: '160x120',
    size: PlatformSize.landscape169,
    fps: 30,
    widthOverride: 160,
    heightOverride: 120,
  );

  Map<String, Object?> cutoutProps() => libraryEffectsProperties(const [
    AppliedLibraryEffect(id: 'body-cutout-silhouette', strength: 1),
  ]);

  test('cutout presets labelled, describe marks export-prerender', () {
    final cutouts = libraryEffectsIn(EffectCategory.body)
        .where((p) => p.segmentationPrerender)
        .toList();
    expect(cutouts.map((p) => p.id), [
      'body-cutout-blur',
      'body-cutout-colour',
      'body-cutout-silhouette',
    ]);
    for (final preset in cutouts) {
      expect(preset.description, contains('classic segmentation'));
      expect(preset.description, contains('no model'));
      expect(preset.description, contains('export pre-render'));
    }
    expect(
      describeLibraryEffects(const [
        AppliedLibraryEffect(id: 'body-cutout-blur'),
      ]),
      'fx:Cutout backdrop blur[export-prerender]',
    );
  });

  test('planner refuses cutout without pre-render, strips with it', () {
    expect(
      () => planExport(
        project: project(properties: cutoutProps()),
        bin: {'base': asset('/media/base.mp4')},
        preset: preset(),
        tempOutputPath: '/tmp/slice-i.mp4.part',
      ),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          contains('Cutout silhouette'),
        ),
      ),
    );
    final plan = planExport(
      project: project(properties: cutoutProps()),
      bin: {'base': asset('/media/base.mp4')},
      preset: preset(),
      tempOutputPath: '/tmp/slice-i.mp4.part',
      segmentationPrerenderedClipIds: const {'base1'},
    );
    expect(plan.args.join(' '), isNot(contains('cutout')));
  });

  test('photo export renders body reshape (shared path)', () async {
    final dir = await Directory.systemTemp.createTemp('tc-slice-i-photo-');
    addTearDown(() => dir.delete(recursive: true));
    final image = syntheticMovingSubjectFrame(t: 0.5);
    final src = File('${dir.path}/subject.bmp');
    await src.writeAsBytes(encodeBmp(image));
    final face = convertMediaPipeFace(
      syntheticMediaPipeFace(cx: 0.5, cy: 0.2, rx: 0.055, ry: 0.085),
    ).face;
    final session = PhotoEditSession(
      imageRef: src.path,
      imageWidth: 160,
      imageHeight: 120,
      beauty: BeautySettings(
        strengths: const {
          BeautyParameter.bodySlim: 80,
          BeautyParameter.waistReshape: 80,
        },
      ),
    );
    final result = await PhotoExporter(
      beautyDetector: FixedBeautyDetector(faces: [face]),
    ).export(session: session, outputDir: dir);
    expect(
      result.warnings.join(' '),
      contains('Body reshape rendered with classic'),
    );
    final codec = await ui.instantiateImageCodec(
      await result.file.readAsBytes(),
    );
    final frame = await codec.getNextFrame();
    final exported = await uiImageToRgba(frame.image);
    frame.image.dispose();
    codec.dispose();
    expect(exported, isNotNull);
    int tealRun(RgbaImage img, int y) {
      var n = 0;
      for (var x = 0; x < img.width; x++) {
        final o = (y * img.width + x) * 4;
        if (img.pixels[o] < 80 &&
            img.pixels[o + 1] > 90 &&
            img.pixels[o + 2] > 90) {
          n++;
        }
      }
      return n;
    }

    expect(
      tealRun(exported!, 58),
      lessThan(tealRun(image, 58) - 3),
      reason: 'waist must narrow in exported photo pixels',
    );
  });

  test('cutout pre-render on synthetic moving subject (real FFmpeg)', () async {
    // Slice-E pattern: Process.run throws ProcessException when
    // ffmpeg is absent from PATH (shard runners: pinned FFmpeg
    // is TONGCUT_FFMPEG only, and it has no mpeg4 encoder for
    // this fixture), it does not return a non-zero exit code.
    final ProcessResult probe;
    try {
      probe = await Process.run('ffmpeg', ['-version']);
    } on ProcessException {
      markTestSkipped('no ffmpeg on this host');
      return;
    }
    if (probe.exitCode != 0) {
      markTestSkipped('no ffmpeg on this host');
      return;
    }
    final dir = await Directory.systemTemp.createTemp('tc-slice-i-cut-');
    addTearDown(() => dir.delete(recursive: true));
    // Synthetic moving-subject video: 30 frames, 10 fps.
    for (var i = 0; i < 30; i++) {
      final frame = syntheticMovingSubjectFrame(t: i / 29);
      final uiImage = await rgbaToUiImage(frame);
      final png = await uiImage.toByteData(format: ui.ImageByteFormat.png);
      uiImage.dispose();
      await File('${dir.path}/src-${i.toString().padLeft(3, '0')}.png')
          .writeAsBytes(
            png!.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes),
          );
    }
    final videoPath = '${dir.path}/subject.mp4';
    final encode = await Process.run('ffmpeg', [
      '-y',
      '-framerate',
      '10',
      '-i',
      '${dir.path}/src-%03d.png',
      '-c:v',
      'mpeg4',
      '-q:v',
      '3',
      '-pix_fmt',
      'yuv420p',
      videoPath,
    ]);
    expect(encode.exitCode, 0, reason: '${encode.stderr}');

    final result = await prerenderBodyCutoutClips(
      project: project(properties: cutoutProps()),
      bin: {'base': asset(videoPath)},
      gateway: ProcessMediaGateway(),
      workDir: Directory('${dir.path}/work'),
    );
    expect(result.prerenderedClipIds, contains('base1'));
    expect(result.warnings.join(' '), contains('classic'));
    expect(result.warnings.join(' '), contains('no body model'));

    // Pixel proof on the intermediate: mid-clip frame is
    // lemon subject on carbon background.
    final intermediate = result.bin.values
        .firstWhere((a) => a.id.contains('cutout'))
        .uri;
    final raw = await Process.run('ffmpeg', [
      '-v',
      'error',
      '-ss',
      '1.5',
      '-i',
      intermediate,
      '-frames:v',
      '1',
      '-f',
      'rawvideo',
      '-pix_fmt',
      'rgb24',
      '-',
    ], stdoutEncoding: null);
    expect(raw.exitCode, 0, reason: '${raw.stderr}');
    final pixels = Uint8List.fromList(raw.stdout as List<int>);
    expect(pixels.length, 160 * 120 * 3);
    (int, int, int) at(int x, int y) {
      final o = (y * 160 + x) * 3;
      return (pixels[o], pixels[o + 1], pixels[o + 2]);
    }

    final subject = at(80, 52);
    expect(subject.$1, greaterThan(180), reason: 'subject lemon R');
    expect(subject.$2, greaterThan(170), reason: 'subject lemon G');
    final corner = at(4, 4);
    expect(corner.$1, lessThan(80), reason: 'background carbon R');
    expect(corner.$2, lessThan(80), reason: 'background carbon G');

    // Planner accepts the pre-rendered project.
    final plan = planExport(
      project: result.project,
      bin: result.bin,
      preset: preset(),
      tempOutputPath: '${dir.path}/out.mp4.part',
      segmentationPrerenderedClipIds: result.prerenderedClipIds,
    );
    expect(plan.args.join(' '), contains('cutout'));
  }, timeout: const Timeout(Duration(minutes: 3)));
}
