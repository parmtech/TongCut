/// Sticker layer model (image / animated image / emoji stickers).
///
/// Model only in S9: decoding, GPU compositing and any sticker asset
/// library are platform-layer work and NOT RUN here.
library;

import 'model.dart';

enum StickerKind { image, animatedImage, emoji }

/// A timed sticker overlay. Image stickers reference an asset by
/// [assetRef] (app asset path, imported file path, or content URI — the
/// platform layer resolves it); emoji stickers carry [emojiText].
/// Position/scale/rotation mirror [TextLayer] conventions.
class StickerLayer {
  StickerLayer({
    required String id,
    required this.kind,
    required this.start,
    required this.end,
    this.assetRef,
    this.emojiText,
    this.positionX = 0.5,
    this.positionY = 0.5,
    this.scale = 1.0,
    this.rotationDeg = 0,
    this.opacity = 1.0,
    this.flipHorizontal = false,
    this.flipVertical = false,
    TextAnimation? animationIn,
    TextAnimation? animationOut,
  })  : id = checkId('id', id),
        animationIn = animationIn ?? TextAnimation.none,
        animationOut = animationOut ?? TextAnimation.none {
    checkTimeRange('sticker layer', start, end);
    checkRange('positionX', positionX, 0, 1);
    checkRange('positionY', positionY, 0, 1);
    checkPositive('scale', scale);
    checkRange('opacity', opacity, 0, 1);
    if (!rotationDeg.isFinite) {
      throw ArgumentError.value(rotationDeg, 'rotationDeg', 'must be finite');
    }
    switch (kind) {
      case StickerKind.image:
      case StickerKind.animatedImage:
        if (assetRef == null || assetRef!.trim().isEmpty) {
          throw ArgumentError('image stickers require a non-empty assetRef');
        }
        if (emojiText != null) {
          throw ArgumentError('image stickers must not set emojiText');
        }
      case StickerKind.emoji:
        if (emojiText == null || emojiText!.trim().isEmpty) {
          throw ArgumentError('emoji stickers require non-empty emojiText');
        }
        if (assetRef != null) {
          throw ArgumentError('emoji stickers must not set assetRef');
        }
    }
    final animTotal = this.animationIn.duration + this.animationOut.duration;
    if (animTotal > duration) {
      throw ArgumentError(
        'animation in+out (${animTotal.inMilliseconds}ms) exceeds layer '
        'duration (${duration.inMilliseconds}ms)',
      );
    }
  }

  factory StickerLayer.fromJson(Map<String, Object?> json) {
    final kindName = json['kind'] as String?;
    final kind = StickerKind.values.where((k) => k.name == kindName);
    if (kind.isEmpty) {
      throw FormatException('unknown sticker kind: $kindName');
    }
    TextAnimation? anim(Object? value) => value == null
        ? null
        : TextAnimation.fromJson((value as Map).cast<String, Object?>());
    return StickerLayer(
      id: json['id'] as String? ?? '',
      kind: kind.first,
      start: Duration(milliseconds: (json['startMs'] as num?)?.toInt() ?? 0),
      end: Duration(milliseconds: (json['endMs'] as num?)?.toInt() ?? 0),
      assetRef: json['assetRef'] as String?,
      emojiText: json['emojiText'] as String?,
      positionX: (json['positionX'] as num?)?.toDouble() ?? 0.5,
      positionY: (json['positionY'] as num?)?.toDouble() ?? 0.5,
      scale: (json['scale'] as num?)?.toDouble() ?? 1.0,
      rotationDeg: (json['rotationDeg'] as num?)?.toDouble() ?? 0,
      opacity: (json['opacity'] as num?)?.toDouble() ?? 1.0,
      flipHorizontal: json['flipHorizontal'] as bool? ?? false,
      flipVertical: json['flipVertical'] as bool? ?? false,
      animationIn: anim(json['animationIn']),
      animationOut: anim(json['animationOut']),
    );
  }

  final String id;
  final StickerKind kind;
  final Duration start;

  /// Exclusive end time.
  final Duration end;
  final String? assetRef;
  final String? emojiText;

  /// Anchor (centre) as a fraction of canvas width/height, 0..1.
  final double positionX;
  final double positionY;

  /// Size multiplier relative to the sticker's default size.
  final double scale;
  final double rotationDeg;
  final double opacity;
  final bool flipHorizontal;
  final bool flipVertical;
  final TextAnimation animationIn;
  final TextAnimation animationOut;

  Duration get duration => end - start;
  bool isActiveAt(Duration time) => time >= start && time < end;

  Map<String, Object?> toJson() => {
        'id': id,
        'kind': kind.name,
        'startMs': start.inMilliseconds,
        'endMs': end.inMilliseconds,
        if (assetRef != null) 'assetRef': assetRef,
        if (emojiText != null) 'emojiText': emojiText,
        'positionX': positionX,
        'positionY': positionY,
        'scale': scale,
        'rotationDeg': rotationDeg,
        'opacity': opacity,
        'flipHorizontal': flipHorizontal,
        'flipVertical': flipVertical,
        'animationIn': animationIn.toJson(),
        'animationOut': animationOut.toJson(),
      };

  @override
  bool operator ==(Object other) =>
      other is StickerLayer &&
      other.id == id &&
      other.kind == kind &&
      other.start == start &&
      other.end == end &&
      other.assetRef == assetRef &&
      other.emojiText == emojiText &&
      other.positionX == positionX &&
      other.positionY == positionY &&
      other.scale == scale &&
      other.rotationDeg == rotationDeg &&
      other.opacity == opacity &&
      other.flipHorizontal == flipHorizontal &&
      other.flipVertical == flipVertical &&
      other.animationIn == animationIn &&
      other.animationOut == animationOut;

  @override
  int get hashCode => Object.hashAll([
        id,
        kind,
        start,
        end,
        assetRef,
        emojiText,
        positionX,
        positionY,
        scale,
        rotationDeg,
        opacity,
        flipHorizontal,
        flipVertical,
        animationIn,
        animationOut,
      ]);

  @override
  String toString() => 'StickerLayer($id, ${kind.name}, $start..$end)';
}
