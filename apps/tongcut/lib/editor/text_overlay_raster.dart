import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

import 'export_planner.dart';
import 'font_pack.dart';

/// Pre-rendered text overlay rasteriser (slice E: iOS text
/// burn-in without drawtext).
///
/// The iOS bundled FFmpeg has no `drawtext`/`subtitles`/`ass`
/// filter (built with no external deps — see docs/IOS_FFMPEG.md),
/// so text/caption/word-sticker clips cannot burn in there the
/// way they do on Android/desktop. Instead the export planner
/// (TextBurnInMode.prerenderedOverlay) emits one transparent PNG
/// input per text segment and this rasteriser paints each segment
/// in-app with the bundled OFL fonts — the same families, weight
/// and decoration shadows the preview overlay uses
/// (editor_screen.dart), so preview = export, and Indic shaping
/// is Flutter's text engine rather than drawtext's unshaped
/// FreeType rendering. Decoration (stroke/shadow/glow/background)
/// is baked into the PNG; animation alpha/scale/offset stays in
/// the filter graph, evaluated per frame.
///
/// Fail closed: an unknown font id or a PNG encode failure throws
/// and refuses the export — text is never silently dropped.
Future<Uint8List> rasterizeTextOverlayPng(TextOverlaySegment segment) async {
  final font = bundledFontById(segment.fontId);
  if (font == null) {
    throw StateError(
      'Text segment for clip "${segment.clipId}" names unknown '
      'bundled font "${segment.fontId}"; export refused rather '
      'than burning text in a substitute font.',
    );
  }
  final decoration = segment.decoration;
  final canvasHeight = segment.canvasHeight;
  final pad = textOverlayPadPx(decoration, canvasHeight);
  final strokeWidth = decoration.strokeEnabled
      ? decoration.strokeWidthFraction * canvasHeight
      : 0.0;
  final glowRadius = decoration.glowEnabled
      ? decoration.glowRadiusFraction * canvasHeight
      : 0.0;
  final shadowX = decoration.shadowEnabled
      ? decoration.shadowXFraction * canvasHeight
      : 0.0;
  final shadowY = decoration.shadowEnabled
      ? decoration.shadowYFraction * canvasHeight
      : 0.0;
  final color = Color(segment.colorArgb).withValues(
    alpha: (Color(segment.colorArgb).a * segment.alphaMultiplier.clamp(0, 1))
        .toDouble(),
  );
  final style = TextStyle(
    fontSize: segment.fontSizePx.toDouble(),
    height: 1.2,
    color: color,
    fontWeight: segment.bold ? FontWeight.w700 : FontWeight.w400,
    fontFamily: font.family,
    fontFamilyFallback: const [
      'Noto Sans Gurmukhi',
      'Noto Sans Devanagari',
      'Noto Sans',
    ],
    shadows: [
      if (glowRadius > 0)
        for (var i = 0; i < 3; i++)
          Shadow(
            blurRadius: glowRadius,
            color: Color(decoration.glowColorArgb),
          ),
      if (strokeWidth > 0)
        for (final offset in [
          Offset(strokeWidth, 0),
          Offset(-strokeWidth, 0),
          Offset(0, strokeWidth),
          Offset(0, -strokeWidth),
          Offset(strokeWidth * 0.7071, strokeWidth * 0.7071),
          Offset(-strokeWidth * 0.7071, strokeWidth * 0.7071),
          Offset(strokeWidth * 0.7071, -strokeWidth * 0.7071),
          Offset(-strokeWidth * 0.7071, -strokeWidth * 0.7071),
        ])
          Shadow(offset: offset, color: Color(decoration.strokeColorArgb)),
      if (shadowX != 0 || shadowY != 0)
        Shadow(
          offset: Offset(shadowX, shadowY),
          color: Color(decoration.shadowColorArgb),
        ),
    ],
  );
  final painter = TextPainter(
    text: TextSpan(text: segment.text, style: style),
    textDirection: TextDirection.ltr,
  )..layout();
  final widthPx = math.max(2, (painter.width + pad * 2).ceil());
  final heightPx = math.max(2, (painter.height + pad * 2).ceil());
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(
    recorder,
    Rect.fromLTWH(0, 0, widthPx.toDouble(), heightPx.toDouble()),
  );
  if (decoration.backgroundEnabled) {
    final bgPad = decoration.backgroundPaddingFraction == null
        ? 8.0
        : decoration.backgroundPaddingFraction! * canvasHeight;
    canvas.drawRect(
      Rect.fromLTWH(
        pad - bgPad,
        pad - bgPad,
        painter.width + bgPad * 2,
        painter.height + bgPad * 2,
      ),
      Paint()..color = Color(decoration.backgroundColorArgb),
    );
  }
  painter.paint(canvas, Offset(pad.toDouble(), pad.toDouble()));
  final picture = recorder.endRecording();
  final image = await picture.toImage(widthPx, heightPx);
  picture.dispose();
  try {
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    if (data == null) {
      throw StateError(
        'Text overlay PNG encoding returned no data for clip '
        '"${segment.clipId}"; export refused.',
      );
    }
    return data.buffer.asUint8List();
  } finally {
    image.dispose();
  }
}

/// Rasterises every planned segment to its planned path (parent
/// directory created). Throws on the first failure so the export
/// refuses by name instead of burning a timeline without text.
Future<void> rasterizeTextOverlaySegments(
  List<TextOverlaySegment> segments,
) async {
  for (final segment in segments) {
    final png = await rasterizeTextOverlayPng(segment);
    final file = File(segment.path);
    await file.parent.create(recursive: true);
    await file.writeAsBytes(png, flush: true);
  }
}
