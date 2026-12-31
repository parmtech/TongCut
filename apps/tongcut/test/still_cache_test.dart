/// Preview still cache (slice A, 1.9): byte-bounded LRU so
/// grade-slider edits / playhead revisits skip redundant FFmpeg
/// still extraction. Still-based preview stays labelled; the
/// cache never changes which pixels are shown, only whether
/// FFmpeg re-runs to produce identical bytes.
library;

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tongcut/preview/still_cache.dart';

Uint8List _bytes(int length, [int fill = 1]) =>
    Uint8List.fromList(List.filled(length, fill));

void main() {
  group('PreviewStillCache', () {
    test('hit returns identical bytes and counts', () {
      final cache = PreviewStillCache(maxBytes: 100);
      cache.put('a', _bytes(10, 7));
      expect(cache.get('a'), _bytes(10, 7));
      expect(cache.get('missing'), isNull);
      expect(cache.hits, 1);
      expect(cache.misses, 1);
      expect(cache.totalBytes, 10);
    });

    test('evicts least recently used until budget fits', () {
      final cache = PreviewStillCache(maxBytes: 30);
      cache.put('a', _bytes(15));
      cache.put('b', _bytes(15));
      expect(cache.get('a'), isNotNull); // a now most recent
      cache.put('c', _bytes(15)); // evicts b, not a
      expect(cache.get('b'), isNull);
      expect(cache.get('a'), isNotNull);
      expect(cache.get('c'), isNotNull);
      expect(cache.totalBytes, 30);
    });

    test('oversize and null values are never stored', () {
      final cache = PreviewStillCache(maxBytes: 10);
      cache.put('big', _bytes(11));
      cache.put('none', null);
      expect(cache.entryCount, 0);
      expect(cache.totalBytes, 0);
    });

    test('re-put replaces bytes without double counting', () {
      final cache = PreviewStillCache(maxBytes: 100);
      cache.put('a', _bytes(40));
      cache.put('a', _bytes(10));
      expect(cache.totalBytes, 10);
      expect(cache.entryCount, 1);
    });

    test('keys separate raw instants and graph filters', () {
      final raw1 = PreviewStillCache.rawKey('clip.mp4', Duration.zero);
      final raw2 = PreviewStillCache.rawKey(
        'clip.mp4',
        const Duration(milliseconds: 1),
      );
      expect(raw1, isNot(raw2));
      final graph1 = PreviewStillCache.graphKey('eq=1', 'clip.mp4', 0.5);
      final graph2 = PreviewStillCache.graphKey('eq=2', 'clip.mp4', 0.5);
      final graph3 = PreviewStillCache.graphKey('eq=1', 'clip.mp4', 0.501);
      expect(graph1, isNot(graph2));
      expect(graph1, isNot(graph3));
    });
  });
}
