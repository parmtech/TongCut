import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/services.dart' show rootBundle;
import 'package:material_ui/material_ui.dart';

import '../home/library_pack_paths.dart';
import '../l10n/app_locale.dart';

/// Rendering for TongCut's own SVG shape stickers
/// (`assets/starter/stickers/<id>.svg`, 48 geometric shapes generated
/// in-house — see docs/ASSET_PACK.md).
///
/// One parser + painter drives every surface so preview = export:
/// the Stickers sheet thumbnails, the editor preview overlay, the
/// photo preview, the photo PNG export, and the video export (the
/// shape is rasterised in-app to a transparent PNG, then composited
/// by FFmpeg `overlay`). No third-party SVG library and no external
/// assets: the parser accepts only the element/attribute subset our
/// own generator emits (svg/g/path/polygon/polyline/circle/ellipse/
/// rect/line/text, fill/stroke/opacity/dash/linecap/linejoin,
/// rotate/translate/scale transforms, path M/L/H/V/C/Q/T/A/Z) and
/// fails closed with [FormatException] on anything else — external
/// references (`href`, `<image>`, `url(...)`) included — rather
/// than silently drawing a partial sticker.
class SvgStickerArt {
  const SvgStickerArt({required this.viewBox, required this.shapes});

  /// `viewBox` rectangle the shape coordinates live in.
  final Rect viewBox;
  final List<SvgShape> shapes;
}

/// One painted element: a [path] with fill/stroke, or a [text] label.
class SvgShape {
  const SvgShape({
    this.path,
    this.text,
    this.textAt = Offset.zero,
    this.fontSize = 30,
    this.textAnchor = 'start',
    this.fill,
    this.stroke,
    this.strokeWidth = 1,
    this.opacity = 1,
    this.dash,
    this.strokeCap = StrokeCap.butt,
    this.strokeJoin = StrokeJoin.miter,
  });

  final Path? path;
  final String? text;
  final Offset textAt;
  final double fontSize;
  final String textAnchor;
  final Color? fill;
  final Color? stroke;
  final double strokeWidth;
  final double opacity;
  final List<double>? dash;
  final StrokeCap strokeCap;
  final StrokeJoin strokeJoin;
}

final _tagRe = RegExp(r'<(/?)([a-zA-Z][\w-]*)([^>]*?)(/?)>');
final _attrRe = RegExp(r'''([\w-]+)\s*=\s*"([^"]*)"''');
final _numRe = RegExp(r'[-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?');

List<double> _nums(String s) =>
    _numRe.allMatches(s).map((m) => double.parse(m.group(0)!)).toList();

Color? _color(String? raw, String what) {
  if (raw == null) return null;
  final v = raw.trim();
  if (v == 'none') return null;
  final hex = RegExp(r'^#([0-9a-fA-F]{6})$').firstMatch(v);
  if (hex == null) {
    throw FormatException('Unsupported $what colour "$raw" in SVG sticker');
  }
  return Color(0xFF000000 | int.parse(hex.group(1)!, radix: 16));
}

double _attrNum(Map<String, String> a, String key, double fallback) {
  final raw = a[key];
  if (raw == null) return fallback;
  final v = double.tryParse(raw);
  if (v == null) throw FormatException('Bad $key="$raw" in SVG sticker');
  return v;
}

/// Parses one own-pack SVG sticker. Throws [FormatException] on any
/// element/attribute outside the supported subset.
SvgStickerArt parseSvgSticker(String svg) {
  if (svg.contains('href') || svg.contains('url(') || svg.contains('<image')) {
    throw const FormatException(
      'SVG sticker has an external reference; refusing to render it',
    );
  }
  Rect? viewBox;
  final shapes = <SvgShape>[];
  // Inherited presentation attributes from enclosing <g>/<svg>.
  final inherited = <Map<String, String>>[<String, String>{}];
  var textCapture = '';
  Map<String, String>? textAttrs;

  SvgShape shapeFor(Path path, Map<String, String> a) => SvgShape(
    path: path,
    fill: a.containsKey('fill')
        ? _color(a['fill'], 'fill')
        : const Color(0xFF000000),
    stroke: _color(a['stroke'], 'stroke'),
    strokeWidth: _attrNum(a, 'stroke-width', 1),
    opacity: _attrNum(a, 'opacity', 1).clamp(0.0, 1.0),
    dash: a['stroke-dasharray'] == null ? null : _nums(a['stroke-dasharray']!),
    strokeCap: switch (a['stroke-linecap']) {
      'round' => StrokeCap.round,
      'square' => StrokeCap.square,
      null || 'butt' => StrokeCap.butt,
      final other => throw FormatException('Bad stroke-linecap "$other"'),
    },
    strokeJoin: switch (a['stroke-linejoin']) {
      'round' => StrokeJoin.round,
      'bevel' => StrokeJoin.bevel,
      null || 'miter' => StrokeJoin.miter,
      final other => throw FormatException('Bad stroke-linejoin "$other"'),
    },
  );

  Path transformed(Path path, Map<String, String> a) {
    final t = a['transform'];
    if (t == null) return path;
    final m = RegExp(r'^(\w+)\(([^)]*)\)$').firstMatch(t.trim());
    if (m == null) throw FormatException('Unsupported transform "$t"');
    final args = _nums(m.group(2)!);
    final matrix = Matrix4.identity();
    switch (m.group(1)) {
      case 'rotate':
        final cx = args.length > 1 ? args[1] : 0.0;
        final cy = args.length > 2 ? args[2] : 0.0;
        matrix
          ..translateByDouble(cx, cy, 0, 1)
          ..rotateZ(args.first * math.pi / 180)
          ..translateByDouble(-cx, -cy, 0, 1);
      case 'translate':
        matrix.translateByDouble(
          args.first,
          args.length > 1 ? args[1] : 0.0,
          0,
          1,
        );
      case 'scale':
        matrix.scaleByDouble(
          args.first,
          args.length > 1 ? args[1] : args.first,
          1,
          1,
        );
      default:
        throw FormatException('Unsupported transform "$t"');
    }
    return path.transform(matrix.storage);
  }

  var cursor = 0;
  for (final tag in _tagRe.allMatches(svg)) {
    if (textAttrs != null && tag.start > cursor) {
      textCapture += svg.substring(cursor, tag.start);
    }
    cursor = tag.end;
    final closing = tag.group(1) == '/';
    final name = tag.group(2)!;
    final selfClosing = tag.group(4) == '/';
    final attrs = <String, String>{
      for (final m in _attrRe.allMatches(tag.group(3)!))
        m.group(1)!: m.group(2)!,
    };
    if (closing) {
      if (name == 'g' || name == 'svg') {
        if (inherited.length > 1) inherited.removeLast();
      } else if (name == 'text' && textAttrs != null) {
        final a = textAttrs;
        shapes.add(
          SvgShape(
            text: textCapture.trim(),
            textAt: Offset(_attrNum(a, 'x', 0), _attrNum(a, 'y', 0)),
            fontSize: _attrNum(a, 'font-size', 30),
            textAnchor: a['text-anchor'] ?? 'start',
            fill: _color(a['fill'], 'fill') ?? const Color(0xFF000000),
            opacity: _attrNum(a, 'opacity', 1).clamp(0.0, 1.0),
          ),
        );
        textAttrs = null;
        textCapture = '';
      }
      continue;
    }
    final a = {...inherited.last, ...attrs};
    switch (name) {
      case 'svg':
        final vb = _nums(attrs['viewBox'] ?? '');
        if (vb.length != 4) {
          throw const FormatException('SVG sticker has no viewBox');
        }
        viewBox = Rect.fromLTWH(vb[0], vb[1], vb[2], vb[3]);
        if (!selfClosing) inherited.add(a);
      case 'g':
        if (!selfClosing) inherited.add(a);
      case 'text':
        textAttrs = a;
        textCapture = '';
      case 'path':
        shapes.add(shapeFor(transformed(_parsePath(a['d'] ?? ''), a), a));
      case 'polygon' || 'polyline':
        final pts = _nums(a['points'] ?? '');
        if (pts.length < 4 || pts.length.isOdd) {
          throw FormatException('Bad points in <$name> SVG sticker');
        }
        final path = Path()..moveTo(pts[0], pts[1]);
        for (var i = 2; i < pts.length; i += 2) {
          path.lineTo(pts[i], pts[i + 1]);
        }
        if (name == 'polygon') path.close();
        shapes.add(shapeFor(transformed(path, a), a));
      case 'circle' || 'ellipse':
        final cx = _attrNum(a, 'cx', 0), cy = _attrNum(a, 'cy', 0);
        final rx = name == 'circle'
            ? _attrNum(a, 'r', 0)
            : _attrNum(a, 'rx', 0);
        final ry = name == 'circle'
            ? _attrNum(a, 'r', 0)
            : _attrNum(a, 'ry', 0);
        final path = Path()
          ..addOval(
            Rect.fromCenter(
              center: Offset(cx, cy),
              width: rx * 2,
              height: ry * 2,
            ),
          );
        shapes.add(shapeFor(transformed(path, a), a));
      case 'rect':
        final rect = Rect.fromLTWH(
          _attrNum(a, 'x', 0),
          _attrNum(a, 'y', 0),
          _attrNum(a, 'width', 0),
          _attrNum(a, 'height', 0),
        );
        final rx = _attrNum(a, 'rx', 0);
        final path = Path()
          ..addRRect(RRect.fromRectAndRadius(rect, Radius.circular(rx)));
        shapes.add(shapeFor(transformed(path, a), a));
      case 'line':
        final path = Path()
          ..moveTo(_attrNum(a, 'x1', 0), _attrNum(a, 'y1', 0))
          ..lineTo(_attrNum(a, 'x2', 0), _attrNum(a, 'y2', 0));
        shapes.add(shapeFor(transformed(path, a), a));
      default:
        throw FormatException('Unsupported element <$name> in SVG sticker');
    }
  }
  if (viewBox == null || shapes.isEmpty) {
    throw const FormatException('SVG sticker has no drawable shapes');
  }
  return SvgStickerArt(viewBox: viewBox, shapes: shapes);
}

/// SVG path data: M/L/H/V/C/Q/T/A/Z, absolute and relative.
Path _parsePath(String d) {
  final tokens = RegExp(
    r'[MLHVCQTAZmlhvcqtaz]|[-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?',
  ).allMatches(d).map((m) => m.group(0)!).toList();
  final path = Path();
  var i = 0;
  var cmd = '';
  var cur = Offset.zero;
  var start = Offset.zero;
  Offset? lastControl;
  double next() {
    if (i >= tokens.length) throw FormatException('Truncated path "$d"');
    final v = double.tryParse(tokens[i]);
    if (v == null) throw FormatException('Bad path token "${tokens[i]}"');
    i++;
    return v;
  }

  bool hasNum() => i < tokens.length && double.tryParse(tokens[i]) != null;
  Offset point(bool rel) {
    final p = Offset(next(), next());
    return rel ? cur + p : p;
  }

  while (i < tokens.length) {
    if (!hasNum()) {
      cmd = tokens[i++];
    } else if (cmd == 'M') {
      cmd = 'L';
    } else if (cmd == 'm') {
      cmd = 'l';
    }
    final rel = cmd == cmd.toLowerCase();
    switch (cmd.toUpperCase()) {
      case 'M':
        cur = point(rel);
        start = cur;
        path.moveTo(cur.dx, cur.dy);
        lastControl = null;
      case 'L':
        cur = point(rel);
        path.lineTo(cur.dx, cur.dy);
        lastControl = null;
      case 'H':
        cur = Offset(rel ? cur.dx + next() : next(), cur.dy);
        path.lineTo(cur.dx, cur.dy);
        lastControl = null;
      case 'V':
        cur = Offset(cur.dx, rel ? cur.dy + next() : next());
        path.lineTo(cur.dx, cur.dy);
        lastControl = null;
      case 'C':
        final c1 = point(rel), c2 = point(rel), end = point(rel);
        path.cubicTo(c1.dx, c1.dy, c2.dx, c2.dy, end.dx, end.dy);
        lastControl = c2;
        cur = end;
      case 'Q':
        final c = point(rel), end = point(rel);
        path.quadraticBezierTo(c.dx, c.dy, end.dx, end.dy);
        lastControl = c;
        cur = end;
      case 'T':
        final c = lastControl == null
            ? cur
            : Offset(2 * cur.dx - lastControl.dx, 2 * cur.dy - lastControl.dy);
        final end = point(rel);
        path.quadraticBezierTo(c.dx, c.dy, end.dx, end.dy);
        lastControl = c;
        cur = end;
      case 'A':
        final rx = next(), ry = next();
        next(); // x-axis-rotation: our generator only emits 0
        final largeArc = next() != 0;
        final sweep = next() != 0;
        final end = point(rel);
        path.arcToPoint(
          end,
          radius: Radius.elliptical(rx, ry),
          largeArc: largeArc,
          clockwise: sweep,
        );
        lastControl = null;
        cur = end;
      case 'Z':
        path.close();
        cur = start;
        lastControl = null;
      default:
        throw FormatException('Unsupported path command "$cmd"');
    }
  }
  return path;
}

/// Paints [art] scaled from its viewBox into [dest] (aspect kept by
/// the caller's square dest; viewBox is square in our pack).
void paintSvgSticker(Canvas canvas, SvgStickerArt art, Rect dest) {
  canvas.save();
  canvas.translate(dest.left, dest.top);
  canvas.scale(
    dest.width / art.viewBox.width,
    dest.height / art.viewBox.height,
  );
  canvas.translate(-art.viewBox.left, -art.viewBox.top);
  for (final shape in art.shapes) {
    final text = shape.text;
    if (text != null) {
      if (text.isEmpty) continue;
      final builder =
          ui.ParagraphBuilder(
              ui.ParagraphStyle(
                textAlign: TextAlign.left,
                fontSize: shape.fontSize,
                fontWeight: FontWeight.w700,
                fontFamily: 'Noto Sans',
              ),
            )
            ..pushStyle(
              ui.TextStyle(
                color: (shape.fill ?? const Color(0xFF000000)).withValues(
                  alpha: shape.opacity,
                ),
                fontSize: shape.fontSize,
                fontWeight: FontWeight.w700,
                fontFamily: 'Noto Sans',
                fontFamilyFallback: const [
                  'Noto Sans Gurmukhi',
                  'Noto Sans Devanagari',
                ],
              ),
            )
            ..addText(text);
      final paragraph = builder.build()
        ..layout(const ui.ParagraphConstraints(width: 10000));
      final dx = switch (shape.textAnchor) {
        'middle' => shape.textAt.dx - paragraph.maxIntrinsicWidth / 2,
        'end' => shape.textAt.dx - paragraph.maxIntrinsicWidth,
        _ => shape.textAt.dx,
      };
      // SVG y is the text baseline; Paragraph paints from its top.
      canvas.drawParagraph(
        paragraph,
        Offset(dx, shape.textAt.dy - shape.fontSize),
      );
      paragraph.dispose();
      continue;
    }
    final path = shape.path!;
    if (shape.fill != null) {
      canvas.drawPath(
        path,
        Paint()
          ..color = shape.fill!.withValues(alpha: shape.opacity)
          ..isAntiAlias = true,
      );
    }
    if (shape.stroke != null) {
      final paint = Paint()
        ..color = shape.stroke!.withValues(alpha: shape.opacity)
        ..style = PaintingStyle.stroke
        ..strokeWidth = shape.strokeWidth
        ..strokeCap = shape.strokeCap
        ..strokeJoin = shape.strokeJoin
        ..isAntiAlias = true;
      final dash = shape.dash;
      if (dash == null || dash.isEmpty) {
        canvas.drawPath(path, paint);
      } else {
        for (final metric in path.computeMetrics()) {
          var distance = 0.0;
          var index = 0;
          while (distance < metric.length) {
            final segment = dash[index % dash.length];
            if (index.isEven && segment > 0) {
              canvas.drawPath(
                metric.extractPath(
                  distance,
                  math.min(distance + segment, metric.length),
                ),
                paint,
              );
            }
            distance += segment;
            index++;
          }
        }
      }
    }
  }
  canvas.restore();
}

/// Rasterises [svg] to a transparent square PNG of [sizePx] — the
/// file FFmpeg `overlay` composites in video export, generated
/// in-app from the bundled own artwork.
Future<Uint8List> rasterizeSvgStickerPng(String svg, {int sizePx = 480}) async {
  final art = parseSvgSticker(svg);
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(
    recorder,
    Rect.fromLTWH(0, 0, sizePx.toDouble(), sizePx.toDouble()),
  );
  paintSvgSticker(
    canvas,
    art,
    Rect.fromLTWH(0, 0, sizePx.toDouble(), sizePx.toDouble()),
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(sizePx, sizePx);
  picture.dispose();
  try {
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    if (data == null) {
      throw StateError('SVG sticker PNG encoding returned no data');
    }
    return data.buffer.asUint8List();
  } finally {
    image.dispose();
  }
}

final _svgCache = <String, Future<String>>{};

/// Drops cached sticker SVGs (after a library-pack import or
/// uninstall, so removed/updated shapes are re-resolved honestly).
void clearSvgStickerCache() => _svgCache.clear();

/// SVG text for shape sticker [id] (cached): the bundled starter
/// pack first, then an installed library pack recording
/// `stickers/<id>.svg` (slice 16). Preview, photo export and video
/// export all resolve through here, so an installed shape renders
/// identically everywhere; an id in neither place throws by name.
Future<String> loadSvgSticker(String id, {Directory? packsRoot}) {
  final key = '$id|${packsRoot?.path ?? ''}';
  final future = _svgCache.putIfAbsent(key, () async {
    try {
      return await rootBundle.loadString('assets/starter/stickers/$id.svg');
    } on Object {
      final file = await findInstalledPackAssetFile(
        'stickers/$id.svg',
        packsRoot: packsRoot,
      );
      if (file == null) {
        throw FormatException(
          'Shape sticker "$id" is in neither the bundled pack nor '
          'an installed library pack; refusing it',
        );
      }
      return File(file.path).readAsStringSync();
    }
  });
  // Never cache a failure (see loadAnimatedSticker).
  future.then(
    (_) {},
    onError: (Object _) {
      if (identical(_svgCache[key], future)) _svgCache.remove(key);
    },
  );
  return future;
}

/// Renders shape sticker [id] from the bundled own SVG. Shows a
/// labelled error instead of a blank if the asset cannot parse.
class SvgStickerWidget extends StatelessWidget {
  const SvgStickerWidget({super.key, required this.stickerId});

  final String stickerId;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<String>(
      future: loadSvgSticker(stickerId),
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return Center(
            child: Text(
              context.t('Sticker "{0}" failed to load', [stickerId]),
              key: Key('svg-sticker-error-$stickerId'),
              textAlign: TextAlign.center,
            ),
          );
        }
        final svg = snapshot.data;
        if (svg == null) return const SizedBox.expand();
        final SvgStickerArt art;
        try {
          art = parseSvgSticker(svg);
        } on FormatException catch (e) {
          return Center(
            child: Text(
              context.t('Sticker "{0}" unreadable: {1}', [
                stickerId,
                e.message,
              ]),
              key: Key('svg-sticker-error-$stickerId'),
              textAlign: TextAlign.center,
            ),
          );
        }
        return CustomPaint(
          key: Key('svg-sticker-$stickerId'),
          painter: _SvgStickerPainter(art),
          size: Size.infinite,
        );
      },
    );
  }
}

class _SvgStickerPainter extends CustomPainter {
  const _SvgStickerPainter(this.art);
  final SvgStickerArt art;

  @override
  void paint(Canvas canvas, Size size) {
    final side = math.min(size.width, size.height);
    paintSvgSticker(
      canvas,
      art,
      Rect.fromCenter(
        center: Offset(size.width / 2, size.height / 2),
        width: side,
        height: side,
      ),
    );
  }

  @override
  bool shouldRepaint(_SvgStickerPainter oldDelegate) =>
      !identical(oldDelegate.art, art);
}
