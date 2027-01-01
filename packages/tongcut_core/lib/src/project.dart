import 'canvas.dart';
import 'equality.dart';
import 'json_helpers.dart';
import 'timeline.dart';
import 'track.dart';

/// Kind of a media asset referenced by a project.
enum MediaKind { video, audio, image, font, lut, other }

/// How a media file is referenced by the project (user's choice at
/// import: copy into the project bundle, or link to the original).
enum MediaReferenceMode { linked, copied }

/// A media file referenced by clips. Core stores the reference only;
/// probing/thumbnails/proxies belong to the media package.
class MediaAsset {
  /// Creates a media asset reference.
  MediaAsset({
    required this.id,
    required this.uri,
    required this.kind,
    this.mode = MediaReferenceMode.linked,
    this.duration,
    this.width,
    this.height,
    this.proxyUri,
    this.displayName = '',
    this.originalUri,
    this.fileSizeBytes,
    this.fileModifiedAt,
    this.contentHash,
    this.linkBookmark,
  }) {
    if (id.isEmpty) throw ArgumentError.value(id, 'id', 'Must not be empty');
    if (uri.isEmpty) {
      throw ArgumentError.value(uri, 'uri', 'Must not be empty');
    }
    if (duration != null && duration!.isNegative) {
      throw ArgumentError.value(duration, 'duration', 'Must be >= 0');
    }
    if ((width != null && width! <= 0) || (height != null && height! <= 0)) {
      throw ArgumentError('Media dimensions must be positive');
    }
    if (fileSizeBytes != null && fileSizeBytes! < 0) {
      throw ArgumentError.value(fileSizeBytes, 'fileSizeBytes', 'Must be >= 0');
    }
    if (contentHash != null && contentHash!.isEmpty) {
      throw ArgumentError.value(
        contentHash,
        'contentHash',
        'Must not be empty',
      );
    }
  }

  /// Unique within the project; clips reference this.
  final String id;

  /// File path or URI of the original media.
  final String uri;

  /// What kind of media this is.
  final MediaKind kind;

  /// Linked to the original file, or copied into the project bundle.
  final MediaReferenceMode mode;

  /// Source duration when known (null for images / unprobed media).
  final Duration? duration;

  /// Source pixel width when known.
  final int? width;

  /// Source pixel height when known.
  final int? height;

  /// Generated proxy file for smooth editing of heavy media, if any.
  /// Export always uses [uri], never the proxy.
  final String? proxyUri;

  /// Name shown in the media bin.
  final String displayName;

  /// Where the user picked this media from, when that differs from
  /// [uri] (copy-mode imports: [uri] is the app-private copy,
  /// [originalUri] is the source the user chose). Null for linked
  /// imports (where [uri] IS the original) and for legacy projects
  /// written before slice 11 recorded it.
  final String? originalUri;

  /// Identity of the file at [uri] when it was imported/relinked:
  /// byte size, modification time (UTC) and content hash
  /// (`sha256:...` full-file, or `sha256-sampled:...` for very
  /// large files — the prefix says which, hashes are only compared
  /// within the same scheme). All optional and additive in schema
  /// v1: projects written before slice 11 have none of them and
  /// load unchanged; missing-media detection then falls back to
  /// existence + probe. A present file whose recorded identity no
  /// longer matches is reported as *changed*, never silently
  /// treated as the same media.
  final int? fileSizeBytes;
  final DateTime? fileModifiedAt;
  final String? contentHash;

  /// Opaque platform link handle for mobile linked imports
  /// (slice B): base64 security-scoped bookmark on iOS, where
  /// a plain path stops being accessible after relaunch.
  /// Android linked imports carry the persistable
  /// `content://` URI in [uri] itself and need no bookmark.
  /// Additive in schema v1: absent on desktop/copy/legacy
  /// assets, old readers ignore it.
  final String? linkBookmark;

  /// True when any identity was recorded for this asset.
  bool get hasIdentity =>
      fileSizeBytes != null || fileModifiedAt != null || contentHash != null;

  /// Returns a copy with the given fields replaced.
  /// Pass explicit null for [proxyUri]/[duration] to clear them.
  MediaAsset copyWith({
    String? id,
    String? uri,
    MediaKind? kind,
    MediaReferenceMode? mode,
    Object? duration = unset,
    Object? width = unset,
    Object? height = unset,
    Object? proxyUri = unset,
    String? displayName,
    Object? originalUri = unset,
    Object? fileSizeBytes = unset,
    Object? fileModifiedAt = unset,
    Object? contentHash = unset,
    Object? linkBookmark = unset,
  }) {
    return MediaAsset(
      id: id ?? this.id,
      uri: uri ?? this.uri,
      kind: kind ?? this.kind,
      mode: mode ?? this.mode,
      duration:
          identical(duration, unset) ? this.duration : duration as Duration?,
      width: identical(width, unset) ? this.width : width as int?,
      height: identical(height, unset) ? this.height : height as int?,
      proxyUri:
          identical(proxyUri, unset) ? this.proxyUri : proxyUri as String?,
      displayName: displayName ?? this.displayName,
      originalUri: identical(originalUri, unset)
          ? this.originalUri
          : originalUri as String?,
      fileSizeBytes: identical(fileSizeBytes, unset)
          ? this.fileSizeBytes
          : fileSizeBytes as int?,
      fileModifiedAt: identical(fileModifiedAt, unset)
          ? this.fileModifiedAt
          : fileModifiedAt as DateTime?,
      contentHash: identical(contentHash, unset)
          ? this.contentHash
          : contentHash as String?,
      linkBookmark: identical(linkBookmark, unset)
          ? this.linkBookmark
          : linkBookmark as String?,
    );
  }

  /// Serializes to the `.tongcut` JSON shape (schema v1).
  ///
  /// Slice-11 identity fields are emitted only when recorded, so a
  /// project without them serializes byte-identically to the
  /// pre-slice shape and old readers ignore the extra keys.
  Map<String, Object?> toJson() => {
        'id': id,
        'uri': uri,
        'kind': kind.name,
        'mode': mode.name,
        'durationUs': duration?.inMicroseconds,
        'width': width,
        'height': height,
        'proxyUri': proxyUri,
        'displayName': displayName,
        if (originalUri != null) 'originalUri': originalUri,
        if (fileSizeBytes != null) 'fileSizeBytes': fileSizeBytes,
        if (fileModifiedAt != null)
          'fileModifiedAt': fileModifiedAt!.toUtc().toIso8601String(),
        if (contentHash != null) 'contentHash': contentHash,
        if (linkBookmark != null) 'linkBookmark': linkBookmark,
      };

  /// Parses [toJson] output. Throws [FormatException] on bad input.
  factory MediaAsset.fromJson(Map<String, Object?> json) {
    return MediaAsset(
      id: asString(json['id'], 'media.id'),
      uri: asString(json['uri'], 'media.uri'),
      kind: asEnum(MediaKind.values, json['kind'], 'media.kind'),
      mode: json['mode'] == null
          ? MediaReferenceMode.linked
          : asEnum(MediaReferenceMode.values, json['mode'], 'media.mode'),
      duration: asNullableDuration(json['durationUs'], 'media.durationUs'),
      width: asNullableInt(json['width'], 'media.width'),
      height: asNullableInt(json['height'], 'media.height'),
      proxyUri: asNullableString(json['proxyUri'], 'media.proxyUri'),
      displayName: json['displayName'] == null
          ? ''
          : asString(json['displayName'], 'media.displayName'),
      originalUri: asNullableString(json['originalUri'], 'media.originalUri'),
      fileSizeBytes: asNullableInt(
        json['fileSizeBytes'],
        'media.fileSizeBytes',
      ),
      fileModifiedAt: json['fileModifiedAt'] == null
          ? null
          : asDateTime(json['fileModifiedAt'], 'media.fileModifiedAt'),
      contentHash: asNullableString(json['contentHash'], 'media.contentHash'),
      linkBookmark: asNullableString(
        json['linkBookmark'],
        'media.linkBookmark',
      ),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is MediaAsset &&
      other.id == id &&
      other.uri == uri &&
      other.kind == kind &&
      other.mode == mode &&
      other.duration == duration &&
      other.width == width &&
      other.height == height &&
      other.proxyUri == proxyUri &&
      other.displayName == displayName &&
      other.originalUri == originalUri &&
      other.fileSizeBytes == fileSizeBytes &&
      other.fileModifiedAt == fileModifiedAt &&
      other.contentHash == contentHash &&
      other.linkBookmark == linkBookmark;

  @override
  int get hashCode => Object.hash(
        id,
        uri,
        kind,
        mode,
        duration,
        width,
        height,
        proxyUri,
        displayName,
        originalUri,
        fileSizeBytes,
        fileModifiedAt,
        contentHash,
        linkBookmark,
      );

  @override
  String toString() => 'MediaAsset($id, ${kind.name}, $uri)';
}

/// A whole TongCut project: canvas, timeline, media references.
///
/// Immutable; edits produce new projects (see `EditorSession` for the
/// undoable command flow). [createdAt]/[modifiedAt] are UTC.
class Project {
  /// Creates a project. [fps] must be within 1..240.
  Project({
    required this.id,
    required this.name,
    required this.canvas,
    required this.timeline,
    Iterable<MediaAsset> mediaAssets = const [],
    required this.createdAt,
    required this.modifiedAt,
    this.fps = 30,
    Map<String, Object?> properties = const {},
  })  : mediaAssets = List.unmodifiable(mediaAssets),
        properties = Map.unmodifiable(properties) {
    if (id.isEmpty) throw ArgumentError.value(id, 'id', 'Must not be empty');
    if (fps < 1 || fps > 240) {
      throw ArgumentError.value(fps, 'fps', 'Must be within 1..240');
    }
    final seen = <String>{};
    for (final asset in this.mediaAssets) {
      if (!seen.add(asset.id)) {
        throw ArgumentError('Duplicate media asset id "${asset.id}"');
      }
    }
  }

  /// A fresh empty project with one video track, ready for import.
  factory Project.create({
    required String id,
    required String name,
    required DateTime now,
    CanvasSettings? canvas,
    int fps = 30,
    String firstTrackId = 'track-video-1',
  }) {
    final utcNow = now.toUtc();
    return Project(
      id: id,
      name: name,
      canvas: canvas ?? CanvasSettings.vertical9x16(),
      timeline: Timeline(
        tracks: [Track(id: firstTrackId, type: TrackType.video)],
      ),
      createdAt: utcNow,
      modifiedAt: utcNow,
      fps: fps,
    );
  }

  /// Unique project id.
  final String id;

  /// User-visible project name.
  final String name;

  /// Output canvas settings.
  final CanvasSettings canvas;

  /// The edit timeline.
  final Timeline timeline;

  /// Media referenced by clips. Unmodifiable.
  final List<MediaAsset> mediaAssets;

  /// Creation time (UTC).
  final DateTime createdAt;

  /// Last modification time (UTC).
  final DateTime modifiedAt;

  /// Timeline frame rate (export offers 24/25/30/50/60; model allows
  /// 1..240 so imported projects never fail to load on fps alone).
  final int fps;

  /// JSON-safe project-level feature bag (like clip properties):
  /// whole-project settings that are not timeline state, e.g. the
  /// project loudness target/measured gain. Serialized only when
  /// non-empty, so older schema-v1 files load unchanged and files
  /// without project properties stay byte-identical in shape.
  final Map<String, Object?> properties;

  /// Timeline duration.
  Duration get duration => timeline.duration;

  /// The media asset with [mediaId], or null.
  MediaAsset? mediaById(String mediaId) {
    for (final asset in mediaAssets) {
      if (asset.id == mediaId) return asset;
    }
    return null;
  }

  /// Media ids referenced by clips but missing from [mediaAssets]
  /// (broken links the UI must surface, never silently drop).
  Set<String> get missingMediaIds {
    final known = {for (final asset in mediaAssets) asset.id};
    return {
      for (final track in timeline.tracks)
        for (final clip in track.clips)
          if (clip.mediaId != null && !known.contains(clip.mediaId))
            clip.mediaId!,
    };
  }

  /// Returns a copy with the given fields replaced.
  Project copyWith({
    String? id,
    String? name,
    CanvasSettings? canvas,
    Timeline? timeline,
    Iterable<MediaAsset>? mediaAssets,
    DateTime? createdAt,
    DateTime? modifiedAt,
    int? fps,
    Map<String, Object?>? properties,
  }) {
    return Project(
      id: id ?? this.id,
      name: name ?? this.name,
      canvas: canvas ?? this.canvas,
      timeline: timeline ?? this.timeline,
      mediaAssets: mediaAssets ?? this.mediaAssets,
      createdAt: createdAt ?? this.createdAt,
      modifiedAt: modifiedAt ?? this.modifiedAt,
      fps: fps ?? this.fps,
      properties: properties ?? this.properties,
    );
  }

  /// A copy stamped as modified at [now] (converted to UTC).
  Project touched(DateTime now) => copyWith(modifiedAt: now.toUtc());

  /// Adds a media asset. Throws on duplicate id.
  Project addMedia(MediaAsset asset) {
    if (mediaById(asset.id) != null) {
      throw ArgumentError('Media asset id "${asset.id}" already exists');
    }
    return copyWith(mediaAssets: [...mediaAssets, asset]);
  }

  /// Removes a media asset reference. Clips keep their mediaId and show
  /// up in [missingMediaIds] until relinked or removed — removing media
  /// never silently deletes edits.
  Project removeMedia(String mediaId) {
    if (mediaById(mediaId) == null) {
      throw ArgumentError('Media asset "$mediaId" not found');
    }
    return copyWith(
      mediaAssets: [
        for (final asset in mediaAssets)
          if (asset.id != mediaId) asset,
      ],
    );
  }

  /// Replaces the asset with the same id (relink/repair, identity
  /// refresh). Clips keep referencing the id, so every clip using
  /// the media follows the relink; undo restores the old reference
  /// because the session snapshots whole projects.
  Project replaceMediaAsset(MediaAsset asset) {
    if (mediaById(asset.id) == null) {
      throw ArgumentError('Media asset "${asset.id}" not found');
    }
    return copyWith(
      mediaAssets: [
        for (final existing in mediaAssets)
          if (existing.id == asset.id) asset else existing,
      ],
    );
  }

  /// Serializes the project body (the format envelope wraps this).
  Map<String, Object?> toJson() => {
        'id': id,
        'name': name,
        'canvas': canvas.toJson(),
        'fps': fps,
        'createdAt': createdAt.toUtc().toIso8601String(),
        'modifiedAt': modifiedAt.toUtc().toIso8601String(),
        'mediaAssets': [for (final asset in mediaAssets) asset.toJson()],
        'timeline': timeline.toJson(),
        if (properties.isNotEmpty) 'properties': properties,
      };

  /// Parses [toJson] output. Throws [FormatException] on bad input.
  factory Project.fromJson(Map<String, Object?> json) {
    return Project(
      id: asString(json['id'], 'project.id'),
      name: asString(json['name'], 'project.name'),
      canvas: CanvasSettings.fromJson(asMap(json['canvas'], 'project.canvas')),
      fps: asInt(json['fps'], 'project.fps', fallback: 30),
      createdAt: asDateTime(json['createdAt'], 'project.createdAt'),
      modifiedAt: asDateTime(json['modifiedAt'], 'project.modifiedAt'),
      mediaAssets: [
        for (final raw in asList(
          json['mediaAssets'] ?? const [],
          'project.mediaAssets',
        ))
          MediaAsset.fromJson(asMap(raw, 'project.mediaAssets[]')),
      ],
      timeline: Timeline.fromJson(asMap(json['timeline'], 'project.timeline')),
      properties: json['properties'] == null
          ? const {}
          : asMap(json['properties'], 'project.properties'),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is Project &&
      other.id == id &&
      other.name == name &&
      other.canvas == canvas &&
      other.timeline == timeline &&
      other.createdAt == createdAt &&
      other.modifiedAt == modifiedAt &&
      other.fps == fps &&
      mapEquals(other.properties, properties) &&
      listEquals(other.mediaAssets, mediaAssets);

  @override
  int get hashCode => Object.hash(
        id,
        name,
        canvas,
        timeline,
        createdAt,
        modifiedAt,
        fps,
        deepHash(properties),
        Object.hashAll(mediaAssets),
      );

  @override
  String toString() => 'Project($id, "$name", $timeline)';
}
