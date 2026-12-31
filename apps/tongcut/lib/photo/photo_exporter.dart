import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:tongcut_assets/tongcut_assets.dart' as assets;
import 'package:tongcut_beauty/tongcut_beauty.dart' as beauty;

import '../beauty/beauty_preview.dart' show rgbaToUiImage, uiImageToRgba;
import '../beauty/face_landmarker_service.dart';
import '../editor/native_media_bridge.dart';
import '../editor/svg_sticker.dart';
import '../home/library_pack_paths.dart';
import '../home/template_catalog.dart' show kStarterStickerIds;
import '../home/draft_store.dart';
import 'photo_effects.dart';

/// Photo export rendering (M2): renders a [beauty.PhotoEditSession]
/// to a real PNG file with `dart:ui` — crop, quarter-turn rotation,
/// horizontal flip, the chosen own filter preset (same colour
/// matrix as the preview, so preview = export for colour), and
/// text overlays at their recorded bounds.
///
/// Slice 7: multi-photo collage (every cell cover-cropped from its
/// real image, same [beauty.collageLayout] geometry as preview)
/// and background blur (blurred cover-fill behind the sharp fitted
/// photo, same composition as preview; classic fill blur, no AI
/// segmentation). A collage photo that cannot be read/decoded
/// fails closed by name instead of exporting a partial collage.
///
/// Own SVG shape stickers are drawn at their recorded bounds with
/// the same parser/painter as the photo preview. Honest limits,
/// reported in [PhotoExportResult.warnings] rather than silently
/// dropped: beauty is rendered on-device via MediaPipe Face
/// Landmarker (slice 18; no face / detector unavailable is a
/// labelled warning, never silent), filter gamma/hue are not modelled
/// in preview or export, and an
/// animated source exports its first frame. A chosen filter whose
/// preset cannot be found fails closed instead of exporting
/// unfiltered. Output is PNG (lossless; `dart:ui` has no JPEG
/// encoder), written to a temp file in the output directory and
/// renamed into place only when complete, so a partial photo never
/// reaches the gallery. Very large outputs are scaled to
/// [PhotoExporter.maxLongEdge] with a warning (mobile canvas
/// memory), never silently.

/// Colour matrix for a K4 filter [preset] at [normalisedStrength]
/// (0..1): saturation matrix (luma weights) + per-channel shifts.
/// Shared by the photo preview and this exporter so the two cannot
/// drift. Gamma/hue are not modelled (see file doc).
List<double> photoFilterColorMatrix(
  assets.FilterPreset preset,
  double normalisedStrength,
) {
  final t = normalisedStrength.clamp(0.0, 1.0);
  final sat = 1 + (preset.saturation - 1) * t;
  const lr = 0.2126, lg = 0.7152, lb = 0.0722;
  final inv = 1 - sat;
  return [
    inv * lr + sat,
    inv * lg,
    inv * lb,
    0,
    preset.redShift * 64 * t,
    inv * lr,
    inv * lg + sat,
    inv * lb,
    0,
    preset.greenShift * 64 * t,
    inv * lr,
    inv * lg,
    inv * lb + sat,
    0,
    preset.blueShift * 64 * t,
    0,
    0,
    0,
    1,
    0,
  ];
}

/// 4x5 colour-matrix composition: [outer] after [inner].
List<double> _multiplyColorMatrices(List<double> outer, List<double> inner) {
  final out = List<double>.filled(20, 0);
  for (var row = 0; row < 4; row++) {
    for (var col = 0; col < 4; col++) {
      var sum = 0.0;
      for (var k = 0; k < 4; k++) {
        sum += outer[row * 5 + k] * inner[k * 5 + col];
      }
      out[row * 5 + col] = sum;
    }
    var offset = outer[row * 5 + 4];
    for (var k = 0; k < 4; k++) {
      offset += outer[row * 5 + k] * inner[k * 5 + 4];
    }
    out[row * 5 + 4] = offset;
  }
  return out;
}

/// Photo export could not be rendered/written. [message] is shown
/// to the user as-is.
class PhotoExportException implements Exception {
  PhotoExportException(this.message, [this.cause]);

  final String message;
  final Object? cause;

  @override
  String toString() => cause == null ? message : '$message ($cause)';
}

/// One completed photo render.
class PhotoExportResult {
  const PhotoExportResult({
    required this.file,
    required this.width,
    required this.height,
    required this.warnings,
  });

  /// The finished PNG (already renamed into place).
  final File file;
  final int width;
  final int height;

  /// Everything recorded in the session that this render did not
  /// apply, in plain language. Empty means fully rendered.
  final List<String> warnings;
}

/// Renders photo sessions to PNG files. Stateless; injectable in
/// the photo screen for tests.
class PhotoExporter {
  const PhotoExporter({this.maxLongEdge = 4096, this.beautyDetector});

  /// Longest output edge in pixels; larger sessions are scaled
  /// down proportionally with a warning.
  final int maxLongEdge;

  /// Face detector for photo beauty (slice 18); null uses the
  /// shared MediaPipe detector. Injectable for tests.
  final BeautyLandmarkDetector? beautyDetector;

  Future<PhotoExportResult> export({
    required beauty.PhotoEditSession session,
    required Directory outputDir,
    assets.FilterPreset? preset,
    String? displayName,
  }) async {
    final warnings = <String>[];

    final choice = session.filter;
    if (choice != null && choice.strength > 0) {
      if (preset == null || preset.id != choice.filterId) {
        throw PhotoExportException(
          'Filter "${choice.filterId}" is not available, so the '
          'photo was not exported unfiltered.',
        );
      }
      if (preset.gamma != 1 || preset.hueDegrees != 0) {
        warnings.add(
          'Filter "${preset.name}" gamma/hue are not modelled in '
          'preview or export yet.',
        );
      }
    }
    // Photo effects (slice B): unknown ids fail closed, and
    // dart:ui approximations of the FFmpeg fragments are
    // warned, never silent.
    for (final effect in session.effects) {
      if (!isPhotoModeEffect(effect.effectId)) {
        throw PhotoExportException(
          'Photo effect "${effect.effectId}" is not in the own '
          'photo-effect library, so the photo was not exported '
          'without it.',
        );
      }
      if (photoEffectIsApproximation(effect.effectId)) {
        warnings.add(
          'Photo effect "${effect.effectId}" renders as a '
          'labelled approximation of the timeline effect in '
          'photo mode (same in preview and export).',
        );
      }
    }
    // Fail closed on a sticker id outside the bundled + installed
    // packs: drawing nothing while claiming success would silently
    // drop it. Installed-pack shapes resolve through loadSvgSticker
    // below, exactly like bundled ones.
    for (final sticker in session.stickers) {
      if (!kStarterStickerIds.contains(sticker.assetId) &&
          await findInstalledPackAssetFile('stickers/${sticker.assetId}.svg') ==
              null) {
        throw PhotoExportException(
          'Sticker "${sticker.assetId}" is not in the own sticker '
          'pack, so the photo was not exported without it.',
        );
      }
    }

    final source = File(session.imageRef);
    final Uint8List bytes;
    try {
      bytes = await source.readAsBytes();
    } on FileSystemException catch (e) {
      throw PhotoExportException(
        'Source image is not readable at ${session.imageRef}.',
        e.message,
      );
    }
    if (bytes.isEmpty) {
      throw PhotoExportException(
        'Source image at ${session.imageRef} is empty.',
      );
    }

    final ui.Codec codec;
    try {
      codec = await ui.instantiateImageCodec(bytes);
    } catch (e) {
      throw PhotoExportException(
        'Source image at ${session.imageRef} could not be decoded.',
        e,
      );
    }
    if (codec.frameCount > 1) {
      warnings.add(
        'Source is animated (${codec.frameCount} frames); only '
        'the first frame was exported.',
      );
    }
    final frame = await codec.getNextFrame();
    final image = frame.image;
    final collageImages = <ui.Image>[];
    final beautifiedImages = <ui.Image>[];
    final collageCodecs = <ui.Codec>[];
    try {
      for (final ref in session.collageImageRefs) {
        final Uint8List extraBytes;
        try {
          extraBytes = await File(ref).readAsBytes();
        } on FileSystemException catch (e) {
          throw PhotoExportException(
            'Collage photo is not readable at $ref; the collage '
            'was not exported without it.',
            e.message,
          );
        }
        if (extraBytes.isEmpty) {
          throw PhotoExportException('Collage photo at $ref is empty.');
        }
        final ui.Codec extraCodec;
        try {
          extraCodec = await ui.instantiateImageCodec(extraBytes);
        } catch (e) {
          throw PhotoExportException(
            'Collage photo at $ref could not be decoded.',
            e,
          );
        }
        collageCodecs.add(extraCodec);
        if (extraCodec.frameCount > 1) {
          warnings.add(
            'Collage photo $ref is animated '
            '(${extraCodec.frameCount} frames); only the first '
            'frame was exported.',
          );
        }
        collageImages.add((await extraCodec.getNextFrame()).image);
      }
      if (image.width != session.imageWidth ||
          image.height != session.imageHeight) {
        throw PhotoExportException(
          'Source image is ${image.width}×${image.height} but the '
          'session was edited against '
          '${session.imageWidth}×${session.imageHeight}; refusing '
          'to export with mismatched crop coordinates.',
        );
      }
      // Slice 18: render beauty on the real photo (and collage
      // cells) on-device. No face / detector unavailable keeps
      // the original pixels and adds a labelled warning.
      var renderImage = image;
      var renderCollage = collageImages;
      if (!session.beauty.isIdentity) {
        Future<ui.Image> beautify(ui.Image src) async {
          final rgba = await uiImageToRgba(src);
          if (rgba == null) {
            warnings.add(
              'Beauty could not be rendered: photo pixels could '
              'not be read; original exported.',
            );
            return src;
          }
          final result = await detectAndApplyBeauty(
            rgba,
            session.beauty,
            detector: beautyDetector,
          );
          for (final note in result.notes) {
            if (!warnings.contains(note)) warnings.add(note);
          }
          if (result.outcome == beauty.BeautyApplyOutcome.identity) {
            return src;
          }
          final out = await rgbaToUiImage(result.image);
          beautifiedImages.add(out);
          return out;
        }

        renderImage = await beautify(image);
        renderCollage = [
          for (final cell in collageImages) await beautify(cell),
        ];
      }
      final stickerArt = <String, SvgStickerArt>{
        for (final sticker in session.stickers)
          sticker.assetId: parseSvgSticker(
            await loadSvgSticker(sticker.assetId),
          ),
      };
      try {
        return await _render(
          stickerArt: stickerArt,
          session: session,
          image: renderImage,
          collageImages: renderCollage,
          preset: preset,
          outputDir: outputDir,
          displayName: displayName,
          warnings: warnings,
        );
      } finally {
        for (final img in beautifiedImages) {
          img.dispose();
        }
      }
    } finally {
      for (final extra in collageImages) {
        extra.dispose();
      }
      for (final extraCodec in collageCodecs) {
        extraCodec.dispose();
      }
      image.dispose();
      codec.dispose();
    }
  }

  Future<PhotoExportResult> _render({
    required Map<String, SvgStickerArt> stickerArt,
    required beauty.PhotoEditSession session,
    required ui.Image image,
    required List<ui.Image> collageImages,
    required assets.FilterPreset? preset,
    required Directory outputDir,
    required String? displayName,
    required List<String> warnings,
  }) async {
    final cropped = session.croppedPixelSize;
    final cropWidthPx = math.max(1, cropped.width);
    final cropHeightPx = math.max(1, cropped.height);
    var outWidth = math.max(1, session.outputPixelSize.width);
    var outHeight = math.max(1, session.outputPixelSize.height);
    final longEdge = math.max(outWidth, outHeight);
    if (longEdge > maxLongEdge) {
      final scale = maxLongEdge / longEdge;
      outWidth = math.max(1, (outWidth * scale).round());
      outHeight = math.max(1, (outHeight * scale).round());
      warnings.add(
        'Output scaled to $outWidth×$outHeight (max long edge '
        '${maxLongEdge}px) to bound canvas memory.',
      );
    }
    // Uniform scale from cropped pixels to output pixels (the
    // quarter-turn swap is handled by the canvas rotation).
    final scale = session.normalisedQuarterTurns.isOdd
        ? outWidth / cropHeightPx
        : outWidth / cropWidthPx;

    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(
      recorder,
      ui.Rect.fromLTWH(0, 0, outWidth.toDouble(), outHeight.toDouble()),
    );
    final paint = ui.Paint()
      ..filterQuality = ui.FilterQuality.high
      ..isAntiAlias = true;
    final choice = session.filter;
    // Filter matrix, then photo-effect matrices composed in
    // stack order (4x5 matrix multiplication), so preview —
    // which stacks ColorFiltered in the same order — matches.
    List<double>? composed;
    if (choice != null && choice.strength > 0 && preset != null) {
      composed = photoFilterColorMatrix(preset, choice.normalisedStrength);
    }
    for (final effect in session.effects) {
      final matrix = photoEffectColorMatrix(
        effect.effectId,
        effect.normalisedStrength,
      );
      if (matrix == null) continue;
      composed = composed == null
          ? matrix
          : _multiplyColorMatrices(matrix, composed);
    }
    if (composed != null) {
      paint.colorFilter = ui.ColorFilter.matrix(composed);
    }
    final cropRect = ui.Rect.fromLTWH(
      session.crop.left * image.width,
      session.crop.top * image.height,
      session.crop.width * image.width,
      session.crop.height * image.height,
    );
    final outRect = ui.Rect.fromLTWH(
      0,
      0,
      outWidth.toDouble(),
      outHeight.toDouble(),
    );

    // Cover-crop source rect for filling [dest] from [src].
    ui.Rect coverSource(ui.Rect src, ui.Rect dest) {
      final srcRatio = src.width / src.height;
      final destRatio = dest.width / dest.height;
      if (srcRatio > destRatio) {
        final w = src.height * destRatio;
        return ui.Rect.fromLTWH(
          src.left + (src.width - w) / 2,
          src.top,
          w,
          src.height,
        );
      }
      final h = src.width / destRatio;
      return ui.Rect.fromLTWH(
        src.left,
        src.top + (src.height - h) / 2,
        src.width,
        h,
      );
    }

    if (session.isCollage) {
      // Slice 7 collage: same layout geometry as the preview
      // (gap/padding 0.02), each cell cover-cropped from its real
      // photo, filter applied to every cell. Rotate/flip apply to
      // the single-photo render only — stated, never silent.
      if (session.normalisedQuarterTurns != 0 || session.flipHorizontal) {
        warnings.add(
          'Rotate/flip are not applied to collage cells; they '
          'apply to the single-photo render.',
        );
      }
      if (session.backgroundBlurSigma > 0) {
        warnings.add(
          'Background blur is not applied over a collage; it '
          'applies to the single-photo render.',
        );
      }
      canvas.drawRect(outRect, ui.Paint()..color = const ui.Color(0xFF0B0B0D));
      final cells = beauty.collageLayout(
        count: session.collageCount,
        style: session.collageStyle,
        gap: 0.02,
        padding: 0.02,
      );
      final images = [image, ...collageImages];
      for (var i = 0; i < cells.length; i++) {
        final cell = ui.Rect.fromLTWH(
          cells[i].left * outWidth,
          cells[i].top * outHeight,
          cells[i].width * outWidth,
          cells[i].height * outHeight,
        );
        final src = i == 0
            ? cropRect
            : ui.Rect.fromLTWH(
                0,
                0,
                images[i].width.toDouble(),
                images[i].height.toDouble(),
              );
        canvas.drawImageRect(images[i], coverSource(src, cell), cell, paint);
      }
    } else if (session.backgroundBlurSigma > 0) {
      // Slice 7 background blur: blurred cover-fill of the cropped
      // photo behind the sharp fitted photo — the exact
      // composition the preview shows. Classic fill blur; no AI
      // segmentation, and the UI says so.
      final sigma = session.backgroundBlurSigma;
      canvas.saveLayer(
        outRect,
        ui.Paint()
          ..imageFilter = ui.ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
      );
      canvas.drawImageRect(
        image,
        coverSource(cropRect, outRect),
        outRect,
        paint,
      );
      canvas.restore();
      // Sharp foreground fitted (contain) inside the canvas,
      // honouring quarter-turns/flip like the plain render. The
      // canvas aspect comes from the session aspect (see
      // PhotoEditSession.outputPixelSize), so margins show the
      // blurred fill.
      final rotated = session.normalisedQuarterTurns.isOdd;
      final fit = math.min(
        outWidth / (rotated ? cropHeightPx : cropWidthPx),
        outHeight / (rotated ? cropWidthPx : cropHeightPx),
      );
      final fgW = cropWidthPx * fit;
      final fgH = cropHeightPx * fit;
      canvas.save();
      canvas.translate(outWidth / 2, outHeight / 2);
      canvas.rotate(session.normalisedQuarterTurns * math.pi / 2);
      if (session.flipHorizontal) canvas.scale(-1, 1);
      canvas.drawImageRect(
        image,
        cropRect,
        ui.Rect.fromCenter(center: ui.Offset.zero, width: fgW, height: fgH),
        paint,
      );
      canvas.restore();
    } else {
      canvas.save();
      canvas.translate(outWidth / 2, outHeight / 2);
      // Flip first, then rotate — same composition as the preview
      // (RotatedBox outside Transform.flip).
      canvas.rotate(session.normalisedQuarterTurns * math.pi / 2);
      if (session.flipHorizontal) canvas.scale(-1, 1);
      canvas.drawImageRect(
        image,
        cropRect,
        ui.Rect.fromCenter(
          center: ui.Offset.zero,
          width: cropWidthPx * scale,
          height: cropHeightPx * scale,
        ),
        paint,
      );
      canvas.restore();
    }

    // Photo-effect overlays (instant border / halftone dots /
    // soft glow), in stack order, under stickers and text —
    // the same composition the preview stacks.
    for (final effect in session.effects) {
      final s = effect.normalisedStrength;
      if (s <= 0) continue;
      switch (photoEffectRenderKind(effect.effectId)) {
        case PhotoEffectRender.instantBorder:
          final border = photoInstantBorder(s);
          final borderPaint = ui.Paint()..color = const ui.Color(0xFFFFFFFF);
          final side = border.side * outWidth;
          canvas.drawRect(
            ui.Rect.fromLTWH(0, 0, side, outHeight.toDouble()),
            borderPaint,
          );
          canvas.drawRect(
            ui.Rect.fromLTWH(outWidth - side, 0, side, outHeight.toDouble()),
            borderPaint,
          );
          canvas.drawRect(
            ui.Rect.fromLTWH(0, 0, outWidth.toDouble(), border.top * outHeight),
            borderPaint,
          );
          canvas.drawRect(
            ui.Rect.fromLTWH(
              0,
              outHeight - border.bottom * outHeight,
              outWidth.toDouble(),
              border.bottom * outHeight,
            ),
            borderPaint,
          );
        case PhotoEffectRender.halftoneDots:
          final spacing = photoHalftoneSpacing(s, outWidth.toDouble());
          final dotPaint = ui.Paint()
            ..color = ui.Color.fromARGB((90 * s).round(), 0, 0, 0);
          for (var y = spacing / 2; y < outHeight; y += spacing) {
            for (var x = spacing / 2; x < outWidth; x += spacing) {
              canvas.drawCircle(ui.Offset(x, y), spacing * 0.22, dotPaint);
            }
          }
        case PhotoEffectRender.softGlow:
          // Blurred screen-blend copy of the photo over itself.
          // Single-photo render only; over a collage the lift
          // matrix above still applies and this is warned in
          // export() via the approximation list only for the
          // named ids — collage glow is stated here.
          if (!session.isCollage) {
            canvas.saveLayer(
              outRect,
              ui.Paint()
                ..blendMode = ui.BlendMode.screen
                ..color = ui.Color.fromARGB((140 * s).round(), 255, 255, 255)
                ..imageFilter = ui.ImageFilter.blur(
                  sigmaX: 3 + 12 * s,
                  sigmaY: 3 + 12 * s,
                ),
            );
            canvas.drawImageRect(image, cropRect, outRect, ui.Paint());
            canvas.restore();
          }
        case PhotoEffectRender.matrix:
          break;
      }
    }

    for (final sticker in session.stickers) {
      paintSvgSticker(
        canvas,
        stickerArt[sticker.assetId]!,
        ui.Rect.fromLTWH(
          sticker.bounds.left * outWidth,
          sticker.bounds.top * outHeight,
          sticker.bounds.width * outWidth,
          sticker.bounds.height * outHeight,
        ),
      );
    }
    for (final text in session.texts) {
      _drawText(canvas, text, outWidth, outHeight);
    }

    final picture = recorder.endRecording();
    final rendered = await picture.toImage(outWidth, outHeight);
    picture.dispose();
    try {
      final data = await rendered.toByteData(format: ui.ImageByteFormat.png);
      if (data == null) {
        throw PhotoExportException('PNG encoding returned no data.');
      }
      final file = await _writeAtomically(
        outputDir,
        _safeDisplayName(displayName),
        data.buffer.asUint8List(),
      );
      return PhotoExportResult(
        file: file,
        width: outWidth,
        height: outHeight,
        warnings: List.unmodifiable(warnings),
      );
    } finally {
      rendered.dispose();
    }
  }

  void _drawText(
    ui.Canvas canvas,
    beauty.PhotoTextOverlay text,
    int outWidth,
    int outHeight,
  ) {
    final bounds = ui.Rect.fromLTWH(
      text.bounds.left * outWidth,
      text.bounds.top * outHeight,
      text.bounds.width * outWidth,
      text.bounds.height * outHeight,
    );
    final fontSize = math.max(1.0, text.fontSizeFraction * outHeight);
    final builder =
        ui.ParagraphBuilder(
            ui.ParagraphStyle(
              textAlign: ui.TextAlign.left,
              fontSize: fontSize,
              fontWeight: ui.FontWeight.w700,
              fontFamily: 'Noto Sans',
            ),
          )
          ..pushStyle(
            ui.TextStyle(
              color: ui.Color.fromARGB(
                text.colour.a,
                text.colour.r,
                text.colour.g,
                text.colour.b,
              ),
              fontSize: fontSize,
              fontWeight: ui.FontWeight.w700,
              fontFamily: 'Noto Sans',
              fontFamilyFallback: const [
                'Noto Sans Gurmukhi',
                'Noto Sans Devanagari',
              ],
              shadows: const [
                ui.Shadow(color: ui.Color(0xCC000000), blurRadius: 4),
              ],
            ),
          )
          ..addText(text.text);
    final paragraph = builder.build()
      ..layout(ui.ParagraphConstraints(width: math.max(1, bounds.width)));
    canvas.save();
    if (text.rotationDegrees != 0) {
      canvas.translate(bounds.center.dx, bounds.center.dy);
      canvas.rotate(text.rotationDegrees * math.pi / 180);
      canvas.translate(-bounds.center.dx, -bounds.center.dy);
    }
    canvas.drawParagraph(paragraph, bounds.topLeft);
    canvas.restore();
    paragraph.dispose();
  }

  String _safeDisplayName(String? displayName) {
    var name = (displayName ?? 'tongcut-photo.png')
        .split('/')
        .last
        .split('\\')
        .last
        .replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_')
        .trim();
    if (name.isEmpty || name == '.' || name == '..') {
      name = 'tongcut-photo.png';
    }
    if (!name.toLowerCase().endsWith('.png')) {
      final dot = name.lastIndexOf('.');
      name = dot > 0 ? '${name.substring(0, dot)}.png' : '$name.png';
    }
    return name;
  }

  /// Temp file in the same directory + rename; never overwrites an
  /// existing export (de-duplicates with `-2`, `-3`, ...).
  Future<File> _writeAtomically(
    Directory outputDir,
    String displayName,
    List<int> pngBytes,
  ) async {
    try {
      if (!outputDir.existsSync()) {
        outputDir.createSync(recursive: true);
      }
    } on FileSystemException catch (e) {
      throw PhotoExportException(
        'Export directory ${outputDir.path} could not be created.',
        e.message,
      );
    }
    var target = File('${outputDir.path}/$displayName');
    if (target.existsSync()) {
      final stem = displayName.substring(0, displayName.length - 4);
      var n = 2;
      while (target.existsSync()) {
        target = File('${outputDir.path}/$stem-$n.png');
        n++;
      }
    }
    final tmp = File(
      '${target.path}.tmp-${DateTime.now().microsecondsSinceEpoch}',
    );
    try {
      await tmp.writeAsBytes(pngBytes, flush: true);
      await tmp.rename(target.path);
    } on FileSystemException catch (e) {
      if (tmp.existsSync()) tmp.deleteSync();
      throw PhotoExportException(
        'Photo export could not be written to ${target.path}.',
        e.message,
      );
    }
    return target;
  }
}

/// Result of [exportPhotoSession]: the rendered file plus, on
/// mobile, where it was published in the gallery.
class PhotoExportOutcome {
  const PhotoExportOutcome({
    required this.result,
    this.galleryId,
    this.publishError,
  });

  final PhotoExportResult result;

  /// Gallery URI (Android) / Photos identifier (iOS), when the
  /// finished PNG was published. Null on desktop.
  final String? galleryId;

  /// Why gallery publishing failed, when it did. The rendered file
  /// is kept either way; publishing failure never undoes an export.
  final Object? publishError;
}

/// Full photo export flow (M2): render the session to a PNG in the
/// app exports directory (mobile, via [bridge]) or
/// `<drafts>/exports` (desktop, via [store]), then on mobile
/// publish the finished file to the gallery/Photos. Publishing
/// happens only after the render file is complete.
Future<PhotoExportOutcome> exportPhotoSession({
  required beauty.PhotoEditSession session,
  required DraftStore store,
  NativeMediaBridge? bridge,
  assets.FilterPreset? preset,
  PhotoExporter exporter = const PhotoExporter(),
  DateTime Function()? clock,
}) async {
  final stamp = (clock ?? DateTime.now)().toUtc().toIso8601String().replaceAll(
    RegExp(r'[:.]'),
    '-',
  );
  final base = session.imageRef
      .split('/')
      .last
      .split('\\')
      .last
      .split('.')
      .first;
  final displayName = 'tongcut-photo-$base-$stamp.png';

  final Directory outputDir;
  if (bridge != null) {
    outputDir = Directory(await bridge.exportsDir());
  } else {
    outputDir = Directory('${store.root.path}/exports');
  }
  final result = await exporter.export(
    session: session,
    preset: preset,
    outputDir: outputDir,
    displayName: displayName,
  );

  if (bridge == null) return PhotoExportOutcome(result: result);
  try {
    final galleryId = await bridge.publishPhoto(
      result.file.path,
      result.file.uri.pathSegments.last,
    );
    return PhotoExportOutcome(result: result, galleryId: galleryId);
  } catch (e) {
    return PhotoExportOutcome(result: result, publishError: e);
  }
}
