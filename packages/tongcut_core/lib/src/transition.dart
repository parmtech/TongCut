import 'equality.dart';
import 'json_helpers.dart';

/// Built-in transition kinds (TongCut's own library; rendering lives in
/// the render package, this is the model placeholder only).
enum TransitionKind {
  /// Hard cut. Duration must be zero; stored only when explicit.
  cut,
  fade,
  dissolve,
  dipToBlack,
  dipToWhite,
  slide,
  wipe,
  zoom,
  blur,
}

/// A transition between two adjacent clips on the same track.
///
/// Placeholder model for slice S2: it records *what* transition the user
/// picked and for how long; shader/filtergraph rendering arrives with
/// the render slice. [params] is a JSON-safe bag for kind-specific
/// options (direction, softness, ...) owned by that later slice.
class Transition {
  /// Creates a transition. [duration] must be > 0 unless [kind] is
  /// [TransitionKind.cut], where it must be zero.
  Transition({
    required this.id,
    required this.fromClipId,
    required this.toClipId,
    this.kind = TransitionKind.fade,
    this.duration = const Duration(milliseconds: 500),
    Map<String, Object?> params = const {},
  }) : params = Map.unmodifiable(params) {
    if (id.isEmpty) throw ArgumentError.value(id, 'id', 'Must not be empty');
    if (fromClipId == toClipId) {
      throw ArgumentError('Transition from/to clip must differ ($fromClipId)');
    }
    if (kind == TransitionKind.cut) {
      if (duration != Duration.zero) {
        throw ArgumentError('A cut transition must have zero duration');
      }
    } else if (duration <= Duration.zero) {
      throw ArgumentError.value(duration, 'duration', 'Must be > 0');
    }
  }

  /// Unique within the project.
  final String id;

  /// Clip before the cut.
  final String fromClipId;

  /// Clip after the cut.
  final String toClipId;

  /// Which transition effect.
  final TransitionKind kind;

  /// How long the blend lasts, centred on the cut by the renderer.
  final Duration duration;

  /// JSON-safe kind-specific options. Unmodifiable.
  final Map<String, Object?> params;

  /// Returns a copy with the given fields replaced.
  Transition copyWith({
    String? id,
    String? fromClipId,
    String? toClipId,
    TransitionKind? kind,
    Duration? duration,
    Map<String, Object?>? params,
  }) {
    return Transition(
      id: id ?? this.id,
      fromClipId: fromClipId ?? this.fromClipId,
      toClipId: toClipId ?? this.toClipId,
      kind: kind ?? this.kind,
      duration: duration ?? this.duration,
      params: params ?? this.params,
    );
  }

  /// Serializes to the `.tongcut` JSON shape (schema v1).
  Map<String, Object?> toJson() => {
        'id': id,
        'fromClipId': fromClipId,
        'toClipId': toClipId,
        'kind': kind.name,
        'durationUs': duration.inMicroseconds,
        'params': params,
      };

  /// Parses [toJson] output. Throws [FormatException] on bad input.
  factory Transition.fromJson(Map<String, Object?> json) {
    return Transition(
      id: asString(json['id'], 'transition.id'),
      fromClipId: asString(json['fromClipId'], 'transition.fromClipId'),
      toClipId: asString(json['toClipId'], 'transition.toClipId'),
      kind: asEnum(TransitionKind.values, json['kind'], 'transition.kind'),
      duration: asDuration(json['durationUs'], 'transition.durationUs'),
      params: json['params'] == null
          ? const {}
          : asMap(json['params'], 'transition.params'),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is Transition &&
      other.id == id &&
      other.fromClipId == fromClipId &&
      other.toClipId == toClipId &&
      other.kind == kind &&
      other.duration == duration &&
      mapEquals(other.params, params);

  @override
  int get hashCode => Object.hash(
        id,
        fromClipId,
        toClipId,
        kind,
        duration,
        deepHash(params),
      );

  @override
  String toString() =>
      'Transition($id, ${kind.name}, $fromClipId -> $toClipId, '
      '${duration.inMilliseconds}ms)';
}
