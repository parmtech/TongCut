/// Derived-media cache: keys, index, and eviction logic.
///
/// The platform layer owns the actual files; this is the bookkeeping
/// that decides what may be reused and what gets deleted when the
/// cache is full. Rules that matter:
///
/// - A cache key is derived from the source identity + job spec, so
///   the same request always names the same file, and any change to
///   source or spec names a different one.
/// - Eviction is least-recently-used first, but pinned entries (in
///   use by an open project / on screen) are never evicted. If
///   everything is pinned, the cache honestly reports it is over
///   capacity instead of deleting files in use.
/// - A single entry larger than the whole capacity is rejected, not
///   stored by evicting everything else.
/// - Lookups verify the stored identity string, so a hash collision
///   is a miss, never the wrong thumbnail/proxy served.
library;

import 'jobs.dart';
import 'media_asset.dart';
import 'stable_hash.dart';

/// Identity of one derived file in the cache.
class MediaCacheKey {
  /// Creates a key from its parts. Prefer [MediaCacheKey.forJob].
  MediaCacheKey({
    required this.kind,
    required this.sourceIdentity,
    required this.specCanonical,
  }) {
    if (sourceIdentity.isEmpty || specCanonical.isEmpty) {
      throw ArgumentError('Cache key parts must not be empty');
    }
  }

  /// Key for [spec] applied to [asset]: source identity is the
  /// asset's fingerprint when known, else its uri (see
  /// [ProbedMediaAsset.cacheIdentity]).
  factory MediaCacheKey.forJob(ProbedMediaAsset asset, MediaJobSpec spec) {
    return MediaCacheKey(
      kind: spec.kind,
      sourceIdentity: asset.cacheIdentity,
      specCanonical: spec.canonical,
    );
  }

  /// Key for a planned [job] on [asset].
  factory MediaCacheKey.forPlannedJob(ProbedMediaAsset asset, MediaJob job) {
    if (job.assetId != asset.id) {
      throw ArgumentError(
        'Job ${job.id} belongs to asset ${job.assetId}, not ${asset.id}',
      );
    }
    return MediaCacheKey.forJob(asset, job.spec);
  }

  /// Derived-media kind.
  final MediaJobKind kind;

  /// Source identity string (fingerprint canonical or `uri:...`).
  final String sourceIdentity;

  /// Canonical job spec string.
  final String specCanonical;

  /// Full identity string; stored in the index and verified on
  /// lookup so hash collisions cannot serve a wrong file.
  String get identity => '${kind.name}|$sourceIdentity|$specCanonical';

  /// Short stable hash of [identity] (FNV-1a, see stable_hash.dart).
  String get hash => stableHashHex(identity);

  /// Filesystem-safe file name for the derived file, e.g.
  /// `thumb_9f2c….jpg`, `wave_….peaks`, `proxy_….mp4`. The platform
  /// layer joins this onto its cache directory; no path separators
  /// or user-controlled text ever reach the name.
  String get fileName {
    final (prefix, extension) = switch (kind) {
      MediaJobKind.thumbnail => (
        'thumb',
        specCanonical.contains(':png') ? 'png' : 'jpg',
      ),
      MediaJobKind.waveform => ('wave', 'peaks'),
      MediaJobKind.proxy => ('proxy', 'mp4'),
    };
    return '${prefix}_$hash.$extension';
  }

  @override
  bool operator ==(Object other) =>
      other is MediaCacheKey && other.identity == identity;

  @override
  int get hashCode => identity.hashCode;

  @override
  String toString() => 'MediaCacheKey($fileName)';
}

/// One cached derived file, as the index remembers it.
class MediaCacheEntry {
  /// Creates a cache entry.
  MediaCacheEntry({
    required this.key,
    required this.assetId,
    required this.fileUri,
    required this.sizeBytes,
    required this.createdAt,
    DateTime? lastAccessAt,
    this.expiresAt,
    this.pinned = false,
  }) : lastAccessAt = lastAccessAt ?? createdAt {
    if (assetId.isEmpty) {
      throw ArgumentError.value(assetId, 'assetId', 'Must not be empty');
    }
    if (fileUri.isEmpty) {
      throw ArgumentError.value(fileUri, 'fileUri', 'Must not be empty');
    }
    if (sizeBytes < 0) {
      throw ArgumentError.value(sizeBytes, 'sizeBytes', 'Must be >= 0');
    }
  }

  /// Cache key (identity + file name).
  final MediaCacheKey key;

  /// Asset the file was derived from.
  final String assetId;

  /// Where the platform layer stored the file.
  final String fileUri;

  /// File size in bytes (capacity accounting).
  final int sizeBytes;

  /// When the file was produced (UTC).
  final DateTime createdAt;

  /// Last lookup hit (UTC); LRU order keys off this.
  final DateTime lastAccessAt;

  /// Optional expiry; expired entries are evicted before LRU ones.
  final DateTime? expiresAt;

  /// Pinned entries are never evicted (open project, on screen).
  final bool pinned;

  /// Shortcut for `key.kind`.
  MediaJobKind get kind => key.kind;

  /// True when [now] is at/after [expiresAt].
  bool isExpiredAt(DateTime now) =>
      expiresAt != null && !now.toUtc().isBefore(expiresAt!.toUtc());

  /// Copy with updated access time / pin state.
  MediaCacheEntry copyWith({DateTime? lastAccessAt, bool? pinned}) {
    return MediaCacheEntry(
      key: key,
      assetId: assetId,
      fileUri: fileUri,
      sizeBytes: sizeBytes,
      createdAt: createdAt,
      lastAccessAt: lastAccessAt ?? this.lastAccessAt,
      expiresAt: expiresAt,
      pinned: pinned ?? this.pinned,
    );
  }

  /// Serializes to JSON (index persistence is the app layer's job).
  Map<String, Object?> toJson() => {
    'kind': key.kind.name,
    'sourceIdentity': key.sourceIdentity,
    'specCanonical': key.specCanonical,
    'assetId': assetId,
    'fileUri': fileUri,
    'sizeBytes': sizeBytes,
    'createdAt': createdAt.toUtc().toIso8601String(),
    'lastAccessAt': lastAccessAt.toUtc().toIso8601String(),
    'expiresAt': expiresAt?.toUtc().toIso8601String(),
    'pinned': pinned,
  };

  /// Parses [toJson] output. Throws [FormatException] on bad input.
  factory MediaCacheEntry.fromJson(Map<String, Object?> json) {
    String stringField(String field) {
      final value = json[field];
      if (value is String) return value;
      throw FormatException('Field "$field" must be a string, got: $value');
    }

    DateTime dateField(String field) {
      final parsed = DateTime.tryParse(stringField(field));
      if (parsed == null) {
        throw FormatException('Field "$field" is not ISO-8601');
      }
      return parsed.toUtc();
    }

    final kindName = stringField('kind');
    final kind = MediaJobKind.values
        .where((k) => k.name == kindName)
        .firstOrNull;
    if (kind == null) {
      throw FormatException('Unknown cache entry kind: $kindName');
    }
    final size = json['sizeBytes'];
    if (size is! int) {
      throw const FormatException('Field "sizeBytes" must be an integer');
    }
    final rawExpires = json['expiresAt'];
    return MediaCacheEntry(
      key: MediaCacheKey(
        kind: kind,
        sourceIdentity: stringField('sourceIdentity'),
        specCanonical: stringField('specCanonical'),
      ),
      assetId: stringField('assetId'),
      fileUri: stringField('fileUri'),
      sizeBytes: size,
      createdAt: dateField('createdAt'),
      lastAccessAt: dateField('lastAccessAt'),
      expiresAt: rawExpires is String
          ? DateTime.tryParse(rawExpires)?.toUtc()
          : null,
      pinned: json['pinned'] == true,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is MediaCacheEntry &&
      other.key == key &&
      other.assetId == assetId &&
      other.fileUri == fileUri &&
      other.sizeBytes == sizeBytes &&
      other.createdAt == createdAt &&
      other.lastAccessAt == lastAccessAt &&
      other.expiresAt == expiresAt &&
      other.pinned == pinned;

  @override
  int get hashCode => Object.hash(
    key,
    assetId,
    fileUri,
    sizeBytes,
    createdAt,
    lastAccessAt,
    expiresAt,
    pinned,
  );

  @override
  String toString() =>
      'MediaCacheEntry(${key.fileName}, $sizeBytes B, asset $assetId'
      '${pinned ? ', pinned' : ''})';
}

/// Outcome of [MediaCache.put].
class CachePutResult {
  /// Creates a put result.
  const CachePutResult({
    required this.accepted,
    required this.evicted,
    this.rejectionReason,
  });

  /// Whether the entry is now in the index.
  final bool accepted;

  /// Entries evicted to make room; the platform layer deletes these
  /// files. Empty when nothing had to go.
  final List<MediaCacheEntry> evicted;

  /// Why the entry was refused, when [accepted] is false.
  final String? rejectionReason;
}

/// In-memory cache index with byte + entry-count capacity and LRU
/// eviction. Mutable by design (it is an index, not a model value);
/// every operation takes `now` explicitly so behaviour is
/// deterministic and testable. Persist via [entries] + entry JSON.
class MediaCache {
  /// Creates an empty cache. [capacityBytes] and [maxEntries] must
  /// be positive.
  MediaCache({required this.capacityBytes, this.maxEntries = 2000}) {
    if (capacityBytes <= 0) {
      throw ArgumentError.value(capacityBytes, 'capacityBytes', 'Must be > 0');
    }
    if (maxEntries <= 0) {
      throw ArgumentError.value(maxEntries, 'maxEntries', 'Must be > 0');
    }
  }

  /// Restores a cache from persisted [entries] (e.g. after restart).
  /// Over-capacity restores are kept as-is; the next [put] or
  /// [evictToCapacity] trims them — restoring must not delete files
  /// as a side effect of loading.
  factory MediaCache.restore({
    required int capacityBytes,
    int maxEntries = 2000,
    Iterable<MediaCacheEntry> entries = const [],
  }) {
    final cache = MediaCache(
      capacityBytes: capacityBytes,
      maxEntries: maxEntries,
    );
    for (final entry in entries) {
      cache._entries[entry.key.identity] = entry;
    }
    return cache;
  }

  /// Maximum total size of cached files in bytes.
  final int capacityBytes;

  /// Maximum number of entries.
  final int maxEntries;

  final Map<String, MediaCacheEntry> _entries = {};
  int _hits = 0;
  int _misses = 0;
  int _evictions = 0;

  /// Current entries (unmodifiable snapshot).
  List<MediaCacheEntry> get entries => List.unmodifiable(_entries.values);

  /// Number of entries.
  int get entryCount => _entries.length;

  /// Total bytes accounted to the cache.
  int get totalBytes =>
      _entries.values.fold(0, (sum, entry) => sum + entry.sizeBytes);

  /// True when over byte or entry capacity (possible when pinned
  /// entries block eviction, or after an over-capacity restore).
  bool get isOverCapacity =>
      totalBytes > capacityBytes || entryCount > maxEntries;

  /// Lookup hits since creation/restore.
  int get hits => _hits;

  /// Lookup misses since creation/restore.
  int get misses => _misses;

  /// Entries evicted since creation/restore.
  int get evictions => _evictions;

  /// Looks up [key]. A hit refreshes LRU order; an expired entry is
  /// a miss and is removed (returned via [takeExpired] bookkeeping —
  /// the caller deletes the file; see [purgeExpired] for bulk).
  /// Identity is verified: a same-hash different-identity entry is
  /// never returned.
  MediaCacheEntry? get(MediaCacheKey key, {required DateTime now}) {
    final entry = _entries[key.identity];
    if (entry == null || entry.key.identity != key.identity) {
      _misses++;
      return null;
    }
    if (entry.isExpiredAt(now) && !entry.pinned) {
      _entries.remove(key.identity);
      _evictions++;
      _lastExpired.add(entry);
      _misses++;
      return null;
    }
    _hits++;
    final touched = entry.copyWith(lastAccessAt: now.toUtc());
    _entries[key.identity] = touched;
    return touched;
  }

  final List<MediaCacheEntry> _lastExpired = [];

  /// Entries removed by expiry during [get] since the last call;
  /// the platform layer deletes their files. Draining read.
  List<MediaCacheEntry> takeExpired() {
    final drained = List<MediaCacheEntry>.of(_lastExpired);
    _lastExpired.clear();
    return drained;
  }

  /// Whether [key] is present and unexpired, without touching LRU
  /// order or hit/miss counters (planning checks).
  bool contains(MediaCacheKey key, {required DateTime now}) {
    final entry = _entries[key.identity];
    return entry != null && !(entry.isExpiredAt(now) && !entry.pinned);
  }

  /// Inserts or replaces [entry], then evicts to capacity.
  ///
  /// Replacing an existing key frees its old size first. An entry
  /// larger than [capacityBytes] is rejected outright (nothing is
  /// evicted for it). Eviction order: expired first, then
  /// least-recently-used; pinned entries and the just-inserted entry
  /// are never evicted by this call. If pinned entries make capacity
  /// unreachable, the entry is still accepted and [isOverCapacity]
  /// reports the truth.
  CachePutResult put(MediaCacheEntry entry, {required DateTime now}) {
    if (entry.sizeBytes > capacityBytes) {
      return CachePutResult(
        accepted: false,
        evicted: const [],
        rejectionReason:
            'Entry ${entry.key.fileName} is '
            '${entry.sizeBytes} bytes, larger than the whole cache '
            'capacity of $capacityBytes bytes',
      );
    }
    _entries[entry.key.identity] = entry;
    final evicted = _evict(now: now, protectIdentity: entry.key.identity);
    return CachePutResult(accepted: true, evicted: evicted);
  }

  /// Evicts until within capacity (after a restore, a capacity
  /// shrink, or pins being released). Returns evicted entries for
  /// the platform layer to delete.
  List<MediaCacheEntry> evictToCapacity({required DateTime now}) =>
      _evict(now: now);

  /// Removes and returns all expired, unpinned entries.
  List<MediaCacheEntry> purgeExpired({required DateTime now}) {
    final expired = [
      for (final entry in _entries.values)
        if (entry.isExpiredAt(now) && !entry.pinned) entry,
    ];
    for (final entry in expired) {
      _entries.remove(entry.key.identity);
    }
    _evictions += expired.length;
    return expired;
  }

  /// Pins/unpins an entry. Returns false when the key is absent.
  bool setPinned(MediaCacheKey key, bool pinned) {
    final entry = _entries[key.identity];
    if (entry == null) return false;
    _entries[key.identity] = entry.copyWith(pinned: pinned);
    return true;
  }

  /// Removes one entry explicitly (e.g. source asset deleted).
  /// Returns the removed entry so its file can be deleted, or null.
  MediaCacheEntry? remove(MediaCacheKey key) => _entries.remove(key.identity);

  /// Removes every entry derived from [assetId] (asset removed from
  /// the project/bin). Pinned entries are removed too — the asset is
  /// gone, so nothing may keep its derived files alive. Returns the
  /// removed entries for file deletion.
  List<MediaCacheEntry> removeForAsset(String assetId) {
    final removed = [
      for (final entry in _entries.values)
        if (entry.assetId == assetId) entry,
    ];
    for (final entry in removed) {
      _entries.remove(entry.key.identity);
    }
    return removed;
  }

  List<MediaCacheEntry> _evict({
    required DateTime now,
    String? protectIdentity,
  }) {
    if (!isOverCapacity) {
      // Still drop expired entries opportunistically? No: expiry is
      // purgeExpired's explicit job, so file deletion never happens
      // as a surprise side effect of an unrelated put.
      return const [];
    }
    final candidates =
        [
          for (final entry in _entries.values)
            if (!entry.pinned && entry.key.identity != protectIdentity) entry,
        ]..sort((a, b) {
          final aExpired = a.isExpiredAt(now);
          final bExpired = b.isExpiredAt(now);
          if (aExpired != bExpired) return aExpired ? -1 : 1;
          final byAccess = a.lastAccessAt.compareTo(b.lastAccessAt);
          if (byAccess != 0) return byAccess;
          final byCreated = a.createdAt.compareTo(b.createdAt);
          if (byCreated != 0) return byCreated;
          return a.key.identity.compareTo(b.key.identity);
        });
    final evicted = <MediaCacheEntry>[];
    for (final candidate in candidates) {
      if (!isOverCapacity) break;
      _entries.remove(candidate.key.identity);
      evicted.add(candidate);
    }
    _evictions += evicted.length;
    return evicted;
  }
}
