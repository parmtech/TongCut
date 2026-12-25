/// S12 `.cube` 3D LUT parser + validator -> FFmpeg `lut3d`.
///
/// Parses the Adobe/IRIDAS .cube format subset FFmpeg's `lut3d` accepts:
/// `TITLE`, `LUT_3D_SIZE`, `DOMAIN_MIN`, `DOMAIN_MAX` (and the legacy
/// `LUT_3D_INPUT_RANGE`), `#` comments, then size^3 RGB rows with the
/// red component varying fastest. 1D LUTs (`LUT_1D_SIZE`) are rejected
/// with an honest error: they need `lut1d`/haldclut handling, which is
/// out of scope here. Malformed input throws [CubeLutFormatException]
/// with the 1-based line number; nothing is silently repaired.
library;

import 'common.dart';

class CubeLutFormatException extends FormatException {
  CubeLutFormatException(String message, {this.line})
      : super(line == null ? message : 'line $line: $message');

  /// 1-based source line, when the error is tied to one.
  final int? line;
}

/// One LUT entry, components nominally 0..1 (values outside are kept
/// and reported in [CubeLut.warnings], as some film LUTs exceed range).
class LutEntry {
  const LutEntry(this.r, this.g, this.b);
  final double r;
  final double g;
  final double b;

  @override
  bool operator ==(Object other) =>
      other is LutEntry && other.r == r && other.g == g && other.b == b;

  @override
  int get hashCode => Object.hash(r, g, b);

  @override
  String toString() => '($r, $g, $b)';
}

enum LutInterpolation {
  nearest('nearest'),
  trilinear('trilinear'),
  tetrahedral('tetrahedral'),
  pyramid('pyramid'),
  prism('prism');

  const LutInterpolation(this.ffmpegName);
  final String ffmpegName;
}

class CubeLut {
  CubeLut._({
    required this.title,
    required this.size,
    required this.domainMin,
    required this.domainMax,
    required this.entries,
    required this.warnings,
  });

  /// Parses [source] (whole .cube file text). Throws
  /// [CubeLutFormatException] on any structural problem.
  factory CubeLut.parse(String source) {
    String? title;
    int? size;
    var domainMin = const LutEntry(0, 0, 0);
    var domainMax = const LutEntry(1, 1, 1);
    var sawDomainMin = false;
    var sawDomainMax = false;
    final entries = <LutEntry>[];
    final warnings = <String>[];
    var outOfRange = 0;

    final lines = source.split('\n');
    for (var index = 0; index < lines.length; index++) {
      final lineNumber = index + 1;
      var line = lines[index].trim();
      if (line.isEmpty || line.startsWith('#')) continue;
      // Trailing comments are not part of the spec, but common in the
      // wild after data rows; strip only when clearly separated.
      final hash = line.indexOf(' #');
      if (hash > 0) line = line.substring(0, hash).trim();

      final firstWord = line.split(RegExp(r'\s+')).first.toUpperCase();
      final isKeyword = RegExp(r'^[A-Z][A-Z0-9_]*$').hasMatch(firstWord) &&
          double.tryParse(firstWord) == null;

      if (!isKeyword) {
        // Data row.
        if (size == null) {
          throw CubeLutFormatException(
            'data row before LUT_3D_SIZE',
            line: lineNumber,
          );
        }
        final parts = line.split(RegExp(r'\s+'));
        if (parts.length != 3) {
          throw CubeLutFormatException(
            'data row must have exactly 3 values, got ${parts.length}: '
            '"$line"',
            line: lineNumber,
          );
        }
        final values = <double>[];
        for (final part in parts) {
          final value = double.tryParse(part);
          if (value == null || !value.isFinite) {
            throw CubeLutFormatException(
              'non-numeric LUT value "$part"',
              line: lineNumber,
            );
          }
          values.add(value);
          if (value < 0 || value > 1) outOfRange++;
        }
        entries.add(LutEntry(values[0], values[1], values[2]));
        continue;
      }

      if (entries.isNotEmpty) {
        throw CubeLutFormatException(
          'keyword $firstWord after LUT data has started',
          line: lineNumber,
        );
      }

      switch (firstWord) {
        case 'TITLE':
          final match = RegExp(r'^TITLE\s+"([^"]*)"\s*$', caseSensitive: false)
              .firstMatch(line);
          if (match == null) {
            throw CubeLutFormatException(
              'TITLE must be a quoted string',
              line: lineNumber,
            );
          }
          title = match.group(1);
        case 'LUT_3D_SIZE':
          if (size != null) {
            throw CubeLutFormatException(
              'duplicate LUT_3D_SIZE',
              line: lineNumber,
            );
          }
          final parts = line.split(RegExp(r'\s+'));
          final parsed = parts.length == 2 ? int.tryParse(parts[1]) : null;
          if (parsed == null) {
            throw CubeLutFormatException(
              'LUT_3D_SIZE must be a single integer',
              line: lineNumber,
            );
          }
          if (parsed < 2 || parsed > 256) {
            throw CubeLutFormatException(
              'LUT_3D_SIZE $parsed out of supported range 2..256',
              line: lineNumber,
            );
          }
          size = parsed;
        case 'LUT_1D_SIZE':
          throw CubeLutFormatException(
            '1D LUTs (LUT_1D_SIZE) are not supported by this parser; '
            'convert to a 3D .cube first',
            line: lineNumber,
          );
        case 'DOMAIN_MIN':
        case 'DOMAIN_MAX':
          final entry = _parseTriple(line, firstWord, lineNumber);
          if (firstWord == 'DOMAIN_MIN') {
            if (sawDomainMin) {
              throw CubeLutFormatException(
                'duplicate DOMAIN_MIN',
                line: lineNumber,
              );
            }
            sawDomainMin = true;
            domainMin = entry;
          } else {
            if (sawDomainMax) {
              throw CubeLutFormatException(
                'duplicate DOMAIN_MAX',
                line: lineNumber,
              );
            }
            sawDomainMax = true;
            domainMax = entry;
          }
        case 'LUT_3D_INPUT_RANGE':
          // Legacy: "LUT_3D_INPUT_RANGE min max" applied to all channels.
          final parts = line.split(RegExp(r'\s+'));
          final low = parts.length == 3 ? double.tryParse(parts[1]) : null;
          final high = parts.length == 3 ? double.tryParse(parts[2]) : null;
          if (low == null || high == null || high <= low) {
            throw CubeLutFormatException(
              'LUT_3D_INPUT_RANGE must be "min max" with max > min',
              line: lineNumber,
            );
          }
          domainMin = LutEntry(low, low, low);
          domainMax = LutEntry(high, high, high);
          sawDomainMin = true;
          sawDomainMax = true;
        default:
          throw CubeLutFormatException(
            'unknown keyword "$firstWord"',
            line: lineNumber,
          );
      }
    }

    if (size == null) {
      throw CubeLutFormatException('missing LUT_3D_SIZE');
    }
    final expected = size * size * size;
    if (entries.length != expected) {
      throw CubeLutFormatException(
        'LUT data count mismatch: size $size needs $expected rows, '
        'got ${entries.length}',
      );
    }
    if (domainMax.r <= domainMin.r ||
        domainMax.g <= domainMin.g ||
        domainMax.b <= domainMin.b) {
      throw CubeLutFormatException(
        'DOMAIN_MAX must exceed DOMAIN_MIN on every channel',
      );
    }
    if (outOfRange > 0) {
      warnings.add(
        '$outOfRange LUT component value(s) outside 0..1 '
        '(kept as-is; FFmpeg lut3d will clamp on output)',
      );
    }

    return CubeLut._(
      title: title,
      size: size,
      domainMin: domainMin,
      domainMax: domainMax,
      entries: List.unmodifiable(entries),
      warnings: List.unmodifiable(warnings),
    );
  }

  static LutEntry _parseTriple(String line, String keyword, int lineNumber) {
    final parts = line.split(RegExp(r'\s+'));
    if (parts.length != 4) {
      throw CubeLutFormatException(
        '$keyword must have exactly 3 values',
        line: lineNumber,
      );
    }
    final values = <double>[];
    for (final part in parts.skip(1)) {
      final value = double.tryParse(part);
      if (value == null || !value.isFinite) {
        throw CubeLutFormatException(
          'non-numeric $keyword value "$part"',
          line: lineNumber,
        );
      }
      values.add(value);
    }
    return LutEntry(values[0], values[1], values[2]);
  }

  final String? title;

  /// Entries per channel; total rows = size^3.
  final int size;
  final LutEntry domainMin;
  final LutEntry domainMax;

  /// Row-major with red varying fastest, as stored in the file.
  final List<LutEntry> entries;

  /// Non-fatal validation notes (e.g. out-of-range components).
  final List<String> warnings;

  /// True when every entry maps its lattice point to itself (within
  /// [epsilon]) under a 0..1 domain.
  bool isIdentity({double epsilon = 1e-6}) {
    if (domainMin != const LutEntry(0, 0, 0) ||
        domainMax != const LutEntry(1, 1, 1)) {
      return false;
    }
    for (var b = 0; b < size; b++) {
      for (var g = 0; g < size; g++) {
        for (var r = 0; r < size; r++) {
          final entry = entries[(b * size + g) * size + r];
          final step = 1 / (size - 1);
          if ((entry.r - r * step).abs() > epsilon ||
              (entry.g - g * step).abs() > epsilon ||
              (entry.b - b * step).abs() > epsilon) {
            return false;
          }
        }
      }
    }
    return true;
  }

  /// Trilinear reference sample. Input is mapped through the domain and
  /// clamped to the lattice. FFmpeg's default tetrahedral interpolation
  /// will differ slightly; pass [LutInterpolation.trilinear] to
  /// [toFfmpegFilter] when matching this reference matters.
  LutEntry sampleTrilinear(double r, double g, double b) {
    double axis(double value, double min, double max) =>
        clampDouble((value - min) / (max - min), 0, 1) * (size - 1);
    final x = axis(r, domainMin.r, domainMax.r);
    final y = axis(g, domainMin.g, domainMax.g);
    final z = axis(b, domainMin.b, domainMax.b);
    final x0 = x.floor().clamp(0, size - 2);
    final y0 = y.floor().clamp(0, size - 2);
    final z0 = z.floor().clamp(0, size - 2);
    final fx = x - x0;
    final fy = y - y0;
    final fz = z - z0;

    LutEntry at(int dx, int dy, int dz) =>
        entries[((z0 + dz) * size + (y0 + dy)) * size + (x0 + dx)];

    double mix(double a, double b, double t) => a + (b - a) * t;
    LutEntry mixEntry(LutEntry a, LutEntry b, double t) => LutEntry(
          mix(a.r, b.r, t),
          mix(a.g, b.g, t),
          mix(a.b, b.b, t),
        );

    final c00 = mixEntry(at(0, 0, 0), at(1, 0, 0), fx);
    final c10 = mixEntry(at(0, 1, 0), at(1, 1, 0), fx);
    final c01 = mixEntry(at(0, 0, 1), at(1, 0, 1), fx);
    final c11 = mixEntry(at(0, 1, 1), at(1, 1, 1), fx);
    return mixEntry(
      mixEntry(c00, c10, fy),
      mixEntry(c01, c11, fy),
      fz,
    );
  }

  /// `lut3d=file=<escaped>:interp=<mode>` for the LUT at [path].
  /// The file must exist at export time; this package does not embed it.
  static String ffmpegFilterForPath(
    String path, {
    LutInterpolation interpolation = LutInterpolation.tetrahedral,
  }) {
    if (path.isEmpty) {
      throw ArgumentError.value(path, 'path', 'must not be empty');
    }
    return 'lut3d=file=${escapeFilterValue(path)}'
        ':interp=${interpolation.ffmpegName}';
  }

  String toFfmpegFilter(
    String path, {
    LutInterpolation interpolation = LutInterpolation.tetrahedral,
  }) =>
      ffmpegFilterForPath(path, interpolation: interpolation);

  /// Filtergraph fragment applying the LUT at partial [intensity]
  /// (0..1), since `lut3d` itself has no opacity option:
  /// split, grade one copy, blend back with normal mode at [intensity]
  /// opacity. Labels are caller-chosen to avoid graph collisions.
  /// Approximation note: blending in gamma-encoded space, like most
  /// editors' LUT intensity, but not identical to a shader mix.
  static String ffmpegGraphWithIntensity({
    required String inputLabel,
    required String outputLabel,
    required String path,
    required double intensity,
    LutInterpolation interpolation = LutInterpolation.tetrahedral,
    String scratchPrefix = 'lut',
  }) {
    checkRange(intensity, 0, 1, 'intensity');
    if (intensity == 1) {
      return '[$inputLabel]${ffmpegFilterForPath(path, interpolation: interpolation)}'
          '[$outputLabel]';
    }
    if (intensity == 0) {
      return '[$inputLabel]null[$outputLabel]';
    }
    final graded = '${scratchPrefix}graded';
    final original = '${scratchPrefix}orig';
    return '[$inputLabel]split=2[$graded][$original];'
        '[$graded]${ffmpegFilterForPath(path, interpolation: interpolation)}'
        '[${scratchPrefix}out];'
        '[${scratchPrefix}out][$original]'
        'blend=all_mode=normal:all_opacity=${fmtNum(intensity)}'
        '[$outputLabel]';
  }
}
