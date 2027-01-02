import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:tongcut/beauty/beauty_preview.dart';
import 'package:tongcut/beauty/beauty_shader.dart';
import 'package:tongcut/beauty/face_landmarker_service.dart';
import 'package:tongcut_beauty/tongcut_beauty.dart';

/// Beauty fps harness in the app binary (slice C, blueprint 4.5).
///
/// Runs on the Android emulator in CI (android-ffmpeg.yml) and on
/// a physical device when someone attaches one (real-device fps
/// remains NOT RUN until then — an emulator number must never be
/// reported as device performance). Measures, per workload:
/// 1. CPU reference apply (synthetic fixture face),
/// 2. GPU shader preview render (real fragment program; labelled
///    fallback if the shader cannot load on this target),
/// 3. Real MediaPipe detection on the synthetic fixture frame
///    (labelled unavailable if the runtime cannot start here).
/// Slice G adds: multi-face (4) CPU apply, low-light CPU apply
/// (adaptive strength labelled), and detector runs on blank +
/// low-light synthetic frames (faces count labelled — a
/// synthetic drawing is not a real face, so 0 faces there is
/// an honest result, not a failure). Slice I adds body
/// reshape + segmentation/cutout workloads (IoU vs exact
/// synthetic ground truth). The metrics-capture CI
/// (.github/workflows/beauty-metrics-capture.yml) packet-
/// captures around this test on Android emulator + macOS.
/// Asserts completion + sane stats only; no fps threshold gate
/// (emulator/host variance), numbers are printed as BEAUTY_FPS
/// lines for the record with their environment label.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('beauty fps harness (synthetic fixture)', (tester) async {
    final settings = BeautySettings(
      strengths: const {
        BeautyParameter.skinSmooth: 70,
        BeautyParameter.faceSlim: 40,
        BeautyParameter.lipstick: 60,
        BeautyParameter.blush: 40,
        BeautyParameter.portraitLight: 40,
      },
      colours: {BeautyColourSlot.lipstick: RgbaColor.fromHex('#B03060')},
    );
    const frames = 15;

    await tester.runAsync(() async {
      // 1. CPU reference.
      final image = syntheticFaceImage(width: 640, height: 360);
      final face = convertMediaPipeFace(syntheticMediaPipeFace()).face;
      applyBeautyToFrame(image, settings, faces: [face]); // warm-up
      final cpuDurations = <Duration>[];
      for (var i = 0; i < frames; i++) {
        final sw = Stopwatch()..start();
        final r = applyBeautyToFrame(image, settings, faces: [face]);
        sw.stop();
        expect(r.facesApplied, 1);
        cpuDurations.add(sw.elapsed);
      }
      // ignore: avoid_print
      print(
        'BEAUTY_FPS cpu-reference 640x360 '
        '${beautyFpsStats(cpuDurations)} [emulator/device as run, '
        'synthetic fixture]',
      );

      // 2. GPU shader preview.
      final uiImage = await rgbaToUiImage(image);
      final renderer = BeautyShaderRenderer();
      final first = await renderer.render(uiImage, settings, face: face);
      if (first.usedGpu) {
        final gpuDurations = <Duration>[];
        for (var i = 0; i < frames; i++) {
          final sw = Stopwatch()..start();
          final r = await renderer.render(uiImage, settings, face: face);
          sw.stop();
          expect(r.usedGpu, isTrue, reason: r.fallbackReason);
          r.image!.dispose();
          gpuDurations.add(sw.elapsed);
        }
        // ignore: avoid_print
        print(
          'BEAUTY_FPS gpu-shader-preview 640x360 '
          '${beautyFpsStats(gpuDurations)} [emulator/device as run, '
          'synthetic fixture]',
        );
        first.image!.dispose();
      } else {
        // ignore: avoid_print
        print(
          'BEAUTY_FPS gpu-shader-preview UNAVAILABLE '
          '${first.fallbackReason}',
        );
      }
      uiImage.dispose();

      // 3. Real detector on synthetic fixture (metrics-blocked
      // desktop / no-INTERNET Android; see BEAUTY_METRICS_CAPTURE).
      final detectDurations = <Duration>[];
      String? unavailable;
      var faces = -1;
      for (var i = 0; i < 5; i++) {
        final sw = Stopwatch()..start();
        final d = await sharedBeautyDetector.detect(image);
        sw.stop();
        unavailable = d.unavailableReason;
        faces = d.faces.length;
        if (unavailable != null) break;
        detectDurations.add(sw.elapsed);
      }
      if (unavailable != null) {
        // ignore: avoid_print
        print('BEAUTY_FPS mediapipe-detect UNAVAILABLE $unavailable');
      } else {
        // ignore: avoid_print
        print(
          'BEAUTY_FPS mediapipe-detect 640x360 faces=$faces '
          '${beautyFpsStats(detectDurations)} [synthetic fixture]',
        );
      }
      // 4. Slice G: multi-face CPU apply (4 synthetic faces).
      final multiFaces = [
        for (final cx in [0.22, 0.42, 0.62, 0.82])
          convertMediaPipeFace(
            syntheticMediaPipeFace(cx: cx, rx: 0.11, ry: 0.2),
          ).face,
      ];
      final multiDurations = <Duration>[];
      for (var i = 0; i < frames; i++) {
        final sw = Stopwatch()..start();
        final r = applyBeautyToFrame(image, settings, faces: multiFaces);
        sw.stop();
        expect(r.facesApplied, 4);
        multiDurations.add(sw.elapsed);
      }
      // ignore: avoid_print
      print(
        'BEAUTY_FPS cpu-multiface-4 640x360 '
        '${beautyFpsStats(multiDurations)} [emulator/device as '
        'run, synthetic fixture]',
      );

      // 5. Slice G: low-light CPU apply (darkened fixture;
      // adaptive strength must engage and be labelled).
      final darkPixels = [
        for (var i = 0; i < image.pixels.length; i++)
          i % 4 == 3 ? 255 : (image.pixels[i] * 0.16).round(),
      ];
      final darkImage = RgbaImage(image.width, image.height, darkPixels);
      final darkResult = applyBeautyToFrame(darkImage, settings, faces: [face]);
      expect(darkResult.lighting, BeautyFrameLighting.lowLight);
      expect(darkResult.strengthScale, lessThan(1.0));
      final darkDurations = <Duration>[];
      for (var i = 0; i < frames; i++) {
        final sw = Stopwatch()..start();
        applyBeautyToFrame(darkImage, settings, faces: [face]);
        sw.stop();
        darkDurations.add(sw.elapsed);
      }
      // ignore: avoid_print
      print(
        'BEAUTY_FPS cpu-lowlight 640x360 '
        'strengthScale=${darkResult.strengthScale.toStringAsFixed(2)} '
        '${beautyFpsStats(darkDurations)} [synthetic fixture]',
      );

      // 6. Slice G: detector on blank + low-light frames.
      // Synthetic drawings: faces=0 is honest, unavailable is
      // labelled; neither is a real-face accuracy claim.
      for (final (label, frame) in [
        ('blank', RgbaImage(320, 240, List<int>.filled(320 * 240 * 4, 128))),
        ('lowlight', darkImage),
      ]) {
        final sw = Stopwatch()..start();
        final d = await sharedBeautyDetector.detect(frame);
        sw.stop();
        // ignore: avoid_print
        print(
          'BEAUTY_FPS mediapipe-$label faces=${d.faces.length} '
          'unavailable=${d.unavailableReason} '
          'ms=${sw.elapsedMilliseconds} [synthetic fixture]',
        );
      }
      // 7. Slice I: body reshape CPU apply (face-seeded
      // classic segmentation warp on the moving-subject
      // fixture; applied + confidence labelled).
      final bodyFrame = syntheticMovingSubjectFrame(
        width: 640,
        height: 480,
        t: 0.5,
      );
      final bodyBackground = [
        syntheticMovingSubjectFrame(width: 640, height: 480, t: 0),
        syntheticMovingSubjectFrame(width: 640, height: 480, t: 1),
      ];
      final bodyPrevious = syntheticMovingSubjectFrame(
        width: 640,
        height: 480,
        t: 0.38,
      );
      final bodyCx = syntheticSubjectCentreX(0.5);
      final bodyFaceBox = (
        left: bodyCx - 0.055,
        top: 0.115,
        right: bodyCx + 0.055,
        bottom: 0.285,
      );
      final bodySettings = BeautySettings(
        strengths: const {
          BeautyParameter.bodySlim: 60,
          BeautyParameter.waistReshape: 60,
        },
      );
      final bodyDurations = <Duration>[];
      var bodyApplied = false;
      double? bodyConfidence;
      for (var i = 0; i < frames; i++) {
        final sw = Stopwatch()..start();
        final r = applyBodyReshape(
          bodyFrame,
          bodySettings,
          faceBox: bodyFaceBox,
          backgroundFrames: bodyBackground,
          previousFrame: bodyPrevious,
        );
        sw.stop();
        bodyDurations.add(sw.elapsed);
        bodyApplied = r.applied;
        bodyConfidence = r.mask?.confidence;
      }
      expect(bodyApplied, isTrue);
      // ignore: avoid_print
      print(
        'BEAUTY_FPS cpu-body-reshape 640x480 applied=$bodyApplied '
        'conf=${bodyConfidence?.toStringAsFixed(2)} '
        '${beautyFpsStats(bodyDurations)} [emulator/device as '
        'run, synthetic fixture]',
      );

      // 8. Slice I: segmentation + cutout composite, IoU vs
      // exact ground truth printed with the timing.
      final seed = bodySeedFromFaceBox(
        faceLeft: bodyFaceBox.left,
        faceTop: bodyFaceBox.top,
        faceRight: bodyFaceBox.right,
        faceBottom: bodyFaceBox.bottom,
      );
      final segDurations = <Duration>[];
      var iou = 0.0;
      for (var i = 0; i < frames; i++) {
        final sw = Stopwatch()..start();
        final mask = segmentBodyClassicCv(
          bodyFrame,
          backgroundFrames: bodyBackground,
          previousFrame: bodyPrevious,
          seed: seed,
        );
        applyBodyCutoutEffect(
          bodyFrame,
          mask,
          BodyCutoutEffect.backdropBlur,
          0.8,
        );
        sw.stop();
        segDurations.add(sw.elapsed);
        iou = bodyMaskIou(
          mask,
          syntheticSubjectGroundTruth(width: 640, height: 480, t: 0.5),
        );
      }
      expect(iou, greaterThan(0.8));
      // ignore: avoid_print
      print(
        'BEAUTY_FPS cpu-body-segmentation 640x480 '
        'iou=${iou.toStringAsFixed(3)} '
        '${beautyFpsStats(segDurations)} [emulator/device as '
        'run, synthetic fixture]',
      );
      await sharedBeautyDetector.dispose();
    });
  }, timeout: const Timeout(Duration(minutes: 5)));
}
