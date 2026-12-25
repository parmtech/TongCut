/// Stable, dependency-free string hashing for cache keys and job ids.
///
/// FNV-1a 64-bit over UTF-8 bytes. This is *not* cryptographic: it
/// names derived files, it does not prove content identity (that is
/// SourceFingerprint.contentHash's job, computed by the platform
/// layer). The cache index stores the full identity string beside
/// each entry and verifies it on lookup, so a hash collision is a
/// cache miss, never a wrong file served. Not exported.
library;

import 'dart:convert';

/// FNV-1a 64-bit hash of [input] as 16 lower-case hex digits.
/// Deterministic across runs, platforms and Dart versions (unlike
/// [Object.hashCode], which is explicitly not stable).
String stableHashHex(String input) {
  // FNV-1a 64: offset basis and prime. Dart ints are 64-bit signed
  // on native platforms; mask after each multiply to stay in range.
  var hash = 0xcbf29ce484222325;
  const prime = 0x100000001b3;
  const mask = 0xFFFFFFFFFFFFFFFF;
  for (final byte in utf8.encode(input)) {
    hash ^= byte;
    hash = (hash * prime) & mask;
  }
  // Render as unsigned hex (hash may be negative as a signed int).
  final unsigned = hash.toUnsigned(64);
  return unsigned.toRadixString(16).padLeft(16, '0');
}
