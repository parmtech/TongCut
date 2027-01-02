import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tongcut/editor/effect_library.dart';
import 'package:tongcut/home/template_catalog.dart';
import 'package:tongcut/editor/music_library.dart';

/// Slice G: body-effects depth (3.8, classic CV, no
/// segmentation), library depth 3 (3.11/6.2/8.5, pack
/// 1.6.0). Beauty accuracy lives in tongcut_beauty
/// test/run_slice_g_tests.dart; metrics capture CI is
/// .github/workflows/beauty-metrics-capture.yml. Real
/// face/device NOT RUN.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('body effects depth (3.8)', () {
    test('19 own body presets (16 slice-G + 3 slice-I cutouts), ids present + labelled', () {
      final body = libraryEffectsIn(EffectCategory.body);
      expect(body, hasLength(19));
      final ids = body.map((e) => e.id).toSet();
      expect(
        ids,
        containsAll([
          'body-motion-glow',
          'body-motion-silhouette',
          'body-rim-light',
          'body-contour-lines',
          'body-backdrop-blur',
          'body-colour-centre',
          'body-chroma-pop',
          'body-strobe-trail',
        ]),
      );
      // Segmentation-free honesty is in the descriptions the
      // sheet shows, not just in code comments.
      String desc(String id) => body.firstWhere((e) => e.id == id).description;
      expect(desc('body-motion-glow'), contains('not a body mask'));
      expect(desc('body-motion-silhouette'), contains('not a'));
      expect(desc('body-backdrop-blur'), contains('not'));
      expect(desc('body-backdrop-blur'), contains('segmentation'));
      expect(desc('body-colour-centre'), contains('centre-weighted'));
      // Temporal flags: motion/trail looks are temporal.
      for (final id in [
        'body-motion-glow',
        'body-motion-silhouette',
        'body-strobe-trail',
      ]) {
        expect(body.firstWhere((e) => e.id == id).temporal, isTrue, reason: id);
      }
    });

    test('new presets compile to allowlisted classic-CV filters', () {
      String chains(String id) => libraryEffectChains(
        [AppliedLibraryEffect(id: id, strength: 0.7)],
        inputLabel: 'in',
        outputLabel: 'out',
        scratchPrefix: 'x',
        width: 320,
        height: 240,
      ).join(';');
      expect(
        chains('body-motion-glow'),
        contains('tblend=all_mode=difference'),
      );
      expect(
        chains('body-motion-silhouette'),
        contains('tblend=all_mode=difference'),
      );
      expect(chains('body-backdrop-blur'), contains('maskedmerge'));
      expect(chains('body-backdrop-blur'), contains('geq='));
      expect(chains('body-colour-centre'), contains('maskedmerge'));
      expect(chains('body-rim-light'), contains('edgedetect=mode=colormix'));
      expect(chains('body-contour-lines'), contains('edgedetect='));
      expect(chains('body-chroma-pop'), contains('hue=s='));
      expect(chains('body-strobe-trail'), contains('lagfun='));
      // Range enable gate reaches the final blend for masked
      // presets too.
      final gated = libraryEffectChains(
        const [AppliedLibraryEffect(id: 'body-backdrop-blur', strength: 0.7)],
        inputLabel: 'in',
        outputLabel: 'out',
        scratchPrefix: 'x',
        width: 320,
        height: 240,
        enable: 'between(t,1,2)',
      ).join(';');
      expect(gated, contains("enable='between(t,1,2)'"));
      // No GPL filter names anywhere in the body catalogue
      // (slice-I cutouts have no fragment; chains refuse).
      for (final preset in libraryEffectsIn(EffectCategory.body)) {
        if (preset.segmentationPrerender) continue;
        final c = chains(preset.id);
        // GPL eq filter only (allowlisted geq= must not trip).
        expect(
          RegExp(r'(^|[,;\]])eq=').hasMatch(c),
          isFalse,
          reason: '${preset.id} eq',
        );
        for (final gpl in ['boxblur', 'hqdn3d', 'negate']) {
          expect(c, isNot(contains(gpl)), reason: '${preset.id} $gpl');
        }
      }
    });

    test(
      'real FFmpeg: motion silhouette lights movement, not stills',
      () async {
        if (!await _hasFfmpeg()) {
          markTestSkipped('no ffmpeg on this host');
          return;
        }
        // Moving white box on black: frame difference is large
        // at the box edges; a static frame differences to ~0.
        final moving = await _meanLumaOfEffect(
          'body-motion-silhouette',
          "nullsrc=s=160x120:r=10:d=0.5,geq=lum='if(between(X,10+80*T,40+80*T)*between(Y,40,70),255,0)':cb=128:cr=128",
        );
        final still = await _meanLumaOfEffect(
          'body-motion-silhouette',
          "nullsrc=s=160x120:r=10:d=0.5,geq=lum='if(between(X,60,90)*between(Y,40,70),255,0)':cb=128:cr=128",
        );
        expect(
          moving,
          greaterThan(still + 1),
          reason: 'moving $moving vs still $still',
        );
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );

    test('real FFmpeg: backdrop blur keeps centre sharper', () async {
      if (!await _hasFfmpeg()) {
        markTestSkipped('no ffmpeg on this host');
        return;
      }
      // Checkerboard everywhere: centre patch keeps contrast,
      // corner patch is blurred flat by the centre mask.
      final frame = await _effectFrame(
        'body-backdrop-blur',
        "nullsrc=s=160x120:r=10:d=0.2,geq=lum='if(eq(mod(floor(X/8)+floor(Y/8),2),0),230,30)':cb=128:cr=128",
      );
      double patchStd(int x0, int y0) {
        var mean = 0.0;
        var n = 0;
        for (var y = y0; y < y0 + 24; y++) {
          for (var x = x0; x < x0 + 24; x++) {
            mean += frame[y * 160 + x];
            n++;
          }
        }
        mean /= n;
        var v = 0.0;
        for (var y = y0; y < y0 + 24; y++) {
          for (var x = x0; x < x0 + 24; x++) {
            final d = frame[y * 160 + x] - mean;
            v += d * d;
          }
        }
        return v / n;
      }

      final centre = patchStd(68, 48);
      final corner = patchStd(2, 2);
      expect(
        centre,
        greaterThan(corner * 4),
        reason: 'centre var $centre vs corner var $corner',
      );
    }, timeout: const Timeout(Duration(minutes: 2)));
  });

  group('library depth 3+4 (pack 1.7.0)', () {
    test('190 transitions, all xfade primitives valid', () async {
      final transitions = await loadStarterTransitions();
      expect(transitions, hasLength(190));
      for (final t in transitions) {
        expect(
          t.ffmpegFilter(offsetSeconds: 1),
          startsWith('xfade=transition=${t.xfade}:'),
          reason: t.id,
        );
      }
      expect(
        transitions.map((t) => t.id),
        containsAll(['fade-gentle', 'wipe-up-quick', 'blur-quick']),
      );
    });

    test('144 music loops, new tracks licensed + metadata', () async {
      final tracks = await loadBundledMusic();
      expect(tracks, hasLength(144));
      final run = tracks.firstWhere((t) => t.id == 'music-morning-run');
      expect(run.mood, 'energetic');
      expect(run.bpm, 128);
      expect(run.licence, 'MIT');
      final dir = await Directory.systemTemp.createTemp('tc-g-music-');
      addTearDown(() => dir.delete(recursive: true));
      final installed = await installBundledMusic(run, musicDirectory: dir);
      expect(File(installed.path).lengthSync(), run.bytes);
    });

    test('new templates cross-reference real pack ids', () async {
      final templates = await loadStarterTemplates();
      expect(templates, hasLength(168));
      final filters = (await loadStarterFilters()).map((f) => f.id).toSet();
      expect(filters, hasLength(160));
      final transitionIds = (await loadStarterTransitions())
          .map((t) => t.id)
          .toSet();
      for (final id in ['city-vlog-9x16', 'harvest-festival-16x9']) {
        final template = templates.firstWhere((t) => t.id == id);
        expect(filters, contains(template.filterId), reason: id);
        for (final slot in template.slots) {
          expect(transitionIds, contains(slot.transitionIn), reason: id);
        }
      }
    });
  });
}

Future<bool> _hasFfmpeg() async {
  try {
    final r = await Process.run('ffmpeg', ['-hide_banner', '-version']);
    return r.exitCode == 0;
  } on ProcessException {
    return false;
  }
}

/// Mean luma (0..255) of the last frame after [effectId].
Future<double> _meanLumaOfEffect(String effectId, String lavfi) async {
  final frame = await _effectFrame(effectId, lavfi, lastFrame: true);
  var sum = 0;
  for (final v in frame) {
    sum += v;
  }
  return sum / frame.length;
}

/// One 160x120 gray frame after [effectId] over [lavfi] input.
Future<List<int>> _effectFrame(
  String effectId,
  String lavfi, {
  bool lastFrame = false,
}) async {
  final chains = libraryEffectChains(
    [AppliedLibraryEffect(id: effectId, strength: 0.85)],
    inputLabel: '0:v',
    outputLabel: 'out',
    scratchPrefix: 'x',
    width: 160,
    height: 120,
  ).join(';');
  final r = await Process.run('ffmpeg', [
    '-v',
    'error',
    '-f',
    'lavfi',
    '-i',
    lavfi,
    '-filter_complex',
    lastFrame
        ? "$chains;[out]select='eq(n,4)',format=gray[gray]"
        : '$chains;[out]format=gray[gray]',
    '-map',
    '[gray]',
    '-frames:v',
    '1',
    '-f',
    'rawvideo',
    '-pix_fmt',
    'gray',
    '-',
  ], stdoutEncoding: null);
  expect(r.exitCode, 0, reason: '$effectId: ${r.stderr}');
  final bytes = r.stdout as List<int>;
  expect(bytes.length, greaterThanOrEqualTo(160 * 120));
  return bytes.sublist(bytes.length - 160 * 120);
}
