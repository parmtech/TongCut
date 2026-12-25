/// Deterministic id generation for model objects.
///
/// Core never invents ids inside edit operations (callers pass new ids
/// explicitly, which keeps operations pure and tests exact). This
/// generator is the convenience the app layer uses to mint them:
/// `clip-1`, `clip-2`, ... per prefix, seeded past existing ids so a
/// reopened project never reissues an id already in use.
class IdGenerator {
  /// Creates a generator, optionally seeded with ids already in use.
  IdGenerator([Iterable<String> existingIds = const []]) {
    for (final id in existingIds) {
      observe(id);
    }
  }

  final Map<String, int> _counters = {};

  /// Records an existing id so future ids skip past its number.
  void observe(String id) {
    final match = RegExp(r'^(.*)-(\d+)$').firstMatch(id);
    if (match == null) return;
    final prefix = match.group(1)!;
    final number = int.parse(match.group(2)!);
    final current = _counters[prefix] ?? 0;
    if (number > current) _counters[prefix] = number;
  }

  /// Next id for [prefix], e.g. `next('clip')` -> `clip-1`.
  String next(String prefix) {
    final number = (_counters[prefix] ?? 0) + 1;
    _counters[prefix] = number;
    return '$prefix-$number';
  }
}
