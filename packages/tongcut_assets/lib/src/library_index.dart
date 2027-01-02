/// Catalogue index for library-scale search (slice D, tally
/// 3.11/6.2/8.5).
///
/// The bundled pack is hundreds of own assets today and the owner
/// backlog is 10,000+ templates worldwide later. Browsing that
/// scale cannot linear-scan + rebuild every card: this index is the
/// architecture the catalogue grows into — an inverted token index
/// over id/name/category/tags/canvas, kind/category/tag facets, and
/// paged results so the UI only builds the visible page (the
/// templates grid is a virtualised sliver over [LibraryPage]).
///
/// Pure Dart, no I/O: build it from a parsed manifest (bundled +
/// installed packs merged by the caller) or from any entry list.
/// Search is deterministic: same index + same query = same order,
/// so tests and screenshots do not flake.
library;

import 'manifest.dart';

/// One searchable catalogue entry (a template, filter, music loop,
/// ...). [kind] is the [AssetKind] name for pack assets; callers
/// with their own kinds may use any stable string.
class LibraryEntry {
  /// Creates an entry.
  const LibraryEntry({
    required this.id,
    required this.kind,
    required this.name,
    this.category = '',
    this.tags = const [],
    this.canvas = '',
  });

  /// Stable unique id (pack asset id, e.g. `template-travel-diary-9x16`).
  final String id;

  /// Kind name, e.g. `template`, `filter`, `music`.
  final String kind;

  /// Display name.
  final String name;

  /// Own grouping (`wedding`, `travel`, `kids`, ...), '' if none.
  final String category;

  /// Own descriptive search tags from the manifest metadata.
  final List<String> tags;

  /// Canvas ratio for templates (`9:16`), '' otherwise.
  final String canvas;

  /// Entry for one pack asset: category/tags/canvas from its
  /// manifest metadata (missing metadata = empty, never invented).
  factory LibraryEntry.fromPackAsset(PackAsset asset) {
    final rawTags = asset.meta['tags'];
    return LibraryEntry(
      id: asset.id,
      kind: asset.kind.name,
      name: asset.name,
      category: asset.meta['category'] is String
          ? asset.meta['category'] as String
          : (asset.meta['mood'] is String ? asset.meta['mood'] as String : ''),
      tags: rawTags is List
          ? [
              for (final t in rawTags)
                if (t is String) t
            ]
          : const [],
      canvas:
          asset.meta['canvas'] is String ? asset.meta['canvas'] as String : '',
    );
  }
}

/// One page of search results.
class LibraryPage {
  /// Creates a page.
  const LibraryPage({
    required this.entries,
    required this.total,
    required this.offset,
    required this.limit,
  });

  /// Entries in this page, ranked (see [LibraryIndex.query]).
  final List<LibraryEntry> entries;

  /// Total matches before paging.
  final int total;

  /// Offset of this page into the ranked matches.
  final int offset;

  /// Page size requested.
  final int limit;

  /// Whether more matches exist after this page.
  bool get hasMore => offset + entries.length < total;
}

/// Facet counts for filter chips: how many matches each kind /
/// category would give for the current text+tag query.
class LibraryFacets {
  /// Creates facets.
  const LibraryFacets({
    required this.kinds,
    required this.categories,
    this.tags = const {},
    this.canvases = const {},
  });

  /// Kind name -> match count (only kinds with matches).
  final Map<String, int> kinds;

  /// Category -> match count (only categories with matches;
  /// uncategorised entries are not counted here).
  final Map<String, int> categories;

  /// Lower-cased tag -> match count (slice J: tag chips at
  /// library scale; an entry counts once per distinct tag).
  final Map<String, int> tags;

  /// Canvas ratio -> match count (templates; entries without a
  /// canvas are not counted here).
  final Map<String, int> canvases;
}

final _tokenSplit = RegExp(r'[^\p{L}\p{N}]+', unicode: true);

/// Search tokens for [text]: lower-cased letter/digit runs.
/// `Travel-Diary 9:16` -> `[travel, diary, 9, 16]`. Gurmukhi and
/// Devanagari words tokenise as whole words (combining marks are
/// letters/marks in the same run only when they follow a letter;
/// a leading mark is dropped, which is acceptable for search).
List<String> libraryTokens(String text) => [
      // Canvas ratios stay one token (`9:16` -> `9x16`) so a vertical
      // search never matches `16:9` through shared digit tokens.
      for (final token in text
          .toLowerCase()
          .replaceAllMapped(
            RegExp(r'(\d+):(\d+)'),
            (m) => '${m[1]}x${m[2]}',
          )
          .split(_tokenSplit))
        if (token.isNotEmpty) token,
    ];

/// Inverted-index catalogue search over [LibraryEntry]s.
class LibraryIndex {
  /// Builds the index. Duplicate ids are refused: a catalogue with
  /// two entries under one id would shadow silently at 10k scale,
  /// so it fails closed at build time instead.
  LibraryIndex(List<LibraryEntry> entries)
      : entries = List.unmodifiable(entries) {
    final seen = <String>{};
    for (var i = 0; i < entries.length; i++) {
      final entry = entries[i];
      if (!seen.add(entry.id)) {
        throw ArgumentError('Duplicate library entry id: ${entry.id}');
      }
      final tokens = <String>{
        ...libraryTokens(entry.id),
        ...libraryTokens(entry.name),
        ...libraryTokens(entry.category),
        for (final tag in entry.tags) ...libraryTokens(tag),
        ...libraryTokens(entry.canvas),
        entry.kind,
      };
      _entryTokens.add(tokens);
      for (final token in tokens) {
        (_postings[token] ??= []).add(i);
      }
    }
    _sortedTokens = _postings.keys.toList()..sort();
  }

  /// Index over every asset in a parsed pack manifest.
  factory LibraryIndex.fromManifest(AssetPackManifest manifest) =>
      LibraryIndex([
        for (final asset in manifest.assets) LibraryEntry.fromPackAsset(asset),
      ]);

  /// All entries, in caller order (ranking is per query).
  final List<LibraryEntry> entries;

  final List<Set<String>> _entryTokens = [];
  final Map<String, List<int>> _postings = {};
  late final List<String> _sortedTokens;

  /// Number of indexed entries.
  int get length => entries.length;

  /// Distinct categories present, sorted (filter-chip order).
  List<String> get categories {
    final found = <String>{
      for (final e in entries)
        if (e.category.isNotEmpty) e.category,
    }.toList()
      ..sort();
    return found;
  }

  /// Distinct kinds present, sorted.
  List<String> get kinds {
    final found = <String>{for (final e in entries) e.kind}.toList()..sort();
    return found;
  }

  /// Entry indices whose tokens match every query token (exact or
  /// prefix), with a rank score per index. Empty query = all.
  Map<int, int> _match(String text) {
    final queryTokens = libraryTokens(text);
    if (queryTokens.isEmpty) {
      return {for (var i = 0; i < entries.length; i++) i: 0};
    }
    Map<int, int>? current;
    for (final token in queryTokens) {
      final hits = <int, int>{};
      // Exact token hits rank above prefix hits.
      for (final i in _postings[token] ?? const <int>[]) {
        hits[i] = 2;
      }
      // Prefix range over the sorted token list (binary search),
      // so a 10k catalogue never scans every token per keystroke.
      var lo = 0;
      var hi = _sortedTokens.length;
      while (lo < hi) {
        final mid = (lo + hi) ~/ 2;
        if (_sortedTokens[mid].compareTo(token) < 0) {
          lo = mid + 1;
        } else {
          hi = mid;
        }
      }
      for (var t = lo; t < _sortedTokens.length; t++) {
        final candidate = _sortedTokens[t];
        if (!candidate.startsWith(token)) break;
        if (candidate == token) continue;
        for (final i in _postings[candidate]!) {
          hits.putIfAbsent(i, () => 1);
        }
      }
      if (current == null) {
        current = hits;
      } else {
        // AND across query tokens: keep only entries matching all.
        current.removeWhere((i, _) => !hits.containsKey(i));
        for (final i in current.keys.toList()) {
          current[i] = current[i]! + hits[i]!;
        }
      }
      if (current.isEmpty) break;
    }
    return current ?? const {};
  }

  bool _passes(
    LibraryEntry entry, {
    Set<String>? kinds,
    Set<String>? categories,
    Set<String>? tags,
    Set<String>? canvases,
  }) {
    if (canvases != null &&
        canvases.isNotEmpty &&
        !canvases.contains(entry.canvas)) {
      return false;
    }
    if (kinds != null && kinds.isNotEmpty && !kinds.contains(entry.kind)) {
      return false;
    }
    if (categories != null &&
        categories.isNotEmpty &&
        !categories.contains(entry.category)) {
      return false;
    }
    if (tags != null && tags.isNotEmpty) {
      final own = entry.tags.map((t) => t.toLowerCase()).toSet();
      if (!tags.every((t) => own.contains(t.toLowerCase()))) return false;
    }
    return true;
  }

  /// Ranked, paged search.
  ///
  /// Ranking: query-token score (exact > prefix, summed), then an
  /// exact/prefix display-name bonus, then name, then id — fully
  /// deterministic. [limit] must be positive; [offset] beyond the
  /// end returns an empty page with the true [LibraryPage.total],
  /// never an error, so a virtualised grid can ask safely.
  LibraryPage query({
    String text = '',
    Set<String>? kinds,
    Set<String>? categories,
    Set<String>? tags,
    Set<String>? canvases,
    int offset = 0,
    int limit = 60,
  }) {
    if (limit <= 0) {
      throw ArgumentError.value(limit, 'limit', 'must be positive');
    }
    if (offset < 0) {
      throw ArgumentError.value(offset, 'offset', 'must not be negative');
    }
    final matched = _match(text);
    final needle = text.trim().toLowerCase();
    final ranked = <(int, int)>[]; // (score, entry index)
    matched.forEach((i, score) {
      final entry = entries[i];
      if (!_passes(entry,
          kinds: kinds,
          categories: categories,
          tags: tags,
          canvases: canvases)) {
        return;
      }
      var rank = score * 10;
      if (needle.isNotEmpty) {
        final name = entry.name.toLowerCase();
        if (name == needle) {
          rank += 100;
        } else if (name.startsWith(needle)) {
          rank += 50;
        }
      }
      ranked.add((rank, i));
    });
    ranked.sort((a, b) {
      if (a.$1 != b.$1) return b.$1.compareTo(a.$1);
      final byName = entries[a.$2].name.compareTo(entries[b.$2].name);
      if (byName != 0) return byName;
      return entries[a.$2].id.compareTo(entries[b.$2].id);
    });
    final total = ranked.length;
    final page = offset >= total
        ? const <LibraryEntry>[]
        : [
            for (final (_, i) in ranked.skip(offset).take(limit)) entries[i],
          ];
    return LibraryPage(
      entries: page,
      total: total,
      offset: offset,
      limit: limit,
    );
  }

  /// Kind/category counts for [text]+[tags] (facet chips show what
  /// selecting them would yield; the category facet itself is not
  /// applied, matching standard faceted-search behaviour).
  LibraryFacets facets({String text = '', Set<String>? tags}) {
    final matched = _match(text);
    final kinds = <String, int>{};
    final categories = <String, int>{};
    final tagCounts = <String, int>{};
    final canvases = <String, int>{};
    for (final i in matched.keys) {
      final entry = entries[i];
      if (!_passes(entry, tags: tags)) continue;
      kinds[entry.kind] = (kinds[entry.kind] ?? 0) + 1;
      if (entry.category.isNotEmpty) {
        categories[entry.category] = (categories[entry.category] ?? 0) + 1;
      }
      for (final tag in entry.tags.map((t) => t.toLowerCase()).toSet()) {
        tagCounts[tag] = (tagCounts[tag] ?? 0) + 1;
      }
      if (entry.canvas.isNotEmpty) {
        canvases[entry.canvas] = (canvases[entry.canvas] ?? 0) + 1;
      }
    }
    return LibraryFacets(
      kinds: kinds,
      categories: categories,
      tags: tagCounts,
      canvases: canvases,
    );
  }
}
