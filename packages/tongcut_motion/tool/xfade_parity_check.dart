/// Shaped-transition preview parity (slice A): the Dart
/// [xfadePreviewAt] alpha/overlay model vs FFmpeg `xfade` on
/// synthetic black->white and white->black frames (64x48,
/// yuv420p like the export canvas, progress 0.25/0.5/0.75).
///
/// Uniform frames isolate the alpha/overlay geometry (sampling
/// offsets do not change uniform colours). Stated budget for
/// alpha-modelled primitives: mean abs diff <= 20/255 averaged
/// over both directions and three progress points. Slice F:
/// all primitives gate (distance/slice alpha exact models).
/// Slice H adds sampling cases on coordinate frames (A=B
/// x/y gradient): slice identity sampling, squeeze/zoomin
/// outgoing scale, fadegrays two-sided desaturation
/// (red->blue), and pixelize integer-cell box average
/// (cell phase labelled). Device execution NOT RUN.
///
/// Usage: `dart tool/xfade_parity_check.dart` (needs ffmpeg).
library;

// ignore_for_file: avoid_print

import 'dart:io';
import 'dart:math' as math;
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

/// Slice H sampling cases: raw coordinate/colour frames through
/// xfade, compared with the Dart sampling model (outgoing
/// scale, fadegrays side factors, pixelize cells, slice
/// identity). Returns the number of budget failures.
Future<int> _samplingCases() async {
  var failures = 0;
  final tmp = await Directory.systemTemp.createTemp('xfade_parity_');
  try {
    Uint8List coordFrame() {
      final bytes = Uint8List(_width * _height * 3);
      for (var y = 0; y < _height; y++) {
        for (var x = 0; x < _width; x++) {
          final i = (y * _width + x) * 3;
          bytes[i] = x * 4;
          bytes[i + 1] = y * 5;
          bytes[i + 2] = 128;
        }
      }
      return bytes;
    }

    Uint8List solidFrame(int r, int g, int b) {
      final bytes = Uint8List(_width * _height * 3);
      for (var i = 0; i < bytes.length; i += 3) {
        bytes[i] = r;
        bytes[i + 1] = g;
        bytes[i + 2] = b;
      }
      return bytes;
    }

    Future<Uint8List> rawXfade(
        String name, double p, Uint8List a, Uint8List b) async {
      final fileA = File('${tmp.path}/a.raw');
      final fileB = File('${tmp.path}/b.raw');
      // 40 repeated frames at 20fps; frame n is progress n/20
      // of the 1s xfade.
      await fileA.writeAsBytes(
          Uint8List.fromList([for (var i = 0; i < 40; i++) ...a]));
      await fileB.writeAsBytes(
          Uint8List.fromList([for (var i = 0; i < 40; i++) ...b]));
      final n = (p * 20).round();
      final result = await Process.run(
          'ffmpeg',
          [
            '-v',
            'error',
            '-f',
            'rawvideo',
            '-pix_fmt',
            'rgb24',
            '-s',
            '${_width}x$_height',
            '-r',
            '20',
            '-i',
            fileA.path,
            '-f',
            'rawvideo',
            '-pix_fmt',
            'rgb24',
            '-s',
            '${_width}x$_height',
            '-r',
            '20',
            '-i',
            fileB.path,
            '-filter_complex',
            '[0:v][1:v]xfade=transition=$name:duration=1:offset=0,'
                "select='eq(n\\,$n)',format=rgb24[v]",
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

    void report(
        String name, double mean, double maxDiff, double budget, String route) {
      if (mean > budget) failures++;
      print('| $name | ${mean.toStringAsFixed(3)} | '
          '${maxDiff.toStringAsFixed(0)} | $route (budget $budget) |');
    }

    ({double mean, double max}) compare(
        Uint8List actual, List<double> Function(int x, int y) model) {
      var sum = 0.0;
      var maxDiff = 0.0;
      for (var y = 0; y < _height; y++) {
        for (var x = 0; x < _width; x++) {
          final m = model(x, y);
          for (var c = 0; c < 3; c++) {
            final d = (m[c] - actual[(y * _width + x) * 3 + c]).abs();
            sum += d;
            maxDiff = math.max(maxDiff, d);
          }
        }
      }
      return (mean: sum / (_width * _height * 3), max: maxDiff);
    }

    final coord = coordFrame();
    List<double> coordAt(double u, double v) => [
          (u.clamp(0.0, 1.0) * (_width - 1)).round() * 4.0,
          (v.clamp(0.0, 1.0) * (_height - 1)).round() * 5.0,
          128,
        ];

    // Slice identity sampling: A=B coordinate frame must come
    // through pixel-identical (no within-strip offset).
    for (final name in ['hlslice', 'hrslice', 'vuslice', 'vdslice']) {
      var worst = (mean: 0.0, max: 0.0);
      for (final p in [0.25, 0.5, 0.75]) {
        final frame = await rawXfade(name, p, coord, coord);
        final d = compare(
            frame, (x, y) => coordAt(x / (_width - 1), y / (_height - 1)));
        if (d.mean > worst.mean) worst = d;
      }
      report('$name sampling identity', worst.mean, worst.max, 1,
          'slice H coordinate frame');
    }

    // Squeeze/zoomin outgoing scale (A=B coordinate frame;
    // model composites scaled outgoing under the incoming
    // alpha/scale terms).
    for (final name in ['squeezeh', 'squeezev', 'zoomin']) {
      var sum = 0.0;
      var maxDiff = 0.0;
      for (final p in [0.25, 0.5, 0.75]) {
        final frame = await rawXfade(name, p, coord, coord);
        final d = compare(frame, (x, y) {
          final u = (x + 0.5) / _width;
          final v = (y + 0.5) / _height;
          final sample = xfadePreviewAt(name, p, u, v,
              aspect: _width / _height,
              pixelX: x,
              pixelY: y,
              pixelWidth: _width,
              pixelHeight: _height);
          final out = coordAt(
            0.5 + (u - 0.5) / sample.outgoingScaleX,
            0.5 + (v - 0.5) / sample.outgoingScaleY,
          );
          final inc = coordAt(
            0.5 + (u - 0.5) / sample.incomingScale,
            0.5 + (v - 0.5) / sample.incomingScale,
          );
          return [
            for (var c = 0; c < 3; c++)
              sample.incomingAlpha * inc[c] +
                  (1 - sample.incomingAlpha) * out[c],
          ];
        });
        sum += d.mean;
        maxDiff = math.max(maxDiff, d.max);
      }
      report('$name outgoing scale', sum / 3, maxDiff, 6,
          'slice H coordinate frame');
    }

    // Fadegrays two-sided desaturation, red -> blue.
    {
      var sum = 0.0;
      var maxDiff = 0.0;
      // FFmpeg fadegrays desaturates toward the channel
      // average (slice H: all primaries grey to 85), not luma.
      List<double> desat(List<double> rgb, double f) {
        final avg = (rgb[0] + rgb[1] + rgb[2]) / 3;
        return [for (final c in rgb) avg + f * (c - avg)];
      }

      for (final p in [0.1, 0.3, 0.5, 0.7, 0.9]) {
        final frame = await rawXfade(
            'fadegrays', p, solidFrame(255, 0, 0), solidFrame(0, 0, 255));
        final sample = xfadePreviewAt('fadegrays', p, 0.5, 0.5);
        final out = desat([255, 0, 0], sample.outgoingDesaturationFactor);
        final inc = desat([0, 0, 255], sample.desaturationFactor);
        final d = compare(
            frame,
            (x, y) => [
                  for (var c = 0; c < 3; c++) (1 - p) * out[c] + p * inc[c],
                ]);
        sum += d.mean;
        maxDiff = math.max(maxDiff, d.max);
      }
      report('fadegrays two-sided desat', sum / 5, maxDiff, 6,
          'slice H red->blue');
    }

    // Pixelize integer-cell box average (A=B coordinate
    // frame; cell phase of FFmpeg's scaler is labelled, so
    // the budget is looser than the exact cases).
    {
      var sum = 0.0;
      var maxDiff = 0.0;
      for (final p in [0.25, 0.5, 0.75]) {
        final frame = await rawXfade('pixelize', p, coord, coord);
        final cellsX = pixelizeCellCount(_width.toDouble(), p);
        final cellsY = pixelizeCellCount(_height.toDouble(), p);
        double cellMean(int cell, int cells, int size, int step) {
          final start = cell * size ~/ cells;
          final end = math.max(start + 1, (cell + 1) * size ~/ cells);
          var total = 0.0;
          for (var i = start; i < end; i++) {
            total += i * step;
          }
          return total / (end - start);
        }

        final d = compare(
            frame,
            (x, y) => [
                  cellMean(x * cellsX ~/ _width, cellsX, _width, 4),
                  cellMean(y * cellsY ~/ _height, cellsY, _height, 5),
                  128,
                ]);
        sum += d.mean;
        maxDiff = math.max(maxDiff, d.max);
      }
      report('pixelize cell box average', sum / 3, maxDiff, 12,
          'slice H coordinate frame, cell phase labelled');
    }
  } finally {
    await tmp.delete(recursive: true);
  }
  return failures;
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
  failures += await _samplingCases();
  print(
    failures == 0
        ? 'RESULT: PASS (alpha-modelled primitives within '
            '$_budgetMeanAbs/255 mean; approximations recorded)'
        : 'RESULT: FAIL ($failures primitive(s) over budget)',
  );
  exitCode = failures == 0 ? 0 : 1;
}
