/// Face-landmark abstraction (S15).
///
/// TongCut targets a 468-point face mesh (the widely used dense-mesh
/// size), but **no detection/landmark model is bundled in this package**
/// and none is chosen yet. A permissively licensed model (e.g. Apache-2.0
/// or MIT, with weights whose licence also permits commercial
/// redistribution inside the app) still has to be selected and reviewed
/// before the platform layer implements [FaceLandmarkProvider]. Until
/// then this file only defines the data contract and pure geometry over
/// landmark sets supplied by that future provider (or by tests).
///
/// Coordinates are normalised image space: `x`/`y` in `0.0..1.0` with
/// origin top-left, `z` a relative depth (smaller = closer) in roughly
/// the same scale as `x`. Providers must document any deviation.
library;

import 'dart:math' as math;

/// Number of points in the dense face mesh this layer is designed for.
const int faceLandmarkCount = 468;

/// One landmark in normalised image coordinates.
class LandmarkPoint {
  const LandmarkPoint(this.x, this.y, [this.z = 0]);

  final double x;
  final double y;
  final double z;

  bool get isFinite => x.isFinite && y.isFinite && z.isFinite;

  double distanceTo(LandmarkPoint other) {
    final dx = x - other.x;
    final dy = y - other.y;
    return math.sqrt(dx * dx + dy * dy);
  }

  @override
  bool operator ==(Object other) =>
      other is LandmarkPoint && x == other.x && y == other.y && z == other.z;

  @override
  int get hashCode => Object.hash(x, y, z);

  @override
  String toString() => 'LandmarkPoint($x, $y, $z)';
}

/// Axis-aligned box in normalised image coordinates.
class NormBox {
  const NormBox(this.left, this.top, this.right, this.bottom);

  final double left;
  final double top;
  final double right;
  final double bottom;

  double get width => right - left;
  double get height => bottom - top;
  double get centreX => (left + right) / 2;
  double get centreY => (top + bottom) / 2;

  bool contains(LandmarkPoint p) =>
      p.x >= left && p.x <= right && p.y >= top && p.y <= bottom;

  @override
  String toString() => 'NormBox($left, $top, $right, $bottom)';
}

/// Semantic face regions the beauty passes care about. The index ranges
/// for each region depend on the chosen model's topology, so they live
/// in [LandmarkTopology] rather than being hard-coded here.
enum FaceRegion {
  faceOval,
  leftEye,
  rightEye,
  leftBrow,
  rightBrow,
  nose,
  lipsOuter,
  lipsInner,
  leftCheek,
  rightCheek,
  jawline,
  forehead,
}

/// Semantic single-point anchors used by reshape/makeup passes.
enum FaceAnchor {
  noseTip,
  noseBridge,
  chinTip,
  foreheadCentre,
  leftEyeCentre,
  rightEyeCentre,
  leftMouthCorner,
  rightMouthCorner,
  upperLipCentre,
  lowerLipCentre,
  leftCheekbone,
  rightCheekbone,
  leftJawAngle,
  rightJawAngle,
}

/// Maps semantic regions/anchors to indices in a 468-point mesh.
///
/// The concrete mapping is topology-specific and must be filled in (and
/// verified against the model's documentation) when the landmark model
/// is chosen. [LandmarkTopology.unconfigured] is the honest placeholder:
/// it reports [isConfigured] false and any lookup throws, so no pass can
/// silently run against invented indices.
class LandmarkTopology {
  LandmarkTopology({
    required Map<FaceRegion, List<int>> regions,
    required Map<FaceAnchor, int> anchors,
  })  : regions = Map<FaceRegion, List<int>>.unmodifiable(regions),
        anchors = Map<FaceAnchor, int>.unmodifiable(anchors) {
    for (final entry in this.regions.entries) {
      for (final i in entry.value) {
        _checkIndex(entry.key.name, i);
      }
    }
    for (final entry in this.anchors.entries) {
      _checkIndex(entry.key.name, entry.value);
    }
  }

  const LandmarkTopology.unconfigured()
      : regions = const <FaceRegion, List<int>>{},
        anchors = const <FaceAnchor, int>{};

  static void _checkIndex(String where, int index) {
    if (index < 0 || index >= faceLandmarkCount) {
      throw ArgumentError.value(
          index, where, 'landmark index must be 0..${faceLandmarkCount - 1}');
    }
  }

  final Map<FaceRegion, List<int>> regions;
  final Map<FaceAnchor, int> anchors;

  bool get isConfigured => regions.isNotEmpty && anchors.isNotEmpty;

  List<int> regionIndices(FaceRegion region) {
    final indices = regions[region];
    if (indices == null) {
      throw StateError(
          'LandmarkTopology has no indices for ${region.name}; configure '
          'it for the chosen landmark model first.');
    }
    return indices;
  }

  int anchorIndex(FaceAnchor anchor) {
    final index = anchors[anchor];
    if (index == null) {
      throw StateError(
          'LandmarkTopology has no index for ${anchor.name}; configure '
          'it for the chosen landmark model first.');
    }
    return index;
  }
}

/// One detected face: exactly [faceLandmarkCount] points plus confidence.
class FaceLandmarkSet {
  FaceLandmarkSet({
    required List<LandmarkPoint> points,
    required this.confidence,
    this.trackingId,
  }) : points = List<LandmarkPoint>.unmodifiable(points) {
    if (this.points.length != faceLandmarkCount) {
      throw ArgumentError.value(this.points.length, 'points',
          'expected exactly $faceLandmarkCount landmarks');
    }
    if (confidence.isNaN || confidence < 0 || confidence > 1) {
      throw ArgumentError.value(confidence, 'confidence', 'must be 0.0..1.0');
    }
    for (var i = 0; i < this.points.length; i++) {
      if (!this.points[i].isFinite) {
        throw ArgumentError.value(
            this.points[i], 'points[$i]', 'landmark must be finite');
      }
    }
  }

  final List<LandmarkPoint> points;

  /// Detector confidence in `0.0..1.0`.
  final double confidence;

  /// Stable id across video frames when the provider tracks faces.
  final int? trackingId;

  LandmarkPoint operator [](int index) => points[index];

  List<LandmarkPoint> regionPoints(
          FaceRegion region, LandmarkTopology topology) =>
      topology.regionIndices(region).map((i) => points[i]).toList();

  LandmarkPoint anchor(FaceAnchor anchor, LandmarkTopology topology) =>
      points[topology.anchorIndex(anchor)];

  /// Tight bounding box over all points.
  NormBox get boundingBox {
    var left = points.first.x;
    var right = points.first.x;
    var top = points.first.y;
    var bottom = points.first.y;
    for (final p in points) {
      left = math.min(left, p.x);
      right = math.max(right, p.x);
      top = math.min(top, p.y);
      bottom = math.max(bottom, p.y);
    }
    return NormBox(left, top, right, bottom);
  }

  LandmarkPoint centroidOf(FaceRegion region, LandmarkTopology topology) {
    final pts = regionPoints(region, topology);
    if (pts.isEmpty) {
      throw StateError('region ${region.name} has no points');
    }
    var x = 0.0;
    var y = 0.0;
    var z = 0.0;
    for (final p in pts) {
      x += p.x;
      y += p.y;
      z += p.z;
    }
    return LandmarkPoint(x / pts.length, y / pts.length, z / pts.length);
  }

  /// Distance between eye centres; a scale reference for reshape passes.
  double interEyeDistance(LandmarkTopology topology) =>
      anchor(FaceAnchor.leftEyeCentre, topology)
          .distanceTo(anchor(FaceAnchor.rightEyeCentre, topology));
}

/// What the platform layer must supply. Implementations run a real
/// on-device model; this package ships none.
///
/// [frameRef] is an opaque platform handle (texture id, file path, …)
/// owned by the caller — deliberately not a byte buffer or any network
/// type, so frames never pass through this layer.
abstract interface class FaceLandmarkProvider {
  /// Topology of the model behind this provider.
  LandmarkTopology get topology;

  /// Detect faces in one frame. Returns an empty list when no face is
  /// found; never throws for "no face".
  Future<List<FaceLandmarkSet>> detect(Object frameRef);

  /// Release model resources.
  Future<void> dispose();
}

/// Requirements the eventual landmark model must meet. Recorded here so
/// the licence decision is explicit, not accidental.
class LandmarkModelRequirement {
  const LandmarkModelRequirement({
    required this.pointCount,
    required this.licenceMustBePermissive,
    required this.weightsRedistributionAllowed,
    required this.runsFullyOnDevice,
    required this.notes,
  });

  final int pointCount;

  /// Apache-2.0 / MIT / BSD class only; no copyleft, no non-commercial,
  /// no "research only" weights.
  final bool licenceMustBePermissive;

  /// The app ships the weights, so redistribution inside a commercial
  /// binary must be allowed by the weights' own licence, not just code.
  final bool weightsRedistributionAllowed;

  final bool runsFullyOnDevice;
  final String notes;
}

/// The standing requirement until a model is chosen and reviewed.
const LandmarkModelRequirement landmarkModelRequirement =
    LandmarkModelRequirement(
  pointCount: faceLandmarkCount,
  licenceMustBePermissive: true,
  weightsRedistributionAllowed: true,
  runsFullyOnDevice: true,
  notes: 'MODEL NOT CHOSEN: pick a permissively licensed 468-point '
      'landmark model, verify code AND weights licences, then fill in '
      'LandmarkTopology from its documented topology. No model is '
      'bundled with this package.',
);
