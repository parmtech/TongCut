/// Parameterised own music loops (slice J, tally 6.2/8.5).
///
/// A parameterised loop is a small declarative JSON definition
/// (`music/<id>.json`: chord progression as MIDI notes, bpm, mood
/// and beat metadata) instead of a bundled WAV binary. The WAV is
/// synthesised deterministically on install/preview with the same
/// sine+harmonic recipe the pack generator uses for its WAV loops
/// (fundamental + 2nd/3rd harmonics + root bass, per-chord
/// attack/release envelope so the loop joins cleanly), so hundreds
/// of loops cost kilobytes in the pack, not megabytes. No samples,
/// no third-party music, no network: the definition is the asset,
/// hash/licence-verified like every other pack asset before use.
library;

import 'dart:math' as math;
import 'dart:typed_data';

/// One parameterised music-loop definition. Ranges are validated
/// fail-closed: a definition outside them is refused by name at
/// parse time, never clamped into a different loop.
class MusicLoopPreset {
  /// Creates a preset; throws [ArgumentError] outside the ranges.
  MusicLoopPreset({
    required this.id,
    required this.name,
    required this.bpm,
    required this.mood,
    required this.seconds,
    required this.sampleRate,
    required this.channels,
    required this.chordsMidi,
    this.beatsPerBar = 4,
    this.firstBeatOffsetSeconds = 0,
    this.tags = const [],
  }) {
    if (id.trim().isEmpty || name.trim().isEmpty) {
      throw ArgumentError('Music loop id/name must not be empty');
    }
    if (bpm < 30 || bpm > 240) {
      throw ArgumentError.value(bpm, 'bpm', 'Within 30..240');
    }
    if (mood.trim().isEmpty) {
      throw ArgumentError('Music loop $id needs a mood');
    }
    if (!seconds.isFinite || seconds < 0.5 || seconds > 30) {
      throw ArgumentError.value(seconds, 'seconds', 'Within 0.5..30');
    }
    if (sampleRate < 8000 || sampleRate > 48000) {
      throw ArgumentError.value(sampleRate, 'sampleRate', 'Within 8000..48000');
    }
    if (channels != 1) {
      throw ArgumentError.value(
        channels,
        'channels',
        'Parameterised loops are mono (1)',
      );
    }
    if (chordsMidi.isEmpty || chordsMidi.length > 16) {
      throw ArgumentError('Music loop $id needs 1..16 chords');
    }
    for (final chord in chordsMidi) {
      if (chord.isEmpty || chord.length > 8) {
        throw ArgumentError('Music loop $id chords need 1..8 notes');
      }
      for (final note in chord) {
        if (note < 12 || note > 108) {
          throw ArgumentError.value(note, 'chordsMidi', 'MIDI within 12..108');
        }
      }
    }
    if (beatsPerBar < 1 || beatsPerBar > 12) {
      throw ArgumentError.value(beatsPerBar, 'beatsPerBar', 'Within 1..12');
    }
    if (!firstBeatOffsetSeconds.isFinite ||
        firstBeatOffsetSeconds < 0 ||
        firstBeatOffsetSeconds > 2) {
      throw ArgumentError.value(
        firstBeatOffsetSeconds,
        'firstBeatOffsetSeconds',
        'Within 0..2',
      );
    }
    if (tags.length > 24 ||
        tags.any((t) => t.trim().isEmpty || t.length > 40)) {
      throw ArgumentError('Music loop $id tags must be 1..40 chars, max 24');
    }
  }

  /// Loop id, e.g. `sunrise-pop-c` (file `music/<id>.json`).
  final String id;

  /// Display name.
  final String name;

  /// Tempo in beats per minute.
  final int bpm;

  /// Mood/category (`calm`, `energetic`, ...).
  final String mood;

  /// Loop length in seconds.
  final double seconds;

  /// Synthesised WAV sample rate.
  final int sampleRate;

  /// Synthesised WAV channels (mono only).
  final int channels;

  /// Chord progression: one list of MIDI notes per chord.
  final List<List<int>> chordsMidi;

  /// Beats per bar for beat-grid trim/looping.
  final int beatsPerBar;

  /// Offset of the first beat from the loop start, seconds.
  final double firstBeatOffsetSeconds;

  /// Own descriptive search tags.
  final List<String> tags;

  /// Seconds between beats at [bpm].
  double get beatIntervalSeconds => 60.0 / bpm;

  /// Exact synthesised WAV size in bytes (44-byte header + 16-bit PCM).
  int get wavBytes => 44 + (seconds * sampleRate).round() * channels * 2;

  static const _knownKeys = {
    'id',
    'kind',
    'name',
    'format',
    'synthVersion',
    'bpm',
    'mood',
    'seconds',
    'sampleRate',
    'channels',
    'chordsMidi',
    'beatsPerBar',
    'firstBeatOffsetSeconds',
    'tags',
  };

  /// Parses a `music/<id>.json` parameterised definition. Unknown
  /// keys, a wrong format/synth version, or non-integer MIDI notes
  /// are refused, never coerced.
  factory MusicLoopPreset.fromJson(Map<String, Object?> json) {
    for (final key in json.keys) {
      if (!_knownKeys.contains(key)) {
        throw FormatException('Music loop: unknown key "$key"; refusing');
      }
    }
    if (json['kind'] != 'music' || json['format'] != 'parameterised') {
      throw FormatException(
        'Music loop format must be kind=music format=parameterised, '
        'got kind=${json['kind']} format=${json['format']}',
      );
    }
    if (json['synthVersion'] != 1) {
      throw FormatException(
        'Music loop synthVersion ${json['synthVersion']} not supported '
        '(this TongCut synthesises version 1)',
      );
    }
    String s(String key) {
      final value = json[key];
      if (value is String) return value;
      throw FormatException('Music loop field "$key" must be a string');
    }

    int i(String key) {
      final value = json[key];
      if (value is int) return value;
      throw FormatException('Music loop field "$key" must be an integer');
    }

    double d(String key) {
      final value = json[key];
      if (value is num) return value.toDouble();
      throw FormatException('Music loop field "$key" must be a number');
    }

    final rawChords = json['chordsMidi'];
    if (rawChords is! List) {
      throw const FormatException('Music loop chordsMidi must be a list');
    }
    final chords = <List<int>>[];
    for (final rawChord in rawChords) {
      if (rawChord is! List || rawChord.any((n) => n is! int)) {
        throw const FormatException(
          'Music loop chordsMidi must be lists of integer MIDI notes',
        );
      }
      chords.add([for (final n in rawChord) n as int]);
    }
    final rawTags = json['tags'];
    if (rawTags != null &&
        (rawTags is! List || rawTags.any((t) => t is! String))) {
      throw const FormatException('Music loop tags must be a list of strings');
    }
    return MusicLoopPreset(
      id: s('id'),
      name: s('name'),
      bpm: i('bpm'),
      mood: s('mood'),
      seconds: d('seconds'),
      sampleRate: i('sampleRate'),
      channels: i('channels'),
      chordsMidi: chords,
      beatsPerBar: json['beatsPerBar'] == null ? 4 : i('beatsPerBar'),
      firstBeatOffsetSeconds: json['firstBeatOffsetSeconds'] == null
          ? 0
          : d('firstBeatOffsetSeconds'),
      tags: rawTags == null
          ? const []
          : [for (final t in rawTags as List) t as String],
    );
  }

  /// Problems where this definition disagrees with its pack
  /// manifest [meta] (empty = consistent). A pack whose manifest
  /// advertises one loop and whose definition synthesises another
  /// is refused by the caller.
  List<String> metaProblems(Map<String, Object?> meta) {
    final problems = <String>[];
    void check(String key, Object? expected) {
      final actual = meta[key];
      final matches = expected is num && actual is num
          ? (actual.toDouble() - expected.toDouble()).abs() < 1e-9
          : actual == expected;
      if (!matches) {
        problems.add('$id: meta.$key is $actual, definition says $expected');
      }
    }

    check('format', 'parameterised');
    check('bpm', bpm);
    check('mood', mood);
    check('seconds', seconds);
    check('sampleRate', sampleRate);
    check('channels', channels);
    check('beatsPerBar', beatsPerBar);
    final metaChords = meta['chordsMidi'];
    var chordsMatch =
        metaChords is List && metaChords.length == chordsMidi.length;
    if (chordsMatch) {
      for (var c = 0; c < chordsMidi.length; c++) {
        final metaChord = metaChords[c];
        if (metaChord is! List ||
            metaChord.length != chordsMidi[c].length ||
            [
              for (var n = 0; n < chordsMidi[c].length; n++)
                metaChord[n] == chordsMidi[c][n],
            ].contains(false)) {
          chordsMatch = false;
          break;
        }
      }
    }
    if (!chordsMatch) {
      problems.add('$id: meta.chordsMidi does not match the definition');
    }
    return problems;
  }

  /// Synthesises the loop as a 16-bit PCM mono WAV, deterministically:
  /// same definition, same bytes, every run and platform (the recipe
  /// mirrors the pack generator's WAV loops).
  Uint8List synthesizeWav() {
    final frames = (seconds * sampleRate).round();
    final perChord = frames ~/ chordsMidi.length;
    final dataBytes = frames * channels * 2;
    final out = Uint8List(44 + dataBytes);
    final view = ByteData.sublistView(out);
    void tag(int offset, String text) {
      for (var i = 0; i < text.length; i++) {
        out[offset + i] = text.codeUnitAt(i);
      }
    }

    tag(0, 'RIFF');
    view.setUint32(4, 36 + dataBytes, Endian.little);
    tag(8, 'WAVE');
    tag(12, 'fmt ');
    view.setUint32(16, 16, Endian.little);
    view.setUint16(20, 1, Endian.little); // PCM
    view.setUint16(22, channels, Endian.little);
    view.setUint32(24, sampleRate, Endian.little);
    view.setUint32(28, sampleRate * channels * 2, Endian.little);
    view.setUint16(32, channels * 2, Endian.little);
    view.setUint16(34, 16, Endian.little);
    tag(36, 'data');
    view.setUint32(40, dataBytes, Endian.little);

    double freq(int midi) => 440.0 * math.pow(2, (midi - 69) / 12).toDouble();
    for (var i = 0; i < frames; i++) {
      final chordIndex = math.min(i ~/ perChord, chordsMidi.length - 1);
      final chord = chordsMidi[chordIndex];
      final t = i / sampleRate;
      final local = (i % perChord) / perChord;
      final env =
          math.min(local / 0.08, 1.0) * math.min((1.0 - local) / 0.12, 1.0);
      var v = 0.0;
      for (final midi in chord) {
        final f = freq(midi);
        v += math.sin(2 * math.pi * f * t);
        v += 0.35 * math.sin(2 * math.pi * 2 * f * t);
        v += 0.12 * math.sin(2 * math.pi * 3 * f * t);
      }
      v += 0.8 * math.sin(2 * math.pi * freq(chord[0] - 12) * t);
      final sample = (v * env * 0.16).clamp(-1.0, 1.0) * 32767;
      view.setInt16(44 + i * 2, sample.round(), Endian.little);
    }
    return out;
  }
}
