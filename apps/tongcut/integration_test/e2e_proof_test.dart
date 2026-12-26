import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tongcut/design/theme.dart';
import 'package:tongcut/editor/editor_controller.dart';
import 'package:tongcut/screens/editor_screen.dart';
import 'package:tongcut_colour/tongcut_colour.dart' as colour;
import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_export/tongcut_export.dart';
import 'package:tongcut_media/tongcut_media.dart' as media;
import 'package:tongcut_render/tongcut_render.dart';

/// N6 end-to-end proof on a real app binary (Android emulator in
/// CI, see .github/workflows/android-ffmpeg.yml; also runnable on
/// a physical device, which remains NOT RUN until someone does).
///
/// The editor screen is pumped in the actual app, then one
/// synthetic project runs the whole pipeline through the platform
/// gateway (bundled LGPL FFmpeg + h264_mediacodec on Android):
/// sample-clip generate -> import -> split/trim -> colour grade ->
/// scale keyframes -> text + manual caption -> volume/fade ->
/// preview frame/descriptor/layers -> export MP4 -> ffprobe
/// asserts (1280x720 h264 + AAC, duration matches the trim).
///
/// Pixel and audio-content proof lives in the host harness
/// (test/e2e_proof_test.dart), where decoded-frame/PCM asserts are
/// cheap; this test proves the same edits export through the
/// bundled on-device FFmpeg. An emulator pass is NOT a real-device
/// pass (docs/E2E_PROOF.md, docs/DEVICE_MATRIX.md). Manual
/// captions only — auto captions are AI and skipped.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('N6 e2e (app binary): import -> edit -> preview -> export MP4', (
    tester,
  ) async {
    final controller = EditorController();
    addTearDown(controller.dispose);
    controller.setCanvas(core.CanvasSettings.horizontal16x9());

    await tester.pumpWidget(
      MaterialApp(
        theme: tongCutTheme(),
        home: EditorScreen(controller: controller),
      ),
    );
    await tester.pump();

    await tester.runAsync(() async {
      // Generate + import through the platform gateway (bundled
      // FFmpeg sample clip into app-private storage on mobile).
      expect(
        await controller.addSampleClip(),
        isTrue,
        reason: controller.status,
      );
      expect(controller.mediaBin, hasLength(1));
      expect(controller.videoTrack!.clips, hasLength(1));
      final original = controller.videoTrack!.clips.single;
      expect(original.duration.inSeconds, 6);

      // Split at 2 s, trim the tail by 1 s: 5 s timeline.
      var timeline = controller.timeline.splitClip(
        original.id,
        const Duration(seconds: 2),
        newClipId: 'n6-tail',
      );
      timeline = timeline.trimClipEnd('n6-tail', const Duration(seconds: -1));
      controller.applyTimeline(timeline);
      expect(controller.videoTrack!.clips, hasLength(2));
      expect(controller.timeline.duration, const Duration(seconds: 5));
      final first = controller.videoTrack!.clips[0];
      final second = controller.videoTrack!.clips[1];

      // Colour grade + volume/fade on clip 1.
      controller.selectClip(first.id);
      controller.setSelectedColourGrade(
        ColourGradeNode(adjustment: colour.ColourAdjustment(saturation: -60)),
      );
      controller.setSelectedVolume(0.6);
      controller.setSelectedAudioFades(fadeInMs: 500);

      // Scale keyframes on clip 2 (pixel proof is host-side; here
      // the motion graph must export through bundled FFmpeg).
      controller.selectClip(second.id);
      controller.setPlayhead(const Duration(seconds: 2));
      controller.upsertSelectedKeyframe(core.KeyframeProperty.scale, 1.0);
      controller.setPlayhead(const Duration(seconds: 5));
      controller.upsertSelectedKeyframe(core.KeyframeProperty.scale, 0.6);
      expect(
        controller.timeline
            .clipById(second.id)!
            .keyframeTracks[core.KeyframeProperty.scale]!
            .keyframes,
        hasLength(2),
      );

      // Text + manual caption clips.
      controller.setPlayhead(const Duration(milliseconds: 200));
      expect(
        controller.addTextClip(
          'TONGCUT E2E',
          duration: const Duration(milliseconds: 1600),
          bold: true,
        ),
        isNotNull,
        reason: controller.status,
      );
      controller.setPlayhead(const Duration(milliseconds: 3200));
      expect(
        controller.addCaptionClip(
          'caption proof line',
          duration: const Duration(milliseconds: 1600),
        ),
        isNotNull,
        reason: controller.status,
      );

      // Preview: real frame + descriptor with the grade, layers
      // list text at 1 s and caption at 4 s.
      Future<void> awaitPreview(String clipId) async {
        for (var i = 0; i < 150; i++) {
          if (controller.previewClipId == clipId &&
              controller.previewFrame != null &&
              controller.previewDescriptor != null) {
            return;
          }
          await Future<void>.delayed(const Duration(milliseconds: 200));
        }
        fail('preview never rendered for $clipId (${controller.status})');
      }

      controller.setPlayhead(const Duration(seconds: 1));
      await awaitPreview(first.id);
      expect(controller.previewFrame!.length, greaterThan(100));
      expect(
        controller.previewDescriptor!.nodeSummaries.map((n) => n['type']),
        contains('colourGrade'),
      );
      expect(
        controller.previewLayers.map((l) => l.kind),
        containsAll(['base', 'text']),
      );
      controller.setPlayhead(const Duration(seconds: 4));
      await awaitPreview(second.id);
      expect(
        controller.previewDescriptor!.nodeSummaries.map((n) => n['type']),
        contains('motionTransform'),
      );
      expect(
        controller.previewLayers.map((l) => l.kind),
        containsAll(['base', 'caption']),
      );

      // Export through the platform gateway and ffprobe the MP4.
      final outPath = '${Directory.systemTemp.path}/tongcut-n6-e2e-export.mp4';
      final ok = await controller.exportTo(
        finalOutputPath: outPath,
        tier: ResolutionTier.p720,
      );
      expect(ok, isTrue, reason: controller.status);
      expect(controller.activeJob!.state, ExportJobState.completed);
      expect(File(outPath).existsSync(), isTrue);
      expect(File(outPath).lengthSync(), greaterThan(10000));
      expect(File('$outPath.part').existsSync(), isFalse);

      final probeJson = jsonDecode(
        await controller.gateway.probeJson(outPath),
      ) as Map<String, Object?>;
      final streams = (probeJson['streams'] as List)
          .cast<Map<String, Object?>>();
      final video = streams.firstWhere((s) => s['codec_type'] == 'video');
      final audio = streams.firstWhere((s) => s['codec_type'] == 'audio');
      expect(video['codec_name'], 'h264');
      expect(video['width'], 1280);
      expect(video['height'], 720);
      expect(audio['codec_name'], 'aac');
      final probe = media.FfprobeParser.parse(
        await controller.gateway.probeJson(outPath),
      );
      expect(probe.hasAudio, isTrue);
      expect(
        probe.duration!.inMicroseconds / 1e6,
        closeTo(5.0, 0.5),
        reason: 'exported duration matches the trimmed timeline',
      );
    });

    await tester.pump();
  }, timeout: const Timeout(Duration(minutes: 10)));
}
