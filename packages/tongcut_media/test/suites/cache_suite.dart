/// Cache key + LRU eviction tests.
library;

import '../../lib/tongcut_media.dart';
import '../fixtures.dart';
import '../harness.dart';

MediaCacheEntry _entry(
  String assetId,
  MediaJobSpec spec, {
  int sizeBytes = 100,
  DateTime? createdAt,
  DateTime? expiresAt,
  bool pinned = false,
  String? hash,
}) {
  final asset = ProbedMediaAsset(
    id: assetId,
    uri: '/media/$assetId.mp4',
    probe: videoAsset().probe,
    fingerprint: SourceFingerprint(contentHash: hash ?? 'sha256:$assetId'),
  );
  final key = MediaCacheKey.forJob(asset, spec);
  return MediaCacheEntry(
    key: key,
    assetId: assetId,
    fileUri: '/cache/${key.fileName}',
    sizeBytes: sizeBytes,
    createdAt: createdAt ?? testNow,
    expiresAt: expiresAt,
    pinned: pinned,
  );
}

/// Registers the cache suite.
void registerCacheSuite(Harness h) {
  h.test('cache key is deterministic and filesystem-safe', () {
    final a = MediaCacheKey.forJob(videoAsset(), ThumbnailSpec());
    final b = MediaCacheKey.forJob(videoAsset(), ThumbnailSpec());
    h.expectEq(a, b);
    h.expectEq(a.fileName, b.fileName);
    h.expectTrue(a.fileName.startsWith('thumb_'));
    h.expectTrue(a.fileName.endsWith('.jpg'));
    h.expectFalse(a.fileName.contains('/'));
    h.expectEq(
      MediaCacheKey.forJob(
        videoAsset(),
        ThumbnailSpec(format: ThumbnailFormat.png),
      ).fileName.endsWith('.png'),
      true,
    );
    h.expectTrue(
      MediaCacheKey.forJob(
        videoAsset(),
        WaveformSpec(),
      ).fileName.endsWith('.peaks'),
    );
    h.expectTrue(
      MediaCacheKey.forJob(videoAsset(), ProxySpec()).fileName.endsWith('.mp4'),
    );
  });

  h.test('different spec or source means different key', () {
    final base = MediaCacheKey.forJob(videoAsset(), ThumbnailSpec());
    h.expectNotEq(
      base,
      MediaCacheKey.forJob(
        videoAsset(),
        ThumbnailSpec(time: const Duration(seconds: 3)),
      ),
    );
    final otherSource = videoAsset().copyWith(
      fingerprint: SourceFingerprint(contentHash: 'sha256:different'),
    );
    h.expectNotEq(base, MediaCacheKey.forJob(otherSource, ThumbnailSpec()));
    // Same content hash at a different uri is the same derived file.
    final moved = videoAsset().copyWith(uri: '/elsewhere/clip.mp4');
    h.expectEq(base, MediaCacheKey.forJob(moved, ThumbnailSpec()));
  });

  h.test('put/get hit and miss accounting', () {
    final cache = MediaCache(capacityBytes: 1000);
    final entry = _entry('a', ThumbnailSpec());
    final result = cache.put(entry, now: testNow);
    h.expectTrue(result.accepted);
    h.expectEq(result.evicted.length, 0);
    h.expectEq(cache.get(entry.key, now: testNow)?.assetId, 'a');
    h.expectEq(cache.hits, 1);
    final missing = _entry('nope', ThumbnailSpec());
    h.expectEq(cache.get(missing.key, now: testNow), null);
    h.expectEq(cache.misses, 1);
    h.expectEq(cache.totalBytes, 100);
    h.expectEq(cache.entryCount, 1);
  });

  h.test('LRU eviction: least recently used goes first', () {
    final cache = MediaCache(capacityBytes: 300);
    final a = _entry('a', ThumbnailSpec());
    final b = _entry('b', ThumbnailSpec());
    final c = _entry('c', ThumbnailSpec());
    cache.put(a, now: testNow);
    cache.put(b, now: testNow.add(const Duration(minutes: 1)));
    cache.put(c, now: testNow.add(const Duration(minutes: 2)));
    // Touch a so b becomes least recently used.
    cache.get(a.key, now: testNow.add(const Duration(minutes: 3)));
    final d = _entry('d', ThumbnailSpec());
    final result = cache.put(d, now: testNow.add(const Duration(minutes: 4)));
    h.expectTrue(result.accepted);
    h.expectListEq([for (final e in result.evicted) e.assetId], ['b']);
    h.expectEq(cache.totalBytes, 300);
    h.expectTrue(cache.contains(a.key, now: testNow));
    h.expectFalse(cache.contains(b.key, now: testNow));
    h.expectEq(cache.evictions, 1);
  });

  h.test('entry-count capacity evicts too', () {
    final cache = MediaCache(capacityBytes: 100000, maxEntries: 2);
    cache.put(_entry('a', ThumbnailSpec(), sizeBytes: 1), now: testNow);
    cache.put(
      _entry('b', ThumbnailSpec(), sizeBytes: 1),
      now: testNow.add(const Duration(minutes: 1)),
    );
    final result = cache.put(
      _entry('c', ThumbnailSpec(), sizeBytes: 1),
      now: testNow.add(const Duration(minutes: 2)),
    );
    h.expectListEq([for (final e in result.evicted) e.assetId], ['a']);
    h.expectEq(cache.entryCount, 2);
  });

  h.test('pinned entries are never evicted; over-capacity is honest', () {
    final cache = MediaCache(capacityBytes: 200);
    final pinned = _entry('pinned', ProxySpec(), sizeBytes: 150, pinned: true);
    cache.put(pinned, now: testNow);
    final other = _entry('other', ThumbnailSpec(), sizeBytes: 150);
    final result = cache.put(
      other,
      now: testNow.add(const Duration(minutes: 1)),
    );
    // The new entry is protected from its own put; the pinned one
    // cannot go either, so the cache reports over capacity instead
    // of deleting a file in use.
    h.expectTrue(result.accepted);
    h.expectEq(result.evicted.length, 0);
    h.expectTrue(cache.isOverCapacity);
    h.expectTrue(cache.contains(pinned.key, now: testNow));
    // Unpin + explicit eviction restores capacity (LRU: pinned is older).
    h.expectTrue(cache.setPinned(pinned.key, false));
    final evicted = cache.evictToCapacity(
      now: testNow.add(const Duration(minutes: 2)),
    );
    h.expectListEq([for (final e in evicted) e.assetId], ['pinned']);
    h.expectFalse(cache.isOverCapacity);
  });

  h.test('oversize single entry is rejected, nothing evicted for it', () {
    final cache = MediaCache(capacityBytes: 100);
    cache.put(_entry('a', ThumbnailSpec(), sizeBytes: 50), now: testNow);
    final huge = _entry('huge', ProxySpec(), sizeBytes: 101);
    final result = cache.put(huge, now: testNow);
    h.expectFalse(result.accepted);
    h.expectTrue(result.rejectionReason!.contains('larger than'));
    h.expectEq(result.evicted.length, 0);
    h.expectEq(cache.entryCount, 1);
  });

  h.test('replacing an entry frees its old size', () {
    final cache = MediaCache(capacityBytes: 150);
    final v1 = _entry('a', ThumbnailSpec(), sizeBytes: 100);
    cache.put(v1, now: testNow);
    final v2 = _entry('a', ThumbnailSpec(), sizeBytes: 140);
    final result = cache.put(v2, now: testNow);
    h.expectTrue(result.accepted);
    h.expectEq(result.evicted.length, 0);
    h.expectEq(cache.totalBytes, 140);
    h.expectEq(cache.entryCount, 1);
  });

  h.test('expiry: purgeExpired and get() both honour it, pinned survives', () {
    final cache = MediaCache(capacityBytes: 10000);
    final expired = _entry(
      'old',
      ThumbnailSpec(),
      expiresAt: testNow.subtract(const Duration(days: 1)),
    );
    final pinnedExpired = _entry(
      'pinned-old',
      WaveformSpec(),
      expiresAt: testNow.subtract(const Duration(days: 1)),
      pinned: true,
    );
    final fresh = _entry('fresh', ProxySpec());
    cache.put(expired, now: testNow);
    cache.put(pinnedExpired, now: testNow);
    cache.put(fresh, now: testNow);

    h.expectEq(cache.get(expired.key, now: testNow), null);
    h.expectListEq([for (final e in cache.takeExpired()) e.assetId], ['old']);
    h.expectEq(cache.takeExpired().length, 0);

    final purged = cache.purgeExpired(now: testNow);
    h.expectEq(purged.length, 0); // pinned expired entry is kept
    h.expectTrue(cache.contains(pinnedExpired.key, now: testNow));
    h.expectTrue(cache.contains(fresh.key, now: testNow));
  });

  h.test('expired entries evict before fresh LRU entries', () {
    final cache = MediaCache(capacityBytes: 200);
    final freshOld = _entry('fresh-old', ThumbnailSpec(), sizeBytes: 100);
    final expiredNew = _entry(
      'expired-new',
      WaveformSpec(),
      sizeBytes: 100,
      expiresAt: testNow.add(const Duration(minutes: 5)),
    );
    cache.put(freshOld, now: testNow);
    cache.put(expiredNew, now: testNow.add(const Duration(minutes: 1)));
    // At +10min expired-new is expired; adding a third entry must
    // evict it even though fresh-old is less recently used.
    final result = cache.put(
      _entry('c', ProxySpec(), sizeBytes: 100),
      now: testNow.add(const Duration(minutes: 10)),
    );
    h.expectListEq(
      [for (final e in result.evicted) e.assetId],
      ['expired-new'],
    );
  });

  h.test('removeForAsset removes all derived files of an asset', () {
    final cache = MediaCache(capacityBytes: 10000);
    cache.put(_entry('a', ThumbnailSpec()), now: testNow);
    cache.put(_entry('a', WaveformSpec()), now: testNow);
    cache.put(_entry('b', ThumbnailSpec()), now: testNow);
    final removed = cache.removeForAsset('a');
    h.expectEq(removed.length, 2);
    h.expectEq(cache.entryCount, 1);
    h.expectEq(cache.removeForAsset('missing').length, 0);
  });

  h.test('restore keeps entries; entry JSON round-trips', () {
    final entry = _entry(
      'a',
      ProxySpec(),
      sizeBytes: 12345,
      expiresAt: testNow.add(const Duration(days: 7)),
      pinned: true,
    );
    h.expectEq(MediaCacheEntry.fromJson(entry.toJson()), entry);
    final cache = MediaCache.restore(
      capacityBytes: 1000,
      entries: [MediaCacheEntry.fromJson(entry.toJson())],
    );
    h.expectEq(cache.entryCount, 1);
    h.expectEq(cache.get(entry.key, now: testNow)?.sizeBytes, 12345);
    h.expectThrows<FormatException>(
      () => MediaCacheEntry.fromJson({'kind': 'banana'}),
    );
  });

  h.test('cache capacity validation', () {
    h.expectThrows<ArgumentError>(() => MediaCache(capacityBytes: 0));
    h.expectThrows<ArgumentError>(
      () => MediaCache(capacityBytes: 100, maxEntries: 0),
    );
    final cache = MediaCache(capacityBytes: 100);
    h.expectFalse(cache.setPinned(_entry('x', ThumbnailSpec()).key, true));
  });
}
