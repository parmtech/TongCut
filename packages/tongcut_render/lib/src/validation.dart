/// Graph validation with honest, collected errors.
///
/// Nothing is clamped, defaulted or silently dropped: every value the
/// compiler cannot honour exactly is reported here, all at once, and
/// compilation of a graph with errors throws. Warnings mark things
/// that compile fine but the user/platform layer must know about
/// (placeholder text, no-op nodes, invisible/muted output).
library;

import 'package:tongcut_motion/tongcut_motion.dart' as motion;

import 'ir.dart';

/// One validation problem or warning, tied to a graph location.
class ValidationIssue {
  const ValidationIssue(this.location, this.message);

  /// e.g. `source`, `canvas`, `nodes[2] (transform)`.
  final String location;
  final String message;

  @override
  String toString() => '$location: $message';
}

/// Result of [validateGraph].
class ValidationReport {
  ValidationReport(List<ValidationIssue> errors, List<ValidationIssue> warnings)
      : errors = List.unmodifiable(errors),
        warnings = List.unmodifiable(warnings);

  final List<ValidationIssue> errors;
  final List<ValidationIssue> warnings;

  bool get isValid => errors.isEmpty;

  @override
  String toString() {
    final buffer = StringBuffer(
      'ValidationReport(${errors.length} errors, ${warnings.length} warnings)',
    );
    for (final error in errors) {
      buffer.write('\n  ERROR $error');
    }
    for (final warning in warnings) {
      buffer.write('\n  WARN  $warning');
    }
    return buffer.toString();
  }
}

/// Thrown when compiling (or building export args for) an invalid graph.
class RenderValidationException implements Exception {
  RenderValidationException(this.report);

  final ValidationReport report;

  @override
  String toString() =>
      'RenderValidationException: graph is not compilable\n$report';
}

/// Validates [graph] completely; never throws for bad values.
ValidationReport validateGraph(RenderGraph graph) {
  final errors = <ValidationIssue>[];
  final warnings = <ValidationIssue>[];
  void error(String location, String message) =>
      errors.add(ValidationIssue(location, message));
  void warn(String location, String message) =>
      warnings.add(ValidationIssue(location, message));

  bool finite(String location, String field, double value) {
    if (value.isNaN || value.isInfinite) {
      error(location, '$field must be a finite number, got $value');
      return false;
    }
    return true;
  }

  void range(
    String location,
    String field,
    double value,
    double min,
    double max, {
    bool minExclusive = false,
  }) {
    if (!finite(location, field, value)) return;
    final belowMin = minExclusive ? value <= min : value < min;
    if (belowMin || value > max) {
      error(
        location,
        '$field must be in ${minExclusive ? '(' : '['}$min, $max], '
        'got $value',
      );
    }
  }

  // --- Source -------------------------------------------------------------
  final source = graph.source;
  if (source.inputPath.isEmpty) {
    error('source', 'inputPath must not be empty');
  }
  if (source.width <= 0 || source.height <= 0) {
    error(
      'source',
      'dimensions must be positive, got ${source.width}x${source.height}',
    );
  }
  if (source.duration <= Duration.zero) {
    error('source', 'duration must be > 0, got ${source.duration}');
  }
  if (source.sourceIn.isNegative) {
    error('source', 'sourceIn must be >= 0, got ${source.sourceIn}');
  }
  if (finite('source', 'fps', source.fps) && source.fps <= 0) {
    error('source', 'fps must be > 0, got ${source.fps}');
  }
  if (source.reversed && source.freezeFrame) {
    error('source', 'reversed and freezeFrame are mutually exclusive');
  }
  if (source.reversed) {
    warn(
      'source',
      'reverse is chunked (bounded chunks reversed and '
          'concatenated); each chunk is buffered in memory, so '
          'high-resolution clips are still heavy per chunk',
    );
  }

  // --- Canvas -------------------------------------------------------------
  final canvas = graph.canvas;
  if (canvas.width <= 0 || canvas.height <= 0) {
    error(
      'canvas',
      'dimensions must be positive, got ${canvas.width}x${canvas.height}',
    );
  } else if (canvas.width.isOdd || canvas.height.isOdd) {
    // Export pixel format is yuv420p, which needs even dimensions.
    // Refuse rather than silently resize the user's canvas.
    error(
      'canvas',
      'dimensions must be even for yuv420p export, '
          'got ${canvas.width}x${canvas.height}',
    );
  }

  // Canvas depth ranges (mirror tongcut_core CanvasSettings; the
  // compiler refuses rather than clamping a hand-edited graph).
  range('canvas', 'cropLeft', canvas.cropLeft, 0, 0.9);
  range('canvas', 'cropTop', canvas.cropTop, 0, 0.9);
  range('canvas', 'cropRight', canvas.cropRight, 0, 0.9);
  range('canvas', 'cropBottom', canvas.cropBottom, 0, 0.9);
  if (canvas.cropLeft + canvas.cropRight >= 0.95 ||
      canvas.cropTop + canvas.cropBottom >= 0.95) {
    error('canvas', 'crop insets leave less than 5% of the frame');
  }
  if (canvas.rotationQuarterTurns < 0 || canvas.rotationQuarterTurns > 3) {
    error(
      'canvas',
      'rotationQuarterTurns must be in [0, 3], '
          'got ${canvas.rotationQuarterTurns}',
    );
  }
  range('canvas', 'rotationDegrees', canvas.rotationDegrees, -45, 45);
  range('canvas', 'zoom', canvas.zoom, 0.25, 4);
  range('canvas', 'panX', canvas.panX, -1, 1);
  range('canvas', 'panY', canvas.panY, -1, 1);
  range('canvas', 'backgroundBlurSigma', canvas.backgroundBlurSigma, 1, 100);
  range('canvas', 'backgroundDim', canvas.backgroundDim, 0, 0.9);
  range('canvas', 'frameWidthFraction', canvas.frameWidthFraction, 0, 0.1);
  if (canvas.backgroundKind == CanvasBackgroundKind.image &&
      (canvas.backgroundImagePath == null ||
          canvas.backgroundImagePath!.isEmpty)) {
    error('canvas', 'backgroundKind=image needs a backgroundImagePath');
  }
  if (canvas.backgroundKind == CanvasBackgroundKind.image) {
    warn(
      'canvas',
      'image background compiles to a [canvasbg] input pad; the '
          'caller must supply that input cover-scaled to the target',
    );
  }

  // --- Nodes --------------------------------------------------------------
  final seenSingletons = <String, int>{};
  for (var i = 0; i < graph.nodes.length; i++) {
    final node = graph.nodes[i];
    final location = 'nodes[$i] (${node.type})';

    if (node is CropNode ||
        node is TransformNode ||
        node is MotionTransformNode ||
        node is AudioNode) {
      // Transform and motionTransform both composite over the
      // background; together they would double-composite.
      final singletonKey = node is TransformNode || node is MotionTransformNode
          ? 'transform'
          : node.type;
      final first = seenSingletons[singletonKey];
      if (first != null) {
        error(
          location,
          'duplicate ${node.type} node (first at nodes[$first]); '
          'at most one ${node.type} per graph',
        );
      } else {
        seenSingletons[singletonKey] = i;
      }
    }

    switch (node) {
      case CropNode():
        range(location, 'left', node.left, 0, 1, minExclusive: false);
        range(location, 'top', node.top, 0, 1);
        range(location, 'width', node.width, 0, 1, minExclusive: true);
        range(location, 'height', node.height, 0, 1, minExclusive: true);
        if (node.left + node.width > 1 + 1e-9) {
          error(
            location,
            'left + width must be <= 1, got ${node.left} + ${node.width}',
          );
        }
        if (node.top + node.height > 1 + 1e-9) {
          error(
            location,
            'top + height must be <= 1, got ${node.top} + ${node.height}',
          );
        }
        if (source.width > 0 && source.height > 0) {
          final pixelWidth = (node.width * source.width).round();
          final pixelHeight = (node.height * source.height).round();
          if (pixelWidth < 2 || pixelHeight < 2) {
            error(
              location,
              'crop resolves to ${pixelWidth}x$pixelHeight px of the '
              '${source.width}x${source.height} source; minimum is 2x2',
            );
          }
        }
        if (node.left == 0 &&
            node.top == 0 &&
            node.width == 1 &&
            node.height == 1) {
          warn(location, 'crop covers the whole frame (no-op)');
        }
      case TransformNode():
        range(location, 'scale', node.scale, 0, 8, minExclusive: true);
        finite(location, 'rotationDegrees', node.rotationDegrees);
        range(location, 'opacity', node.opacity, 0, 1);
        if (node.opacity == 0) {
          warn(location, 'opacity is 0; clip will be invisible');
        }
        if (node.isIdentity) {
          warn(location, 'transform is identity (no-op)');
        }
      case MotionTransformNode():
        // Base + every keyframe value must stay renderable; the
        // motion model already rejects non-finite values, ranges
        // are the compiler's contract (scale cap keeps the rotate
        // canvas bounded).
        range(location, 'base.scale', node.base.scale, 0, 8,
            minExclusive: true);
        range(location, 'base.opacity', node.base.opacity, 0, 1);
        finite(location, 'base.offsetX', node.base.offsetX);
        finite(location, 'base.offsetY', node.base.offsetY);
        finite(location, 'base.rotationDegrees', node.base.rotationDegrees);
        void checkTrack(
            String name, motion.KeyframeTrack? track, double min, double max,
            {bool minExclusive = false}) {
          if (track == null) return;
          for (final key in track.keyframes) {
            range(location, '$name keyframe value', key.value, min, max,
                minExclusive: minExclusive);
            final t = key.timeSeconds;
            if (t < 0 ||
                t >
                    source.effectiveTimelineDuration.inMicroseconds / 1e6 +
                        1e-9) {
              error(
                  location,
                  '$name keyframe at ${t}s is outside the clip timeline '
                  'duration ${source.effectiveTimelineDuration}');
            }
          }
        }

        checkTrack('offsetX', node.tracks.offsetX, -2, 2);
        checkTrack('offsetY', node.tracks.offsetY, -2, 2);
        checkTrack('scale', node.tracks.scale, 0, 8, minExclusive: true);
        checkTrack('opacity', node.tracks.opacity, 0, 1);
        if (node.tracks.rotationDegrees != null) {
          for (final key in node.tracks.rotationDegrees!.keyframes) {
            finite(location, 'rotation keyframe value', key.value);
          }
        }
        if (node.isIdentity) {
          warn(location, 'motion transform is identity (no-op)');
        }
      case ColourEqNode():
        range(location, 'brightness', node.brightness, -1, 1);
        range(location, 'contrast', node.contrast, 0, 2);
        range(location, 'saturation', node.saturation, 0, 3);
        if (node.params.isIdentity) {
          warn(location, 'colour EQ is identity (no-op)');
        }
        if (node.brightness.abs() > 0.7) {
          warn(
            location,
            'brightness ${node.brightness} exceeds the LGPL '
            'colorbalance range; export brightness saturates at '
            '${node.brightness < 0 ? -0.7 : 0.7}',
          );
        }
      case FilterPresetNode():
        range(location, 'intensity', node.intensity, 0, 1);
        if (node.intensity == 0) {
          warn(location, 'preset "${node.preset.name}" at intensity 0 (no-op)');
        }
      case ColourGradeNode():
        // Slider ranges are enforced by the tongcut_colour model
        // constructors; the node-level LUT fields are checked here.
        range(location, 'lutIntensity', node.lutIntensity, 0, 1);
        if (node.lutPath != null && node.lutPath!.isEmpty) {
          error(location, 'lutPath must not be empty when given');
        }
        if (node.lutIntensity > 0 &&
            (node.lutPath == null || node.lutPath!.isEmpty) &&
            node.lutName != null) {
          warn(
            location,
            'LUT "${node.lutName}" has no file path; it will not be '
            'applied in export or preview',
          );
        }
        if (node.isIdentity) {
          warn(location, 'colour grade is identity (no-op)');
        }
      case BlurNode():
        range(location, 'sigma', node.sigma, 0, 100);
        if (node.sigma == 0) {
          warn(location, 'blur sigma is 0 (no-op)');
        }
      case DenoiseNode():
        range(location, 'strength', node.strength, 0, 30);
        if (node.strength == 0) {
          warn(location, 'denoise strength is 0 (no-op)');
        }
      case EffectKeyframesNode():
        range(location, 'staticBlur', node.staticBlur, 0, 50);
        range(location, 'staticDenoise', node.staticDenoise, 0, 30);
        range(location, 'staticBrightness', node.staticBrightness, -100, 100);
        range(location, 'staticContrast', node.staticContrast, -100, 100);
        range(location, 'staticSaturation', node.staticSaturation, -100, 100);
        range(
          location,
          'staticEffectOpacity',
          node.staticEffectOpacity,
          0,
          1,
        );
        void trackRange(
          String name,
          motion.KeyframeTrack? track,
          double min,
          double max,
        ) {
          if (track == null) return;
          for (final key in track.keyframes) {
            range(location, '$name keyframe', key.value, min, max);
          }
        }

        trackRange('blur', node.blurTrack, 0, 50);
        trackRange('denoise', node.denoiseTrack, 0, 30);
        trackRange('brightness', node.brightnessTrack, -100, 100);
        trackRange('contrast', node.contrastTrack, -100, 100);
        trackRange('saturation', node.saturationTrack, -100, 100);
        trackRange('effectOpacity', node.effectOpacityTrack, 0, 1);
        if (node.isIdentity) {
          warn(location, 'effect keyframes node is identity (no-op)');
        }
      case TextOverlayNode():
        if (node.text.isEmpty) {
          error(location, 'text must not be empty');
        }
        if (node.text.contains('\n') || node.text.contains('\r')) {
          error(
            location,
            'multi-line text is not supported by the S7 placeholder; '
            'split into one node per line',
          );
        }
        range(location, 'x', node.x, 0, 1);
        range(location, 'y', node.y, 0, 1);
        range(
          location,
          'fontSizeFraction',
          node.fontSizeFraction,
          0,
          0.5,
          minExclusive: true,
        );
        if (node.fontFile != null && node.fontFile!.isEmpty) {
          error(location, 'fontFile must not be empty when given');
        }
        warn(
          location,
          'text overlay is an S7 placeholder compiled via drawtext; '
          'final shaping/rasterization is S9, text pixels are not '
          'guaranteed identical across hosts',
        );
        if (node.fontFile == null) {
          warn(
            location,
            'no fontFile given; FFmpeg/fontconfig default font will be '
            'used, which varies by host',
          );
        }
      case AudioNode():
        range(location, 'volume', node.volume, 0, 4);
        if (node.fadeIn.isNegative || node.fadeOut.isNegative) {
          error(location, 'fade durations must be >= 0');
        }
        if (node.fadeIn + node.fadeOut > source.duration) {
          error(
            location,
            'fadeIn + fadeOut (${node.fadeIn + node.fadeOut}) exceeds '
            'clip duration (${source.duration})',
          );
        }
        if (!source.hasAudio) {
          error(
            location,
            'audio node present but source.hasAudio is false; '
            'there is no audio stream to process',
          );
        }
        if (node.volume == 0) {
          warn(location, 'volume is 0; audio will be silent');
        }
        if (node.isIdentity) {
          warn(location, 'audio node is identity (no-op)');
        }
    }
  }

  return ValidationReport(errors, warnings);
}

/// Throws [RenderValidationException] if [graph] has validation errors.
/// Returns the report (warnings included) when valid.
ValidationReport requireValid(RenderGraph graph) {
  final report = validateGraph(graph);
  if (!report.isValid) throw RenderValidationException(report);
  return report;
}
