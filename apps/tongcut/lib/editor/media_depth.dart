/// Media link/copy execution (slice 11): file identity
/// (size/mtime/SHA-256), copy-into-project-storage, missing
/// observation and folder scanning for relink.
///
/// Identity hashing: full SHA-256 up to [fullHashLimitBytes];
/// larger files get a sampled SHA-256 (head/middle/tail 1 MiB
/// windows + size) prefixed `sha256-sampled:` so the two
/// schemes are never compared against each other (core
/// enforces that). Pure Dart SHA-256 — no new dependency.
///
/// IO here is synchronous inside async signatures, like
/// draft_store: deterministic in widget tests (fake-async
/// zones never complete real IO futures) and bounded —
/// hashing reads at most [fullHashLimitBytes] whole or 3 MiB
/// sampled.
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:tongcut_core/tongcut_core.dart' as core;

/// Files at or below this size are hashed whole.
const int fullHashLimitBytes = 32 * 1024 * 1024;
const int _sampleWindowBytes = 1024 * 1024;

/// Observed identity of the file at [path], or a missing
/// observation when it does not exist / cannot be stat'ed.
/// [hash] false skips hashing (cheap health refresh); identity
/// comparison then rests on size/mtime, labelled as such by
/// core when no hash was recorded.
Future<core.MediaFileObservation> observeMediaFile(
  String path, {
  bool hash = true,
}) async {
  final file = File(path);
  try {
    final stat = file.statSync();
    if (stat.type != FileSystemEntityType.file) {
      return const core.MediaFileObservation.missing();
    }
    return core.MediaFileObservation(
      exists: true,
      fileSizeBytes: stat.size,
      fileModifiedAt: stat.modified.toUtc(),
      contentHash: hash ? hashMediaFileSync(file, stat.size) : null,
    );
  } on FileSystemException {
    return const core.MediaFileObservation.missing();
  }
}

/// Synchronous existence+size+mtime observation (no hash) for
/// health checks that must not block the UI on hashing.
core.MediaFileObservation observeMediaFileSync(String path) {
  try {
    final stat = File(path).statSync();
    if (stat.type != FileSystemEntityType.file) {
      return const core.MediaFileObservation.missing();
    }
    return core.MediaFileObservation(
      exists: true,
      fileSizeBytes: stat.size,
      fileModifiedAt: stat.modified.toUtc(),
    );
  } on FileSystemException {
    return const core.MediaFileObservation.missing();
  }
}

/// Scheme-prefixed content hash of [file] (see library doc).
String hashMediaFileSync(File file, int sizeBytes) {
  final raf = file.openSync();
  try {
    if (sizeBytes <= fullHashLimitBytes) {
      final sha = Sha256();
      var remaining = sizeBytes;
      while (remaining > 0) {
        final chunk = raf.readSync(
          remaining > _sampleWindowBytes ? _sampleWindowBytes : remaining,
        );
        if (chunk.isEmpty) break;
        sha.add(chunk);
        remaining -= chunk.length;
      }
      return 'sha256:${sha.digestHex()}';
    }
    final sha = Sha256();
    sha.add(Uint8List.fromList('tongcut-sampled:$sizeBytes:'.codeUnits));
    for (final offset in [
      0,
      (sizeBytes - _sampleWindowBytes) ~/ 2,
      sizeBytes - _sampleWindowBytes,
    ]) {
      raf.setPositionSync(offset);
      sha.add(raf.readSync(_sampleWindowBytes));
    }
    return 'sha256-sampled:${sha.digestHex()}';
  } finally {
    raf.closeSync();
  }
}

/// Copies [sourcePath] into [libraryDir]/[projectId]/ as
/// `<mediaId>-<basename>` (temp + rename, never a torn copy).
/// Returns the copy path. Throws [FileSystemException] with
/// the reason when the source cannot be read or the copy
/// cannot be written — copy-mode import then refuses honestly
/// instead of silently linking.
Future<String> copyMediaIntoProject({
  required String sourcePath,
  required Directory libraryDir,
  required String projectId,
  required String mediaId,
}) async {
  final source = File(sourcePath);
  if (!source.existsSync()) {
    throw FileSystemException(
      'Cannot copy media: source file not found',
      sourcePath,
    );
  }
  final safeProject = projectId.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
  final dir = Directory('${libraryDir.path}/$safeProject');
  dir.createSync(recursive: true);
  final base = sourcePath.replaceAll('\\', '/').split('/').last;
  final safeBase = base.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
  final target = File('${dir.path}/$mediaId-$safeBase');
  if (target.path == source.absolute.path) return target.path;
  final temp = File(
    '${target.path}.tmp-${DateTime.now().microsecondsSinceEpoch}',
  );
  source.copySync(temp.path);
  temp.renameSync(target.path);
  return target.path;
}

/// Result of a relink folder scan: candidates plus whether
/// the file cap truncated the walk (stated to the user, never
/// silent — a missing match may simply be beyond the cap).
class RelinkFolderScan {
  const RelinkFolderScan({
    required this.candidates,
    required this.truncated,
    required this.foldersVisited,
  });
  final List<core.RelinkCandidate> candidates;
  final bool truncated;
  final int foldersVisited;
}

/// Files under [folderPath], RECURSIVELY (slice B: relink
/// folders are usually a moved project/media tree, not one
/// flat folder), as relink candidates with size/mtime/hash
/// observed. Breadth-first so shallow files win the cap;
/// symlinked directories are not followed and visited
/// canonical paths are de-duplicated, so link cycles cannot
/// loop the walk. Depth is capped at [maxDepth] and files at
/// [maxFiles]; hitting either sets [RelinkFolderScan.truncated].
/// Probing (kind/duration) is the caller's job — candidates
/// carry [core.MediaKind.other] until probed; matching by
/// hash/name+size/name does not need the probe.
Future<RelinkFolderScan> scanRelinkFolderDetailed(
  String folderPath, {
  int maxFiles = 2000,
  int maxDepth = 12,
}) async {
  final rootDir = Directory(folderPath);
  if (!rootDir.existsSync()) {
    throw FileSystemException('Folder not found', folderPath);
  }
  final candidates = <core.RelinkCandidate>[];
  var truncated = false;
  var foldersVisited = 0;
  final visited = <String>{};
  // Breadth-first queue of (directory, depth).
  final queue = <(Directory, int)>[(rootDir, 0)];
  while (queue.isNotEmpty) {
    final (dir, depth) = queue.removeAt(0);
    String canonical;
    try {
      canonical = dir.resolveSymbolicLinksSync();
    } on FileSystemException {
      continue;
    }
    if (!visited.add(canonical)) continue;
    foldersVisited++;
    final List<FileSystemEntity> entities;
    try {
      entities = dir.listSync(followLinks: false)
        ..sort((a, b) => a.path.compareTo(b.path));
    } on FileSystemException {
      continue; // unreadable subfolder: skip, keep scanning
    }
    for (final entity in entities) {
      if (entity is Directory) {
        if (depth < maxDepth) {
          queue.add((entity, depth + 1));
        } else {
          truncated = true;
        }
        continue;
      }
      if (entity is! File) continue;
      if (candidates.length >= maxFiles) {
        truncated = true;
        continue;
      }
      final observed = await observeMediaFile(entity.path);
      if (!observed.exists) continue;
      candidates.add(
        core.RelinkCandidate(
          uri: entity.path,
          kind: core.MediaKind.other,
          fileSizeBytes: observed.fileSizeBytes,
          fileModifiedAt: observed.fileModifiedAt,
          contentHash: observed.contentHash,
        ),
      );
    }
  }
  candidates.sort((a, b) => a.uri.compareTo(b.uri));
  return RelinkFolderScan(
    candidates: candidates,
    truncated: truncated,
    foldersVisited: foldersVisited,
  );
}

/// Back-compat wrapper returning only the candidates.
Future<List<core.RelinkCandidate>> scanRelinkFolder(
  String folderPath, {
  int maxFiles = 2000,
}) async =>
    (await scanRelinkFolderDetailed(folderPath, maxFiles: maxFiles)).candidates;

/// Minimal streaming SHA-256 (FIPS 180-4), dependency-free.
class Sha256 {
  static const _k = [
    0x428a2f98,
    0x71374491,
    0xb5c0fbcf,
    0xe9b5dba5,
    0x3956c25b,
    0x59f111f1,
    0x923f82a4,
    0xab1c5ed5,
    0xd807aa98,
    0x12835b01,
    0x243185be,
    0x550c7dc3,
    0x72be5d74,
    0x80deb1fe,
    0x9bdc06a7,
    0xc19bf174,
    0xe49b69c1,
    0xefbe4786,
    0x0fc19dc6,
    0x240ca1cc,
    0x2de92c6f,
    0x4a7484aa,
    0x5cb0a9dc,
    0x76f988da,
    0x983e5152,
    0xa831c66d,
    0xb00327c8,
    0xbf597fc7,
    0xc6e00bf3,
    0xd5a79147,
    0x06ca6351,
    0x14292967,
    0x27b70a85,
    0x2e1b2138,
    0x4d2c6dfc,
    0x53380d13,
    0x650a7354,
    0x766a0abb,
    0x81c2c92e,
    0x92722c85,
    0xa2bfe8a1,
    0xa81a664b,
    0xc24b8b70,
    0xc76c51a3,
    0xd192e819,
    0xd6990624,
    0xf40e3585,
    0x106aa070,
    0x19a4c116,
    0x1e376c08,
    0x2748774c,
    0x34b0bcb5,
    0x391c0cb3,
    0x4ed8aa4a,
    0x5b9cca4f,
    0x682e6ff3,
    0x748f82ee,
    0x78a5636f,
    0x84c87814,
    0x8cc70208,
    0x90befffa,
    0xa4506ceb,
    0xbef9a3f7,
    0xc67178f2,
  ];

  final _h = Uint32List.fromList([
    0x6a09e667,
    0xbb67ae85,
    0x3c6ef372,
    0xa54ff53a,
    0x510e527f,
    0x9b05688c,
    0x1f83d9ab,
    0x5be0cd19,
  ]);
  final _buffer = BytesBuilder(copy: false);
  int _length = 0;

  void add(List<int> bytes) {
    _length += bytes.length;
    _buffer.add(bytes);
    final pending = _buffer.takeBytes();
    var offset = 0;
    while (pending.length - offset >= 64) {
      _block(pending, offset);
      offset += 64;
    }
    if (offset < pending.length) {
      _buffer.add(Uint8List.sublistView(pending, offset));
    }
  }

  String digestHex() {
    final bitLength = _length * 8;
    final tail = BytesBuilder(copy: false)
      ..add(_buffer.takeBytes())
      ..addByte(0x80);
    while (tail.length % 64 != 56) {
      tail.addByte(0);
    }
    final lengthBytes = ByteData(8)..setUint64(0, bitLength);
    tail.add(lengthBytes.buffer.asUint8List());
    final bytes = tail.takeBytes();
    for (var offset = 0; offset < bytes.length; offset += 64) {
      _block(bytes, offset);
    }
    return _h.map((v) => v.toRadixString(16).padLeft(8, '0')).join();
  }

  static int _rotr(int x, int n) => ((x >> n) | (x << (32 - n))) & 0xFFFFFFFF;

  void _block(Uint8List bytes, int offset) {
    final w = Uint32List(64);
    final view = ByteData.sublistView(bytes, offset, offset + 64);
    for (var i = 0; i < 16; i++) {
      w[i] = view.getUint32(i * 4);
    }
    for (var i = 16; i < 64; i++) {
      final s0 = _rotr(w[i - 15], 7) ^ _rotr(w[i - 15], 18) ^ (w[i - 15] >> 3);
      final s1 = _rotr(w[i - 2], 17) ^ _rotr(w[i - 2], 19) ^ (w[i - 2] >> 10);
      w[i] = (w[i - 16] + s0 + w[i - 7] + s1) & 0xFFFFFFFF;
    }
    var a = _h[0], b = _h[1], c = _h[2], d = _h[3];
    var e = _h[4], f = _h[5], g = _h[6], h = _h[7];
    for (var i = 0; i < 64; i++) {
      final s1 = _rotr(e, 6) ^ _rotr(e, 11) ^ _rotr(e, 25);
      final ch = (e & f) ^ (~e & g);
      final t1 = (h + s1 + ch + _k[i] + w[i]) & 0xFFFFFFFF;
      final s0 = _rotr(a, 2) ^ _rotr(a, 13) ^ _rotr(a, 22);
      final maj = (a & b) ^ (a & c) ^ (b & c);
      final t2 = (s0 + maj) & 0xFFFFFFFF;
      h = g;
      g = f;
      f = e;
      e = (d + t1) & 0xFFFFFFFF;
      d = c;
      c = b;
      b = a;
      a = (t1 + t2) & 0xFFFFFFFF;
    }
    _h[0] = (_h[0] + a) & 0xFFFFFFFF;
    _h[1] = (_h[1] + b) & 0xFFFFFFFF;
    _h[2] = (_h[2] + c) & 0xFFFFFFFF;
    _h[3] = (_h[3] + d) & 0xFFFFFFFF;
    _h[4] = (_h[4] + e) & 0xFFFFFFFF;
    _h[5] = (_h[5] + f) & 0xFFFFFFFF;
    _h[6] = (_h[6] + g) & 0xFFFFFFFF;
    _h[7] = (_h[7] + h) & 0xFFFFFFFF;
  }
}
