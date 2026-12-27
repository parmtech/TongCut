/// FFmpeg `drawtext` / `subtitles` filter-string builder.
///
/// The returned filter string is ONE argv element (e.g. the argument to
/// `-vf`); it is not shell-quoted. Use [quoteForShell] only if embedding
/// it in a shell command line.
///
/// Escaping (FFmpeg filtergraph level, values emitted unquoted):
/// `\ ' : , ; [ ] =` are backslash-escaped, in that order (backslash
/// first). Inside drawtext text, `%` additionally becomes `%%` because
/// `%{...}` is drawtext's expansion syntax. Non-ASCII text such as
/// Gurmukhi passes through unchanged (UTF-8 argv).
///
/// Honesty rules: effects drawtext cannot represent (glow, rotation,
/// letter spacing, rounded background corners, shadow blur,
/// multi-line alignment) are returned as [FfmpegFilterResult.warnings],
/// never silently dropped or faked. In/out/loop animations (fade,
/// slide, scale/pop, bounce, typewriter) ARE represented: fade/loop
/// via `alpha=`, slides/bounce via `x=`/`y=` offsets, scale via a
/// `fontsize=` expression, typewriter as a chain of stepped
/// drawtext segments — the identical formulas the preview evaluator
/// (animation.dart) applies.
///
/// NOT RUN in S9: these strings are unit-tested only; no FFmpeg binary
/// was executed and no text was rendered. For arbitrary user text,
/// prefer the `textfile=` mode ([buildDrawtextFilter] with
/// `useTextFile: true`), which sidesteps inline-text escaping entirely.
library;

import 'animation.dart';
import 'caption.dart';
import 'model.dart';
import 'text_layer.dart';

/// A built filter string plus warnings about anything not represented.
class FfmpegFilterResult {
  FfmpegFilterResult(this.filter, [List<String> warnings = const []])
      : warnings = List.unmodifiable(warnings);

  final String filter;
  final List<String> warnings;

  bool get hasWarnings => warnings.isNotEmpty;

  @override
  String toString() => filter;
}

String _escapeFilterValue(String value, {required bool drawtextText}) {
  final buffer = StringBuffer();
  for (final char in value.split('')) {
    switch (char) {
      case r'\':
        buffer.write(r'\\');
      case "'":
        buffer.write(r"\'");
      case ':':
        buffer.write(r'\:');
      case ',':
        buffer.write(r'\,');
      case ';':
        buffer.write(r'\;');
      case '[':
        buffer.write(r'\[');
      case ']':
        buffer.write(r'\]');
      case '=':
        buffer.write(r'\=');
      case '%':
        // Only drawtext text expands %{...}; paths keep a literal %.
        buffer.write(drawtextText ? '%%' : '%');
      default:
        buffer.write(char);
    }
  }
  return buffer.toString();
}

/// Escapes a string for use as drawtext `text=` value.
/// Example: `It's 10:30, 100%` -> `It\'s 10\:30\, 100%%`.
String escapeDrawtextText(String text) =>
    _escapeFilterValue(text, drawtextText: true);

/// Escapes a plain filter option value (paths, font names):
/// `\ ' : , ; [ ] =` are backslash-escaped; `%` stays literal.
String escapeFilterOptionValue(String value) =>
    _escapeFilterValue(value, drawtextText: false);

/// POSIX-shell single-quoting for embedding a filter string in a shell
/// command line. Not needed when passing argv directly (preferred).
String quoteForShell(String value) => "'${value.replaceAll("'", r"'\''")}'";

/// Formats a number with up to 3 decimals, trailing zeros trimmed.
String _num(double value) {
  var text = value.toStringAsFixed(3);
  if (text.contains('.')) {
    text = text.replaceAll(RegExp(r'0+$'), '').replaceAll(RegExp(r'\.$'), '');
  }
  return text == '-0' ? '0' : text;
}

String _seconds(Duration time) => _num(time.inMicroseconds / 1000000.0);

/// Builds a `drawtext=...` filter for [layer].
///
/// Position: `x`/`y` expressions anchor the text box at
/// ([TextLayer.positionX], [TextLayer.positionY]) of the canvas;
/// horizontal hang follows alignment (left: box starts at anchor,
/// centre: centred, right: box ends at anchor; justify behaves as
/// centre for the box), vertical is centred on the anchor.
/// Visibility uses `enable=gte(t,start)*lt(t,end)` (end exclusive).
/// Fade in/out become an `alpha=` expression; slides offset `x`/`y`.
///
/// With [useTextFile], [textFilePath] is required and emitted as
/// `textfile=` instead of inline `text=` (recommended for user text).
FfmpegFilterResult buildDrawtextFilter(
  TextLayer layer, {
  bool useTextFile = false,
  String? textFilePath,
}) {
  final warnings = <String>[];
  final options = <String>[];

  if (useTextFile) {
    if (textFilePath == null || textFilePath.trim().isEmpty) {
      throw ArgumentError('useTextFile requires a non-empty textFilePath');
    }
    options.add('textfile=${escapeFilterOptionValue(textFilePath)}');
  } else {
    options.add('text=${escapeDrawtextText(layer.content)}');
  }

  final font = layer.font;
  if (font.filePath != null && font.filePath!.trim().isNotEmpty) {
    options.add('fontfile=${escapeFilterOptionValue(font.filePath!)}');
  } else {
    options.add('font=${escapeFilterOptionValue(font.family)}');
    warnings.add(
      'font family lookup (font=${font.family}) requires an FFmpeg build '
      'with fontconfig; prefer fontfile= with the bundled font for '
      'predictable Gurmukhi rendering',
    );
  }
  if (font.isBold || font.italic) {
    warnings.add(
      'drawtext has no bold/italic switch; weight ${font.weight}'
      '${font.italic ? ' italic' : ''} must come from the font file/family',
    );
  }

  final stroke = layer.stroke;
  if (stroke != null && stroke.isVisible) {
    options
      ..add('borderw=${_num(stroke.widthPx)}')
      ..add('bordercolor=${stroke.color.toFfmpeg()}');
  }
  final shadow = layer.shadow;
  if (shadow != null && shadow.isVisible) {
    options
      ..add('shadowx=${_num(shadow.offsetXPx)}')
      ..add('shadowy=${_num(shadow.offsetYPx)}')
      ..add('shadowcolor=${shadow.color.toFfmpeg()}');
    if (shadow.blurPx > 0) {
      warnings.add(
        'shadow blur (${_num(shadow.blurPx)}px) is not '
        'supported by drawtext and was omitted',
      );
    }
  }
  if (layer.glow != null && layer.glow!.isVisible) {
    warnings.add(
      'glow is not supported by drawtext and was omitted; '
      'render it in the GPU preview/export path instead',
    );
  }
  final background = layer.background;
  if (background != null && background.isVisible) {
    options
      ..add('box=1')
      ..add('boxcolor=${background.color.toFfmpeg()}')
      ..add('boxborderw=${_num(background.paddingPx)}');
    if (background.cornerRadiusPx > 0) {
      warnings.add(
        'background corner radius '
        '(${_num(background.cornerRadiusPx)}px) is not supported by '
        'drawtext (square corners) and was omitted',
      );
    }
  }
  if (layer.lineSpacingPx != 0) {
    options.add('line_spacing=${_num(layer.lineSpacingPx)}');
  }
  if (layer.letterSpacingPx != 0) {
    warnings.add(
      'letter spacing (${_num(layer.letterSpacingPx)}px) is '
      'not supported by drawtext and was omitted',
    );
  }
  if (layer.rotationDeg != 0) {
    warnings.add(
      'rotation (${_num(layer.rotationDeg)}deg) needs a '
      'separate rotate step and was omitted from drawtext',
    );
  }
  if (layer.isMultiline && layer.alignment != TextAlignment.left) {
    warnings.add(
      'multi-line ${layer.alignment.name} alignment inside '
      'the text box is not emitted (drawtext text_align support '
      'varies by FFmpeg version); box placement still follows '
      'alignment',
    );
  }

  // --- position + animation expressions (shared with preview) ---
  final anchorX = switch (layer.alignment) {
    TextAlignment.left => 'w*${_num(layer.positionX)}',
    TextAlignment.center ||
    TextAlignment.justify =>
      '(w-text_w)*${_num(layer.positionX)}',
    TextAlignment.right => 'w*${_num(layer.positionX)}-text_w',
  };
  final anchorY = '(h-text_h)*${_num(layer.positionY)}';
  // Slide/bounce distances are authored on the 1080px reference
  // canvas; this builder does not know the output height, so it
  // emits them at reference scale (the app planner passes the real
  // canvas height to buildTextAnimFfmpeg).
  final anim = buildTextAnimFfmpeg(
    layer.animationSet,
    clipStart: layer.start,
    clipDuration: layer.duration,
    canvasHeightPx: textAnimReferenceHeightPx,
  );
  String esc(String expr) => expr.replaceAll(',', r'\,');
  final alphaFactors = <String>[
    if (layer.opacity != 1.0) _num(layer.opacity),
    if (anim.alphaExpr != '1') anim.alphaExpr,
  ];
  // fontsize/fontcolor keep their legacy position (after text +
  // font) and plain form when unanimated, so existing filter
  // strings are byte-identical for clips without animation.
  options.insertAll(2, [
    anim.scaleExpr == '1'
        ? 'fontsize=${_num(layer.fontSizePx)}'
        : 'fontsize=${esc('${_num(layer.fontSizePx)}*(${anim.scaleExpr})')}',
    'fontcolor=${layer.color.toFfmpeg()}',
    if (alphaFactors.isNotEmpty) 'alpha=${esc(alphaFactors.join('*'))}',
  ]);
  final xExpr =
      anim.xOffsetExpr == '0' ? anchorX : '$anchorX+(${anim.xOffsetExpr})';
  final yExpr =
      anim.yOffsetExpr == '0' ? anchorY : '$anchorY+(${anim.yOffsetExpr})';
  options
    ..add('x=${esc(xExpr)}')
    ..add('y=${esc(yExpr)}');

  String enableExpr(Duration from, Duration to) =>
      'enable=gte(t\\,${_seconds(from)})*lt(t\\,${_seconds(to)})';

  final segments = useTextFile
      ? null
      : typewriterSegments(
          layer.animationSet,
          text: layer.content,
          clipStart: layer.start,
          clipDuration: layer.duration,
        );
  if (segments == null) {
    if (useTextFile && layer.animationSet.hasTypewriter) {
      warnings.add(
        'typewriter animation needs inline text segments and was '
        'omitted in textfile mode',
      );
    }
    options.add(enableExpr(layer.start, layer.end));
    return FfmpegFilterResult('drawtext=${options.join(':')}', warnings);
  }
  // Typewriter: one drawtext per stepped prefix, chained. The
  // text= option is the first option built above; swap it per
  // segment, everything else (font/alpha/position) is shared.
  final filters = <String>[];
  for (final segment in segments) {
    final segmentOptions = [...options];
    segmentOptions[0] = 'text=${escapeDrawtextText(segment.text)}';
    segmentOptions.add(enableExpr(segment.start, segment.end));
    filters.add('drawtext=${segmentOptions.join(':')}');
  }
  if (filters.isEmpty) {
    // Nothing ever visible (empty reveal); emit a never-enabled
    // drawtext so the chain stays valid.
    options.add(enableExpr(layer.start, layer.start));
    filters.add('drawtext=${options.join(':')}');
  }
  return FfmpegFilterResult(filters.join(','), warnings);
}

/// ASS numpad alignment for a caption style (1-3 bottom, 4-6 middle,
/// 7-9 top; columns left/centre/right).
int _assAlignment(CaptionStyle style) {
  final row = switch (style.verticalPosition) {
    CaptionVerticalPosition.bottom => 0,
    CaptionVerticalPosition.center => 3,
    CaptionVerticalPosition.top => 6,
  };
  final column = switch (style.alignment) {
    TextAlignment.left => 1,
    TextAlignment.center || TextAlignment.justify => 2,
    TextAlignment.right => 3,
  };
  return row + column;
}

/// Builds a `subtitles=...` burn-in filter for an SRT/ASS file at
/// [filename], optionally forcing [style] via ASS `force_style`.
///
/// The filename is filter-escaped (drive-letter colons, spaces and
/// apostrophes included). `force_style` is single-quoted so its commas
/// survive filtergraph parsing; a font family containing commas/quotes
/// is sanitised with a warning rather than breaking the filter.
FfmpegFilterResult buildSubtitlesFilter({
  required String filename,
  CaptionStyle? style,
  String? fontsDir,
}) {
  if (filename.trim().isEmpty) {
    throw ArgumentError.value(filename, 'filename', 'must not be empty');
  }
  final warnings = <String>[];
  final options = <String>['filename=${escapeFilterOptionValue(filename)}'];
  if (fontsDir != null && fontsDir.trim().isNotEmpty) {
    options.add('fontsdir=${escapeFilterOptionValue(fontsDir)}');
  }
  if (style != null) {
    var family = style.font.family;
    if (family.contains(',') || family.contains("'")) {
      warnings.add(
        'font family "$family" contains characters that '
        'cannot appear in force_style and was sanitised',
      );
      family = family.replaceAll(',', ' ').replaceAll("'", '');
    }
    final fields = <String>[
      'FontName=$family',
      'FontSize=${_num(style.fontSizePx)}',
      'PrimaryColour=${style.color.toAss()}',
      if (style.backgroundColor != null)
        'BackColour=${style.backgroundColor!.toAss()}',
      if (style.stroke != null && style.stroke!.isVisible) ...[
        'OutlineColour=${style.stroke!.color.toAss()}',
        'Outline=${_num(style.stroke!.widthPx)}',
      ],
      if (style.shadow != null && style.shadow!.isVisible)
        'Shadow=${_num(style.shadow!.offsetYPx.abs())}',
      'Bold=${style.font.isBold ? -1 : 0}',
      'Italic=${style.font.italic ? -1 : 0}',
      'Alignment=${_assAlignment(style)}',
      'MarginV=${_num(style.marginVerticalPx)}',
      'MarginL=${_num(style.marginHorizontalPx)}',
      'MarginR=${_num(style.marginHorizontalPx)}',
    ];
    final forceStyle = fields.join(',').replaceAll(r'\', r'\\');
    options.add("force_style='$forceStyle'");
    if (style.lineSpacingPx != 0) {
      warnings.add(
        'caption line spacing is not representable in '
        'force_style and was omitted',
      );
    }
  }
  return FfmpegFilterResult('subtitles=${options.join(':')}', warnings);
}
