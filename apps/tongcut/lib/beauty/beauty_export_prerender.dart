import 'dart:io';
import 'dart:ui' as ui;

import 'package:tongcut_beauty/tongcut_beauty.dart' as beauty;
import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_media/tongcut_media.dart' as media;

import '../editor/media_gateway.dart';
import 'beauty_preview.dart' show rgbaToUiImage, uiImageToRgba;
import 'face_landmarker_service.dart';

/// Video-export beauty pre-render (slice 18, blueprint 4.3).
///
/// FFmpeg filtergraphs cannot run landmark detection, so each
/// base-track clip with active beauty settings is pre-rendered
/// frame by frame before planning: FFmpeg extracts the clip's
/// used source span as PNG frames (gateway args only, so this
/// works on desktop, Android and iOS gateways alike), Dart
/// detects faces on-device (MediaPipe) and applies the same
/// [beauty.applyBeautyToFrame] path as preview/photo, then
/// FFmpeg re-encodes an intermediate (lossless FFV1 in MKV when
/// available, else high-quality MPEG-4) carrying the span's
/// audio. The planner then receives a project copy whose beauty
/// clips point at the intermediate with `sourceIn` zeroed, plus
/// the set of pre-rendered clip ids so it does not warn
/// saved-not-applied for them.
///
/// Slice G: landmarks are temporally smoothed across frames
/// ([beauty.BeautyTemporalSmoother], centre-matched EMA, scene
/// cuts pass through) so reshape/makeup does not jitter with
/// per-frame detector noise. Preview is a single frame and is
/// unsmoothed; the settings/passes are identical.
///
/// Slice I: body reshape renders in this same path. Up to
/// seven frames sampled across the clip form the classic
/// segmentation background model and the previous frame
/// gives motion, strengthening the face-seeded mask;
/// applied/not-rendered body frames are counted in warnings
/// (approximation labelled, never silent).
///
/// Honest limits, all labelled in [BeautyPrerenderResult.warnings]
/// and never silent: detector unavailable (platform floor/arch)
/// or a clip longer than [maxBeautyPrerenderFrames] leaves that
/// clip un-beautified with the saved-not-applied warning intact;
/// frames with no detected face pass through unchanged and are
/// counted in a warning. A mid-render FFmpeg/decode failure
/// throws [StateError] — export refuses rather than silently
/// dropping beauty. Device proof NOT RUN.

/// Frame cap per beauty clip (2 minutes at 30 fps). Beyond this
/// the PNG-sequence intermediate is unreasonable on mobile;
/// the clip exports un-beautified with a labelled warning.
const int maxBeautyPrerenderFrames = 3600;

/// Detection runs on a copy at most this wide (landmarks are
/// normalised, so they apply at full resolution unchanged).
const int beautyDetectionMaxWidth = 640;

class BeautyPrerenderResult {
  const BeautyPrerenderResult({
    required this.project,
    required this.bin,
    required this.prerenderedClipIds,
    required this.warnings,
  });

  final core.Project project;
  final Map<String, media.ProbedMediaAsset> bin;
  final Set<String> prerenderedClipIds;
  final List<String> warnings;
}

beauty.BeautySettings? _activeBeauty(core.Clip clip) {
  final raw = clip.properties['beauty'];
  if (raw is! Map) return null;
  try {
    final settings = beauty.BeautySettings.fromJson(
      raw.map((k, v) => MapEntry(k.toString(), v)),
    );
    return settings.isIdentity ? null : settings;
  } on Object {
    return null; // planner warns for unreadable data
  }
}

/// Downscales [image] to at most [maxWidth] wide (nearest
/// neighbour; detection input only).
beauty.RgbaImage downscaleForDetection(
  beauty.RgbaImage image, {
  int maxWidth = beautyDetectionMaxWidth,
}) {
  if (image.width <= maxWidth) return image;
  final scale = maxWidth / image.width;
  final w = maxWidth;
  final h = (image.height * scale).round().clamp(1, image.height);
  final out = List<int>.filled(w * h * 4, 255);
  for (var y = 0; y < h; y++) {
    final sy = (y / scale).floor().clamp(0, image.height - 1);
    for (var x = 0; x < w; x++) {
      final sx = (x / scale).floor().clamp(0, image.width - 1);
      final si = (sy * image.width + sx) * 4;
      final di = (y * w + x) * 4;
      out[di] = image.pixels[si];
      out[di + 1] = image.pixels[si + 1];
      out[di + 2] = image.pixels[si + 2];
      out[di + 3] = image.pixels[si + 3];
    }
  }
  return beauty.RgbaImage(w, h, out);
}

Future<BeautyPrerenderResult> prerenderBeautyClips({
  required core.Project project,
  required Map<String, media.ProbedMediaAsset> bin,
  required MediaGateway gateway,
  required Directory workDir,
  BeautyLandmarkDetector? detector,
  void Function(String status)? onStatus,
}) async {
  final warnings = <String>[];
  final prerendered = <String>{};
  final newBin = Map<String, media.ProbedMediaAsset>.of(bin);
  final replacements = <String, core.Clip>{};

  core.Track? videoTrack;
  for (final track in project.timeline.tracks) {
    if (track.type == core.TrackType.video && !track.hidden) {
      videoTrack = track;
      break;
    }
  }
  if (videoTrack == null) {
    return BeautyPrerenderResult(
      project: project,
      bin: bin,
      prerenderedClipIds: prerendered,
      warnings: warnings,
    );
  }

  for (final clip in videoTrack.clips) {
    final settings = _activeBeauty(clip);
    if (settings == null) continue;
    final asset = clip.mediaId == null ? null : bin[clip.mediaId];
    if (asset == null || asset.kind == media.MediaKind.image) {
      // Image clips: beauty applies via the photo path only;
      // planner warning stays. Missing media: planner refuses.
      continue;
    }
    final span = clip.sourceDuration;
    final frameCount = (span.inMicroseconds / 1e6 * project.fps).ceil();
    if (frameCount > maxBeautyPrerenderFrames) {
      warnings.add(
        'Beauty on clip "${clip.label}" was not applied in export: '
        'clip is $frameCount frames, over the '
        '$maxBeautyPrerenderFrames-frame beauty pre-render limit. '
        'Split the clip to apply beauty.',
      );
      continue;
    }
    onStatus?.call(
      'Applying beauty to "${clip.label}" '
      '($frameCount frames, on-device)…',
    );
    final dir = Directory('${workDir.path}/beauty-${clip.id}');
    if (dir.existsSync()) dir.deleteSync(recursive: true);
    dir.createSync(recursive: true);
    String secs(Duration d) => (d.inMicroseconds / 1e6).toStringAsFixed(6);
    final extract = await gateway.runFfmpegCapture([
      '-y',
      '-ss',
      secs(clip.sourceIn),
      '-i',
      asset.uri,
      '-t',
      secs(span),
      '-vf',
      'fps=${project.fps}',
      '-frames:v',
      '$frameCount',
      '${dir.path}/frame-%05d.png',
    ]);
    if (extract.exitCode != 0) {
      throw StateError(
        'Beauty pre-render could not read frames of '
        '"${clip.label}" (FFmpeg exit ${extract.exitCode}); '
        'export refused rather than dropping beauty silently.',
      );
    }
    final frameFiles =
        dir
            .listSync()
            .whereType<File>()
            .where((f) => f.path.endsWith('.png'))
            .toList()
          ..sort((a, b) => a.path.compareTo(b.path));
    if (frameFiles.isEmpty) {
      throw StateError(
        'Beauty pre-render read no frames of "${clip.label}"; '
        'export refused rather than dropping beauty silently.',
      );
    }
    var noFaceFrames = 0;
    var appliedFrames = 0;
    var bodyAppliedFrames = 0;
    var bodyNotRenderedFrames = 0;
    final bodyActive = beauty.bodyReshapeActive(settings);
    String? unavailable;
    final smoother = beauty.BeautyTemporalSmoother();
    Future<beauty.RgbaImage?> decodeFrame(File file) async {
      final codec = await ui.instantiateImageCodec(await file.readAsBytes());
      final frame = await codec.getNextFrame();
      final rgba = await uiImageToRgba(frame.image);
      frame.image.dispose();
      codec.dispose();
      return rgba;
    }

    // Slice I background model: up to seven frames sampled
    // across the clip (downscaled; segmentation resamples).
    final backgroundFrames = <beauty.RgbaImage>[];
    if (bodyActive) {
      final sampleCount = frameFiles.length < 7 ? frameFiles.length : 7;
      final seen = <int>{};
      for (var k = 0; k < sampleCount; k++) {
        final index = sampleCount == 1
            ? 0
            : (k * (frameFiles.length - 1) / (sampleCount - 1)).round();
        if (!seen.add(index)) continue;
        final sampled = await decodeFrame(frameFiles[index]);
        if (sampled != null) {
          backgroundFrames.add(downscaleForDetection(sampled));
        }
      }
    }
    beauty.RgbaImage? previousFrame;
    for (final file in frameFiles) {
      final rgba = await decodeFrame(file);
      if (rgba == null) {
        throw StateError(
          'Beauty pre-render could not decode a frame of '
          '"${clip.label}"; export refused.',
        );
      }
      final detection = await (detector ?? sharedBeautyDetector).detect(
        downscaleForDetection(rgba),
      );
      // Body-only settings can still render from the
      // background/motion segmentation when the face
      // detector is unavailable; any face/skin/makeup
      // setting keeps the saved-not-applied behaviour.
      final bodyOnly =
          bodyActive &&
          settings.activeParameters.every(
            (p) => p.category == beauty.BeautyCategory.bodyReshape,
          );
      if (detection.unavailableReason != null && !bodyOnly) {
        unavailable = detection.unavailableReason;
        break;
      }
      final result = beauty.applyBeautyToFrame(
        rgba,
        settings,
        faces: smoother.smooth(detection.faces),
        detectorUnavailableReason: detection.unavailableReason,
        backgroundFrames: backgroundFrames,
        previousFrame: previousFrame,
      );
      previousFrame = downscaleForDetection(rgba);
      if (result.landmarkPassesApplied || result.bodyReshapeApplied) {
        appliedFrames++;
      } else {
        noFaceFrames++;
      }
      if (bodyActive) {
        if (result.bodyReshapeApplied) {
          bodyAppliedFrames++;
        } else {
          bodyNotRenderedFrames++;
        }
      }
      final outImage = await rgbaToUiImage(result.image);
      final png = await outImage.toByteData(format: ui.ImageByteFormat.png);
      outImage.dispose();
      if (png == null) {
        throw StateError(
          'Beauty pre-render could not encode a frame of '
          '"${clip.label}"; export refused.',
        );
      }
      await file.writeAsBytes(
        png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes),
        flush: true,
      );
    }
    if (unavailable != null) {
      warnings.add(
        'Beauty settings on clip "${clip.label}" are saved but '
        'not applied in export: face detection is unavailable '
        'on this device ($unavailable).',
      );
      continue;
    }
    if (noFaceFrames > 0) {
      warnings.add(
        'Beauty on clip "${clip.label}": no face detected in '
        '$noFaceFrames of ${frameFiles.length} frames; those '
        'frames are unchanged ($appliedFrames beautified).',
      );
    }
    if (bodyActive && bodyAppliedFrames > 0) {
      warnings.add(
        'Body reshape on clip "${clip.label}" rendered on '
        '$bodyAppliedFrames of ${frameFiles.length} frames '
        'with classic on-device segmentation (no body model; '
        'approximation).',
      );
    }
    if (bodyActive && bodyNotRenderedFrames > 0) {
      warnings.add(
        'Body reshape on clip "${clip.label}" was not rendered '
        'on $bodyNotRenderedFrames of ${frameFiles.length} '
        'frames (segmentation confidence too low or no face/'
        'reference); those frames keep the original body shape.',
      );
    }
    // Re-encode intermediate with the span's audio.
    final intermediate = '${dir.path}/beauty.mkv';
    var encode = await gateway.runFfmpegCapture([
      '-y',
      '-framerate',
      '${project.fps}',
      '-i',
      '${dir.path}/frame-%05d.png',
      '-ss',
      secs(clip.sourceIn),
      '-t',
      secs(span),
      '-i',
      asset.uri,
      '-map',
      '0:v',
      '-map',
      '1:a?',
      '-c:v',
      'ffv1',
      '-level',
      '3',
      '-pix_fmt',
      'yuv420p',
      '-c:a',
      'copy',
      '-shortest',
      intermediate,
    ]);
    if (encode.exitCode != 0) {
      // FFV1 absent in some bundled builds: high-quality MPEG-4.
      final fallback = '${dir.path}/beauty.mp4';
      encode = await gateway.runFfmpegCapture([
        '-y',
        '-framerate',
        '${project.fps}',
        '-i',
        '${dir.path}/frame-%05d.png',
        '-ss',
        secs(clip.sourceIn),
        '-t',
        secs(span),
        '-i',
        asset.uri,
        '-map',
        '0:v',
        '-map',
        '1:a?',
        '-c:v',
        'mpeg4',
        '-q:v',
        '2',
        '-pix_fmt',
        'yuv420p',
        '-c:a',
        'aac',
        '-shortest',
        fallback,
      ]);
      if (encode.exitCode != 0) {
        throw StateError(
          'Beauty pre-render could not encode "${clip.label}" '
          '(FFmpeg exit ${encode.exitCode}); export refused '
          'rather than dropping beauty silently.',
        );
      }
      await File(fallback).rename(intermediate);
    }
    final newId = '${asset.id}-beauty-${clip.id}';
    newBin[newId] = media.ProbedMediaAsset(
      id: newId,
      uri: intermediate,
      displayName: asset.displayName,
      probe: asset.probe,
    );
    replacements[clip.id] = clip.copyWith(
      mediaId: newId,
      sourceIn: Duration.zero,
    );
    prerendered.add(clip.id);
  }

  if (replacements.isEmpty) {
    return BeautyPrerenderResult(
      project: project,
      bin: newBin,
      prerenderedClipIds: prerendered,
      warnings: warnings,
    );
  }
  final timeline = core.Timeline(
    tracks: [
      for (final track in project.timeline.tracks)
        track.copyWith(
          clips: [
            for (final clip in track.clips) replacements[clip.id] ?? clip,
          ],
        ),
    ],
    transitions: project.timeline.transitions,
    markers: project.timeline.markers,
  );
  return BeautyPrerenderResult(
    project: project.copyWith(timeline: timeline),
    bin: newBin,
    prerenderedClipIds: prerendered,
    warnings: warnings,
  );
}

/// Bytes helper kept for tests of the frame cap math.
int beautyPrerenderFrameCount(Duration span, int fps) =>
    (span.inMicroseconds / 1e6 * fps).ceil();
