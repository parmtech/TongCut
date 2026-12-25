/// Shared value types and FFmpeg filter-string helpers.
library;

import 'dart:math' as math;

/// Formats a double for an FFmpeg filter argument: fixed 4 decimals,
/// trailing zeros trimmed, `-0` normalised to `0`.
String fmtNum(double value) {
  if (!value.isFinite) {
    throw ArgumentError.value(value, 'value', 'must be finite');
  }
  var text = value.toStringAsFixed(4);
  if (text.contains('.')) {
    text = text.replaceAll(RegExp(r'0+$'), '').replaceAll(RegExp(r'\.$'), '');
  }
  return text == '-0' ? '0' : text;
}

/// Validates [value] is finite and inside [min]..[max]; returns it.
double checkRange(double value, double min, double max, String name) {
  if (!value.isFinite || value < min || value > max) {
    throw ArgumentError.value(value, name, 'must be in $min..$max');
  }
  return value;
}

double clampDouble(double value, double min, double max) =>
    math.min(max, math.max(min, value));

/// Escapes a raw value (e.g. a file path) for use inside an FFmpeg
/// filtergraph argument. Backslash-escapes the filtergraph specials
/// `\ ' : , ; [ ]`.
String escapeFilterValue(String value) {
  final buffer = StringBuffer();
  for (final char in value.split('')) {
    if (r"'\:,;[]".contains(char)) buffer.write(r'\');
    buffer.write(char);
  }
  return buffer.toString();
}

/// An 8-bit RGB colour.
class RgbColor {
  const RgbColor(this.r, this.g, this.b);

  factory RgbColor.fromHex(String hex) {
    final match = RegExp(r'^#?([0-9a-fA-F]{6})$').firstMatch(hex.trim());
    if (match == null) {
      throw FormatException('expected RRGGBB hex colour', hex);
    }
    final value = int.parse(match.group(1)!, radix: 16);
    return RgbColor((value >> 16) & 0xff, (value >> 8) & 0xff, value & 0xff);
  }

  factory RgbColor.fromJson(Map<String, Object?> json) {
    int channel(String key) {
      final value = json[key];
      if (value is! int || value < 0 || value > 255) {
        throw FormatException('RgbColor.$key must be an int in 0..255');
      }
      return value;
    }

    return RgbColor(channel('r'), channel('g'), channel('b'));
  }

  final int r;
  final int g;
  final int b;

  /// `0xRRGGBB`, the form FFmpeg colour options accept.
  String get ffmpegHex => '0x${r.toRadixString(16).padLeft(2, '0')}'
      '${g.toRadixString(16).padLeft(2, '0')}'
      '${b.toRadixString(16).padLeft(2, '0')}';

  Map<String, Object?> toJson() => {'r': r, 'g': g, 'b': b};

  @override
  bool operator ==(Object other) =>
      other is RgbColor && other.r == r && other.g == g && other.b == b;

  @override
  int get hashCode => Object.hash(r, g, b);

  @override
  String toString() => 'RgbColor($r, $g, $b)';
}

/// Reads a required double field from [json] (int accepted), range-checked.
double jsonDouble(
  Map<String, Object?> json,
  String key,
  double min,
  double max, {
  double? fallback,
}) {
  final value = json[key];
  if (value == null && fallback != null) return fallback;
  if (value is! num) {
    throw FormatException('field "$key" must be a number, got $value');
  }
  return checkRange(value.toDouble(), min, max, key);
}
