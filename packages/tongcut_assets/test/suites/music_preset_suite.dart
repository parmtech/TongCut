/// Parameterised music loops (slice J): parse/validate fail-closed,
/// deterministic non-silent WAV synthesis, manifest-meta agreement.
library;

import 'dart:typed_data';

import 'package:tongcut_assets/tongcut_assets.dart';

import '../harness.dart';

Map<String, Object?> _doc() => {
      'id': 'test-loop',
      'kind': 'music',
      'name': 'Test Loop',
      'format': 'parameterised',
      'synthVersion': 1,
      'bpm': 120,
      'mood': 'energetic',
      'seconds': 4.0,
      'sampleRate': 22050,
      'channels': 1,
      'chordsMidi': [
        [60, 64, 67],
        [57, 60, 64],
        [53, 57, 60],
        [55, 59, 62],
      ],
      'beatsPerBar': 4,
      'firstBeatOffsetSeconds': 0.0,
      'tags': ['energetic', 'parameterised'],
    };

void registerMusicPresetSuite(Harness h) {
  h.test('parameterised loop synthesises deterministic non-silent WAV', () {
    final preset = MusicLoopPreset.fromJson(_doc());
    h.expectEq(preset.beatIntervalSeconds, 0.5);
    h.expectEq(preset.wavBytes, 44 + 4 * 22050 * 2);
    final wav = preset.synthesizeWav();
    h.expectEq(wav.length, preset.wavBytes);
    h.expectEq(String.fromCharCodes(wav.sublist(0, 4)), 'RIFF');
    h.expectEq(String.fromCharCodes(wav.sublist(8, 12)), 'WAVE');
    final view = ByteData.sublistView(wav);
    h.expectEq(view.getUint32(24, Endian.little), 22050);
    h.expectEq(view.getUint16(22, Endian.little), 1);
    var peak = 0;
    var sumSquares = 0.0;
    for (var i = 44; i + 1 < wav.length; i += 2) {
      final sample = view.getInt16(i, Endian.little);
      if (sample.abs() > peak) peak = sample.abs();
      sumSquares += sample * sample;
    }
    h.expectTrue(peak > 4000, 'peak $peak must be clearly audible');
    h.expectTrue(peak <= 32767);
    h.expectTrue(sumSquares > 0);
    // Deterministic: same definition, byte-identical WAV.
    h.expectEq(sha256Hex(preset.synthesizeWav()), sha256Hex(wav));
    // A different progression synthesises different audio.
    final other = MusicLoopPreset.fromJson(
      _doc()
        ..['chordsMidi'] = [
          [62, 66, 69],
          [59, 62, 66],
          [57, 61, 64],
          [59, 62, 66],
        ],
    );
    h.expectTrue(sha256Hex(other.synthesizeWav()) != sha256Hex(wav));
  });

  h.test('parameterised loop refuses invalid definitions', () {
    void refuses(Map<String, Object?> doc, String why) {
      var threw = false;
      try {
        MusicLoopPreset.fromJson(doc);
      } on Object {
        threw = true;
      }
      h.expectTrue(threw, why);
    }

    refuses(_doc()..['format'] = 'wav', 'wrong format');
    refuses(_doc()..['synthVersion'] = 2, 'unknown synth version');
    refuses(_doc()..['url'] = 'https://example.invalid/x', 'unknown key');
    refuses(_doc()..['bpm'] = 999, 'bpm out of range');
    refuses(_doc()..['channels'] = 2, 'stereo refused, not faked');
    refuses(_doc()..['chordsMidi'] = <Object?>[], 'no chords');
    refuses(
      _doc()
        ..['chordsMidi'] = [
          [60.5, 64],
        ],
      'non-integer MIDI note',
    );
    refuses(
      _doc()
        ..['chordsMidi'] = [
          [200],
        ],
      'MIDI note out of range',
    );
    refuses(_doc()..['mood'] = '', 'empty mood');
  });

  h.test('definition/manifest meta disagreement is named', () {
    final preset = MusicLoopPreset.fromJson(_doc());
    final meta = <String, Object?>{
      'format': 'parameterised',
      'bpm': 120,
      'mood': 'energetic',
      'seconds': 4.0,
      'sampleRate': 22050,
      'channels': 1,
      'beatsPerBar': 4,
      'chordsMidi': [
        [60, 64, 67],
        [57, 60, 64],
        [53, 57, 60],
        [55, 59, 62],
      ],
    };
    h.expectListEq(preset.metaProblems(meta), const <String>[]);
    final wrongBpm = Map<String, Object?>.of(meta)..['bpm'] = 90;
    h.expectTrue(preset.metaProblems(wrongBpm).isNotEmpty);
    final wrongChords = Map<String, Object?>.of(meta)
      ..['chordsMidi'] = [
        [61, 64, 67],
        [57, 60, 64],
        [53, 57, 60],
        [55, 59, 62],
      ];
    h.expectTrue(preset.metaProblems(wrongChords).isNotEmpty);
  });
}
