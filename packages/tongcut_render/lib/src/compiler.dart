/// Compiler from [RenderGraph] IR to an FFmpeg filtergraph and to a
/// full export command argument list.
///
/// This is the ONLY graph-to-filtergraph code path. Export compiles at
/// canvas size; preview (preview.dart) compiles the identical graph at
/// proxy size through this same function. Preview = export parity is
/// therefore a construction property, and the parity tool under
/// `tool/` measures the remaining (resampling/encoding) difference
/// with real FFmpeg renders instead of asserting it.
///
/// Sequential semantics: video nodes apply in list order. The
/// transform composites the clip centred over the canvas background;
/// if no transform is present, the clip is fit-to-canvas and padded
/// with the background colour at the end. Identity colour/preset/
/// audio settings emit no filter (documented no-op, warned in
/// validation), never a filter that pretends to do something.
library;

import 'dart:math' as math;

import 'ir.dart';
import 'validation.dart';

/// Pixel size a graph is compiled for (canvas for export, proxy size
/// for preview). Both dimensions must be positive and even (yuv420p).
class RenderTarget {
  const RenderTarget(this.width, this.height);

  factory RenderTarget.fromCanvas(RenderCanvas canvas) =>
      RenderTarget(canvas.width, canvas.height);

  final int width;
  final int height;

  @override
  String toString() => '${width}x$height';
}

/// A compiled graph: filtergraph string plus the labels to map.
class CompiledRender {
  const CompiledRender({
    required this.graphHash,
    required this.target,
    required this.filterComplex,
    required this.videoLabel,
    required this.audioLabel,
    required this.warnings,
  });

  /// Hash of the source graph (see [RenderGraph.graphHash]).
  final String graphHash;
  final RenderTarget target;

  /// Value for FFmpeg `-filter_complex`.
  final String filterComplex;

  /// Output pad labels, e.g. `[vout]` / `[aout]` (audio null when the
  /// source has no audio stream).
  final String videoLabel;
  final String? audioLabel;

  /// Validation warnings carried through so callers can surface them.
  final List<ValidationIssue> warnings;

  /// Ordered filter names in [filterComplex], e.g.
  /// `[trim, setpts, crop, colorbalance, curves, hue, scale, ...]`. Preview/export parity
  /// checks compare this sequence: same graph, same filters, only
  /// dimension-bearing numbers may differ.
  List<String> get filterSequence {
    // Split on chain/filter separators, respecting single-quoted
    // values (drawtext text may contain ',' or ';').
    final parts = <String>[];
    final current = StringBuffer();
    var inQuote = false;
    for (var i = 0; i < filterComplex.length; i++) {
      final char = filterComplex[i];
      if (char == "'" && (i == 0 || filterComplex[i - 1] != r'\')) {
        inQuote = !inQuote;
      }
      if (!inQuote && (char == ',' || char == ';')) {
        parts.add(current.toString());
        current.clear();
      } else {
        current.write(char);
      }
    }
    parts.add(current.toString());

    final names = <String>[];
    for (final part in parts) {
      var trimmed = part.trim();
      // Strip leading pad labels like [0:v] or [bg][fg].
      while (trimmed.startsWith('[')) {
        final close = trimmed.indexOf(']');
        if (close < 0) break;
        trimmed = trimmed.substring(close + 1);
      }
      if (trimmed.isEmpty) continue;
      final name =
          trimmed.split('=').first.replaceAll(RegExp(r'\[[^\]]*\]$'), '');
      if (name.isNotEmpty) names.add(name);
    }
    return names;
  }
}

/// Deterministic number formatting for filtergraph values: up to 6
/// decimal places, no trailing zeros, no `-0`, no scientific notation.
String formatFilterNumber(double value) {
  if (value == 0) return '0';
  var text = value.toStringAsFixed(6);
  if (text.contains('.')) {
    text = text.replaceAll(RegExp(r'0+$'), '');
    text = text.replaceAll(RegExp(r'\.$'), '');
  }
  return text == '-0' ? '0' : text;
}

int _even(double value) => math.max(2, (value / 2).round() * 2);

String _argbToFfmpegColor(int argb) {
  final rgb = argb & 0xFFFFFF;
  return '0x${rgb.toRadixString(16).padLeft(6, '0').toUpperCase()}';
}

double _argbAlpha(int argb) => ((argb >> 24) & 0xFF) / 255.0;

/// Escapes a value for use inside single quotes in a filtergraph
/// (drawtext `text=` / `fontfile=`). `%{...}` expansion is disabled
/// separately via `expansion=none`, so `%` needs no escaping.
///
/// Verified against system FFmpeg (see tool/parity_logs): a literal
/// backslash needs `\\`, a colon needs `\:` even inside quotes, and a
/// literal quote cannot be `\'` inside quotes — it must close the
/// quote, escape, and reopen: `'\''`.
String escapeFilterQuoted(String value) => value
    .replaceAll(r'\', r'\\')
    .replaceAll(':', r'\:')
    .replaceAll("'", r"'\''");

/// Compiles [graph] for [target].
///
/// Throws [RenderValidationException] listing every problem if the
/// graph (or target) is invalid — no partial/silently-fixed output.
CompiledRender compileGraph(RenderGraph graph, RenderTarget target) {
  final report = validateGraph(graph);
  final errors = [...report.errors];
  if (target.width <= 0 || target.height <= 0) {
    errors.add(
      ValidationIssue('target', 'dimensions must be positive, got $target'),
    );
  } else if (target.width.isOdd || target.height.isOdd) {
    errors.add(
      ValidationIssue(
        'target',
        'dimensions must be even for yuv420p, got $target',
      ),
    );
  }
  if (errors.isNotEmpty) {
    throw RenderValidationException(ValidationReport(errors, report.warnings));
  }

  final source = graph.source;
  final chains = <String>[];
  final video = <String>[];

  // Trim to the clip window, reset timestamps to 0.
  final startSec = source.sourceIn.inMicroseconds / 1e6;
  final endSec = startSec + source.duration.inMicroseconds / 1e6;
  video.add(
    'trim=start=${formatFilterNumber(startSec)}'
    ':end=${formatFilterNumber(endSec)}',
  );
  video.add('setpts=PTS-STARTPTS');

  // Frame dimensions as the chain progresses (for concrete scale /
  // drawtext geometry). Starts at source size; crop and compositing
  // update it. Colour nodes do not change geometry.
  var frameWidth = source.width;
  var frameHeight = source.height;
  var composited = false;

  // Pad label(s) feeding the current linear video chain. Starts as
  // the source input; a partial-intensity LUT grade flushes the
  // chain and continues from its blend output, and the transform
  // switches the head to the [bg][fg] overlay pair. With no grade
  // the emitted strings are exactly the pre-N4a ones.
  var chainHead = '[0:v]';
  var gradeCount = 0;

  void applyColour(ColourParams params) {
    video.addAll(colourFiltersForParams(params));
  }

  for (final node in graph.nodes) {
    switch (node) {
      case CropNode():
        final x = (node.left * source.width).round();
        final y = (node.top * source.height).round();
        var w = (node.width * source.width).round();
        var h = (node.height * source.height).round();
        // Keep the rect inside the source even after rounding.
        if (x + w > source.width) w = source.width - x;
        if (y + h > source.height) h = source.height - y;
        video.add('crop=$w:$h:$x:$y');
        frameWidth = w;
        frameHeight = h;
      case ColourEqNode():
        applyColour(node.params);
      case FilterPresetNode():
        applyColour(node.resolvedParams);
      case ColourGradeNode():
        // N4a full grade: tongcut_colour adjustment/HSL/curves chain
        // (plus a full-intensity lut3d) in graph order. A
        // partial-intensity LUT cannot be a linear filter, so flush
        // the chain so far and continue from the split/blend output.
        video.addAll(node.toFfmpegFilters());
        final lutFragment = node.lutGraphFragment(
          inputLabel: 'grade${gradeCount}in',
          outputLabel: 'grade${gradeCount}out',
          scratchPrefix: 'grade${gradeCount}lut',
        );
        if (lutFragment != null) {
          // After a transform the pending chain is the overlay
          // chain fed by [bg][fg]; before it, chainHead feeds it.
          final head = composited ? '[bg][fg]' : chainHead;
          chains.add(
            '$head${video.isEmpty ? 'null' : video.join(',')}'
            '[grade${gradeCount}in]',
          );
          if (composited) composited = false;
          video.clear();
          chains.add(lutFragment);
          chainHead = '[grade${gradeCount}out]';
        }
        gradeCount++;
      case TransformNode():
        // Scale relative to fit-to-target, rotate with transparent
        // fill, apply opacity, composite centred over the background.
        final fit = math.min(
          target.width / frameWidth,
          target.height / frameHeight,
        );
        final scaledW = _even(frameWidth * fit * node.scale);
        final scaledH = _even(frameHeight * fit * node.scale);
        video.add('scale=$scaledW:$scaledH:flags=lanczos');
        video.add('format=rgba');
        final radians = node.rotationDegrees * math.pi / 180.0;
        if (radians != 0) {
          final angle = formatFilterNumber(radians);
          // Even output dimensions: odd rotw/roth would centre the
          // clip on a half-pixel differently at export vs proxy size
          // (measured ~1 proxy-pixel shift, SSIM 0.856 -> 0.879 on
          // the parity graph). Even dims keep centring integral and
          // proportional at every target size.
          video.add(
            'rotate=$angle'
            ':ow=ceil(rotw($angle)/2)*2'
            ':oh=ceil(roth($angle)/2)*2'
            ':c=none',
          );
        }
        if (node.opacity != 1.0) {
          video.add('colorchannelmixer=aa=${formatFilterNumber(node.opacity)}');
        }
        final durationSec = source.duration.inMicroseconds / 1e6;
        chains.add('$chainHead${video.join(',')}[fg]');
        video.clear();
        chains.add(
          'color=c=${_argbToFfmpegColor(graph.canvas.backgroundColorArgb)}'
          ':s=${target.width}x${target.height}'
          ':r=${formatFilterNumber(source.fps)}'
          ':d=${formatFilterNumber(durationSec)}[bg]',
        );
        video.add('overlay=(W-w)/2:(H-h)/2:shortest=1');
        // The overlay chain consumes [bg][fg]; mark with a sentinel
        // handled when the chain is emitted below.
        composited = true;
        frameWidth = target.width;
        frameHeight = target.height;
      case BlurNode():
        // LGPL gblur replaces GPL boxblur (absent from the pinned
        // LGPL FFmpeg build). Sigma 0 is a documented no-op.
        if (node.sigma > 0) {
          video.add('gblur=sigma=${formatFilterNumber(node.sigma)}');
        }
      case DenoiseNode():
        // LGPL nlmeans replaces GPL hqdn3d. Strength 0 = no-op;
        // nlmeans itself only accepts s in [1, 30].
        if (node.strength > 0) {
          video.add(
            'nlmeans=s=${formatFilterNumber(node.strength.clamp(1, 30))}',
          );
        }
      case TextOverlayNode():
        final fontSize = math.max(
          1,
          (node.fontSizeFraction * frameHeight).round(),
        );
        final x = (node.x * frameWidth).round();
        final y = (node.y * frameHeight).round();
        final buffer = StringBuffer('drawtext=');
        if (node.fontFile != null) {
          buffer.write("fontfile='${escapeFilterQuoted(node.fontFile!)}':");
        }
        buffer
          ..write("text='${escapeFilterQuoted(node.text)}'")
          ..write(':expansion=none')
          ..write(':fontsize=$fontSize')
          ..write(
            ':fontcolor=${_argbToFfmpegColor(node.colorArgb)}'
            '@${formatFilterNumber(_argbAlpha(node.colorArgb))}',
          )
          ..write(':x=$x:y=$y');
        video.add(buffer.toString());
      case AudioNode():
        break; // Extracted to the audio chain below.
    }
  }

  if (!composited) {
    // Fit inside the target preserving aspect, pad with background.
    final fit = math.min(
      target.width / frameWidth,
      target.height / frameHeight,
    );
    final scaledW = _even(frameWidth * fit);
    final scaledH = _even(frameHeight * fit);
    if (scaledW != frameWidth || scaledH != frameHeight) {
      video.add('scale=$scaledW:$scaledH:flags=lanczos');
    }
    if (scaledW != target.width || scaledH != target.height) {
      video.add(
        'pad=${target.width}:${target.height}:(ow-iw)/2:(oh-ih)/2'
        ':color=${_argbToFfmpegColor(graph.canvas.backgroundColorArgb)}',
      );
    }
  }
  video.add('setsar=1');
  video.add('format=yuv420p');

  if (composited) {
    chains.add('[bg][fg]${video.join(',')}[vout]');
  } else {
    chains.add('$chainHead${video.join(',')}[vout]');
  }

  // --- Audio chain --------------------------------------------------------
  String? audioLabel;
  if (source.hasAudio) {
    final audio = <String>[
      'atrim=start=${formatFilterNumber(startSec)}'
          ':end=${formatFilterNumber(endSec)}',
      'asetpts=PTS-STARTPTS',
    ];
    final audioNodes = graph.nodesOfType<AudioNode>();
    if (audioNodes.isNotEmpty) {
      final node = audioNodes.first;
      if (node.volume != 1.0) {
        audio.add('volume=${formatFilterNumber(node.volume)}');
      }
      if (node.fadeIn > Duration.zero) {
        audio.add(
          'afade=t=in:st=0'
          ':d=${formatFilterNumber(node.fadeIn.inMicroseconds / 1e6)}',
        );
      }
      if (node.fadeOut > Duration.zero) {
        final fadeOutStart =
            (source.duration - node.fadeOut).inMicroseconds / 1e6;
        audio.add(
          'afade=t=out:st=${formatFilterNumber(fadeOutStart)}'
          ':d=${formatFilterNumber(node.fadeOut.inMicroseconds / 1e6)}',
        );
      }
    }
    chains.add('[0:a]${audio.join(',')}[aout]');
    audioLabel = '[aout]';
  }

  return CompiledRender(
    graphHash: graph.graphHash,
    target: target,
    filterComplex: chains.join(';'),
    videoLabel: '[vout]',
    audioLabel: audioLabel,
    warnings: report.warnings,
  );
}

/// LGPL-clean FFmpeg filters for one colour stage (J1).
///
/// The GPL `eq` filter is absent from the pinned LGPL FFmpeg build
/// (`--disable-gpl`, see native/ffmpeg/ENCODER_MATRIX.md), so the
/// stage compiles to LGPL filters only:
///
/// - brightness -> `colorbalance` with all nine shadow/midtone/
///   highlight values equal and `pl=0`. Measured on FFmpeg 9.1
///   (raw RGB frames): equal values shift every channel uniformly
///   by `0.698 * value`, so `value = brightness / 0.7` reproduces
///   an additive RGB brightness of [ColourParams.brightness]
///   (saturating at |brightness| = 0.7, the colorbalance range;
///   validation warns beyond that).
/// - contrast -> `curves` master line `y = 0.5 + (x - 0.5) * c`,
///   sampled at collinear points so pchip interpolation stays on
///   the line (measured within ~4/255 at the clip corners, ~1/255
///   elsewhere on FFmpeg 9.1).
/// - saturation + hue -> one `hue` filter: chroma scale is
///   `saturation * hueSaturation`, rotation is `hueDegrees`.
///
/// The GPU shader / CPU preview (`shader_preview.dart`) implements
/// exactly this math in the same order, so preview = export.
List<String> colourFiltersForParams(ColourParams params) {
  final filters = <String>[];
  if (params.brightness != 0) {
    final v = formatFilterNumber((params.brightness / 0.7).clamp(-1.0, 1.0));
    filters.add(
      'colorbalance=rs=$v:gs=$v:bs=$v:rm=$v:gm=$v:bm=$v'
      ':rh=$v:gh=$v:bh=$v:pl=0',
    );
  }
  if (params.contrast != 1.0) {
    filters.add(_contrastCurve(params.contrast));
  }
  final chromaScale = params.saturation * params.hueSaturation;
  if (params.hueDegrees != 0 || chromaScale != 1.0) {
    filters.add(
      'hue=h=${formatFilterNumber(params.hueDegrees)}'
      ':s=${formatFilterNumber(chromaScale)}',
    );
  }
  return filters;
}

String _contrastCurve(double contrast) {
  String pt(double x, double y) =>
      '${formatFilterNumber(x)}/${formatFilterNumber(y)}';
  final points = <String>[];
  if (contrast <= 0) {
    points.addAll([pt(0, 0.5), pt(0.5, 0.5), pt(1, 0.5)]);
  } else if (contrast < 1) {
    for (var i = 0; i <= 8; i++) {
      final x = i / 8;
      points.add(pt(x, 0.5 + (x - 0.5) * contrast));
    }
  } else {
    final x0 = (contrast - 1) / (2 * contrast);
    final x1 = (contrast + 1) / (2 * contrast);
    points.add(pt(0, 0));
    points.add(pt(x0, 0));
    for (var i = 1; i < 8; i++) {
      final x = x0 + (x1 - x0) * i / 8;
      points.add(pt(x, 0.5 + (x - 0.5) * contrast));
    }
    points.add(pt(x1, 1));
    points.add(pt(1, 1));
  }
  return "curves=master='${points.join(' ')}':interp=pchip";
}

/// Export encoding settings. Only H.264/AAC MP4-class output is
/// supported in S7; asking for anything else is an honest error at
/// [buildExportArgs] time, not a silent substitution. Preset/CRF
/// ranges mirror libx264.
class ExportSettings {
  const ExportSettings({
    required this.outputPath,
    this.videoCodec = 'libx264',
    this.crf = 18,
    this.preset = 'medium',
    this.audioCodec = 'aac',
    this.audioBitrateKbps = 192,
  });

  final String outputPath;
  final String videoCodec;
  final int crf;
  final String preset;
  final String audioCodec;
  final int audioBitrateKbps;

  static const supportedPresets = {
    'ultrafast',
    'superfast',
    'veryfast',
    'faster',
    'fast',
    'medium',
    'slow',
    'slower',
    'veryslow',
  };

  List<ValidationIssue> validate() {
    final errors = <ValidationIssue>[];
    void error(String message) =>
        errors.add(ValidationIssue('exportSettings', message));
    if (outputPath.isEmpty) error('outputPath must not be empty');
    if (videoCodec != 'libx264') {
      error(
        'videoCodec "$videoCodec" is not supported in S7 '
        '(only libx264); refusing to substitute silently',
      );
    }
    if (crf < 0 || crf > 51) error('crf must be in [0, 51], got $crf');
    if (!supportedPresets.contains(preset)) {
      error(
        'preset "$preset" is not a libx264 preset '
        '(${supportedPresets.join(', ')})',
      );
    }
    if (audioCodec != 'aac') {
      error(
        'audioCodec "$audioCodec" is not supported in S7 '
        '(only aac); refusing to substitute silently',
      );
    }
    if (audioBitrateKbps <= 0) {
      error('audioBitrateKbps must be > 0, got $audioBitrateKbps');
    }
    return errors;
  }
}

/// Full FFmpeg argument list (excluding the `ffmpeg` binary itself)
/// that renders [graph] at canvas size to [settings.outputPath].
///
/// Arguments are a list, never a shell string, so paths with spaces or
/// quotes need no escaping. Use [shellQuoteArgs] only for display/logs.
List<String> buildExportArgs(RenderGraph graph, ExportSettings settings) {
  final compiled = compileGraph(graph, RenderTarget.fromCanvas(graph.canvas));
  return buildArgsForCompiled(graph, compiled, settings);
}

/// Argument list for an already-compiled render (export or preview).
List<String> buildArgsForCompiled(
  RenderGraph graph,
  CompiledRender compiled,
  ExportSettings settings,
) {
  final settingErrors = settings.validate();
  if (settingErrors.isNotEmpty) {
    throw RenderValidationException(ValidationReport(settingErrors, const []));
  }
  final args = <String>[
    '-hide_banner',
    '-y',
    '-i',
    graph.source.inputPath,
    '-filter_complex',
    compiled.filterComplex,
    '-map',
    compiled.videoLabel,
  ];
  if (compiled.audioLabel != null) {
    args.addAll(['-map', compiled.audioLabel!]);
  }
  args.addAll([
    '-c:v',
    settings.videoCodec,
    '-crf',
    '${settings.crf}',
    '-preset',
    settings.preset,
    '-pix_fmt',
    'yuv420p',
  ]);
  if (compiled.audioLabel != null) {
    args.addAll([
      '-c:a',
      settings.audioCodec,
      '-b:a',
      '${settings.audioBitrateKbps}k',
    ]);
  } else {
    args.add('-an');
  }
  args.addAll(['-movflags', '+faststart', settings.outputPath]);
  return args;
}

/// POSIX-shell-quoted rendering of an argument list, for logs only.
/// Never feed this back into a shell to execute; use the list form.
String shellQuoteArgs(List<String> args) => args.map((arg) {
      if (arg.isEmpty) return "''";
      if (RegExp(r'^[A-Za-z0-9_@%+=:,./-]+$').hasMatch(arg)) return arg;
      return "'${arg.replaceAll("'", r"'\''")}'";
    }).join(' ');
