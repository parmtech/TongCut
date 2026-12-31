/// LRU cache for preview still frames (slice A, 1.9).
///
/// The effected preview is still-based: every edit re-runs
/// `_refreshPreviewOnce`, which re-extracts the same source
/// frame through FFmpeg even when only a grade slider changed
/// (the shader uniforms carry the edit; the pixels do not
/// change). This cache keeps recently extracted stills —
/// raw source frames keyed by path + source instant, graph
/// stills keyed by the full filter string + path + local
/// instant — so slider edits, playhead revisits and transition
/// scrubbing back over already-seen instants skip the FFmpeg
/// process entirely. It does not make preview live video: the
/// native compositor seam (native_compositor.dart) remains
/// unimplemented and effected=false; this only removes
/// redundant still extraction from the labelled still path.
///
/// Byte-bounded LRU: entries are PNG byte lists; eviction is
/// least-recently-used until the total fits [maxBytes]. A
/// single frame larger than the budget is never stored.
/// Keys must capture everything that changes the pixels; the
/// controller builds them (see editor_controller.dart). A
/// media file replaced on disk under the same path can serve
/// a stale still until eviction — the same staleness the
/// proxy path already accepts, bounded by the small cache.
library;

import 'dart:typed_data';

class PreviewStillCache {
  PreviewStillCache({this.maxBytes = 32 * 1024 * 1024});

  /// Total PNG bytes retained (default 32 MiB, roughly 16-64
  /// proxy-resolution stills depending on content).
  final int maxBytes;

  final Map<String, Uint8List> _entries = {};
  int _bytes = 0;
  int _hits = 0;
  int _misses = 0;

  int get entryCount => _entries.length;
  int get totalBytes => _bytes;
  int get hits => _hits;
  int get misses => _misses;

  /// Returns the cached still for [key], marking it most
  /// recently used, or null on a miss.
  Uint8List? get(String key) {
    final value = _entries.remove(key);
    if (value == null) {
      _misses++;
      return null;
    }
    _entries[key] = value;
    _hits++;
    return value;
  }

  /// Stores [value] under [key], evicting least-recently-used
  /// entries until the byte budget fits. Null/oversize values
  /// are not stored.
  void put(String key, Uint8List? value) {
    final existing = _entries.remove(key);
    if (existing != null) _bytes -= existing.length;
    if (value == null || value.length > maxBytes) return;
    _entries[key] = value;
    _bytes += value.length;
    while (_bytes > maxBytes && _entries.length > 1) {
      final lruKey = _entries.keys.first;
      _bytes -= _entries.remove(lruKey)!.length;
    }
  }

  void clear() {
    _entries.clear();
    _bytes = 0;
  }

  /// Cache key for a raw source still.
  static String rawKey(String path, Duration at) =>
      'raw|$path|${at.inMicroseconds}';

  /// Cache key for an FFmpeg graph still: the filter string
  /// carries every effect parameter, so any slider edit that
  /// changes pixels changes the key.
  static String graphKey(String filter, String path, double localSeconds) =>
      'graph|$path|${localSeconds.toStringAsFixed(3)}|$filter';
}
