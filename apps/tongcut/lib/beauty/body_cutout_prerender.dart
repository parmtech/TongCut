import 'dart:io';
import 'dart:ui' as ui;

import 'package:tongcut_beauty/tongcut_beauty.dart' as beauty;
import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_media/tongcut_media.dart' as media;

import '../editor/effect_library.dart';
import '../editor/media_gateway.dart';
import 'beauty_export_prerender.dart'
    show downscaleForDetection, maxBeautyPrerenderFrames;
import 'beauty_preview.dart' show rgbaToUiImage, uiImageToRgba;

/// Cutout-effect export pre-render (slice I, blueprint 3.8).
///
/// The body-cutout presets have no FFmpeg fragment: classic
/// on-device segmentation ([beauty.segmentBodyClassicCv],
/// background-model + motion + colour, NO model) runs frame
/// by frame here, exactly like the beauty pre-render, and
/// the planner strips the cutout effects only for clips in
/// [BodyCutoutPrerenderResult.prerenderedClipIds]. A clip
/// that cannot be pre-rendered (over the frame cap, image
/// clip, every frame low-confidence) is NOT marked, so the
/// planner refuses the export naming the effect — never a
/// silent drop and never a fake centre mask.
///
/// Honest limits, counted in warnings: frames whose
/// segmentation confidence is too low pass through
/// unchanged; the mask is an approximation (still camera,
/// subject differing from background work best). Preview
/// does not show cutouts; the layer detail labels them
/// `[export-prerender]`. Real-footage/device NOT RUN.

class BodyCutoutPrerenderResult {
  const BodyCutoutPrerenderResult({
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

beauty.BodyCutoutEffect _effectFor(String id) => switch (id) {
  'body-cutout-blur' => beauty.BodyCutoutEffect.backdropBlur,
  'body-cutout-colour' => beauty.BodyCutoutEffect.colourPop,
  'body-cutout-silhouette' => beauty.BodyCutoutEffect.silhouette,
  _ => throw ArgumentError.value(id, 'id', 'not a cutout preset'),
};

Future<BodyCutoutPrerenderResult> prerenderBodyCutoutClips({
  required core.Project project,
  required Map<String, media.ProbedMediaAsset> bin,
  required MediaGateway gateway,
  required Directory workDir,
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
    return BodyCutoutPrerenderResult(
      project: project,
      bin: bin,
      prerenderedClipIds: prerendered,
      warnings: warnings,
    );
  }

  for (final clip in videoTrack.clips) {
    final List<AppliedLibraryEffect> cutouts;
    try {
      cutouts = segmentationEffectsIn(libraryEffectsForClip(clip));
    } on FormatException {
      continue; // planner refuses unreadable data by name
    }
    if (cutouts.isEmpty) continue;
    final asset = clip.mediaId == null ? null : bin[clip.mediaId];
    if (asset == null || asset.kind == media.MediaKind.image) {
      continue; // planner refuses: cutout needs a video base clip
    }
    final span = clip.sourceDuration;
    final frameCount = (span.inMicroseconds / 1e6 * project.fps).ceil();
    if (frameCount > maxBeautyPrerenderFrames) {
      warnings.add(
        'Cutout effect on clip "${clip.label}" was not applied '
        'in export: clip is $frameCount frames, over the '
        '$maxBeautyPrerenderFrames-frame segmentation '
        'pre-render limit. Split the clip to apply it.',
      );
      continue;
    }
    onStatus?.call(
      'Segmenting subject on "${clip.label}" '
      '($frameCount frames, on-device)…',
    );
    final dir = Directory('${workDir.path}/cutout-${clip.id}');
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
        'Cutout pre-render could not read frames of '
        '"${clip.label}" (FFmpeg exit ${extract.exitCode}); '
        'export refused rather than dropping the effect.',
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
        'Cutout pre-render read no frames of "${clip.label}"; '
        'export refused rather than dropping the effect.',
      );
    }

    Future<beauty.RgbaImage?> decodeFrame(File file) async {
      final codec = await ui.instantiateImageCodec(await file.readAsBytes());
      final frame = await codec.getNextFrame();
      final rgba = await uiImageToRgba(frame.image);
      frame.image.dispose();
      codec.dispose();
      return rgba;
    }

    // Background model: up to seven frames sampled across
    // the clip (median; downscaled, segmentation resamples).
    final backgroundFrames = <beauty.RgbaImage>[];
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

    var appliedFrames = 0;
    var lowConfidenceFrames = 0;
    beauty.RgbaImage? previousFrame;
    for (final file in frameFiles) {
      final rgba = await decodeFrame(file);
      if (rgba == null) {
        throw StateError(
          'Cutout pre-render could not decode a frame of '
          '"${clip.label}"; export refused.',
        );
      }
      final mask = beauty.segmentBodyClassicCv(
        rgba,
        backgroundFrames: backgroundFrames,
        previousFrame: previousFrame,
      );
      previousFrame = downscaleForDetection(rgba);
      if (!mask.usable) {
        lowConfidenceFrames++;
        continue; // frame unchanged, counted below
      }
      var work = rgba;
      for (final cutout in cutouts) {
        work = beauty.applyBodyCutoutEffect(
          work,
          mask,
          _effectFor(cutout.id),
          cutout.strength,
        );
      }
      appliedFrames++;
      final outImage = await rgbaToUiImage(work);
      final png = await outImage.toByteData(format: ui.ImageByteFormat.png);
      outImage.dispose();
      if (png == null) {
        throw StateError(
          'Cutout pre-render could not encode a frame of '
          '"${clip.label}"; export refused.',
        );
      }
      await file.writeAsBytes(
        png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes),
        flush: true,
      );
    }
    if (appliedFrames == 0) {
      warnings.add(
        'Cutout effect on clip "${clip.label}" could not be '
        'rendered: segmentation confidence too low on all '
        '${frameFiles.length} frames (classic segmentation, '
        'no model). Export will refuse rather than drop it; '
        'try a plainer background or remove the effect.',
      );
      continue;
    }
    if (lowConfidenceFrames > 0) {
      warnings.add(
        'Cutout effect on clip "${clip.label}": segmentation '
        'confidence too low on $lowConfidenceFrames of '
        '${frameFiles.length} frames; those frames are '
        'unchanged ($appliedFrames cut out). Classic '
        'segmentation approximation, no body model.',
      );
    } else {
      warnings.add(
        'Cutout effect on clip "${clip.label}" rendered on '
        'all ${frameFiles.length} frames with classic '
        'on-device segmentation (no body model; '
        'approximation).',
      );
    }

    final intermediate = '${dir.path}/cutout.mkv';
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
      final fallback = '${dir.path}/cutout.mp4';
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
          'Cutout pre-render could not encode "${clip.label}" '
          '(FFmpeg exit ${encode.exitCode}); export refused '
          'rather than dropping the effect.',
        );
      }
      await File(fallback).rename(intermediate);
    }
    final newId = '${asset.id}-cutout-${clip.id}';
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
    return BodyCutoutPrerenderResult(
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
  return BodyCutoutPrerenderResult(
    project: project.copyWith(timeline: timeline),
    bin: newBin,
    prerenderedClipIds: prerendered,
    warnings: warnings,
  );
}
