import 'dart:convert';

import 'project.dart';

/// One schema migration step: transforms a decoded `.tongcut` envelope
/// at version N into version N+1. Migrations must be pure and total for
/// every file the older version could write.
typedef TongcutMigration = Map<String, Object?> Function(
  Map<String, Object?> envelope,
);

/// The `.tongcut` project format: a versioned JSON envelope around the
/// project body.
///
/// ```json
/// {
///   "format": "tongcut",
///   "schemaVersion": 1,
///   "app": "TongCut",
///   "project": { ... }
/// }
/// ```
///
/// Rules that keep old projects opening forever:
/// - Readers accept every schema version <= [currentSchemaVersion],
///   migrating step by step through [migrations].
/// - A file from a *newer* schema fails loudly ([FormatException]) —
///   never a half-loaded project.
/// - Every future schema bump ships its migration in the same change,
///   with a round-trip test from a frozen old-version fixture.
class TongcutFormat {
  /// Creates a format reader/writer. Extra [migrations] (keyed by the
  /// version they upgrade *from*) are merged over the built-ins; this is
  /// the hook future schema versions — and tests — use.
  TongcutFormat({Map<int, TongcutMigration> migrations = const {}})
      : migrations = Map.unmodifiable({
          ...builtInMigrations,
          ...migrations,
        });

  /// Schema version this build writes.
  static const int currentSchemaVersion = 1;

  /// Value of the envelope `format` field.
  static const String formatName = 'tongcut';

  /// Migrations shipped with the core, keyed by source version.
  ///
  /// v0 was the pre-release shape: no envelope, project fields at the
  /// top level, canvas/fps optional. The migration wraps it and fills
  /// defaults so v1 parsing can stay strict.
  static final Map<int, TongcutMigration> builtInMigrations = {
    0: _migrateV0ToV1,
  };

  /// All migrations available to this reader, by source version.
  final Map<int, TongcutMigration> migrations;

  static Map<String, Object?> _migrateV0ToV1(
    Map<String, Object?> envelope,
  ) {
    final project = Map<String, Object?>.from(
      (envelope['project'] as Map?)?.cast<String, Object?>() ?? envelope,
    );
    project.putIfAbsent(
      'canvas',
      () => {'width': 1080, 'height': 1920, 'ratio': 'vertical9x16'},
    );
    project.putIfAbsent('fps', () => 30);
    project.putIfAbsent('mediaAssets', () => <Object?>[]);
    final now = DateTime.utc(2026).toIso8601String();
    project.putIfAbsent('createdAt', () => now);
    project.putIfAbsent('modifiedAt', () => now);
    return {
      'format': formatName,
      'schemaVersion': 1,
      'app': 'TongCut',
      'project': project,
    };
  }

  /// Encodes [project] as a schema-v1 envelope map.
  Map<String, Object?> encode(Project project) => {
        'format': formatName,
        'schemaVersion': currentSchemaVersion,
        'app': 'TongCut',
        'project': project.toJson(),
      };

  /// Encodes [project] as JSON text (pretty-printed by default so
  /// project files stay diffable and hand-inspectable).
  String encodeToString(Project project, {bool pretty = true}) {
    final envelope = encode(project);
    return pretty
        ? const JsonEncoder.withIndent('  ').convert(envelope)
        : jsonEncode(envelope);
  }

  /// The schema version of a decoded envelope.
  ///
  /// A missing `schemaVersion` with project fields at the top level is
  /// the v0 pre-release shape. Anything unrecognizable throws.
  int schemaVersionOf(Map<String, Object?> envelope) {
    final raw = envelope['schemaVersion'];
    if (raw is int) return raw;
    if (raw == null && envelope.containsKey('timeline')) return 0;
    throw FormatException(
      'Not a .tongcut file: missing/invalid "schemaVersion" ($raw)',
    );
  }

  /// Migrates a decoded envelope up to [currentSchemaVersion].
  ///
  /// Throws [FormatException] for newer-than-supported files or when a
  /// migration step is missing.
  Map<String, Object?> migrate(Map<String, Object?> envelope) {
    var version = schemaVersionOf(envelope);
    if (version > currentSchemaVersion) {
      throw FormatException(
        'This project uses .tongcut schema v$version, but this build '
        'supports up to v$currentSchemaVersion. Update TongCut to open it.',
      );
    }
    var current = envelope;
    while (version < currentSchemaVersion) {
      final step = migrations[version];
      if (step == null) {
        throw FormatException(
          'No migration registered from .tongcut schema v$version',
        );
      }
      current = step(current);
      final next = schemaVersionOf(current);
      if (next != version + 1) {
        throw FormatException(
          'Migration from v$version produced v$next; '
          'migrations must advance exactly one version',
        );
      }
      version = next;
    }
    return current;
  }

  /// Decodes an envelope map (any supported schema version) to a project.
  Project decode(Map<String, Object?> envelope) {
    final migrated = migrate(envelope);
    final format = migrated['format'];
    if (format != null && format != formatName) {
      throw FormatException('Not a .tongcut file: format is "$format"');
    }
    final rawProject = migrated['project'];
    if (rawProject is! Map) {
      throw const FormatException(
        'Not a .tongcut file: missing "project" object',
      );
    }
    try {
      return Project.fromJson(rawProject.cast<String, Object?>());
    } on ArgumentError catch (error) {
      // Model validation failures inside a file are format errors to the
      // caller: the file is corrupt/hand-edited, not a programming bug.
      throw FormatException('Invalid .tongcut project: ${error.message}');
    }
  }

  /// Decodes `.tongcut` JSON text. Throws [FormatException] on any
  /// malformed input, including non-object JSON.
  Project decodeString(String text) {
    final Object? decoded;
    try {
      decoded = jsonDecode(text);
    } on FormatException catch (error) {
      throw FormatException('Not valid JSON: ${error.message}');
    }
    if (decoded is! Map) {
      throw const FormatException(
        'Not a .tongcut file: top level must be a JSON object',
      );
    }
    return decode(decoded.cast<String, Object?>());
  }
}
