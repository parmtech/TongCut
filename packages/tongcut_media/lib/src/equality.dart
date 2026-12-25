/// Internal deep-equality helpers for the immutable model classes.
///
/// Not exported from the package: model classes expose `==`/`hashCode`
/// and callers should not depend on these helpers.
library;

/// Element-wise equality for lists (elements compared with `==`).
bool listEquals<T>(List<T> a, List<T> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// Key-wise equality for maps (values compared with [deepEquals]).
bool mapEquals<K, V>(Map<K, V> a, Map<K, V> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (final key in a.keys) {
    if (!b.containsKey(key) || !deepEquals(a[key], b[key])) return false;
  }
  return true;
}

/// Deep equality for JSON-shaped values (maps, lists, scalars).
bool deepEquals(Object? a, Object? b) {
  if (identical(a, b)) return true;
  if (a is Map && b is Map) {
    if (a.length != b.length) return false;
    for (final key in a.keys) {
      if (!b.containsKey(key) || !deepEquals(a[key], b[key])) return false;
    }
    return true;
  }
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!deepEquals(a[i], b[i])) return false;
    }
    return true;
  }
  return a == b;
}

/// Hash consistent with [deepEquals] for JSON-shaped values.
int deepHash(Object? value) {
  if (value is Map) {
    return Object.hashAllUnordered(
      value.entries.map((e) => Object.hash(e.key, deepHash(e.value))),
    );
  }
  if (value is List) return Object.hashAll(value.map(deepHash));
  return value.hashCode;
}

/// Sentinel for `copyWith` methods that must distinguish "leave unchanged"
/// from "set to null".
const Object unset = Object();
