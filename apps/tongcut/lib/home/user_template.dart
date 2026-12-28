import 'dart:convert';

import 'package:tongcut_core/tongcut_core.dart' as core;

/// Save-own-template + share/export template file (this slice).
///
/// A user template is a sanitised snapshot of one of the user's own
/// projects, stored as `<id>.tongcut-template.json` beside the
/// drafts (see DraftStore) and exportable/importable as the same
/// file so it can be shared. Sanitising is the point:
///
/// - Media-bearing clips (the user's footage/voice files) become
///   placeholder slots (`templatePlaceholder: true`, no mediaId) —
///   timing, labels-as-slot-names, grades, keyframes, text, stickers,
///   captions, effects and transitions are kept, the media itself
///   and every device file path are not. A shared template file
///   therefore contains no personal media and no local paths.
/// - Bundled own-music clips keep playing: their media reference is
///   rewritten to `bundled-music:<manifest-id>` and re-installed
///   from the app bundle when the template is instantiated (the
///   loops are TongCut's own MIT-licensed generated assets, already
///   inside every install).
/// - Clip properties whose key names a path/uri/file are stripped.
///
/// Instantiating creates a fresh draft project (new id/timestamps)
/// from the snapshot; placeholder slots are filled by importing
/// media, exactly like starter-pack template slots.
class UserTemplate {
  const UserTemplate({
    required this.id,
    required this.name,
    required this.createdAt,
    required this.snapshot,
  });

  final String id;
  final String name;
  final DateTime createdAt;

  /// Sanitised project snapshot (see [sanitizeProjectForTemplate]).
  final core.Project snapshot;

  static const String fileKind = 'tongcut-user-template';
  static const int fileVersion = 1;
  static const String fileExtension = '.tongcut-template.json';

  int get clipCount => snapshot.timeline.tracks.fold(
    0,
    (sum, track) => sum + track.clips.length,
  );

  int get placeholderCount => snapshot.timeline.tracks.fold(
    0,
    (sum, track) =>
        sum +
        track.clips
            .where((c) => c.properties['templatePlaceholder'] == true)
            .length,
  );

  Duration get duration => snapshot.duration;

  /// Bundled-music manifest ids referenced by the snapshot.
  Set<String> get bundledMusicIds => {
    for (final track in snapshot.timeline.tracks)
      for (final clip in track.clips)
        if (clip.properties['bundledMusicId'] is String)
          clip.properties['bundledMusicId']! as String,
  };

  Map<String, Object?> toJson() => {
    'kind': fileKind,
    'version': fileVersion,
    'id': id,
    'name': name,
    'createdAt': createdAt.toUtc().toIso8601String(),
    'project': core.TongcutFormat().encode(snapshot),
  };

  String encodeToString() =>
      const JsonEncoder.withIndent('  ').convert(toJson());

  /// Parses a template file. Throws [FormatException] on anything
  /// that is not a supported TongCut user-template file; a snapshot
  /// that still carries non-bundled media references is refused
  /// (hand-edited files cannot smuggle local paths back in).
  factory UserTemplate.fromJsonString(String text) {
    final Object? decoded;
    try {
      decoded = jsonDecode(text);
    } on FormatException catch (e) {
      throw FormatException('Template file is not valid JSON: ${e.message}');
    }
    if (decoded is! Map) {
      throw const FormatException('Template file must be a JSON object');
    }
    final json = decoded.cast<String, Object?>();
    if (json['kind'] != fileKind) {
      throw FormatException(
        'Not a TongCut template file (kind: ${json['kind']})',
      );
    }
    final version = json['version'];
    if (version is! int || version > fileVersion) {
      throw FormatException(
        'Template file version $version is not supported by this build '
        '(up to $fileVersion). Update TongCut to open it.',
      );
    }
    String reqString(String key) {
      final value = json[key];
      if (value is String && value.trim().isNotEmpty) return value;
      throw FormatException('Template file is missing "$key"');
    }

    final rawProject = json['project'];
    if (rawProject is! Map) {
      throw const FormatException('Template file has no project snapshot');
    }
    final snapshot = core.TongcutFormat().decode(
      rawProject.cast<String, Object?>(),
    );
    for (final asset in snapshot.mediaAssets) {
      if (!asset.uri.startsWith('bundled-music:')) {
        throw FormatException(
          'Template snapshot carries a non-bundled media reference '
          '("${asset.displayName}"); refusing to import local paths.',
        );
      }
    }
    final createdAt = DateTime.tryParse('${json['createdAt']}');
    return UserTemplate(
      id: reqString('id'),
      name: reqString('name'),
      createdAt: (createdAt ?? DateTime.now()).toUtc(),
      snapshot: snapshot,
    );
  }

  /// Creates a fresh draft project from this template.
  ///
  /// [installedMusicPaths] maps bundled-music manifest ids to the
  /// installed file path on this device (see installBundledMusic);
  /// a referenced loop missing from the map keeps its
  /// `bundled-music:` reference so the missing media is surfaced,
  /// never silently dropped.
  core.Project instantiate({
    required String id,
    required DateTime now,
    String? name,
    Map<String, String> installedMusicPaths = const {},
  }) {
    final utcNow = now.toUtc();
    final media = [
      for (final asset in snapshot.mediaAssets)
        if (asset.uri.startsWith('bundled-music:') &&
            installedMusicPaths[asset.uri.substring('bundled-music:'.length)] !=
                null)
          asset.copyWith(
            uri:
                installedMusicPaths[asset.uri.substring(
                  'bundled-music:'.length,
                )]!,
          )
        else
          asset,
    ];
    return snapshot.copyWith(
      id: id,
      name: name ?? '${this.name} project',
      mediaAssets: media,
      createdAt: utcNow,
      modifiedAt: utcNow,
    );
  }
}

bool _isPathProperty(String key) {
  final lower = key.toLowerCase();
  return lower.contains('path') ||
      lower.contains('uri') ||
      lower.endsWith('file');
}

/// Sanitised snapshot of [project] for saving/sharing as a template
/// (see [UserTemplate] doc). Pure: the source project is untouched.
core.Project sanitizeProjectForTemplate(
  core.Project project, {
  required String templateId,
  required String name,
  required DateTime now,
}) {
  final utcNow = now.toUtc();
  final keptMedia = <String, core.MediaAsset>{};
  final tracks = <core.Track>[];
  var slotIndex = 0;
  for (final track in project.timeline.tracks) {
    final clips = <core.Clip>[];
    for (final clip in track.clips) {
      final properties = <String, Object?>{
        for (final entry in clip.properties.entries)
          if (!_isPathProperty(entry.key)) entry.key: entry.value,
      };
      final bundledMusicId = properties['bundledMusicId'];
      if (clip.mediaId != null && bundledMusicId is String) {
        // Own bundled loop: keep the clip, rewrite the reference to
        // the bundle id (re-installed on instantiate).
        final source = project.mediaById(clip.mediaId!);
        keptMedia[clip.mediaId!] = core.MediaAsset(
          id: clip.mediaId!,
          uri: 'bundled-music:$bundledMusicId',
          kind: core.MediaKind.audio,
          duration: source?.duration,
          displayName: source?.displayName ?? clip.label,
        );
        clips.add(clip.copyWith(properties: properties));
      } else if (clip.mediaId != null) {
        // User media: placeholder slot, no media, no path.
        clips.add(
          clip.copyWith(
            mediaId: null,
            label: 'Slot — add media',
            sourceIn: Duration.zero,
            properties: {
              ...properties,
              'templatePlaceholder': true,
              'templateSlot': slotIndex++,
              'userTemplateId': templateId,
            },
          ),
        );
      } else {
        clips.add(clip.copyWith(properties: properties));
      }
    }
    tracks.add(track.copyWith(clips: clips));
  }
  return core.Project(
    id: 'template-$templateId',
    name: name,
    canvas: project.canvas,
    fps: project.fps,
    timeline: core.Timeline(
      tracks: tracks,
      transitions: project.timeline.transitions,
      markers: project.timeline.markers,
    ),
    mediaAssets: keptMedia.values,
    createdAt: utcNow,
    modifiedAt: utcNow,
  );
}

/// Builds a [UserTemplate] from the user's current [project].
UserTemplate userTemplateFromProject(
  core.Project project, {
  required String id,
  required String name,
  required DateTime now,
}) {
  final trimmed = name.trim();
  if (trimmed.isEmpty) {
    throw ArgumentError.value(name, 'name', 'Template name must not be empty');
  }
  return UserTemplate(
    id: id,
    name: trimmed,
    createdAt: now.toUtc(),
    snapshot: sanitizeProjectForTemplate(
      project,
      templateId: id,
      name: trimmed,
      now: now,
    ),
  );
}
