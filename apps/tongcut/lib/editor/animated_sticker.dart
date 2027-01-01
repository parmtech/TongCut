import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/scheduler.dart' show Ticker;
import 'package:flutter/services.dart' show rootBundle;
import 'package:material_ui/material_ui.dart';

import '../home/library_pack_paths.dart';
import '../l10n/app_locale.dart';

/// TongCut's own animated-sticker format (blueprint 5.13, slice 12).
///
/// A sticker is one declarative JSON document
/// (`assets/starter/stickers/anim-<id>.json`, generated in-house by
/// `assets/starter/generate_assets.py`, licence-recorded in the pack
/// manifest): a fixed 240x240 viewBox of own vector shapes / text
/// glyphs, each with keyframed transform+opacity over the sticker's
/// loop duration. There is no code, script, expression language or
/// external reference in the format, and the parser fails closed
/// ([FormatException]) on anything outside the allowlist — unknown
/// keys/shapes/easings, external refs, out-of-range numbers,
/// unsorted keyframes — exactly like the SVG sticker parser, rather
/// than silently drawing a partial sticker.
///
/// Preview = export by construction: [evaluateAnimatedSticker] is
/// the one deterministic frame-at-time function. The Stickers-sheet
/// live preview, the editor preview overlay (at the playhead) and
/// the export rasteriser (one transparent PNG per export frame,
/// composited by FFmpeg `overlay`) all paint through
/// [paintAnimatedSticker] with that evaluation, so geometry and
/// timing cannot drift between surfaces.
const String kAnimatedStickerFormat = 'tongcut-animated-sticker';
const int kAnimatedStickerFormatVersion = 1;

/// Own animated sticker ids in display order (packs 1.3.0 + 1.5.0).
const List<String> kAnimatedStickerIds = [
  'bounce-arrow',
  'pulse-heart',
  'pulse-star',
  'spin-badge',
  'typing-dots',
  'sparkle-burst',
  'ring-bell',
  'follow-button',
  'countdown-ring',
  'wave-hand',
  'check-pop',
  'music-notes',
  'confetti-fall',
  'orbit-dots',
  // Pack 1.5.0 (slice D library depth 2).
  'bounce-ball',
  'wag-tail',
  'drive-car',
  'grow-tree',
  'pulse-plus',
  'spin-globe',
];

/// How a sticker's loop duration maps onto clip-local time.
enum AnimStickerLoopMode {
  /// Restart from frame 0 every loop duration.
  loop,

  /// Play forward then backward, period 2x the loop duration.
  pingPong,

  /// Play once, then hold the final frame for the rest of the clip.
  once;

  static AnimStickerLoopMode parse(String? name) => switch (name) {
    'loop' => AnimStickerLoopMode.loop,
    'pingPong' => AnimStickerLoopMode.pingPong,
    'once' => AnimStickerLoopMode.once,
    _ => throw FormatException('Unknown animated-sticker loop mode "$name"'),
  };

  /// Lenient read for clip properties: unknown/absent falls back to
  /// the document default instead of breaking an old project.
  static AnimStickerLoopMode? tryParse(Object? name) => switch (name) {
    'loop' => AnimStickerLoopMode.loop,
    'pingPong' => AnimStickerLoopMode.pingPong,
    'once' => AnimStickerLoopMode.once,
    _ => null,
  };

  String get label => switch (this) {
    AnimStickerLoopMode.loop => 'Loop',
    AnimStickerLoopMode.pingPong => 'Ping-pong',
    AnimStickerLoopMode.once => 'Once',
  };
}

/// Keyframe easing towards the next keyframe.
enum AnimStickerEasing {
  linear,
  easeIn,
  easeOut,
  easeInOut,
  step;

  static AnimStickerEasing parse(String? name) => switch (name) {
    'linear' => AnimStickerEasing.linear,
    'easeIn' => AnimStickerEasing.easeIn,
    'easeOut' => AnimStickerEasing.easeOut,
    'easeInOut' => AnimStickerEasing.easeInOut,
    'step' => AnimStickerEasing.step,
    _ => throw FormatException('Unknown animated-sticker easing "$name"'),
  };

  double apply(double t) => switch (this) {
    AnimStickerEasing.linear => t,
    AnimStickerEasing.easeIn => t * t,
    AnimStickerEasing.easeOut => 1 - (1 - t) * (1 - t),
    AnimStickerEasing.easeInOut =>
      t < 0.5 ? 2 * t * t : 1 - math.pow(-2 * t + 2, 2) / 2,
    AnimStickerEasing.step => t >= 1 ? 1 : 0,
  };
}

/// One keyframe: normalised time [t] (0..1 of the loop duration)
/// plus the element transform at that instant. Translation is in
/// viewBox units, rotation in degrees around the element pivot.
class AnimStickerKeyframe {
  const AnimStickerKeyframe({
    required this.t,
    this.dx = 0,
    this.dy = 0,
    this.scale = 1,
    this.rotationDeg = 0,
    this.opacity = 1,
    this.easingToNext = AnimStickerEasing.linear,
  });

  final double t;
  final double dx;
  final double dy;
  final double scale;
  final double rotationDeg;
  final double opacity;
  final AnimStickerEasing easingToNext;
}

enum AnimStickerShape { circle, ellipse, rect, polygon, polyline, text }

/// One vector element of an animated sticker. Geometry lives in the
/// 240x240 viewBox; [keyframes] animate it around ([pivotX],
/// [pivotY]).
class AnimStickerElement {
  const AnimStickerElement({
    required this.id,
    required this.shape,
    this.cx = 120,
    this.cy = 120,
    this.rx = 0,
    this.ry = 0,
    this.x = 0,
    this.y = 0,
    this.width = 0,
    this.height = 0,
    this.cornerRadius = 0,
    this.points = const [],
    this.text,
    this.fontSize = 30,
    this.fontId = 'noto-sans',
    this.fill,
    this.stroke,
    this.strokeWidth = 1,
    this.pivotX = 120,
    this.pivotY = 120,
    this.keyframes = const [AnimStickerKeyframe(t: 0)],
  });

  final String id;
  final AnimStickerShape shape;
  final double cx;
  final double cy;
  final double rx;
  final double ry;
  final double x;
  final double y;
  final double width;
  final double height;
  final double cornerRadius;
  final List<Offset> points;
  final String? text;
  final double fontSize;
  final String fontId;
  final Color? fill;
  final Color? stroke;
  final double strokeWidth;
  final double pivotX;
  final double pivotY;
  final List<AnimStickerKeyframe> keyframes;
}

/// A parsed, validated animated sticker document.
class AnimatedSticker {
  const AnimatedSticker({
    required this.id,
    required this.name,
    required this.duration,
    required this.defaultLoopMode,
    required this.elements,
  });

  final String id;
  final String name;

  /// One loop of the animation.
  final Duration duration;
  final AnimStickerLoopMode defaultLoopMode;
  final List<AnimStickerElement> elements;

  /// ViewBox side; the format is square like the SVG shape pack.
  static const double viewBoxSide = 240;
}

/// One element's evaluated transform at an instant.
class AnimStickerElementFrame {
  const AnimStickerElementFrame({
    required this.element,
    required this.dx,
    required this.dy,
    required this.scale,
    required this.rotationDeg,
    required this.opacity,
  });

  final AnimStickerElement element;
  final double dx;
  final double dy;
  final double scale;
  final double rotationDeg;
  final double opacity;
}

/// Maps clip-local [localTime] onto normalised loop phase 0..1 for
/// [mode]. Negative time clamps to 0; [AnimStickerLoopMode.once]
/// holds phase 1 after the loop duration.
double animatedStickerPhase(
  AnimatedSticker sticker,
  Duration localTime,
  AnimStickerLoopMode mode,
) {
  final totalUs = sticker.duration.inMicroseconds;
  if (totalUs <= 0) return 0;
  final tUs = math.max(0, localTime.inMicroseconds);
  return switch (mode) {
    AnimStickerLoopMode.loop => (tUs % totalUs) / totalUs,
    AnimStickerLoopMode.pingPong => () {
      final cycle = tUs % (2 * totalUs);
      return cycle <= totalUs ? cycle / totalUs : 2 - cycle / totalUs;
    }(),
    AnimStickerLoopMode.once => math.min(1.0, tUs / totalUs),
  };
}

AnimStickerElementFrame _evaluateElement(
  AnimStickerElement element,
  double phase,
) {
  final keys = element.keyframes;
  AnimStickerKeyframe a = keys.first;
  AnimStickerKeyframe b = keys.last;
  var local = 0.0;
  if (phase <= keys.first.t) {
    a = b = keys.first;
  } else if (phase >= keys.last.t) {
    a = b = keys.last;
  } else {
    for (var i = 0; i + 1 < keys.length; i++) {
      if (phase >= keys[i].t && phase <= keys[i + 1].t) {
        a = keys[i];
        b = keys[i + 1];
        local = (phase - a.t) / (b.t - a.t);
        break;
      }
    }
  }
  final e = a.easingToNext.apply(local.clamp(0.0, 1.0));
  double mix(double u, double v) => u + (v - u) * e;
  return AnimStickerElementFrame(
    element: element,
    dx: mix(a.dx, b.dx),
    dy: mix(a.dy, b.dy),
    scale: mix(a.scale, b.scale),
    rotationDeg: mix(a.rotationDeg, b.rotationDeg),
    opacity: mix(a.opacity, b.opacity).clamp(0.0, 1.0),
  );
}

/// The deterministic frame-at-time evaluation shared by every
/// surface (sheet, preview overlay, export rasteriser).
List<AnimStickerElementFrame> evaluateAnimatedSticker(
  AnimatedSticker sticker,
  Duration localTime, {
  AnimStickerLoopMode? loopMode,
}) {
  final phase = animatedStickerPhase(
    sticker,
    localTime,
    loopMode ?? sticker.defaultLoopMode,
  );
  return [for (final el in sticker.elements) _evaluateElement(el, phase)];
}

// --- Parsing (fail closed) -------------------------------------------

const _docKeys = {
  'format',
  'version',
  'id',
  'name',
  'kind',
  'category',
  'durationMs',
  'loopMode',
  'viewBox',
  'elements',
};
const _elementKeys = {
  'id',
  'shape',
  'cx',
  'cy',
  'rx',
  'ry',
  'x',
  'y',
  'width',
  'height',
  'cornerRadius',
  'points',
  'text',
  'fontSize',
  'fontId',
  'fill',
  'stroke',
  'strokeWidth',
  'pivot',
  'keyframes',
};
const _keyframeKeys = {
  't',
  'dx',
  'dy',
  'scale',
  'rotationDeg',
  'opacity',
  'easing',
};
const _fontIds = {
  'noto-sans',
  'noto-sans-gurmukhi',
  'noto-sans-devanagari',
  'bebas-neue',
};
final _idRe = RegExp(r'^[a-z0-9][a-z0-9-]{0,63}$');
final _colorRe = RegExp(r'^#[0-9a-fA-F]{6}$');

Never _bad(String message) => throw FormatException(message);

void _checkKeys(Map<String, Object?> map, Set<String> allowed, String what) {
  for (final key in map.keys) {
    if (!allowed.contains(key)) {
      _bad('Animated sticker $what has unknown key "$key"; refusing it');
    }
  }
}

double _num(
  Map<String, Object?> map,
  String key,
  double fallback, {
  required double min,
  required double max,
  required String what,
}) {
  final raw = map[key];
  if (raw == null) return fallback;
  if (raw is! num || !raw.isFinite) {
    _bad('Animated sticker $what "$key" is not a finite number');
  }
  final value = raw.toDouble();
  if (value < min || value > max) {
    _bad('Animated sticker $what "$key"=$value outside $min..$max');
  }
  return value;
}

Color? _color(Object? raw, String what) {
  if (raw == null) return null;
  if (raw is! String || !_colorRe.hasMatch(raw)) {
    _bad('Animated sticker $what colour "$raw" is not #RRGGBB');
  }
  return Color(0xFF000000 | int.parse(raw.substring(1), radix: 16));
}

String _safeText(Object? raw, String what, {int maxLength = 64}) {
  if (raw is! String || raw.trim().isEmpty || raw.length > maxLength) {
    _bad('Animated sticker $what text is missing or too long');
  }
  final lower = raw.toLowerCase();
  for (final needle in const [
    'http',
    'href',
    'url(',
    '<',
    '>',
    'script',
    'javascript',
    'data:',
    'file:',
  ]) {
    if (lower.contains(needle)) {
      _bad('Animated sticker $what text has a forbidden reference');
    }
  }
  return raw;
}

/// Parses and validates one animated-sticker document. Throws
/// [FormatException] on anything outside the format allowlist.
AnimatedSticker parseAnimatedSticker(String jsonText) {
  final Object? decoded;
  try {
    decoded = jsonDecode(jsonText);
  } on FormatException catch (e) {
    throw FormatException('Animated sticker is not valid JSON: ${e.message}');
  }
  if (decoded is! Map) _bad('Animated sticker document is not an object');
  final doc = decoded.cast<String, Object?>();
  _checkKeys(doc, _docKeys, 'document');
  if (doc['format'] != kAnimatedStickerFormat) {
    _bad('Animated sticker format must be "$kAnimatedStickerFormat"');
  }
  if (doc['version'] != kAnimatedStickerFormatVersion) {
    _bad(
      'Animated sticker version ${doc['version']} unsupported '
      '(this build reads v$kAnimatedStickerFormatVersion)',
    );
  }
  final id = doc['id'];
  if (id is! String || !_idRe.hasMatch(id)) {
    _bad('Animated sticker id "$id" is not a plain slug');
  }
  final name = _safeText(doc['name'], 'name');
  final durationMs = doc['durationMs'];
  if (durationMs is! num ||
      durationMs != durationMs.roundToDouble() ||
      durationMs < 100 ||
      durationMs > 30000) {
    _bad('Animated sticker durationMs "$durationMs" outside 100..30000');
  }
  final viewBox = doc['viewBox'];
  if (viewBox != null && viewBox != AnimatedSticker.viewBoxSide) {
    _bad('Animated sticker viewBox must be ${AnimatedSticker.viewBoxSide}');
  }
  final loopMode = AnimStickerLoopMode.parse(doc['loopMode'] as String?);
  final rawElements = doc['elements'];
  if (rawElements is! List || rawElements.isEmpty || rawElements.length > 32) {
    _bad('Animated sticker needs 1..32 elements');
  }
  final elements = <AnimStickerElement>[];
  final elementIds = <String>{};
  for (final raw in rawElements) {
    if (raw is! Map) _bad('Animated sticker element is not an object');
    final el = raw.cast<String, Object?>();
    _checkKeys(el, _elementKeys, 'element');
    final elId = el['id'];
    if (elId is! String || !_idRe.hasMatch(elId) || !elementIds.add(elId)) {
      _bad('Animated sticker element id "$elId" invalid or duplicated');
    }
    final shape = switch (el['shape']) {
      'circle' => AnimStickerShape.circle,
      'ellipse' => AnimStickerShape.ellipse,
      'rect' => AnimStickerShape.rect,
      'polygon' => AnimStickerShape.polygon,
      'polyline' => AnimStickerShape.polyline,
      'text' => AnimStickerShape.text,
      final other => _bad('Animated sticker shape "$other" unsupported'),
    };
    double n(String key, double fallback, double min, double max) =>
        _num(el, key, fallback, min: min, max: max, what: 'element $elId');
    final points = <Offset>[];
    final rawPoints = el['points'];
    if (shape == AnimStickerShape.polygon ||
        shape == AnimStickerShape.polyline) {
      if (rawPoints is! List ||
          rawPoints.length < 2 ||
          rawPoints.length > 128) {
        _bad('Animated sticker element $elId needs 2..128 points');
      }
      for (final p in rawPoints) {
        if (p is! List || p.length != 2 || p.any((v) => v is! num)) {
          _bad('Animated sticker element $elId point is not [x, y]');
        }
        final px = (p[0] as num).toDouble();
        final py = (p[1] as num).toDouble();
        if (!px.isFinite ||
            !py.isFinite ||
            px < -240 ||
            px > 480 ||
            py < -240 ||
            py > 480) {
          _bad('Animated sticker element $elId point outside the viewBox');
        }
        points.add(Offset(px, py));
      }
    } else if (rawPoints != null) {
      _bad('Animated sticker element $elId: points only for polygon/polyline');
    }
    String? text;
    var fontId = 'noto-sans';
    if (shape == AnimStickerShape.text) {
      text = _safeText(el['text'], 'element $elId', maxLength: 32);
      final rawFont = el['fontId'] ?? 'noto-sans';
      if (rawFont is! String || !_fontIds.contains(rawFont)) {
        _bad('Animated sticker element $elId fontId "$rawFont" not bundled');
      }
      fontId = rawFont;
    } else if (el['text'] != null || el['fontId'] != null) {
      _bad('Animated sticker element $elId: text/fontId only for text shape');
    }
    var pivotX = 120.0;
    var pivotY = 120.0;
    final pivot = el['pivot'];
    if (pivot != null) {
      if (pivot is! List ||
          pivot.length != 2 ||
          pivot.any((v) => v is! num || !v.isFinite)) {
        _bad('Animated sticker element $elId pivot is not [x, y]');
      }
      pivotX = (pivot[0] as num).toDouble().clamp(-240, 480);
      pivotY = (pivot[1] as num).toDouble().clamp(-240, 480);
    }
    final rawKeys = el['keyframes'];
    if (rawKeys is! List || rawKeys.isEmpty || rawKeys.length > 32) {
      _bad('Animated sticker element $elId needs 1..32 keyframes');
    }
    final keyframes = <AnimStickerKeyframe>[];
    var lastT = -1.0;
    for (final rawKey in rawKeys) {
      if (rawKey is! Map) _bad('Animated sticker keyframe is not an object');
      final kf = rawKey.cast<String, Object?>();
      _checkKeys(kf, _keyframeKeys, 'keyframe');
      double kn(String key, double fallback, double min, double max) => _num(
        kf,
        key,
        fallback,
        min: min,
        max: max,
        what: 'element $elId keyframe',
      );
      if (kf['t'] == null) {
        _bad('Animated sticker element $elId keyframe has no t');
      }
      final t = kn('t', 0, 0, 1);
      if (t <= lastT) {
        _bad(
          'Animated sticker element $elId keyframes must be strictly '
          'increasing in t',
        );
      }
      lastT = t;
      keyframes.add(
        AnimStickerKeyframe(
          t: t,
          dx: kn('dx', 0, -480, 480),
          dy: kn('dy', 0, -480, 480),
          scale: kn('scale', 1, 0.01, 8),
          rotationDeg: kn('rotationDeg', 0, -1440, 1440),
          opacity: kn('opacity', 1, 0, 1),
          easingToNext: AnimStickerEasing.parse(
            (kf['easing'] as String?) ?? 'linear',
          ),
        ),
      );
    }
    elements.add(
      AnimStickerElement(
        id: elId,
        shape: shape,
        cx: n('cx', 120, -240, 480),
        cy: n('cy', 120, -240, 480),
        rx: n('rx', 0, 0, 480),
        ry: n('ry', 0, 0, 480),
        x: n('x', 0, -240, 480),
        y: n('y', 0, -240, 480),
        width: n('width', 0, 0, 720),
        height: n('height', 0, 0, 720),
        cornerRadius: n('cornerRadius', 0, 0, 240),
        points: points,
        text: text,
        fontSize: n('fontSize', 30, 6, 160),
        fontId: fontId,
        fill: _color(el['fill'], 'element $elId fill'),
        stroke: _color(el['stroke'], 'element $elId stroke'),
        strokeWidth: n('strokeWidth', 1, 0, 80),
        pivotX: pivotX,
        pivotY: pivotY,
        keyframes: keyframes,
      ),
    );
    final added = elements.last;
    if ((shape == AnimStickerShape.circle && added.rx <= 0) ||
        (shape == AnimStickerShape.ellipse &&
            (added.rx <= 0 || added.ry <= 0)) ||
        (shape == AnimStickerShape.rect &&
            (added.width <= 0 || added.height <= 0))) {
      _bad('Animated sticker element $elId has zero-size geometry');
    }
    if (added.fill == null && added.stroke == null) {
      _bad('Animated sticker element $elId has neither fill nor stroke');
    }
  }
  return AnimatedSticker(
    id: id,
    name: name,
    duration: Duration(milliseconds: durationMs.toInt()),
    defaultLoopMode: loopMode,
    elements: elements,
  );
}

// --- Painting / rasterising ------------------------------------------

String _fontFamily(String fontId) => switch (fontId) {
  'bebas-neue' => 'Bebas Neue',
  'noto-sans-gurmukhi' => 'Noto Sans Gurmukhi',
  'noto-sans-devanagari' => 'Noto Sans Devanagari',
  _ => 'Noto Sans',
};

Path _elementPath(AnimStickerElement el) {
  final path = Path();
  switch (el.shape) {
    case AnimStickerShape.circle:
      path.addOval(
        Rect.fromCenter(
          center: Offset(el.cx, el.cy),
          width: el.rx * 2,
          height: el.rx * 2,
        ),
      );
    case AnimStickerShape.ellipse:
      path.addOval(
        Rect.fromCenter(
          center: Offset(el.cx, el.cy),
          width: el.rx * 2,
          height: el.ry * 2,
        ),
      );
    case AnimStickerShape.rect:
      path.addRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(el.x, el.y, el.width, el.height),
          Radius.circular(el.cornerRadius),
        ),
      );
    case AnimStickerShape.polygon || AnimStickerShape.polyline:
      path.moveTo(el.points.first.dx, el.points.first.dy);
      for (final p in el.points.skip(1)) {
        path.lineTo(p.dx, p.dy);
      }
      if (el.shape == AnimStickerShape.polygon) path.close();
    case AnimStickerShape.text:
      break;
  }
  return path;
}

/// Paints [sticker] at clip-local [localTime] into square [dest],
/// through the shared [evaluateAnimatedSticker] math.
void paintAnimatedSticker(
  Canvas canvas,
  AnimatedSticker sticker,
  Rect dest,
  Duration localTime, {
  AnimStickerLoopMode? loopMode,
}) {
  final frames = evaluateAnimatedSticker(
    sticker,
    localTime,
    loopMode: loopMode,
  );
  canvas.save();
  canvas.translate(dest.left, dest.top);
  canvas.scale(
    dest.width / AnimatedSticker.viewBoxSide,
    dest.height / AnimatedSticker.viewBoxSide,
  );
  for (final frame in frames) {
    if (frame.opacity <= 0) continue;
    final el = frame.element;
    canvas.save();
    canvas.translate(frame.dx, frame.dy);
    canvas.translate(el.pivotX, el.pivotY);
    canvas.rotate(frame.rotationDeg * math.pi / 180);
    canvas.scale(frame.scale);
    canvas.translate(-el.pivotX, -el.pivotY);
    if (el.shape == AnimStickerShape.text) {
      final builder =
          ui.ParagraphBuilder(
              ui.ParagraphStyle(
                textAlign: TextAlign.left,
                fontSize: el.fontSize,
                fontWeight: FontWeight.w700,
                fontFamily: _fontFamily(el.fontId),
              ),
            )
            ..pushStyle(
              ui.TextStyle(
                color: (el.fill ?? const Color(0xFF000000)).withValues(
                  alpha: frame.opacity,
                ),
                fontSize: el.fontSize,
                fontWeight: FontWeight.w700,
                fontFamily: _fontFamily(el.fontId),
                fontFamilyFallback: const [
                  'Noto Sans',
                  'Noto Sans Gurmukhi',
                  'Noto Sans Devanagari',
                ],
              ),
            )
            ..addText(el.text!);
      final paragraph = builder.build()
        ..layout(const ui.ParagraphConstraints(width: 10000));
      canvas.drawParagraph(
        paragraph,
        Offset(
          el.cx - paragraph.maxIntrinsicWidth / 2,
          el.cy - el.fontSize / 2,
        ),
      );
      paragraph.dispose();
    } else {
      final path = _elementPath(el);
      if (el.fill != null) {
        canvas.drawPath(
          path,
          Paint()
            ..color = el.fill!.withValues(alpha: frame.opacity)
            ..isAntiAlias = true,
        );
      }
      if (el.stroke != null && el.strokeWidth > 0) {
        canvas.drawPath(
          path,
          Paint()
            ..color = el.stroke!.withValues(alpha: frame.opacity)
            ..style = PaintingStyle.stroke
            ..strokeWidth = el.strokeWidth
            ..strokeCap = StrokeCap.round
            ..strokeJoin = StrokeJoin.round
            ..isAntiAlias = true,
        );
      }
    }
    canvas.restore();
  }
  canvas.restore();
}

/// Rasterises one frame at [localTime] to a transparent square PNG
/// — the same paint path the preview uses.
Future<Uint8List> rasterizeAnimatedStickerPng(
  AnimatedSticker sticker,
  Duration localTime, {
  AnimStickerLoopMode? loopMode,
  int sizePx = 480,
}) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(
    recorder,
    Rect.fromLTWH(0, 0, sizePx.toDouble(), sizePx.toDouble()),
  );
  paintAnimatedSticker(
    canvas,
    sticker,
    Rect.fromLTWH(0, 0, sizePx.toDouble(), sizePx.toDouble()),
    localTime,
    loopMode: loopMode,
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(sizePx, sizePx);
  picture.dispose();
  try {
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    if (data == null) {
      throw StateError('Animated sticker PNG encoding returned no data');
    }
    return data.buffer.asUint8List();
  } finally {
    image.dispose();
  }
}

/// Frame count for an export sequence covering [clipDuration] at
/// [fps]: one frame per export frame, frame i sampled at i/fps
/// clip-local seconds (the instant the exported frame shows).
int animatedStickerExportFrameCount(Duration clipDuration, int fps) {
  if (fps < 1 || fps > 120) {
    throw ArgumentError.value(fps, 'fps', 'must be 1..120');
  }
  final count = (clipDuration.inMicroseconds * fps / 1e6).ceil();
  if (count < 1) return 1;
  if (count > 7200) {
    throw StateError(
      'Animated sticker clip is too long to rasterise '
      '($count frames at ${fps}fps); shorten the clip before exporting.',
    );
  }
  return count;
}

/// Rasterises the full export frame sequence for one clip. Frame i
/// is [rasterizeAnimatedStickerPng] at i/fps — identical math to
/// the preview at that playhead instant.
Future<List<Uint8List>> rasterizeAnimatedStickerSequence(
  AnimatedSticker sticker, {
  required Duration clipDuration,
  required int fps,
  AnimStickerLoopMode? loopMode,
  int sizePx = 480,
}) async {
  final count = animatedStickerExportFrameCount(clipDuration, fps);
  return [
    for (var i = 0; i < count; i++)
      await rasterizeAnimatedStickerPng(
        sticker,
        Duration(microseconds: (i * 1e6 / fps).round()),
        loopMode: loopMode,
        sizePx: sizePx,
      ),
  ];
}

final _animCache = <String, Future<AnimatedSticker>>{};

/// Drops cached animated stickers (after a library-pack import or
/// uninstall).
void clearAnimatedStickerCache() => _animCache.clear();

/// Animated sticker [id], parsed + validated (cached): bundled
/// starter set first, then an installed library pack recording
/// `stickers/anim-<id>.json` (slice 16). Throws (asset missing /
/// [FormatException]) rather than returning a substitute —
/// callers label or refuse honestly.
Future<AnimatedSticker> loadAnimatedSticker(String id, {Directory? packsRoot}) {
  final key = '$id|${packsRoot?.path ?? ''}';
  final future = _animCache.putIfAbsent(key, () async {
    final String text;
    if (kAnimatedStickerIds.contains(id)) {
      text = await rootBundle.loadString(
        'assets/starter/stickers/anim-$id.json',
      );
    } else {
      final file = await findInstalledPackAssetFile(
        'stickers/anim-$id.json',
        packsRoot: packsRoot,
      );
      if (file == null) {
        throw FormatException('Unknown animated sticker "$id"; refusing it');
      }
      text = File(file.path).readAsStringSync();
    }
    final sticker = parseAnimatedSticker(text);
    if (sticker.id != id) {
      throw FormatException(
        'Animated sticker asset anim-$id.json declares id "${sticker.id}"',
      );
    }
    return sticker;
  });
  // Never cache a failure: a later pack install (or a fresh
  // FutureBuilder subscription) must re-resolve, not replay a
  // stale errored future.
  future.then(
    (_) {},
    onError: (Object _) {
      if (identical(_animCache[key], future)) _animCache.remove(key);
    },
  );
  return future;
}

/// Loads the whole starter set in catalogue order.
Future<List<AnimatedSticker>> loadAnimatedStickers() async => [
  for (final id in kAnimatedStickerIds) await loadAnimatedSticker(id),
];

/// Renders an animated sticker. With [localTime] set it paints that
/// exact clip-local instant (editor preview at the playhead);
/// without it, it animates live on a ticker (Stickers sheet).
/// A load/parse failure shows a labelled error, never a blank or a
/// silent static substitute.
class AnimatedStickerWidget extends StatefulWidget {
  const AnimatedStickerWidget({
    super.key,
    required this.stickerId,
    this.localTime,
    this.loopMode,
  });

  final String stickerId;
  final Duration? localTime;
  final AnimStickerLoopMode? loopMode;

  @override
  State<AnimatedStickerWidget> createState() => _AnimatedStickerWidgetState();
}

class _AnimatedStickerWidgetState extends State<AnimatedStickerWidget>
    with SingleTickerProviderStateMixin {
  Ticker? _ticker;
  Duration _elapsed = Duration.zero;

  @override
  void initState() {
    super.initState();
    if (widget.localTime == null) {
      _ticker = createTicker((elapsed) {
        if (mounted) setState(() => _elapsed = elapsed);
      })..start();
    }
  }

  @override
  void dispose() {
    _ticker?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<AnimatedSticker>(
      future: loadAnimatedSticker(widget.stickerId),
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return Center(
            child: Text(
              context.t('Animated sticker "{0}" failed to load', [
                widget.stickerId,
              ]),
              key: Key('anim-sticker-error-${widget.stickerId}'),
              textAlign: TextAlign.center,
            ),
          );
        }
        final sticker = snapshot.data;
        if (sticker == null) return const SizedBox.expand();
        final at = widget.localTime ?? _elapsed;
        return CustomPaint(
          key: Key('anim-sticker-${widget.stickerId}'),
          painter: _AnimatedStickerPainter(sticker, at, widget.loopMode),
          size: Size.infinite,
        );
      },
    );
  }
}

class _AnimatedStickerPainter extends CustomPainter {
  const _AnimatedStickerPainter(this.sticker, this.localTime, this.loopMode);

  final AnimatedSticker sticker;
  final Duration localTime;
  final AnimStickerLoopMode? loopMode;

  @override
  void paint(Canvas canvas, Size size) {
    final side = math.min(size.width, size.height);
    paintAnimatedSticker(
      canvas,
      sticker,
      Rect.fromCenter(
        center: Offset(size.width / 2, size.height / 2),
        width: side,
        height: side,
      ),
      localTime,
      loopMode: loopMode,
    );
  }

  @override
  bool shouldRepaint(_AnimatedStickerPainter oldDelegate) =>
      oldDelegate.sticker != sticker ||
      oldDelegate.localTime != localTime ||
      oldDelegate.loopMode != loopMode;
}
