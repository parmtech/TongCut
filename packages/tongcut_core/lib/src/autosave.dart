import 'dart:convert';

import 'format.dart';
import 'project.dart';

/// A serialized autosave snapshot: everything needed to recover a
/// project after a crash, with a checksum to detect a torn write.
///
/// Core owns the *model* only — where snapshots are stored (app support
/// dir, project bundle) is the platform layer's job. The checksum is
/// FNV-1a: corruption detection, not security.
class AutosaveSnapshot {
  /// Creates a snapshot. Prefer [AutosavePolicy.createSnapshot].
  const AutosaveSnapshot({
    required this.projectId,
    required this.revision,
    required this.savedAt,
    required this.payloadJson,
    required this.checksum,
  });

  /// Project this snapshot belongs to.
  final String projectId;

  /// Editor session revision at save time.
  final int revision;

  /// When the snapshot was taken (UTC).
  final DateTime savedAt;

  /// The full `.tongcut` JSON payload.
  final String payloadJson;

  /// FNV-1a 64-bit checksum of [payloadJson], hex-encoded.
  final String checksum;

  /// True when [payloadJson] still matches [checksum].
  bool get isIntact => checksumOf(payloadJson) == checksum;

  /// FNV-1a 64-bit checksum of [text], hex-encoded (16 chars).
  static String checksumOf(String text) {
    var hash = 0xcbf29ce484222325;
    for (final byte in utf8.encode(text)) {
      hash ^= byte;
      hash = (hash * 0x100000001b3) & 0xFFFFFFFFFFFFFFFF;
    }
    return hash.toRadixString(16).padLeft(16, '0');
  }

  /// Serializes the snapshot envelope (payload embedded as a string so
  /// the checksum covers exactly the bytes that will be re-parsed).
  String toJsonString() => jsonEncode({
        'kind': 'tongcut-autosave',
        'projectId': projectId,
        'revision': revision,
        'savedAt': savedAt.toUtc().toIso8601String(),
        'checksum': checksum,
        'payloadJson': payloadJson,
      });

  /// Parses [toJsonString] output. Throws [FormatException] on bad
  /// input or checksum mismatch (torn/corrupt write).
  factory AutosaveSnapshot.fromJsonString(String text) {
    final Object? decoded;
    try {
      decoded = jsonDecode(text);
    } on FormatException catch (error) {
      throw FormatException('Autosave is not valid JSON: ${error.message}');
    }
    if (decoded is! Map) {
      throw const FormatException('Autosave must be a JSON object');
    }
    final map = decoded.cast<String, Object?>();
    if (map['kind'] != 'tongcut-autosave') {
      throw const FormatException('Not a TongCut autosave snapshot');
    }
    final payload = map['payloadJson'];
    final checksum = map['checksum'];
    final savedAt = DateTime.tryParse('${map['savedAt']}');
    if (payload is! String || checksum is! String || savedAt == null) {
      throw const FormatException('Autosave snapshot is missing fields');
    }
    final snapshot = AutosaveSnapshot(
      projectId: '${map['projectId']}',
      revision: (map['revision'] as num?)?.toInt() ?? 0,
      savedAt: savedAt.toUtc(),
      payloadJson: payload,
      checksum: checksum,
    );
    if (!snapshot.isIntact) {
      throw const FormatException(
        'Autosave checksum mismatch: snapshot is corrupt, refusing '
        'to restore from it',
      );
    }
    return snapshot;
  }

  @override
  bool operator ==(Object other) =>
      other is AutosaveSnapshot &&
      other.projectId == projectId &&
      other.revision == revision &&
      other.savedAt == savedAt &&
      other.payloadJson == payloadJson &&
      other.checksum == checksum;

  @override
  int get hashCode =>
      Object.hash(projectId, revision, savedAt, payloadJson, checksum);

  @override
  String toString() => 'AutosaveSnapshot($projectId, rev $revision, $savedAt)';
}

/// When to autosave, and how snapshots are made/restored.
///
/// Policy: autosave on every change, debounced by [interval] — a burst
/// of edits (dragging) produces one write after the burst settles, and
/// a crash loses at most [interval] of work. The app layer owns the
/// timer and the file write; this class is the pure decision logic.
class AutosavePolicy {
  /// Creates a policy. [interval] defaults to 2 seconds.
  AutosavePolicy({
    this.interval = const Duration(seconds: 2),
    TongcutFormat? format,
  }) : format = format ?? TongcutFormat();

  /// Minimum quiet time after the last change before writing.
  final Duration interval;

  /// Format used to serialize snapshots.
  final TongcutFormat format;

  /// True when a snapshot should be written now: the project changed
  /// since [lastSavedRevision] and [interval] has passed since the
  /// last change at [lastChangeAt] (debounce), or no save exists yet.
  bool shouldAutosave({
    required int currentRevision,
    required int? lastSavedRevision,
    required DateTime now,
    required DateTime? lastChangeAt,
  }) {
    if (lastSavedRevision == currentRevision) return false;
    if (lastSavedRevision == null) return true;
    if (lastChangeAt == null) return true;
    return now.difference(lastChangeAt) >= interval;
  }

  /// Serializes [project] at [revision] into a snapshot stamped [now].
  AutosaveSnapshot createSnapshot(
    Project project, {
    required int revision,
    required DateTime now,
  }) {
    final payload = format.encodeToString(project, pretty: false);
    return AutosaveSnapshot(
      projectId: project.id,
      revision: revision,
      savedAt: now.toUtc(),
      payloadJson: payload,
      checksum: AutosaveSnapshot.checksumOf(payload),
    );
  }

  /// Restores the project from [snapshot]. Throws [FormatException]
  /// if the snapshot is corrupt or its payload is not a valid project.
  Project restore(AutosaveSnapshot snapshot) {
    if (!snapshot.isIntact) {
      throw const FormatException(
        'Autosave checksum mismatch: snapshot is corrupt, refusing '
        'to restore from it',
      );
    }
    return format.decodeString(snapshot.payloadJson);
  }

  /// True when [snapshot] is newer than the last explicit save at
  /// [lastExplicitSaveAt] — i.e. crash recovery should offer it.
  bool isRecoveryCandidate(
    AutosaveSnapshot snapshot, {
    required DateTime? lastExplicitSaveAt,
  }) {
    if (!snapshot.isIntact) return false;
    if (lastExplicitSaveAt == null) return true;
    return snapshot.savedAt.isAfter(lastExplicitSaveAt);
  }
}
