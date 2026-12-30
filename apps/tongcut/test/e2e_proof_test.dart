import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:tongcut/editor/editor_controller.dart';
import 'package:tongcut/editor/export_planner.dart';
import 'package:tongcut/editor/media_gateway.dart';
import 'package:tongcut_colour/tongcut_colour.dart' as colour;
import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_export/tongcut_export.dart';
import 'package:tongcut_media/tongcut_media.dart' as media;
import 'package:tongcut_render/tongcut_render.dart';

/// N6 end-to-end proof harness (host / CI analyze job).
///
/// One synthetic project exercises the whole editor pipeline with
/// real FFmpeg — no fakes anywhere in this file:
///
///   generate (lavfi) -> import (ffprobe + validation, video + audio)
///   -> split -> trim -> colour grade (saturation -100)
///   -> position keyframes (x 0 -> 0.25) -> text clip -> manual caption
///   (+ a second test: scale-only keyframes shrink base + overlay,
///   corner-pixel proof)
///   clip -> audio volume + fade-in -> preview (frame + descriptor,
///   graph hash == export graph hash, preview layers)
///   -> export MP4 (720p) -> ffprobe stream/duration asserts
///   -> pixel asserts on decoded frames (grey first clip, blue
///   second clip, keyframed position shifts the blue clip right
///   (black canvas strip grows on the left), text pixels top-left only while the text clip lives,
///   caption pixels in the bottom strip only while it lives)
///   -> audio asserts on decoded PCM (880 Hz added tone dominates
///   the 440 Hz base tone; fade-in RMS ramp).
///
/// The synthetic source is deterministic by construction: 3 s of
/// solid red then 3 s of solid blue with a 440 Hz tone, plus a
/// separate 880 Hz WAV. Every threshold below is loose enough for
/// both the pinned LGPL libopenh264 (CI) and a distro libx264
/// (local), and tight enough that dropping any one edit (grade,
/// keyframe, text, caption, fade, trim) fails the test.
///
/// Skipped only when ffmpeg/ffprobe are absent AND
/// TONGCUT_E2E_REQUIRE is unset. CI sets TONGCUT_E2E_REQUIRE=1 so
/// this proof can never silently skip there — a missing FFmpeg is
/// a failure, not a skip. This is a host/CI-runner proof: it is
/// NOT a real-device run (docs/E2E_PROOF.md, docs/DEVICE_MATRIX.md).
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

String get _ffmpeg => Platform.environment['TONGCUT_FFMPEG'] ?? 'ffmpeg';

Future<void> _runFfmpeg(List<String> args) async {
  // -threads 2: synthetic-media generation must not fan out to
  // every core on a small CI runner (see _refreshPreview
  // coalescing; e2e_proof repeatedly starved hosted runners).
  final result = await Process.run(_ffmpeg, [
    '-threads',
    '2',
    '-filter_threads',
    '2',
    '-filter_complex_threads',
    '2',
    ...args,
  ]);
  expect(
    result.exitCode,
    0,
    reason: 'ffmpeg ${args.join(' ')}\n${result.stderr}',
  );
}

/// One decoded RGBA frame of the exported file at [atSeconds].
class _Frame {
  _Frame(this.bytes, this.width, this.height);

  final List<int> bytes;
  final int width;
  final int height;

  /// Mean RGB over a rectangle (fractions of frame size).
  List<double> meanRect(double x0, double y0, double x1, double y1) {
    var r = 0.0, g = 0.0, b = 0.0, n = 0;
    for (var y = (y0 * height).floor(); y < (y1 * height).floor(); y++) {
      for (var x = (x0 * width).floor(); x < (x1 * width).floor(); x++) {
        final i = (y * width + x) * 4;
        r += bytes[i];
        g += bytes[i + 1];
        b += bytes[i + 2];
        n++;
      }
    }
    return [r / n, g / n, b / n];
  }

  /// Fraction of near-white pixels in a rectangle (text/caption
  /// glyphs are white; every synthetic background here is not).
  double nearWhiteFraction(double x0, double y0, double x1, double y1) {
    var white = 0, n = 0;
    for (var y = (y0 * height).floor(); y < (y1 * height).floor(); y++) {
      for (var x = (x0 * width).floor(); x < (x1 * width).floor(); x++) {
        final i = (y * width + x) * 4;
        if (bytes[i] > 200 && bytes[i + 1] > 200 && bytes[i + 2] > 200) {
          white++;
        }
        n++;
      }
    }
    return white / n;
  }
}

Future<_Frame> _frameAt(
  String path,
  double atSeconds, {
  int width = 1280,
  int height = 720,
}) async {
  // PNG via image2 + dart:ui decode: the pinned LGPL FFmpeg has
  // no rawvideo muxer (same constraint as compositing_test.dart).
  final result = await Process.run(_ffmpeg, [
    '-v',
    'error',
    '-threads',
    '2',
    '-ss',
    '$atSeconds',
    '-i',
    path,
    '-frames:v',
    '1',
    '-f',
    'image2',
    '-vcodec',
    'png',
    '-',
  ], stdoutEncoding: null);
  expect(result.exitCode, 0, reason: 'frame @$atSeconds: ${result.stderr}');
  final codec = await ui.instantiateImageCodec(
    Uint8List.fromList(result.stdout as List<int>),
  );
  final frame = await codec.getNextFrame();
  // Default export tier is p720 on a 16:9 canvas: 1280x720
  // (asserted via ffprobe before any frame is read).
  expect(frame.image.width, width);
  expect(frame.image.height, height);
  final data = await frame.image.toByteData(format: ui.ImageByteFormat.rawRgba);
  final bytes = data!.buffer.asUint8List(
    data.offsetInBytes,
    data.lengthInBytes,
  );
  frame.image.dispose();
  codec.dispose();
  return _Frame(bytes, width, height);
}

/// Decoded mono PCM (s16le, 48 kHz) of the exported audio.
Future<List<double>> _pcm(String path) async {
  // WAV muxer, not raw s16le: the pinned LGPL FFmpeg's muxer
  // allowlist has wav only (same constraint as audio_depth_test).
  final result = await Process.run(_ffmpeg, [
    '-v',
    'error',
    '-threads',
    '2',
    '-i',
    path,
    '-map',
    '0:a:0',
    '-ac',
    '1',
    '-ar',
    '48000',
    '-c:a',
    'pcm_s16le',
    '-f',
    'wav',
    '-',
  ], stdoutEncoding: null);
  expect(result.exitCode, 0, reason: 'pcm decode: ${result.stderr}');
  final bytes = result.stdout as List<int>;
  var offset = 44;
  for (var i = 0; i + 8 < bytes.length; i++) {
    if (bytes[i] == 0x64 && // d
        bytes[i + 1] == 0x61 && // a
        bytes[i + 2] == 0x74 && // t
        bytes[i + 3] == 0x61) {
      offset = i + 8;
      break;
    }
  }
  double sample(int i) {
    var value = bytes[i] | (bytes[i + 1] << 8);
    if (value >= 32768) value -= 65536;
    return value / 32768.0;
  }

  return [for (var i = offset; i + 1 < bytes.length; i += 2) sample(i)];
}

double _rms(List<double> pcm, double fromSec, double toSec) {
  final from = (fromSec * 48000).floor();
  final to = math.min(pcm.length, (toSec * 48000).floor());
  var sum = 0.0;
  for (var i = from; i < to; i++) {
    sum += pcm[i] * pcm[i];
  }
  return math.sqrt(sum / (to - from));
}

/// Goertzel power at [hz] over a window — proves which tone is
/// actually in the mix, not just that some audio exists.
double _tonePower(List<double> pcm, double hz, double fromSec, double toSec) {
  final from = (fromSec * 48000).floor();
  final to = math.min(pcm.length, (toSec * 48000).floor());
  final omega = 2 * math.pi * hz / 48000;
  final coeff = 2 * math.cos(omega);
  var s0 = 0.0, s1 = 0.0, s2 = 0.0;
  for (var i = from; i < to; i++) {
    s0 = pcm[i] + coeff * s1 - s2;
    s2 = s1;
    s1 = s0;
  }
  return s1 * s1 + s2 * s2 - coeff * s1 * s2;
}

void main() {
  // Export installs the bundled font pack via rootBundle.
  TestWidgetsFlutterBinding.ensureInitialized();
  final hasFfmpeg = _hasFfmpeg();
  final required = Platform.environment['TONGCUT_E2E_REQUIRE'] == '1';

  test(
    'N6 e2e: import -> split/trim/keyframe/colour/text/caption/'
    'audio -> preview -> export MP4 (pixel + audio proof)',
    () async {
      expect(
        hasFfmpeg,
        isTrue,
        reason:
            'TONGCUT_E2E_REQUIRE=1 but ffmpeg/ffprobe are not '
            'available; the e2e proof must fail, not skip, in CI',
      );
      final tempDir = await Directory.systemTemp.createTemp('tongcut-n6-e2e');
      addTearDown(() => tempDir.delete(recursive: true));
      final gateway = ProcessMediaGateway();
      final controller = EditorController(gateway: gateway);
      addTearDown(controller.dispose);
      controller.setCanvas(core.CanvasSettings.horizontal16x9());

      // --- generate + import -------------------------------------
      // 3 s red + 3 s blue, 440 Hz base tone at half amplitude.
      // 768x432: both dimensions multiples of 16, which the
      // pinned libopenh264 requires (640x360 fails EINVAL/234).
      final sourcePath = '${tempDir.path}/source.mp4';
      await _runFfmpeg([
        '-y',
        '-v',
        'error',
        '-f',
        'lavfi',
        '-i',
        'color=c=0xC02020:s=768x432:r=30:d=3',
        '-f',
        'lavfi',
        '-i',
        'color=c=0x2020C0:s=768x432:r=30:d=3',
        '-f',
        'lavfi',
        '-i',
        'sine=frequency=440:sample_rate=48000:d=6',
        '-filter_complex',
        '[0:v][1:v]concat=n=2:v=1:a=0[v];[2:a]volume=0.5[a]',
        '-map',
        '[v]',
        '-map',
        '[a]',
        '-c:v',
        await gateway.pickH264Encoder(),
        '-pix_fmt',
        'yuv420p',
        '-c:a',
        'aac',
        '-shortest',
        sourcePath,
      ]);
      // Separate 880 Hz audio clip (5 s), also half amplitude.
      final tonePath = '${tempDir.path}/tone.wav';
      await _runFfmpeg([
        '-y',
        '-v',
        'error',
        '-f',
        'lavfi',
        '-i',
        'sine=frequency=880:sample_rate=48000:d=5',
        '-af',
        'volume=0.5',
        '-c:a',
        'pcm_s16le',
        tonePath,
      ]);

      expect(
        await controller.importFile(sourcePath),
        isTrue,
        reason: controller.status,
      );
      expect(
        await controller.importFile(tonePath),
        isTrue,
        reason: controller.status,
      );
      expect(controller.mediaBin, hasLength(2));
      expect(controller.videoTrack!.clips, hasLength(1));
      expect(controller.clipsOfType(core.TrackType.audio), hasLength(1));
      expect(controller.timeline.duration.inSeconds, 6);

      // --- split + trim ------------------------------------------
      // [0..2 red][2..5 red1+blue2]: the blue half must start at
      // timeline 3.0 s in the export if source offsets survive.
      final original = controller.videoTrack!.clips.single;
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
      expect(first.duration, const Duration(seconds: 2));
      expect(second.start, const Duration(seconds: 2));
      expect(second.duration, const Duration(seconds: 3));

      // --- colour + base volume on clip 1 -------------------------
      controller.selectClip(first.id);
      controller.setSelectedColourGrade(
        ColourGradeNode(adjustment: colour.ColourAdjustment(saturation: -100)),
      );
      controller.setSelectedVolume(0.25);

      // --- keyframes + base volume on clip 2 ----------------------
      controller.selectClip(second.id);
      controller.setSelectedVolume(0.25);
      controller.setPlayhead(const Duration(seconds: 2));
      controller.upsertSelectedKeyframe(core.KeyframeProperty.positionX, 0);
      controller.setPlayhead(const Duration(seconds: 5));
      controller.upsertSelectedKeyframe(core.KeyframeProperty.positionX, 0.25);
      final keyframed = controller.timeline.clipById(second.id)!;
      expect(keyframed.keyframeTracks, hasLength(1));
      expect(
        keyframed.keyframeTracks[core.KeyframeProperty.positionX]!.keyframes,
        hasLength(2),
      );

      // --- text + manual caption (auto captions are AI: skipped) --
      controller.setPlayhead(const Duration(milliseconds: 200));
      final textClip = controller.addTextClip(
        'TONGCUT E2E',
        duration: const Duration(milliseconds: 1600),
        fontSizeFraction: 0.09,
        textX: 0.05,
        textY: 0.06,
        bold: true,
      );
      expect(textClip, isNotNull, reason: controller.status);
      controller.setPlayhead(const Duration(milliseconds: 3200));
      final captionClip = controller.addCaptionClip(
        'caption proof line',
        duration: const Duration(milliseconds: 1600),
      );
      expect(captionClip, isNotNull, reason: controller.status);

      // --- audio edit: volume + fade-in on the added tone ---------
      final audioClip = controller.clipsOfType(core.TrackType.audio).single;
      controller.selectClip(audioClip.id);
      controller.setSelectedVolume(0.9);
      controller.setSelectedAudioFades(fadeInMs: 1000);

      // --- preview render -----------------------------------------
      Future<void> awaitPreview(String clipId) async {
        for (var i = 0; i < 100; i++) {
          if (controller.previewClipId == clipId &&
              controller.previewFrame != null &&
              controller.previewDescriptor != null) {
            return;
          }
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
        fail('preview never rendered for $clipId (${controller.status})');
      }

      controller.setPlayhead(const Duration(seconds: 1));
      await awaitPreview(first.id);
      expect(controller.previewFrame!.length, greaterThan(100));
      final firstDescriptor = controller.previewDescriptor!;
      expect(
        firstDescriptor.nodeSummaries.map((n) => n['type']),
        contains('colourGrade'),
        reason: 'colour grade must be in the preview graph',
      );
      expect(
        controller.previewLayers.map((l) => l.kind),
        containsAll(['base', 'text', 'audio']),
        reason: 'preview layers at 1 s: ${controller.previewLayers}',
      );

      controller.setPlayhead(const Duration(seconds: 4));
      await awaitPreview(second.id);
      expect(
        controller.previewDescriptor!.nodeSummaries.map((n) => n['type']),
        contains('motionTransform'),
        reason: 'position keyframes must be in the preview graph',
      );
      expect(
        controller.previewLayers.map((l) => l.kind),
        containsAll(['base', 'caption', 'audio']),
        reason: 'preview layers at 4 s: ${controller.previewLayers}',
      );

      // --- export plan: same graphs, everything composited --------
      final plan = planExport(
        project: controller.project,
        bin: controller.binById,
        preset: presetForCanvas(controller.project.canvas),
        tempOutputPath: '${tempDir.path}/planned.mp4.part',
      );
      expect(plan.graphHashes, hasLength(2));
      expect(
        plan.graphHashes.first,
        firstDescriptor.graphHash,
        reason: 'preview graph hash must equal export graph hash',
      );
      expect(
        plan.compositedClipIds,
        containsAll([textClip!.id, captionClip!.id, audioClip.id]),
        reason: 'text/caption/audio must composite, not drop',
      );
      final filterGraph = plan.args.join(' ');
      expect(filterGraph, contains('hue=h=0:s=0')); // saturation -100
      expect(filterGraph, contains('drawtext='));
      expect(filterGraph, contains('afade=t=in'));
      expect(filterGraph, contains('amix='));
      expect(plan.duration, const Duration(seconds: 5));

      // --- export for real ----------------------------------------
      final outPath = '${tempDir.path}/exported.mp4';
      final ok = await controller.exportTo(
        finalOutputPath: outPath,
        tier: ResolutionTier.p720,
      );
      expect(ok, isTrue, reason: controller.status);
      expect(controller.activeJob!.state, ExportJobState.completed);
      expect(File(outPath).existsSync(), isTrue);
      expect(File(outPath).lengthSync(), greaterThan(10000));
      expect(File('$outPath.part').existsSync(), isFalse);

      // --- ffprobe asserts -----------------------------------------
      final probeJson =
          jsonDecode(await gateway.probeJson(outPath)) as Map<String, Object?>;
      final streams = (probeJson['streams'] as List)
          .cast<Map<String, Object?>>();
      final video = streams.firstWhere((s) => s['codec_type'] == 'video');
      final audio = streams.firstWhere((s) => s['codec_type'] == 'audio');
      expect(video['codec_name'], 'h264');
      expect(video['width'], 1280);
      expect(video['height'], 720);
      expect(video['pix_fmt'], 'yuv420p');
      expect(audio['codec_name'], 'aac');
      expect(audio['sample_rate'], '48000');
      expect(audio['channels'], 2);
      final probe = media.FfprobeParser.parse(await gateway.probeJson(outPath));
      expect(probe.kind, media.MediaKind.video);
      expect(probe.hasAudio, isTrue);
      expect(
        probe.duration!.inMicroseconds / 1e6,
        closeTo(5.0, 0.35),
        reason: 'exported duration matches the trimmed timeline',
      );

      // --- pixel asserts -------------------------------------------
      // t=1.0: red source through saturation -100 => neutral grey.
      final at1 = await _frameAt(outPath, 1.0);
      final centre1 = at1.meanRect(0.45, 0.45, 0.55, 0.55);
      final spread1 = centre1.reduce(math.max) - centre1.reduce(math.min);
      expect(
        spread1,
        lessThan(25),
        reason: 'colour grade: centre at 1 s must be grey, got $centre1',
      );
      expect(centre1[0], inInclusiveRange(35, 170));
      // Text glyphs top-left while the text clip lives (0.2..1.8 s),
      // gone at 4 s; caption glyphs bottom strip at 4 s, absent at 1 s.
      expect(
        at1.nearWhiteFraction(0.03, 0.03, 0.65, 0.22),
        greaterThan(0.002),
        reason: 'text clip must burn in top-left at 1 s',
      );
      expect(
        at1.nearWhiteFraction(0.2, 0.82, 0.8, 0.99),
        lessThan(0.0005),
        reason: 'no caption pixels before the caption clip starts',
      );

      // t=3.3: blue half (split/trim offsets); position offset is
      // ~120 px here (clip-local 1.3 s of the 0 -> 0.25 ramp), so
      // the strip at x 192..269 is still blue. By 4.7 s the offset
      // is ~313 px and that strip is black canvas.
      final at33 = await _frameAt(outPath, 3.3);
      final centre33 = at33.meanRect(0.45, 0.45, 0.55, 0.55);
      expect(
        centre33[2],
        greaterThan(centre33[0] + 50),
        reason: 'blue half must start by 3.3 s, centre $centre33',
      );
      final left33 = at33.meanRect(0.15, 0.45, 0.21, 0.55);
      expect(
        left33[2],
        greaterThan(100),
        reason: 'position ~0 keyframe: left strip blue at 3.3 s, $left33',
      );

      // t=4.0: caption strip. t=4.7: position offset ~0.24 of
      // canvas width, so the left strip is black canvas.
      final at4 = await _frameAt(outPath, 4.0);
      expect(
        at4.nearWhiteFraction(0.2, 0.82, 0.8, 0.99),
        greaterThan(0.002),
        reason: 'caption clip must burn in bottom strip at 4 s',
      );
      expect(
        at4.nearWhiteFraction(0.03, 0.03, 0.65, 0.22),
        lessThan(0.0005),
        reason: 'text pixels must be gone after the text clip ends',
      );
      final at47 = await _frameAt(outPath, 4.7);
      final centre47 = at47.meanRect(0.45, 0.45, 0.55, 0.55);
      expect(
        centre47[2],
        greaterThan(100),
        reason: 'shifted clip still blue at centre 4.7 s, $centre47',
      );
      final left47 = at47.meanRect(0.15, 0.45, 0.21, 0.55);
      expect(
        left47.reduce(math.max),
        lessThan(40),
        reason:
            'position 0.25 keyframe: left strip must be black '
            'canvas by 4.7 s, got $left47',
      );

      // --- audio asserts -------------------------------------------
      final pcm = await _pcm(outPath);
      expect(pcm.length / 48000, closeTo(5.0, 0.35));
      final power880 = _tonePower(pcm, 880, 2.0, 3.0);
      final power440 = _tonePower(pcm, 440, 2.0, 3.0);
      expect(
        power880,
        greaterThan(power440 * 4),
        reason:
            'added 880 Hz tone (vol 0.9) must dominate the 440 Hz '
            'base (vol 0.25): 880=$power880 440=$power440',
      );
      final earlyRms = _rms(pcm, 0.05, 0.35);
      final lateRms = _rms(pcm, 1.3, 1.8);
      expect(
        earlyRms,
        lessThan(lateRms * 0.65),
        reason:
            '1 s fade-in must ramp: early RMS $earlyRms, '
            'late RMS $lateRms',
      );
      // lavfi sine is quiet (max ~-24 dBFS after volume=0.5), so
      // post-fade RMS ~0.03; 0.01 still separates it from silence
      // by orders of magnitude.
      expect(lateRms, greaterThan(0.01), reason: 'export audio not silent');
    },
    skip: hasFfmpeg || required
        ? false
        : 'ffmpeg/ffprobe not on PATH (set TONGCUT_E2E_REQUIRE=1 to fail)',
    timeout: const Timeout(Duration(minutes: 5)),
  );

  test(
    'scale-only keyframes shrink base + overlay picture (pixel proof)',
    () async {
      // Regression for the known gap formerly in docs/E2E_PROOF.md:
      // scale-only keyframes exported full-bleed because FFmpeg's
      // overlay resamples a varying-size foreground back to its
      // initial size. Both the base clip (render compiler) and an
      // overlay clip (export planner) shrink 1.0 -> 0.5 here; at
      // the end the corner must be black canvas (neither clip
      // reaches it) while the centre stays overlay-red. Before
      // the fix the corner stayed red.
      expect(hasFfmpeg, isTrue, reason: 'TONGCUT_E2E_REQUIRE=1, no ffmpeg');
      final tempDir = await Directory.systemTemp.createTemp('tongcut-scalekf');
      addTearDown(() => tempDir.delete(recursive: true));
      final gateway = ProcessMediaGateway();
      Future<String> gen(String name, String colour) async {
        final path = '${tempDir.path}/$name.mp4';
        await _runFfmpeg([
          '-y',
          '-v',
          'error',
          '-f',
          'lavfi',
          '-i',
          'color=c=$colour:s=768x432:r=30:d=3',
          '-f',
          'lavfi',
          '-i',
          'sine=frequency=440:sample_rate=48000:d=3',
          '-c:v',
          await gateway.pickH264Encoder(),
          '-pix_fmt',
          'yuv420p',
          '-c:a',
          'aac',
          '-shortest',
          path,
        ]);
        return path;
      }

      final bluePath = await gen('blue', '0x2020C0');
      final redPath = await gen('red', '0xC02020');
      Future<media.ProbedMediaAsset> probe(String id, String path) async =>
          media.FfprobeParser.parseAsset(
            await gateway.probeJson(path),
            id: id,
            uri: path,
            importedAt: DateTime.utc(2026),
          );
      final bin = {
        'blue': await probe('blue', bluePath),
        'red': await probe('red', redPath),
      };
      core.Clip scaleClip(String id, String mediaId) => core.Clip(
        id: id,
        start: Duration.zero,
        duration: const Duration(seconds: 3),
        mediaId: mediaId,
        label: id,
        keyframeTracks: [
          core.KeyframeTrack(core.KeyframeProperty.scale, [
            core.Keyframe(time: Duration.zero, value: 1),
            core.Keyframe(time: const Duration(seconds: 3), value: 0.5),
          ]),
        ],
      );
      final now = DateTime.utc(2026);
      final project = core.Project(
        id: 'scalekf',
        name: 'Scale keyframe proof',
        canvas: core.CanvasSettings(width: 768, height: 432),
        fps: 30,
        timeline: core.Timeline(
          tracks: [
            core.Track(
              id: 'v',
              type: core.TrackType.video,
              clips: [scaleClip('base', 'blue')],
            ),
            core.Track(
              id: 'o',
              type: core.TrackType.overlay,
              clips: [scaleClip('ov', 'red')],
            ),
          ],
        ),
        createdAt: now,
        modifiedAt: now,
      );
      final outPath = '${tempDir.path}/out.mp4';
      final plan = planExport(
        project: project,
        bin: bin,
        preset: ExportPreset(
          id: 'scalekf-432p',
          label: '768x432',
          size: PlatformSize.landscape169,
          fps: 30,
          widthOverride: 768,
          heightOverride: 432,
        ),
        tempOutputPath: outPath,
        videoEncoder: await gateway.pickH264Encoder(),
      );
      final graph = plan.args.join(' ');
      expect(
        graph,
        contains(':color=black@0:eval=frame'),
        reason: 'animated scale must pad onto a fixed canvas: $graph',
      );
      final run = await Process.run(_ffmpeg, [
        '-threads',
        '2',
        '-filter_threads',
        '2',
        '-filter_complex_threads',
        '2',
        ...plan.args,
      ]);
      expect(run.exitCode, 0, reason: 'export: ${run.stderr}');

      final early = await _frameAt(outPath, 0.2, width: 768, height: 432);
      final earlyCorner = early.meanRect(0.0, 0.0, 0.08, 0.08);
      expect(
        earlyCorner[0],
        greaterThan(100),
        reason: 'scale ~1: overlay red reaches corner, $earlyCorner',
      );
      final late = await _frameAt(outPath, 2.8, width: 768, height: 432);
      final lateCorner = late.meanRect(0.0, 0.0, 0.08, 0.08);
      expect(
        lateCorner.reduce(math.max),
        lessThan(40),
        reason:
            'scale ~0.53: corner must be black canvas (base blue '
            'and overlay red both shrunk), got $lateCorner',
      );
      final lateCentre = late.meanRect(0.45, 0.45, 0.55, 0.55);
      expect(
        lateCentre[0],
        greaterThan(100),
        reason: 'shrunk overlay still red at centre, $lateCentre',
      );
    },
    skip: hasFfmpeg || required
        ? false
        : 'ffmpeg/ffprobe not on PATH (set TONGCUT_E2E_REQUIRE=1 to fail)',
    timeout: const Timeout(Duration(minutes: 5)),
  );
}
