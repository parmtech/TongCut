/// Shaped-transition preview parity (slice A): the Dart
/// [xfadePreviewAt] alpha/overlay model vs FFmpeg `xfade` on
/// synthetic black->white and white->black frames (64x48,
/// yuv420p like the export canvas, progress 0.25/0.5/0.75).
///
/// Uniform frames isolate the alpha/overlay geometry (sampling
/// offsets do not change uniform colours). Stated budget for
/// alpha-modelled primitives: mean abs diff <= 20/255 averaged
/// over both directions and three progress points. Slice F:
/// all primitives gate (distance/slice alpha exact models);
/// pixelize/hblur/fadegrays sampling and desaturation are not
/// alpha geometry and stay labelled in docs/PREVIEW_PARITY.md.
/// Device execution NOT RUN.
///
/// Usage: `dart tool/xfade_parity_check.dart` (needs ffmpeg).
library;

// ignore_for_file: avoid_print

import 'dart:io';
import 'dart:typed_data';

import 'package:tongcut_motion/tongcut_motion.dart';

const int _width = 64;
const int _height = 48;
const double _budgetMeanAbs = 20;

// Slice F: every primitive's alpha geometry is budgeted now
// (distance exact threshold, slice exact strip coverage).
// Pixelize/hblur/fadegrays sampling/desaturation are not
// alpha geometry and stay labelled in docs/PREVIEW_PARITY.md;
// their uniform-frame alpha is budgeted here.
const _approximations = <String>{};

Future<Uint8List> _xfadeFrame(String name, double p, bool blackFirst) async {
  final n = (p * 100).round();
  final first = blackFirst ? 'black' : 'white';
  final second = blackFirst ? 'white' : 'black';
  final result = await Process.run(
      'ffmpeg',
      [
        '-v',
        'error',
        '-f',
        'lavfi',
        '-i',
        'color=c=$first:s=${_width}x$_height:r=100:d=2',
        '-f',
        'lavfi',
        '-i',
        'color=c=$second:s=${_width}x$_height:r=100:d=2',
        '-filter_complex',
        '[0:v]format=yuv420p[a];[1:v]format=yuv420p[b];'
            '[a][b]xfade=transition=$name:duration=1:offset=0,'
            "select='eq(n\\,$n)'[v]",
        '-map',
        '[v]',
        '-frames:v',
        '1',
        '-f',
        'rawvideo',
        '-pix_fmt',
        'rgb24',
        '-',
      ],
      stdoutEncoding: null);
  if (result.exitCode != 0) {
    throw StateError('ffmpeg xfade $name failed: ${result.stderr}');
  }
  return result.stdout as Uint8List;
}

Future<void> main() async {
  var failures = 0;
  print('| Transition | Mean abs diff /255 | Max | Route |');
  print('|---|---|---|---|');
  for (final name in kXfadePrimitiveNames) {
    var sum = 0.0;
    var count = 0;
    var maxDiff = 0.0;
    for (final blackFirst in [true, false]) {
      for (final p in [0.25, 0.5, 0.75]) {
        final frame = await _xfadeFrame(name, p, blackFirst);
        final outgoing = blackFirst ? 0.0 : 255.0;
        final incoming = blackFirst ? 255.0 : 0.0;
        for (var y = 0; y < _height; y++) {
          for (var x = 0; x < _width; x++) {
            final sample = xfadePreviewAt(
              name,
              p,
              (x + 0.5) / _width,
              (y + 0.5) / _height,
              aspect: _width / _height,
              pixelX: x,
              pixelY: y,
              pixelWidth: _width,
              pixelHeight: _height,
              // Black<->white limited-YUV distance 219/255.
              colourDistance: 219 / 255,
            );
            final overlay = sample.overlayRgb == 0xFFFFFF ? 255.0 : 0.0;
            final model = sample.incomingAlpha * incoming +
                (1 - sample.incomingAlpha) *
                    (sample.overlayAlpha * overlay +
                        (1 - sample.overlayAlpha) * outgoing);
            final actual = frame[(y * _width + x) * 3].toDouble();
            final diff = (model - actual).abs();
            sum += diff;
            count++;
            if (diff > maxDiff) maxDiff = diff;
          }
        }
      }
    }
    final mean = sum / count;
    final approx = _approximations.contains(name);
    if (!approx && mean > _budgetMeanAbs) failures++;
    print(
      '| $name | ${mean.toStringAsFixed(3)} | '
      '${maxDiff.toStringAsFixed(0)} | '
      '${approx ? 'labelled approximation (recorded)' : 'alpha model'} |',
    );
  }
  print(
    failures == 0
        ? 'RESULT: PASS (alpha-modelled primitives within '
            '$_budgetMeanAbs/255 mean; approximations recorded)'
        : 'RESULT: FAIL ($failures primitive(s) over budget)',
  );
  exitCode = failures == 0 ? 0 : 1;
}
