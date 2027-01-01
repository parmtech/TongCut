/// LibraryIndex: search/facets/pagination correctness + the
/// 10,000-entry architecture proof (synthetic catalogue generated
/// in-test; no 10k catalogue is bundled or claimed).
library;

import 'dart:io';

import 'package:tongcut_assets/tongcut_assets.dart';

import '../harness.dart';

void registerLibraryIndexSuite(Harness h) {
  final manifest = AssetPackManifest.parse(
    File('../../assets/starter/manifest.json').readAsStringSync(),
  );
  final index = LibraryIndex.fromManifest(manifest);

  h.test('index covers the whole bundled pack', () {
    h.expectEq(index.length, 480);
    h.expectTrue(index.categories.contains('kids'));
    h.expectTrue(index.categories.contains('wedding'));
    h.expectTrue(index.kinds.contains('template'));
    final page = index.query(kinds: {'template'}, limit: 200);
    h.expectEq(page.total, 64);
    h.expectEq(page.entries.length, 64);
    h.expectFalse(page.hasMore);
  });

  h.test('text search: exact, prefix, AND, tags, canvas', () {
    final kids = index.query(text: 'kids birthday', kinds: {'template'});
    h.expectTrue(kids.total >= 1);
    h.expectEq(kids.entries.first.name, 'Kids Birthday');
    final prefix = index.query(text: 'wedd', kinds: {'template'});
    h.expectTrue(prefix.total >= 3, 'prefix wedd -> ${prefix.total}');
    for (final e in prefix.entries) {
      h.expectTrue(
        e.name.toLowerCase().contains('wedd') ||
            e.category == 'wedding' ||
            e.tags.contains('wedding'),
        e.id,
      );
    }
    // Tag-only term finds depth assets through manifest meta.tags.
    final tagged = index.query(tags: {'tropical'});
    h.expectTrue(tagged.total >= 3, 'tropical tags -> ${tagged.total}');
    // Canvas tokens are searchable for templates.
    final vertical = index.query(text: '9:16', kinds: {'template'}, limit: 200);
    h.expectTrue(vertical.total > 10);
    for (final e in vertical.entries) {
      h.expectEq(e.canvas, '9:16', e.id);
    }
    // AND semantics: no entry matches both nonsense terms.
    h.expectEq(index.query(text: 'kids zzznope').total, 0);
  });

  h.test('facets count what selecting them would yield', () {
    final facets = index.facets(text: 'wedding');
    h.expectTrue((facets.categories['wedding'] ?? 0) >= 5);
    h.expectTrue((facets.kinds['template'] ?? 0) >= 3);
    final all = index.facets();
    var kindTotal = 0;
    all.kinds.forEach((_, count) => kindTotal += count);
    h.expectEq(kindTotal, 480);
  });

  h.test('pagination is stable, complete and safe past the end', () {
    final seen = <String>{};
    var offset = 0;
    while (true) {
      final page = index.query(kinds: {'filter'}, offset: offset, limit: 10);
      h.expectEq(page.total, 72);
      for (final e in page.entries) {
        h.expectTrue(seen.add(e.id), 'duplicate across pages: ${e.id}');
      }
      if (!page.hasMore) break;
      offset += page.entries.length;
    }
    h.expectEq(seen.length, 72);
    final past = index.query(offset: 99999, limit: 10);
    h.expectEq(past.entries.length, 0);
    h.expectEq(past.total, 480);
    var threw = false;
    try {
      index.query(limit: 0);
    } on ArgumentError {
      threw = true;
    }
    h.expectTrue(threw, 'limit 0 must throw');
  });

  h.test('duplicate ids fail closed at build time', () {
    var threw = false;
    try {
      LibraryIndex(const [
        LibraryEntry(id: 'x', kind: 'template', name: 'One'),
        LibraryEntry(id: 'x', kind: 'template', name: 'Two'),
      ]);
    } on ArgumentError {
      threw = true;
    }
    h.expectTrue(threw);
  });

  h.test('10,000-entry synthetic catalogue: search + paging', () {
    // Architecture proof only: generated entries, not bundled
    // content and not a claim that a 10k catalogue exists.
    const categories = [
      'wedding',
      'travel',
      'kids',
      'pets',
      'business',
      'sport',
      'food',
      'music',
      'family',
      'news',
      'home',
      'health',
    ];
    const canvases = ['9:16', '16:9', '1:1', '4:5'];
    final entries = <LibraryEntry>[
      for (var i = 0; i < 10000; i++)
        LibraryEntry(
          id: 'template-synth-$i',
          kind: 'template',
          name: 'Synth ${categories[i % categories.length]} $i',
          category: categories[i % categories.length],
          tags: ['synth', 'batch${i % 25}', categories[i % categories.length]],
          canvas: canvases[i % canvases.length],
        ),
    ];
    final watch = Stopwatch()..start();
    final big = LibraryIndex(entries);
    final buildMs = watch.elapsedMilliseconds;
    watch.reset();
    final page = big.query(text: 'wedding', limit: 60);
    final searchMs = watch.elapsedMilliseconds;
    // ignore: avoid_print
    print('library-index 10k: build ${buildMs}ms, search ${searchMs}ms');
    h.expectEq(big.length, 10000);
    // Every 12th entry is wedding (i % 12 == 0): 834 entries.
    h.expectEq(page.total, 834);
    h.expectEq(page.entries.length, 60);
    h.expectTrue(page.hasMore);
    final facets = big.facets(text: 'synth');
    h.expectEq(facets.kinds['template'], 10000);
    h.expectEq(facets.categories['wedding'], 834);
    // Deep page + tag facet stay exact at scale.
    final deep = big.query(tags: {'batch7'}, offset: 390, limit: 20);
    h.expectEq(deep.total, 400);
    h.expectEq(deep.entries.length, 10);
    h.expectFalse(deep.hasMore);
    // Deterministic: identical query, identical order.
    final again = big.query(text: 'wedding', limit: 60);
    h.expectListEq(
      [for (final e in again.entries) e.id],
      [for (final e in page.entries) e.id],
    );
  });
}
