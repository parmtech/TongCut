import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tongcut/design/theme.dart';
import 'package:tongcut/design/tokens.dart';
import 'package:tongcut/home/draft_store.dart';
import 'package:tongcut/home/template_catalog.dart';
import 'package:tongcut/screens/editor_screen.dart';
import 'package:tongcut/screens/home_screen.dart';
import 'package:tongcut/screens/templates_screen.dart';

/// Golden pixel tests (slice 15 + slice D full screens, 9.8).
///
/// The design-screenshot harness (design_screenshots_test.dart) is
/// opt-in capture only; this file pixel-compares a small set of
/// deterministic renders against committed goldens in
/// test/goldens/, in CI (flutter-ci `golden` job). Scenes are built
/// from the real theme/tokens/widgets with the bundled Noto Sans
/// font loaded explicitly, fixed sizes and no clocks/randomness/
/// network, so the only cross-host variance is anti-aliasing --
/// hence a tolerance, not byte equality:
///
///   mean absolute channel difference <= 1.5 / 255, and
///   pixels with any channel differing by > 16 <= 0.5%.
///
/// That catches blank renders, brand-colour changes, layout
/// shifts and missing widgets; it does not catch a 1px nudge, and
/// it is not a device screenshot.
///
/// Run/update:
///   TONGCUT_GOLDEN=1 flutter test test/golden_pixel_test.dart
///   TONGCUT_GOLDEN_UPDATE=1 flutter test test/golden_pixel_test.dart
/// On failure the actual + diff PNGs land in
/// TONGCUT_GOLDEN_DIFF_DIR (default build/golden-diffs) and CI
/// uploads them as an artifact. Env-gated so the sharded
/// flutter-ci suite does not pay for rasterisation per shard;
/// the comparator unit tests below always run.

/// Result of comparing two same-sized RGBA buffers.
class GoldenDiff {
  const GoldenDiff({
    required this.meanAbsDiff,
    required this.badPixelFraction,
    required this.width,
    required this.height,
  });

  /// Mean absolute per-channel difference, 0..255.
  final double meanAbsDiff;

  /// Fraction of pixels with any RGB channel differing by > 16.
  final double badPixelFraction;
  final int width;
  final int height;

  bool get withinTolerance => meanAbsDiff <= 1.5 && badPixelFraction <= 0.005;

  @override
  String toString() =>
      'meanAbsDiff=${meanAbsDiff.toStringAsFixed(3)}/255 '
      'badPixels=${(badPixelFraction * 100).toStringAsFixed(3)}% '
      '(${width}x$height)';
}

/// Compares raw RGBA buffers. Throws on size mismatch (a golden
/// of the wrong size is a failure, never a pass).
GoldenDiff compareRgba(
  Uint8List actual,
  Uint8List golden,
  int width,
  int height,
) {
  final expected = width * height * 4;
  if (actual.length != expected || golden.length != expected) {
    throw ArgumentError(
      'RGBA size mismatch: actual ${actual.length}, golden '
      '${golden.length}, expected $expected for ${width}x$height',
    );
  }
  var totalAbs = 0;
  var badPixels = 0;
  for (var i = 0; i < expected; i += 4) {
    var bad = false;
    for (var c = 0; c < 3; c++) {
      final d = (actual[i + c] - golden[i + c]).abs();
      totalAbs += d;
      if (d > 16) bad = true;
    }
    if (bad) badPixels++;
  }
  final pixels = width * height;
  return GoldenDiff(
    meanAbsDiff: totalAbs / (pixels * 3),
    badPixelFraction: badPixels / pixels,
    width: width,
    height: height,
  );
}

void main() {
  group('golden comparator (always runs)', () {
    Uint8List rgba(List<int> pixels) => Uint8List.fromList(pixels);

    test('identical buffers pass with zero diff', () {
      final diff = compareRgba(
        rgba([10, 20, 30, 255, 200, 100, 50, 255]),
        rgba([10, 20, 30, 255, 200, 100, 50, 255]),
        2,
        1,
      );
      expect(diff.meanAbsDiff, 0);
      expect(diff.badPixelFraction, 0);
      expect(diff.withinTolerance, isTrue);
    });

    test('small anti-aliasing noise passes, gross change fails', () {
      final golden = rgba(List.filled(100 * 4, 128));
      final noisy = rgba(List.filled(100 * 4, 129));
      expect(compareRgba(noisy, golden, 10, 10).withinTolerance, isTrue);
      final blank = rgba(List.filled(100 * 4, 0));
      final diff = compareRgba(blank, golden, 10, 10);
      expect(diff.withinTolerance, isFalse);
      expect(diff.badPixelFraction, 1.0);
    });

    test('size mismatch throws instead of passing', () {
      expect(
        () => compareRgba(rgba([0, 0, 0, 255]), rgba([0, 0, 0, 255]), 2, 2),
        throwsArgumentError,
      );
    });
  });

  final update = Platform.environment['TONGCUT_GOLDEN_UPDATE'] == '1';
  final enabled = update || Platform.environment['TONGCUT_GOLDEN'] == '1';

  group('golden pixel renders', () {
    setUpAll(() async {
      if (!enabled) return;
      TestWidgetsFlutterBinding.ensureInitialized();
      // Load every declared font (MaterialIcons + bundled OFL
      // families) plus a Roboto substitute from bundled Noto,
      // exactly like the design-screenshot harness: headless
      // tests have no platform font, and unloaded families
      // render as blocks, which would make the goldens useless.
      Future<void> load(String family, List<String> assets) async {
        final loader = FontLoader(family);
        for (final asset in assets) {
          loader.addFont(rootBundle.load(asset));
        }
        await loader.load();
      }

      final manifest =
          jsonDecode(await rootBundle.loadString('FontManifest.json')) as List;
      for (final entry in manifest.cast<Map<String, Object?>>()) {
        await load(entry['family']! as String, [
          for (final font
              in (entry['fonts']! as List).cast<Map<String, Object?>>())
            font['asset']! as String,
        ]);
      }
      await load('Roboto', [
        'assets/fonts/NotoSans-Regular.ttf',
        'assets/fonts/NotoSans-Bold.ttf',
      ]);
      await load('Noto Sans', [
        'assets/fonts/NotoSans-Regular.ttf',
        'assets/fonts/NotoSans-Bold.ttf',
      ]);
    });

    /// Real theme with text styles pointed at bundled Noto Sans
    /// (headless default-family substitute, as in the screenshot
    /// harness); every colour/shape is tongCutTheme()'s.
    ThemeData goldenTheme() {
      final base = tongCutTheme(fontFamily: 'Noto Sans');
      return base.copyWith(
        textTheme: base.textTheme.apply(fontFamily: 'Noto Sans'),
        primaryTextTheme: base.primaryTextTheme.apply(fontFamily: 'Noto Sans'),
        chipTheme: base.chipTheme.copyWith(
          labelStyle: base.chipTheme.labelStyle?.copyWith(
            fontFamily: 'Noto Sans',
          ),
        ),
        filledButtonTheme: FilledButtonThemeData(
          style: base.filledButtonTheme.style?.copyWith(
            textStyle: const WidgetStatePropertyAll(
              TextStyle(fontFamily: 'Noto Sans', fontWeight: FontWeight.w700),
            ),
          ),
        ),
      );
    }

    Future<void> checkGolden(
      WidgetTester tester,
      String name,
      Size size,
      Widget scene,
    ) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: goldenTheme(),
          home: RepaintBoundary(
            key: const Key('golden-boundary'),
            child: scene,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(const Key('golden-boundary')),
      );
      late Uint8List actualRgba;
      late Uint8List actualPng;
      late int width;
      late int height;
      await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 1.0);
        width = image.width;
        height = image.height;
        actualRgba = (await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        ))!.buffer.asUint8List();
        actualPng = (await image.toByteData(format: ui.ImageByteFormat.png))!
            .buffer
            .asUint8List();
        image.dispose();
      });
      final goldenFile = File('test/goldens/$name.png');
      if (update) {
        goldenFile.parent.createSync(recursive: true);
        goldenFile.writeAsBytesSync(actualPng, flush: true);
        // ignore: avoid_print
        print('golden updated ${goldenFile.path} ${width}x$height');
        return;
      }
      expect(
        goldenFile.existsSync(),
        isTrue,
        reason:
            'missing golden ${goldenFile.path}; regenerate with '
            'TONGCUT_GOLDEN_UPDATE=1 and review the image',
      );
      late GoldenDiff diff;
      await tester.runAsync(() async {
        final codec = await ui.instantiateImageCodec(
          goldenFile.readAsBytesSync(),
        );
        final frame = await codec.getNextFrame();
        final goldenImage = frame.image;
        expect(goldenImage.width, width, reason: '$name golden width');
        expect(goldenImage.height, height, reason: '$name golden height');
        final goldenRgba = (await goldenImage.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        ))!.buffer.asUint8List();
        diff = compareRgba(actualRgba, goldenRgba, width, height);
        if (!diff.withinTolerance) {
          final diffDir = Directory(
            Platform.environment['TONGCUT_GOLDEN_DIFF_DIR'] ??
                'build/golden-diffs',
          )..createSync(recursive: true);
          File('${diffDir.path}/$name-actual.png')
              .writeAsBytesSync(actualPng, flush: true);
          File('${diffDir.path}/$name-golden.png')
              .writeAsBytesSync(goldenFile.readAsBytesSync(), flush: true);
          // Diff image: red where a channel differs by > 16,
          // dimmed actual elsewhere.
          final diffRgba = Uint8List(actualRgba.length);
          for (var i = 0; i < actualRgba.length; i += 4) {
            final bad =
                (actualRgba[i] - goldenRgba[i]).abs() > 16 ||
                (actualRgba[i + 1] - goldenRgba[i + 1]).abs() > 16 ||
                (actualRgba[i + 2] - goldenRgba[i + 2]).abs() > 16;
            if (bad) {
              diffRgba[i] = 255;
              diffRgba[i + 3] = 255;
            } else {
              diffRgba[i] = actualRgba[i] ~/ 3;
              diffRgba[i + 1] = actualRgba[i + 1] ~/ 3;
              diffRgba[i + 2] = actualRgba[i + 2] ~/ 3;
              diffRgba[i + 3] = 255;
            }
          }
          final diffImage = await _imageFromRgba(diffRgba, width, height);
          final diffPng = (await diffImage.toByteData(
            format: ui.ImageByteFormat.png,
          ))!.buffer.asUint8List();
          File('${diffDir.path}/$name-diff.png')
              .writeAsBytesSync(diffPng, flush: true);
          diffImage.dispose();
        }
        goldenImage.dispose();
      });
      // ignore: avoid_print
      print('golden $name $diff');
      expect(
        diff.withinTolerance,
        isTrue,
        reason:
            '$name pixel diff out of tolerance: $diff '
            '(actual/diff PNGs in golden-diffs artifact)',
      );
    }

    testWidgets('palette + chrome', (tester) async {
      await checkGolden(
        tester,
        'palette_chrome',
        const Size(390, 480),
        const _PaletteChromeScene(),
      );
    }, skip: !enabled);

    testWidgets('timeline strip', (tester) async {
      await checkGolden(
        tester,
        'timeline_strip',
        const Size(720, 300),
        const _TimelineStripScene(),
      );
    }, skip: !enabled);

    // Slice D (9.8): full real screens at phone/tablet/desktop.
    // Deterministic state only: empty draft store in a temp dir
    // with a fixed clock, default editor project, bundled
    // templates preloaded through the real loader. Headless
    // renders, not device screenshots.
    const screenSizes = <String, Size>{
      'phone': Size(390, 844),
      'tablet': Size(834, 1112),
      'desktop': Size(1440, 900),
    };
    for (final entry in screenSizes.entries) {
      testWidgets('full screen home ${entry.key}', (tester) async {
        // Fixed path: HomeScreen prints the drafts directory,
        // so a random temp suffix would make the golden
        // nondeterministic across hosts.
        final dir = Directory('/tmp/tc-golden-home')
          ..createSync(recursive: true);
        for (final entity in dir.listSync()) {
          entity.deleteSync(recursive: true);
        }
        await checkGolden(
          tester,
          'screen_home_${entry.key}',
          entry.value,
          HomeScreen(
            store: DraftStore(dir, clock: () => DateTime.utc(2027, 1, 1, 12)),
            clock: () => DateTime.utc(2027, 1, 1, 12),
          ),
        );
      }, skip: !enabled);

      testWidgets('full screen editor ${entry.key}', (tester) async {
        await checkGolden(
          tester,
          'screen_editor_${entry.key}',
          entry.value,
          const EditorScreen(),
        );
      }, skip: !enabled);

      testWidgets('full screen templates ${entry.key}', (tester) async {
        final templates = await tester.runAsync(loadStarterTemplates);
        await checkGolden(
          tester,
          'screen_templates_${entry.key}',
          entry.value,
          TemplatesScreen(
            onUseTemplate: (_) {},
            loader: () async => templates!,
          ),
        );
      }, skip: !enabled);
    }

    testWidgets('export options', (tester) async {
      await checkGolden(
        tester,
        'export_options',
        const Size(390, 560),
        const _ExportOptionsScene(),
      );
    }, skip: !enabled);
  });
}

Future<ui.Image> _imageFromRgba(Uint8List rgba, int width, int height) {
  final completer = ui.ImmutableBuffer.fromUint8List(rgba);
  return completer.then((buffer) {
    final descriptor = ui.ImageDescriptor.raw(
      buffer,
      width: width,
      height: height,
      pixelFormat: ui.PixelFormat.rgba8888,
    );
    return descriptor.instantiateCodec().then(
      (codec) => codec.getNextFrame().then((frame) => frame.image),
    );
  });
}

/// Brand palette + app chrome from the real tokens/theme.
class _PaletteChromeScene extends StatelessWidget {
  const _PaletteChromeScene();

  @override
  Widget build(BuildContext context) {
    const swatches = [
      TcColors.matteLemon,
      TcColors.carbon900,
      TcColors.carbon700,
      TcColors.carbon500,
      TcColors.trackVideo,
      TcColors.trackText,
      TcColors.trackAudio,
      TcColors.trackCaption,
    ];
    return Scaffold(
      body: Padding(
        padding: const EdgeInsets.all(TcSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: TcColors.matteLemon,
                    borderRadius: BorderRadius.circular(TcRadius.md),
                  ),
                  child: const Icon(
                    Icons.content_cut,
                    color: TcColors.onMatteLemon,
                  ),
                ),
                const SizedBox(width: TcSpacing.md),
                const Text('TongCut', style: TcType.display),
              ],
            ),
            const SizedBox(height: TcSpacing.lg),
            const Text('Create a video', style: TcType.headline),
            const SizedBox(height: TcSpacing.sm),
            const Text(
              'Matte Lemon on carbon — own design tokens.',
              style: TcType.bodySecondary,
            ),
            const SizedBox(height: TcSpacing.lg),
            Wrap(
              spacing: TcSpacing.sm,
              children: [
                for (final color in swatches)
                  Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: color,
                      borderRadius: BorderRadius.circular(TcRadius.sm),
                      border: Border.all(color: TcColors.outline),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: TcSpacing.lg),
            Row(
              children: [
                FilledButton(
                  onPressed: () {},
                  child: const Text('New project'),
                ),
                const SizedBox(width: TcSpacing.md),
                OutlinedButton(
                  onPressed: () {},
                  child: const Text('Templates'),
                ),
              ],
            ),
            const SizedBox(height: TcSpacing.md),
            const Wrap(
              spacing: TcSpacing.sm,
              children: [
                Chip(label: Text('Video')),
                Chip(label: Text('Text')),
                Chip(label: Text('Audio')),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Timeline track rows in the real track colours + playhead.
class _TimelineStripScene extends StatelessWidget {
  const _TimelineStripScene();

  Widget _clip(double left, double width, Color color, String label) {
    return Positioned(
      left: left,
      width: width,
      top: 6,
      bottom: 6,
      child: Container(
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(TcRadius.sm),
        ),
        alignment: Alignment.centerLeft,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Text(
          label,
          style: const TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w600,
            color: Colors.white,
          ),
        ),
      ),
    );
  }

  Widget _row(Color color, List<Widget> clips) {
    return Container(
      height: 52,
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: TcColors.carbon800,
        borderRadius: BorderRadius.circular(TcRadius.sm),
      ),
      child: Stack(children: clips),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Padding(
        padding: const EdgeInsets.all(TcSpacing.md),
        child: Stack(
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Timeline', style: TcType.title),
                const SizedBox(height: TcSpacing.md),
                _row(TcColors.trackVideo, [
                  _clip(0, 220, TcColors.trackVideo, 'clip-1.mp4'),
                  _clip(228, 180, TcColors.trackVideo, 'clip-2.mp4'),
                  _clip(416, 240, TcColors.trackOverlay, 'overlay.png'),
                ]),
                _row(TcColors.trackText, [
                  _clip(60, 300, TcColors.trackText, 'Title text'),
                  _clip(420, 200, TcColors.trackCaption, 'Caption cue'),
                ]),
                _row(TcColors.trackAudio, [
                  _clip(0, 656, TcColors.trackAudio, 'music-loop.wav'),
                ]),
              ],
            ),
            Positioned(
              left: 320,
              top: 0,
              bottom: 0,
              child: Container(width: 2, color: TcColors.matteLemon),
            ),
          ],
        ),
      ),
    );
  }
}

/// Export preset rows from real Material widgets + theme.
class _ExportOptionsScene extends StatelessWidget {
  const _ExportOptionsScene();

  Widget _preset(String label, String detail, bool selected) {
    return Container(
      margin: const EdgeInsets.only(bottom: TcSpacing.sm),
      padding: const EdgeInsets.all(TcSpacing.md),
      decoration: BoxDecoration(
        color: selected ? TcColors.carbon600 : TcColors.carbon800,
        borderRadius: BorderRadius.circular(TcRadius.md),
        border: Border.all(
          color: selected ? TcColors.matteLemon : TcColors.outline,
          width: selected ? 2 : 1,
        ),
      ),
      child: Row(
        children: [
          Icon(
            selected
                ? Icons.radio_button_checked
                : Icons.radio_button_unchecked,
            color: selected ? TcColors.matteLemon : TcColors.textMuted,
          ),
          const SizedBox(width: TcSpacing.md),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label, style: TcType.title),
              Text(detail, style: TcType.caption),
            ],
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Padding(
        padding: const EdgeInsets.all(TcSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Export', style: TcType.headline),
            const SizedBox(height: TcSpacing.lg),
            _preset('720p', '1280 × 720 · H.264', false),
            _preset('1080p', '1920 × 1080 · H.264', true),
            _preset('4K', '3840 × 2160 · H.265', false),
            const SizedBox(height: TcSpacing.md),
            const Text('Bitrate', style: TcType.label),
            Slider(value: 0.6, onChanged: (_) {}),
            Row(
              children: [
                const Expanded(
                  child: Text('Watermark-free', style: TcType.body),
                ),
                Switch(value: true, onChanged: (_) {}),
              ],
            ),
            const SizedBox(height: TcSpacing.lg),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: () {},
                child: const Text('Export video'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
