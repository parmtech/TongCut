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

import 'package:tongcut_motion/tongcut_motion.dart' as motion;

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

/// FFmpeg expression for one motion keyframe track at time variable
/// [timeVar] (`t` in scale/rotate/overlay, `T` in geq), or the
/// constant [baseValue] when there is no track. Polynomial easings
/// compile exactly (same formulas as tongcut_motion/core); a
/// cubic-bezier segment compiles to 8 piecewise-linear samples of
/// the true curve (approximation, documented on MotionTransformNode).
String motionTrackExpression(
  motion.KeyframeTrack? track,
  double baseValue, {
  String timeVar = 't',
}) {
  String n(double v) => formatFilterNumber(v);
  if (track == null || track.keyframes.isEmpty) return n(baseValue);
  final keys = track.keyframes;
  if (keys.length == 1) return n(keys.first.value);
  String segment(int i) {
    final a = keys[i];
    final b = keys[i + 1];
    final span = b.timeSeconds - a.timeSeconds;
    final progress = '(($timeVar-${n(a.timeSeconds)})/${n(span)})';
    final eased = switch (a.interpolation) {
      motion.KeyframeInterpolation.hold => '0',
      motion.KeyframeInterpolation.linear => progress,
      motion.KeyframeInterpolation.easeIn => '($progress*$progress)',
      motion.KeyframeInterpolation.easeOut => '(1-(1-$progress)*(1-$progress))',
      motion.KeyframeInterpolation.easeInOut =>
        'if(lt($progress,0.5),2*$progress*$progress,'
            '1-((-2*$progress+2)*(-2*$progress+2))/2)',
      motion.KeyframeInterpolation.bezier => _bezierSampleExpression(
          track,
          a.timeSeconds,
          b.timeSeconds,
          timeVar,
        ),
    };
    return '(${n(a.value)}+(${n(b.value - a.value)})*$eased)';
  }

  var expr = n(keys.last.value);
  for (var i = keys.length - 2; i >= 0; i--) {
    expr = 'if(lt($timeVar,${n(keys[i + 1].timeSeconds)}),'
        '${segment(i)},$expr)';
  }
  return 'if(lt($timeVar,${n(keys.first.timeSeconds)}),'
      '${n(keys.first.value)},$expr)';
}

String _bezierSampleExpression(
  motion.KeyframeTrack track,
  double from,
  double to,
  String timeVar,
) {
  String n(double v) => formatFilterNumber(v);
  const steps = 8;
  var expr = n(track.evaluate(to));
  for (var i = steps - 1; i >= 0; i--) {
    final t0 = from + (to - from) * i / steps;
    final t1 = from + (to - from) * (i + 1) / steps;
    final v0 = track.evaluate(t0);
    final v1 = track.evaluate(t1);
    final linear =
        '(${n(v0)}+(${n(v1 - v0)})*(($timeVar-${n(t0)})/${n(t1 - t0)}))';
    expr = i == steps - 1 ? linear : 'if(lt($timeVar,${n(t1)}),$linear,$expr)';
  }
  // Returned as the eased progress would be: caller multiplies by
  // (b.value - a.value) and adds a.value, so normalise back.
  final a = track.evaluate(from);
  final b = track.evaluate(to);
  if (b == a) return '0';
  return '(($expr)-(${n(a)}))/(${n(b - a)})';
}

/// Filter chain a caller applies to a canvas background-image
/// input to feed the compiler's `[canvasbg]` pad: cover-scale,
/// centre-crop to [target], optional dim. Shared by the export
/// planner and the preview-frame extraction so both composite the
/// identical background (preview = export).
String canvasImageBackgroundFilter(RenderCanvas canvas, RenderTarget target) {
  final dim = canvas.backgroundDim;
  final dimFilter = dim > 0
      ? ',colorchannelmixer=rr=${formatFilterNumber(1 - dim)}'
          ':gg=${formatFilterNumber(1 - dim)}'
          ':bb=${formatFilterNumber(1 - dim)}'
      : '';
  return 'scale=${target.width}:${target.height}'
      ':force_original_aspect_ratio=increase:flags=lanczos,'
      'crop=${target.width}:${target.height},setsar=1,format=rgba'
      '$dimFilter';
}

/// Frame-border drawbox filters for [canvas] at [target] (empty
/// when no frame). The compiler draws these at the end of the base
/// graph; the export planner draws the identical filters again
/// after overlay/text compositing so the frame borders the whole
/// finished picture (solid drawbox is idempotent).
List<String> canvasFrameFilters(RenderCanvas canvas, RenderTarget target) {
  if (!canvas.hasFrame) return const [];
  final shortSide = math.min(target.width, target.height);
  final t = math.max(1, (canvas.frameWidthFraction * shortSide).round());
  final color = _argbToFfmpegColor(canvas.frameColorArgb);
  final filters = <String>[
    'drawbox=x=0:y=0:w=${target.width}:h=${target.height}'
        ':color=$color:t=$t',
  ];
  if (canvas.frameStyle == CanvasFrameStyle.double) {
    final inset = t * 2;
    final inner = math.max(1, t ~/ 2);
    if (target.width > inset * 2 + inner && target.height > inset * 2 + inner) {
      filters.add(
        'drawbox=x=$inset:y=$inset'
        ':w=${target.width - inset * 2}:h=${target.height - inset * 2}'
        ':color=$color:t=$inner',
      );
    }
  }
  return filters;
}

/// Target chunk length for chunked reverse, and the chunk cap.
/// A reversed clip is split into chunks of at most this many
/// seconds (source-window seconds for video/audio alike), each
/// chunk reversed on its own and the chunks concatenated in
/// reverse order — output identical to a whole-window `reverse`
/// (verified byte-for-byte on synthetic media), but FFmpeg only
/// buffers one chunk at a time instead of the whole clip. Clips
/// longer than [maxReverseChunks] x [reverseChunkSeconds] use
/// proportionally longer chunks so the filtergraph stays bounded.
const double reverseChunkSeconds = 2;
const int maxReverseChunks = 64;

/// Chunk boundaries `[start, end)` in seconds covering
/// `[0, durationSeconds]` for chunked reverse.
List<(double, double)> reverseChunks(double durationSeconds) {
  if (durationSeconds <= 0) return const [(0, 0)];
  var count = (durationSeconds / reverseChunkSeconds).ceil();
  if (count < 1) count = 1;
  if (count > maxReverseChunks) count = maxReverseChunks;
  final step = durationSeconds / count;
  return [
    for (var i = 0; i < count; i++)
      (i * step, i == count - 1 ? durationSeconds : (i + 1) * step),
  ];
}

/// Filtergraph chains reversing the stream at [inputLabel]
/// (already trimmed, timestamps reset to 0, [durationSeconds]
/// long) in bounded chunks, emitting [outputLabel] with
/// timestamps reset to 0 again. [audio] selects
/// `asplit`/`atrim`/`areverse`/`asetpts` over the video forms.
/// Labels are [scratchPrefix]-prefixed; callers compiling several
/// clips into one graph pass distinct prefixes (or remap).
List<String> chunkedReverseChains({
  required String inputLabel,
  required String outputLabel,
  required String scratchPrefix,
  required double durationSeconds,
  bool audio = false,
}) {
  final split = audio ? 'asplit' : 'split';
  final trim = audio ? 'atrim' : 'trim';
  final setpts = audio ? 'asetpts' : 'setpts';
  final reverse = audio ? 'areverse' : 'reverse';
  final chunks = reverseChunks(durationSeconds);
  if (chunks.length == 1) {
    return ['[$inputLabel]$reverse,$setpts=PTS-STARTPTS[$outputLabel]'];
  }
  final chains = <String>[
    '[$inputLabel]$split=${chunks.length}'
        '${[
      for (var i = 0; i < chunks.length; i++) '[${scratchPrefix}in$i]'
    ].join()}',
  ];
  for (var i = 0; i < chunks.length; i++) {
    final (start, end) = chunks[i];
    chains.add(
      '[${scratchPrefix}in$i]'
      '$trim=start=${formatFilterNumber(start)}'
      ':end=${formatFilterNumber(end)},$setpts=PTS-STARTPTS,$reverse'
      '[${scratchPrefix}out$i]',
    );
  }
  chains.add(
    '${[
      for (var i = chunks.length - 1; i >= 0; i--) '[${scratchPrefix}out$i]'
    ].join()}'
    'concat=n=${chunks.length}:v=${audio ? 0 : 1}:a=${audio ? 1 : 0}'
    ',$setpts=PTS-STARTPTS[$outputLabel]',
  );
  return chains;
}

/// Filtergraph chains applying an [EffectKeyframesNode] from
/// [inputLabel] to [outputLabel]. Track times are clip-local
/// seconds; [timeOffsetSeconds] is where clip-local 0 sits in the
/// stream's timestamps (0 for the base graph, the export start
/// for an overlay chain). See the node docs for the exact/blend
/// split per parameter. Alpha is preserved (blend stages set
/// alpha on the effected branch and `overlay` it over the
/// original), so overlay clips keep their transparency.
List<String> effectKeyframeChains(
  EffectKeyframesNode node, {
  required String inputLabel,
  required String outputLabel,
  required String scratchPrefix,
  double timeOffsetSeconds = 0,
}) {
  String n(double v) => formatFilterNumber(v);
  final offset = n(timeOffsetSeconds);
  String exprT(motion.KeyframeTrack? track, double staticValue) =>
      motionTrackExpression(track, staticValue, timeVar: '(T-$offset)');
  String exprt(motion.KeyframeTrack? track, double staticValue) =>
      motionTrackExpression(track, staticValue, timeVar: '(t-$offset)');
  final opacityT = exprT(node.effectOpacityTrack, node.staticEffectOpacity);
  final opacityIsOne =
      node.effectOpacityTrack == null && node.staticEffectOpacity == 1;

  final chains = <String>[];
  var current = inputLabel;
  var stage = 0;

  // One stage: [effectedFilters] applied to a split branch,
  // blended over the original at alpha [kExpr] (geq T seconds),
  // or linear when [kExpr] is null (full strength throughout).
  void addStage(List<String> effectedFilters, String? kExpr) {
    final out = stage == 0 && _isLastStage(node, stage)
        ? outputLabel
        : '${scratchPrefix}s${stage}out';
    if (kExpr == null) {
      chains.add('[$current]${effectedFilters.join(',')}[$out]');
    } else {
      final before = '${scratchPrefix}s${stage}before';
      final fxIn = '${scratchPrefix}s${stage}fxin';
      final fx = '${scratchPrefix}s${stage}fx';
      chains.add('[$current]split=2[$before][$fxIn]');
      chains.add(
        '[$fxIn]${effectedFilters.join(',')},format=rgba,'
        "geq=r='r(X,Y)':g='g(X,Y)':b='b(X,Y)'"
        ":a='alpha(X,Y)*clip($kExpr,0,1)'[$fx]",
      );
      chains.add('[$before][$fx]overlay=0:0:eof_action=pass[$out]');
    }
    current = out;
    stage++;
  }

  // Grade-basic stage: brightness/contrast per-frame geq (the
  // static chain's additive brightness v/200 and contrast slope
  // 1+v/100, exact), saturation per-frame hue expression.
  final gradeActive = node.brightnessTrack != null ||
      node.contrastTrack != null ||
      node.saturationTrack != null ||
      node.staticBrightness != 0 ||
      node.staticContrast != 0 ||
      node.staticSaturation != 0;
  if (gradeActive) {
    final b = exprT(node.brightnessTrack, node.staticBrightness);
    final c = exprT(node.contrastTrack, node.staticContrast);
    final s = exprt(node.saturationTrack, node.staticSaturation);
    String channel(String fn) =>
        'clip((($fn(X,Y)/255+($b)/200)-0.5)*(1+($c)/100)+0.5,0,1)*255';
    addStage(
      [
        'format=rgba',
        "hue=h=0:s='clip(1+($s)/100,0,2)'",
        "geq=r='${channel('r')}':g='${channel('g')}':b='${channel('b')}'"
            ":a='alpha(X,Y)'",
      ],
      opacityIsOne ? null : opacityT,
    );
  }

  // Blur stage: gblur at the track maximum, alpha-blended by
  // sigma(t)/max (endpoints exact; see node docs).
  final blurMax = node.blurTrack == null
      ? node.staticBlur
      : node.blurTrack!.keyframes
          .map((k) => k.value)
          .reduce((a, b) => a > b ? a : b);
  if (blurMax > 0) {
    final k = node.blurTrack == null && opacityIsOne
        ? null
        : '(${exprT(node.blurTrack, node.staticBlur)})/${n(blurMax)}'
            '*($opacityT)';
    addStage(['gblur=sigma=${n(blurMax)}'], k);
  }

  // Denoise stage: same blend shape over nlmeans at the maximum.
  final denoiseMax = node.denoiseTrack == null
      ? node.staticDenoise
      : node.denoiseTrack!.keyframes
          .map((k) => k.value)
          .reduce((a, b) => a > b ? a : b);
  if (denoiseMax > 0) {
    final k = node.denoiseTrack == null && opacityIsOne
        ? null
        : '(${exprT(node.denoiseTrack, node.staticDenoise)})'
            '/${n(denoiseMax)}*($opacityT)';
    addStage(['nlmeans=s=${n(denoiseMax.clamp(1, 30))}'], k);
  }

  if (chains.isEmpty) {
    chains.add('[$inputLabel]null[$outputLabel]');
  } else if (current != outputLabel) {
    chains.add('[$current]null[$outputLabel]');
  }
  return chains;
}

/// Whether stage [stage] is the final stage [node] will emit
/// (lets a single-stage node write straight to the output label).
bool _isLastStage(EffectKeyframesNode node, int stage) {
  var stages = 0;
  if (node.brightnessTrack != null ||
      node.contrastTrack != null ||
      node.saturationTrack != null ||
      node.staticBrightness != 0 ||
      node.staticContrast != 0 ||
      node.staticSaturation != 0) {
    stages++;
  }
  final blurMax = node.blurTrack == null
      ? node.staticBlur
      : node.blurTrack!.keyframes
          .map((k) => k.value)
          .reduce((a, b) => a > b ? a : b);
  if (blurMax > 0) stages++;
  final denoiseMax = node.denoiseTrack == null
      ? node.staticDenoise
      : node.denoiseTrack!.keyframes
          .map((k) => k.value)
          .reduce((a, b) => a > b ? a : b);
  if (denoiseMax > 0) stages++;
  return stage == stages - 1;
}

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
  // Pad label feeding the linear video chain (see below); the
  // chunked-reverse fragment flushes the trim chain and re-heads
  // it at [revdone], where a following setpts re-anchors time —
  // the export planner replaces that setpts with the speed
  // retime, so a variable speed curve retimes the already-
  // reversed stream (curve runs in playback order).
  var chainHead = '[0:v]';
  if (source.reversed && !source.freezeFrame) {
    chains.add('[0:v]${video.join(',')}[revin]');
    chains.addAll(
      chunkedReverseChains(
        inputLabel: 'revin',
        outputLabel: 'revdone',
        scratchPrefix: 'rev',
        durationSeconds: source.duration.inMicroseconds / 1e6,
      ),
    );
    video.clear();
    video.add('setpts=PTS-STARTPTS');
    chainHead = '[revdone]';
  }
  if (source.freezeFrame) {
    // Hold the one trimmed frame for the whole timeline duration:
    // loop repeats it, setpts rebuilds CFR timestamps at source
    // fps (the planner's fps= then conforms to project fps).
    // `loop` is a native LGPL filter, enabled in the pinned build
    // (native/ffmpeg/scripts/common.sh asserts CONFIG_LOOP_FILTER).
    final holdSeconds = source.effectiveTimelineDuration.inMicroseconds / 1e6;
    final frames = (holdSeconds * source.fps).round();
    if (frames > 1) {
      video.add('loop=loop=${frames - 1}:size=1:start=0');
      video.add('setpts=N/(${formatFilterNumber(source.fps)}*TB)');
    }
  }
  // Reversed sources were chunk-reversed above, before the
  // canvas stage, so canvas/effects see playback-order frames.

  // Frame dimensions as the chain progresses (for concrete scale /
  // drawtext geometry). Starts at source size; crop and compositing
  // update it. Colour nodes do not change geometry.
  var frameWidth = source.width;
  var frameHeight = source.height;
  var composited = false;

  // chainHead (declared with the trim chain above) feeds the
  // current linear video chain; a partial-intensity LUT grade
  // flushes the chain and continues from its blend output, and
  // the transform switches the head to the [bg][fg] overlay
  // pair. With no grade/reverse the emitted strings are exactly
  // the pre-N4a ones.
  var gradeCount = 0;
  var compositeHead = '[bg][fg]';

  void applyColour(ColourParams params) {
    video.addAll(colourFiltersForParams(params));
  }

  // --- Canvas depth stage -------------------------------------------
  // Crop/flip/rotate/zoom/pan + background, applied to the base
  // clip before the effect nodes (colour/blur nodes after it grade
  // the composited canvas frame, background included — documented
  // in docs/CANVAS.md). Identity canvas + colour background emits
  // nothing here, so pre-slice graphs compile byte-identically;
  // a frame-only canvas just gets its drawbox at the end.
  final canvas = graph.canvas;
  final needsCanvasStage = !canvas.transformIsIdentity ||
      canvas.backgroundKind != CanvasBackgroundKind.colour;
  if (needsCanvasStage) {
    final pre = <String>[];
    var fw = source.width;
    var fh = source.height;
    if (canvas.cropLeft > 0 ||
        canvas.cropTop > 0 ||
        canvas.cropRight > 0 ||
        canvas.cropBottom > 0) {
      final x = (canvas.cropLeft * source.width).round();
      final y = (canvas.cropTop * source.height).round();
      var w = ((1 - canvas.cropLeft - canvas.cropRight) * source.width).round();
      var h =
          ((1 - canvas.cropTop - canvas.cropBottom) * source.height).round();
      if (x + w > source.width) w = source.width - x;
      if (y + h > source.height) h = source.height - y;
      w = math.max(2, w);
      h = math.max(2, h);
      pre.add('crop=$w:$h:$x:$y');
      fw = w;
      fh = h;
    }
    if (canvas.flipHorizontal) pre.add('hflip');
    if (canvas.flipVertical) pre.add('vflip');
    switch (canvas.rotationQuarterTurns) {
      case 1:
        pre.add('transpose=1'); // 90 degrees clockwise
        final tmp = fw;
        fw = fh;
        fh = tmp;
      case 2:
        pre.add('hflip');
        pre.add('vflip');
      case 3:
        pre.add('transpose=2'); // 90 degrees counter-clockwise
        final tmp = fw;
        fw = fh;
        fh = tmp;
    }
    if (canvas.rotationDegrees != 0) {
      final radians = canvas.rotationDegrees * math.pi / 180.0;
      final angle = formatFilterNumber(radians);
      pre.add('format=rgba');
      pre.add(
        'rotate=$angle'
        ':ow=ceil(rotw($angle)/2)*2'
        ':oh=ceil(roth($angle)/2)*2'
        ':c=none',
      );
      final cosA = math.cos(radians).abs();
      final sinA = math.sin(radians).abs();
      final bw = _even(fw * cosA + fh * sinA);
      final bh = _even(fw * sinA + fh * cosA);
      fw = bw;
      fh = bh;
    }
    final fit = math.min(target.width / fw, target.height / fh);
    final scaledW = _even(fw * fit * canvas.zoom);
    final scaledH = _even(fh * fit * canvas.zoom);
    final overlayX =
        ((target.width - scaledW) / 2 + canvas.panX * target.width).round();
    final overlayY =
        ((target.height - scaledH) / 2 + canvas.panY * target.height).round();
    final durationSec = source.effectiveTimelineDuration.inMicroseconds / 1e6;
    final dim = canvas.backgroundDim;
    final dimFilter = dim > 0
        ? ',colorchannelmixer=rr=${formatFilterNumber(1 - dim)}'
            ':gg=${formatFilterNumber(1 - dim)}'
            ':bb=${formatFilterNumber(1 - dim)}'
        : '';
    final fgChain = [
      ...pre,
      'scale=$scaledW:$scaledH:flags=lanczos',
      'setsar=1',
      'format=rgba',
    ].join(',');
    switch (canvas.backgroundKind) {
      case CanvasBackgroundKind.colour:
        chains.add(
          '$chainHead${video.isEmpty ? 'null' : video.join(',')},'
          '$fgChain[canvasfg]',
        );
        chains.add(
          'color=c=${_argbToFfmpegColor(canvas.backgroundColorArgb)}'
          ':s=${target.width}x${target.height}'
          ':r=${formatFilterNumber(source.fps)}'
          ':d=${formatFilterNumber(durationSec)},setsar=1,format=rgba'
          '[canvasbg]',
        );
      case CanvasBackgroundKind.blur:
        // Split the trimmed source: foreground and blurred-fill
        // background read the identical cropped/flipped/rotated
        // frame, so the fill always matches the picture.
        chains.add(
          '$chainHead${video.isEmpty ? 'null' : video.join(',')},'
          'split[canvasfgin][canvasbgin]',
        );
        chains.add('[canvasfgin]$fgChain[canvasfg]');
        final cover = math.max(target.width / fw, target.height / fh);
        final coverW = math.max(target.width, (fw * cover).ceil());
        final coverH = math.max(target.height, (fh * cover).ceil());
        final sigma = canvas.backgroundBlurSigma *
            target.width /
            math.max(1, canvas.width);
        chains.add(
          '[canvasbgin]${pre.isEmpty ? 'null' : pre.join(',')},'
          'scale=$coverW:$coverH:flags=lanczos,'
          'crop=${target.width}:${target.height},'
          'gblur=sigma=${formatFilterNumber(sigma)},'
          'setsar=1,format=rgba$dimFilter[canvasbg]',
        );
      case CanvasBackgroundKind.image:
        // [canvasbg] is supplied by the caller (see RenderCanvas).
        chains.add(
          '$chainHead${video.isEmpty ? 'null' : video.join(',')},'
          '$fgChain[canvasfg]',
        );
    }
    chains.add(
      '[canvasbg][canvasfg]overlay=x=$overlayX:y=$overlayY:shortest=1'
      '[canvasout]',
    );
    video.clear();
    chainHead = '[canvasout]';
    frameWidth = target.width;
    frameHeight = target.height;
  }

  // Background chain for a transform/motion composite, honouring
  // the canvas background kind. Returns the head label feeding the
  // foreground chain plus a callback emitting the background chain
  // (called after the foreground chain so a plain colour canvas
  // keeps the pre-slice filter order byte-for-byte).
  ({String head, void Function() emitBackground}) prepareTransformBackground(
      double durationSec) {
    switch (canvas.backgroundKind) {
      case CanvasBackgroundKind.colour:
        return (
          head: chainHead,
          emitBackground: () => chains.add(
                'color=c=${_argbToFfmpegColor(canvas.backgroundColorArgb)}'
                ':s=${target.width}x${target.height}'
                ':r=${formatFilterNumber(source.fps)}'
                ':d=${formatFilterNumber(durationSec)}[bg]',
              ),
        );
      case CanvasBackgroundKind.image:
        return (
          head: chainHead,
          emitBackground: () => chains.add('[canvasbg]null[bg]'),
        );
      case CanvasBackgroundKind.blur:
        // Blur the current frame (post canvas stage when present)
        // cover-scaled to the target as the transform background.
        final sigma = canvas.backgroundBlurSigma *
            target.width /
            math.max(1, canvas.width);
        final dim = canvas.backgroundDim;
        final dimFilter = dim > 0
            ? ',colorchannelmixer=rr=${formatFilterNumber(1 - dim)}'
                ':gg=${formatFilterNumber(1 - dim)}'
                ':bb=${formatFilterNumber(1 - dim)}'
            : '';
        chains.add('${chainHead}split[canvasmfg][canvasmbg]');
        return (
          head: '[canvasmfg]',
          emitBackground: () => chains.add(
                '[canvasmbg]scale=${target.width}:${target.height}'
                ':force_original_aspect_ratio=increase:flags=lanczos,'
                'crop=${target.width}:${target.height},'
                'gblur=sigma=${formatFilterNumber(sigma)},'
                'setsar=1,format=rgba$dimFilter[bg]',
              ),
        );
    }
  }

  for (final node in graph.nodes) {
    switch (node) {
      case CropNode():
        final x = (node.left * frameWidth).round();
        final y = (node.top * frameHeight).round();
        var w = (node.width * frameWidth).round();
        var h = (node.height * frameHeight).round();
        // Keep the rect inside the frame even after rounding.
        if (x + w > frameWidth) w = frameWidth - x;
        if (y + h > frameHeight) h = frameHeight - y;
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
          final head = composited ? compositeHead : chainHead;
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
        final durationSec =
            source.effectiveTimelineDuration.inMicroseconds / 1e6;
        final bgPrep = prepareTransformBackground(durationSec);
        chains.add('${bgPrep.head}${video.join(',')}[fg]');
        video.clear();
        bgPrep.emitBackground();
        video.add('overlay=(W-w)/2:(H-h)/2:shortest=1');
        // The overlay chain consumes [bg][fg]; mark with a sentinel
        // handled when the chain is emitted below.
        composited = true;
        frameWidth = target.width;
        frameHeight = target.height;
      case MotionTransformNode():
        // N4b animated transform: identical tracks preview resolves
        // at the playhead, compiled to per-frame expressions.
        // Times are clip-local timeline seconds: the planner's
        // setpts retime runs first in the chain, so `t` here is
        // timeline time even under clip speed / speed curves.
        final fit = math.min(
          target.width / frameWidth,
          target.height / frameHeight,
        );
        final baseW = frameWidth * fit;
        final baseH = frameHeight * fit;
        final scaleTrack = node.tracks.scale;
        final scaleAnimated =
            scaleTrack != null && scaleTrack.keyframes.length > 1;
        final rotationTrack = node.tracks.rotationDegrees;
        final rotationAnimated =
            rotationTrack != null && rotationTrack.keyframes.length > 1;
        final opacityTrack = node.tracks.opacity;
        final opacityAnimated =
            opacityTrack != null && opacityTrack.keyframes.length > 1;
        final rotationStatic = node.evaluateAt(0).rotationDegrees;
        final hasRotation = rotationAnimated || rotationStatic != 0;
        if (scaleAnimated) {
          final scaleExpr = motionTrackExpression(scaleTrack, node.base.scale);
          video.add(
            "scale=w='max(2,trunc(${formatFilterNumber(baseW)}"
            "*($scaleExpr)/2)*2)'"
            ":h='max(2,trunc(${formatFilterNumber(baseH)}"
            "*($scaleExpr)/2)*2)':eval=frame:flags=lanczos",
          );
        } else {
          final scale = node.evaluateAt(0).scale;
          video.add(
            'scale=${_even(baseW * scale)}:${_even(baseH * scale)}'
            ':flags=lanczos',
          );
        }
        video.add('format=rgba');
        final opacityExpr = motionTrackExpression(
          opacityTrack,
          node.base.opacity,
          timeVar: 'T',
        );
        String? geqFilter;
        if (opacityAnimated) {
          geqFilter = "geq=r='r(X,Y)':g='g(X,Y)':b='b(X,Y)'"
              ":a='alpha(X,Y)*clip($opacityExpr,0,1)'";
        } else if (node.evaluateAt(0).opacity != 1.0) {
          video.add(
            'colorchannelmixer=aa='
            '${formatFilterNumber(node.evaluateAt(0).opacity)}',
          );
        }
        final maxScale = [
          node.base.scale,
          if (scaleTrack != null)
            for (final key in scaleTrack.keyframes) key.value,
        ].reduce(math.max);
        final diag = math.sqrt(
          math.pow(baseW * maxScale, 2) + math.pow(baseH * maxScale, 2),
        );
        final canvas = _even(diag);
        String? rotateFilter;
        if (hasRotation) {
          final angleExpr =
              '(${motionTrackExpression(rotationTrack, node.base.rotationDegrees)})'
              '*${formatFilterNumber(math.pi / 180)}';
          rotateFilter = "rotate='$angleExpr':ow=$canvas:oh=$canvas:c=none";
        }
        // Animated scale ALWAYS lands on a fixed canvas before the
        // final overlay: FFmpeg's overlay resamples a varying-size
        // foreground back to its initial size, so scale-only
        // keyframes used to export full-bleed (docs/E2E_PROOF.md).
        // `pad=...:eval=frame` centres the varying frame on a fixed
        // transparent canvas without resampling it (an overlay onto
        // a transparent canvas resamples the same way, so it is not
        // a fix); alpha/rotation then run at fixed size.
        final needsCanvas = scaleAnimated;
        final motionBgPrep = prepareTransformBackground(
          source.effectiveTimelineDuration.inMicroseconds / 1e6,
        );
        final motionFgHead = motionBgPrep.head;
        if (!needsCanvas) {
          if (geqFilter != null) video.add(geqFilter);
          if (rotateFilter != null) video.add(rotateFilter);
          chains.add('$motionFgHead${video.join(',')}[fg]');
          compositeHead = '[bg][fg]';
        } else {
          chains.add('$motionFgHead${video.join(',')}[mfg]');
          final post = <String>[
            'pad=$canvas:$canvas:(ow-iw)/2:(oh-ih)/2'
                ':color=black@0:eval=frame',
            if (geqFilter != null) geqFilter,
            if (rotateFilter != null) rotateFilter,
          ];
          chains.add('[mfg]${post.join(',')}[fg]');
          compositeHead = '[bg][fg]';
        }
        motionBgPrep.emitBackground();
        video.clear();
        final offsetXExpr = motionTrackExpression(
          node.tracks.offsetX,
          node.base.offsetX,
        );
        final offsetYExpr = motionTrackExpression(
          node.tracks.offsetY,
          node.base.offsetY,
        );
        video.add(
          "overlay=x='(W-w)/2+($offsetXExpr)*${target.width}'"
          ":y='(H-h)/2+($offsetYExpr)*${target.height}':shortest=1",
        );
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
      case EffectKeyframesNode():
        // Animated effect parameters: flush the linear chain and
        // run the shared split/blend fragment in graph order.
        if (!node.isIdentity) {
          final head = composited ? compositeHead : chainHead;
          chains.add(
            '$head${video.isEmpty ? 'null' : video.join(',')}[fxkfin]',
          );
          if (composited) composited = false;
          video.clear();
          chains.addAll(
            effectKeyframeChains(
              node,
              inputLabel: 'fxkfin',
              outputLabel: 'fxkfout',
              scratchPrefix: 'fxkf',
            ),
          );
          chainHead = '[fxkfout]';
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
  video.addAll(canvasFrameFilters(canvas, target));
  video.add('setsar=1');
  video.add('format=yuv420p');

  if (composited) {
    chains.add('$compositeHead${video.join(',')}[vout]');
  } else {
    chains.add('$chainHead${video.join(',')}[vout]');
  }

  // --- Audio chain --------------------------------------------------------
  String? audioLabel;
  if (source.hasAudio) {
    var audioHead = '[0:a]';
    final audio = <String>[
      'atrim=start=${formatFilterNumber(startSec)}'
          ':end=${formatFilterNumber(endSec)}',
      'asetpts=PTS-STARTPTS',
      if (source.freezeFrame) ...[
        // A held frame is silent for the whole hold, however short
        // the source audio after the frozen instant is.
        'volume=0',
        'apad',
        'atrim=0:${formatFilterNumber(source.effectiveTimelineDuration.inMicroseconds / 1e6)}',
        'asetpts=PTS-STARTPTS',
      ],
    ];
    if (source.reversed && !source.freezeFrame) {
      // Chunked areverse, same bounds as video; the retime
      // (atempo / segmented variable-speed audio) runs after it
      // in the planner, in playback order.
      chains.add('[0:a]${audio.join(',')}[arevin]');
      chains.addAll(
        chunkedReverseChains(
          inputLabel: 'arevin',
          outputLabel: 'arevdone',
          scratchPrefix: 'arev',
          durationSeconds: source.duration.inMicroseconds / 1e6,
          audio: true,
        ),
      );
      audio.clear();
      audio.add('asetpts=PTS-STARTPTS');
      audioHead = '[arevdone]';
    }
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
    chains.add('$audioHead${audio.join(',')}[aout]');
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
