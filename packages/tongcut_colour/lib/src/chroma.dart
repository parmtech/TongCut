/// S13 chroma key -> FFmpeg `chromakey` + `despill`.
///
/// `chromakey` works in YUV and writes alpha; the chain therefore
/// starts from / converts to an alpha format (`yuva420p`).
/// Approximation: FFmpeg's similarity/blend metric is its own YUV
/// distance, not a GPU shader's; edge quality will differ from preview.
/// Parity NOT RUN (needs device + real green-screen footage).
library;

import 'common.dart';

enum SpillType {
  /// Derive from the key colour (green- or blue-dominant).
  auto,
  green,
  blue,

  /// No despill even when spill amount > 0 (explicit opt-out).
  none,
}

class ChromaKey {
  ChromaKey({
    required this.keyColor,
    double similarity = 0.1,
    double blend = 0.1,
    double spill = 0.5,
    this.spillType = SpillType.auto,
    double spillExpand = 0,
  })  : similarity = checkRange(similarity, 0.00001, 1, 'similarity'),
        blend = checkRange(blend, 0, 1, 'blend'),
        spill = checkRange(spill, 0, 1, 'spill'),
        spillExpand = checkRange(spillExpand, 0, 1, 'spillExpand');

  factory ChromaKey.fromJson(Map<String, Object?> json) {
    final colour = json['keyColor'];
    if (colour is! Map<String, Object?>) {
      throw const FormatException('keyColor must be an {r,g,b} object');
    }
    final spillTypeName = json['spillType'];
    final spillType = SpillType.values.firstWhere(
      (value) => value.name == spillTypeName,
      orElse: () => spillTypeName == null
          ? SpillType.auto
          : throw FormatException('unknown spillType "$spillTypeName"'),
    );
    return ChromaKey(
      keyColor: RgbColor.fromJson(colour),
      similarity: jsonDouble(json, 'similarity', 0.00001, 1, fallback: 0.1),
      blend: jsonDouble(json, 'blend', 0, 1, fallback: 0.1),
      spill: jsonDouble(json, 'spill', 0, 1, fallback: 0.5),
      spillType: spillType,
      spillExpand: jsonDouble(json, 'spillExpand', 0, 1, fallback: 0),
    );
  }

  final RgbColor keyColor;

  /// How close a colour must be to the key to become transparent
  /// (FFmpeg `similarity`, 0.00001..1). Higher keys more.
  final double similarity;

  /// Edge softness (FFmpeg `blend`, 0..1).
  final double blend;

  /// Despill strength 0..1 -> `despill=mix`. 0 disables despill.
  final double spill;
  final SpillType spillType;

  /// `despill=expand` 0..1 (grows the spill map).
  final double spillExpand;

  /// Resolved despill screen type, or null when despill cannot run
  /// (spill requested but key colour is neither green- nor
  /// blue-dominant under [SpillType.auto], or type is [SpillType.none]).
  SpillType? get resolvedSpillType {
    switch (spillType) {
      case SpillType.green:
      case SpillType.blue:
        return spillType;
      case SpillType.none:
        return null;
      case SpillType.auto:
        if (keyColor.g > keyColor.r && keyColor.g > keyColor.b) {
          return SpillType.green;
        }
        if (keyColor.b > keyColor.r && keyColor.b > keyColor.g) {
          return SpillType.blue;
        }
        return null;
    }
  }

  Map<String, Object?> toJson() => {
        'keyColor': keyColor.toJson(),
        'similarity': similarity,
        'blend': blend,
        'spill': spill,
        'spillType': spillType.name,
        'spillExpand': spillExpand,
      };

  /// Ordered filters: format, chromakey, then despill when applicable.
  /// Throws [StateError] if spill > 0 but no despill type resolves —
  /// silently dropping a requested spill cleanup would be a lie; set
  /// spillType explicitly or spill to 0.
  List<String> toFfmpegFilters() {
    final filters = <String>[
      'format=yuva420p',
      'chromakey=color=${keyColor.ffmpegHex}'
          ':similarity=${fmtNum(similarity)}'
          ':blend=${fmtNum(blend)}',
    ];
    if (spill > 0) {
      final resolved = resolvedSpillType;
      if (resolved == null) {
        throw StateError(
          'spill=$spill requested but key colour $keyColor is neither '
          'green- nor blue-dominant; set spillType explicitly or '
          'spill to 0',
        );
      }
      filters.add(
        'despill=type=${resolved.name}'
        ':mix=${fmtNum(spill)}'
        ':expand=${fmtNum(spillExpand)}',
      );
    }
    return filters;
  }

  String toFilterChain() => toFfmpegFilters().join(',');

  @override
  bool operator ==(Object other) =>
      other is ChromaKey &&
      other.keyColor == keyColor &&
      other.similarity == similarity &&
      other.blend == blend &&
      other.spill == spill &&
      other.spillType == spillType &&
      other.spillExpand == spillExpand;

  @override
  int get hashCode =>
      Object.hash(keyColor, similarity, blend, spill, spillType, spillExpand);
}
