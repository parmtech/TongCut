import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tongcut/beauty/face_landmarker_service.dart';
import 'package:tongcut/design/theme.dart';
import 'package:tongcut/editor/native_media_bridge.dart';
import 'package:tongcut/home/draft_store.dart';
import 'package:tongcut/home/drafts_directory.dart';
import 'package:tongcut/photo/photo_exporter.dart';
import 'package:tongcut/screens/home_screen.dart';
import 'package:tongcut/screens/photo_screen.dart';
import 'package:tongcut_assets/tongcut_assets.dart' as assets;
import 'package:tongcut_beauty/tongcut_beauty.dart' as beauty;
import 'package:tongcut_core/tongcut_core.dart' as core;

/// M2: mobile drafts directory (app-support via platform channel,
/// no temp fallback) + photo export wired (render session to
/// file/gallery). Native sides are pinned by the channel-contract
/// tests (android_media_test / ios_media_test), the Kotlin JVM
/// tests, and the instrumented/XCTest suites in CI; real-device
/// runs are NOT RUN.
class FakeBridge implements NativeMediaBridge {
  FakeBridge({
    required this.draftsPath,
    required this.exportsPath,
    this.draftsError,
    this.publishError,
  });

  final String draftsPath;
  final String exportsPath;
  final Object? draftsError;
  final Object? publishError;
  final List<(String, String)> publishedPhotos = [];

  @override
  Future<List<String>> pickMedia({required bool gallery}) async => const [];

  @override
  Future<String> publishExport(String path, String displayName) async =>
      'gallery-video-id';

  @override
  Future<String> publishPhoto(String path, String displayName) async {
    if (publishError != null) throw publishError!;
    publishedPhotos.add((path, displayName));
    return 'gallery-photo-id';
  }

  @override
  Future<String> importsDir() async => '$exportsPath/../imports';

  @override
  Future<String> exportsDir() async => exportsPath;

  @override
  Future<String> appFilesDir() async => exportsPath;

  @override
  Future<String> appSupportDir() async =>
      draftsPath.substring(0, draftsPath.length - '/drafts'.length);

  @override
  Future<String> draftsDir() async {
    if (draftsError != null) throw draftsError!;
    return draftsPath;
  }
}

/// Writes a [width]x[height] PNG: left half red, right half blue
/// (or a solid colour when [solid] is given).
Future<File> writeSourcePng(
  Directory dir,
  String name, {
  int width = 40,
  int height = 20,
  ui.Color? solid,
}) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  if (solid != null) {
    canvas.drawRect(
      ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
      ui.Paint()..color = solid,
    );
  } else {
    canvas.drawRect(
      ui.Rect.fromLTWH(0, 0, width / 2, height.toDouble()),
      ui.Paint()..color = const ui.Color(0xFFFF0000),
    );
    canvas.drawRect(
      ui.Rect.fromLTWH(width / 2, 0, width / 2, height.toDouble()),
      ui.Paint()..color = const ui.Color(0xFF0000FF),
    );
  }
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  picture.dispose();
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  final file = File('${dir.path}/$name');
  await file.writeAsBytes(data!.buffer.asUint8List(), flush: true);
  return file;
}

/// Decodes [file] and returns RGBA bytes + size.
Future<({Uint8List rgba, int width, int height})> decodeRgba(File file) async {
  final codec = await ui.instantiateImageCodec(await file.readAsBytes());
  final frame = await codec.getNextFrame();
  final image = frame.image;
  final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  final result = (
    rgba: data!.buffer.asUint8List(),
    width: image.width,
    height: image.height,
  );
  image.dispose();
  codec.dispose();
  return result;
}

({int r, int g, int b}) pixelAt(
  ({Uint8List rgba, int width, int height}) img,
  int x,
  int y,
) {
  final i = (y * img.width + x) * 4;
  return (r: img.rgba[i], g: img.rgba[i + 1], b: img.rgba[i + 2]);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('tongcut-m2-test');
  });
  tearDown(() async {
    if (tempDir.existsSync()) await tempDir.delete(recursive: true);
  });

  group('mobile drafts directory (no temp fallback)', () {
    test('rootFor throws on mobile without override', () {
      expect(
        () => DraftStore.rootFor(
          environment: const {'HOME': '/data/user/0/app'},
          isMobile: true,
          systemTempPath: '/tmp',
        ),
        throwsStateError,
      );
    });

    test('rootFor: override wins everywhere, desktop rules intact', () {
      expect(
        DraftStore.rootFor(
          environment: const {'TONGCUT_DRAFTS_DIR': '/explicit/drafts'},
          isMobile: true,
          systemTempPath: '/tmp',
        ).path,
        '/explicit/drafts',
      );
      expect(
        DraftStore.rootFor(
          environment: const {'HOME': '/home/you'},
          isMobile: false,
          systemTempPath: '/tmp',
        ).path,
        '/home/you/.tongcut/drafts',
      );
      expect(
        DraftStore.rootFor(
          environment: const {},
          isMobile: false,
          systemTempPath: '/tmp',
        ).path,
        '/tmp/tongcut/drafts',
      );
    });

    test('mobile resolution uses bridge app-support drafts', () async {
      final drafts = '${tempDir.path}/app-support/drafts';
      final bridge = FakeBridge(
        draftsPath: drafts,
        exportsPath: '${tempDir.path}/exports',
      );
      final dir = await resolveDraftsDirectory(
        bridge: bridge,
        isMobile: true,
        environment: const {},
        systemTempPath: '${tempDir.path}/SHOULD-NOT-BE-USED',
      );
      expect(dir.path, drafts);
      expect(dir.existsSync(), isTrue);
      expect(
        Directory('${tempDir.path}/SHOULD-NOT-BE-USED').existsSync(),
        isFalse,
      );
    });

    test('mobile channel failure fails closed, never temp', () async {
      final bridge = FakeBridge(
        draftsPath: '${tempDir.path}/app-support/drafts',
        exportsPath: '${tempDir.path}/exports',
        draftsError: StateError('channel missing'),
      );
      await expectLater(
        resolveDraftsDirectory(
          bridge: bridge,
          isMobile: true,
          environment: const {},
          systemTempPath: '${tempDir.path}/temp-fallback',
        ),
        throwsA(isA<DraftsDirectoryException>()),
      );
      expect(Directory('${tempDir.path}/temp-fallback').existsSync(), isFalse);
    });

    test('mobile without bridge / with bad path fails closed', () async {
      await expectLater(
        resolveDraftsDirectory(
          isMobile: true,
          environment: const {},
          systemTempPath: tempDir.path,
          // No bridge injected and this host is not Android/iOS,
          // so defaultNativeBridge() is null — exactly the
          // missing-channel case.
        ),
        throwsA(isA<DraftsDirectoryException>()),
      );
      for (final bad in ['', 'relative/drafts']) {
        await expectLater(
          resolveDraftsDirectory(
            bridge: FakeBridge(draftsPath: bad, exportsPath: tempDir.path),
            isMobile: true,
            environment: const {},
          ),
          throwsA(isA<DraftsDirectoryException>()),
          reason: 'path "$bad" must be refused',
        );
      }
    });

    test('override skips the channel even on mobile', () async {
      final bridge = FakeBridge(
        draftsPath: '${tempDir.path}/unused',
        exportsPath: tempDir.path,
        draftsError: StateError('must not be called'),
      );
      final dir = await resolveDraftsDirectory(
        bridge: bridge,
        isMobile: true,
        environment: {'TONGCUT_DRAFTS_DIR': '${tempDir.path}/explicit'},
      );
      expect(dir.path, '${tempDir.path}/explicit');
      expect(dir.existsSync(), isTrue);
    });

    test('openDefaultDraftStore persists drafts in app-support', () async {
      final drafts = '${tempDir.path}/app-support/drafts';
      final store = await openDefaultDraftStore(
        bridge: FakeBridge(
          draftsPath: drafts,
          exportsPath: '${tempDir.path}/exports',
        ),
        isMobile: true,
        environment: const {},
      );
      expect(store.root.path, drafts);
      final now = DateTime.utc(2026, 12, 26, 9);
      final project = core.Project(
        id: 'project-m2',
        name: 'M2 draft',
        canvas: core.CanvasSettings.vertical9x16(),
        timeline: core.Timeline(tracks: const []),
        createdAt: now,
        modifiedAt: now,
      );
      store.saveProject(project);
      expect(File('$drafts/project-m2.tongcut').existsSync(), isTrue);
      expect(store.loadProject('project-m2').name, 'M2 draft');
      expect(store.list().drafts, hasLength(1));
    });

    testWidgets('home shows honest error + retry when drafts fail', (
      tester,
    ) async {
      var attempts = 0;
      final good = DraftStore(Directory('${tempDir.path}/drafts'));
      await tester.pumpWidget(
        MaterialApp(
          theme: tongCutTheme(),
          home: HomeScreen(
            storeLoader: () async {
              attempts++;
              if (attempts == 1) {
                throw DraftsDirectoryException(
                  'channel could not report app-support',
                );
              }
              return good;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('home-drafts-error')), findsOneWidget);
      expect(find.textContaining('Drafts could not be opened'), findsOneWidget);
      await tester.tap(find.byKey(const Key('home-drafts-retry')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('home-drafts-error')), findsNothing);
      expect(find.byKey(const Key('entry-new-project')), findsOneWidget);
    });
  });

  group('photo export rendering', () {
    test('crop + flip + rotate render to PNG with right pixels', () async {
      final source = await writeSourcePng(tempDir, 'src.png');
      // Centre square crop of 40x20 is x=10..30 (left red, right
      // blue); flip makes left blue; one CW quarter-turn puts the
      // blue half on top.
      final session = beauty.PhotoEditSession(
        imageRef: source.path,
        imageWidth: 40,
        imageHeight: 20,
      ).withAspect(beauty.PhotoAspect.square);
      final edited = beauty.PhotoEditSession(
        imageRef: session.imageRef,
        imageWidth: 40,
        imageHeight: 20,
        aspect: session.aspect,
        crop: session.crop,
        rotationQuarterTurns: 1,
        flipHorizontal: true,
      );
      final outDir = Directory('${tempDir.path}/out');
      final result = await const PhotoExporter().export(
        session: edited,
        outputDir: outDir,
        displayName: 'edited.png',
      );
      expect(result.width, 20);
      expect(result.height, 20);
      expect(result.warnings, isEmpty);
      expect(result.file.existsSync(), isTrue);
      final img = await decodeRgba(result.file);
      final top = pixelAt(img, 10, 2);
      final bottom = pixelAt(img, 10, 17);
      expect(top.b, greaterThan(200), reason: 'top half blue: $top');
      expect(top.r, lessThan(60));
      expect(bottom.r, greaterThan(200), reason: 'bottom red: $bottom');
      expect(bottom.b, lessThan(60));
      // No temp residue.
      expect(outDir.listSync().where((e) => e.path.contains('.tmp-')), isEmpty);
    });

    test('filter colour matrix renders (mono preset greys red)', () async {
      final source = await writeSourcePng(
        tempDir,
        'red.png',
        width: 20,
        height: 20,
        solid: const ui.Color(0xFFFF0000),
      );
      final preset = assets.FilterPreset(
        id: 'mono-test',
        name: 'Mono Test',
        saturation: 0,
        gamma: 1.4,
      );
      final session = beauty.PhotoEditSession(
        imageRef: source.path,
        imageWidth: 20,
        imageHeight: 20,
        filter: beauty.PhotoFilterChoice(filterId: 'mono-test', strength: 100),
      );
      final result = await const PhotoExporter().export(
        session: session,
        preset: preset,
        outputDir: Directory('${tempDir.path}/out'),
      );
      final img = await decodeRgba(result.file);
      final px = pixelAt(img, 10, 10);
      // Saturation 0: r≈g≈b≈luma(red)=54.
      expect((px.r - px.g).abs(), lessThan(4), reason: '$px');
      expect((px.g - px.b).abs(), lessThan(4), reason: '$px');
      expect(px.r, inInclusiveRange(40, 70), reason: '$px');
      // Gamma not modelled is warned, not silent.
      expect(result.warnings.join(' '), contains('gamma/hue'));
    });

    test('missing filter preset fails closed', () async {
      final source = await writeSourcePng(tempDir, 'src.png');
      final session = beauty.PhotoEditSession(
        imageRef: source.path,
        imageWidth: 40,
        imageHeight: 20,
        filter: beauty.PhotoFilterChoice(filterId: 'gone', strength: 80),
      );
      await expectLater(
        const PhotoExporter().export(
          session: session,
          outputDir: Directory('${tempDir.path}/out'),
        ),
        throwsA(isA<PhotoExportException>()),
      );
    });

    test('beauty warning, sticker + text overlay drawn', () async {
      final source = await writeSourcePng(
        tempDir,
        'black.png',
        width: 100,
        height: 100,
        solid: const ui.Color(0xFF000000),
      );
      final session = beauty.PhotoEditSession(
        imageRef: source.path,
        imageWidth: 100,
        imageHeight: 100,
        beauty: beauty.BeautySettings.identity.withStrength(
          beauty.BeautyParameter.skinSmooth,
          60,
        ),
        texts: const [
          beauty.PhotoTextOverlay(
            id: 'text-1',
            text: 'TongCut',
            bounds: beauty.NormRect(0.05, 0.8, 0.9, 0.15),
            fontSizeFraction: 0.1,
          ),
        ],
        stickers: const [
          beauty.PhotoSticker(
            id: 'sticker-1',
            assetId: 'star',
            bounds: beauty.NormRect(0.8, 0.05, 0.15, 0.15),
          ),
        ],
      );
      // Slice 18: beauty renders when a face is detected; with
      // detection unavailable it is a labelled warning.
      final result = await const PhotoExporter(
        beautyDetector: FixedBeautyDetector(unavailableReason: 'test floor'),
      ).export(session: session, outputDir: Directory('${tempDir.path}/out'));
      final warnings = result.warnings.join(' ');
      expect(warnings, contains('not applied'));
      // Shape sticker artwork is drawn now, not warned away.
      expect(warnings, isNot(contains('not drawn')));
      final stickerImg = await decodeRgba(result.file);
      final starCentre = pixelAt(stickerImg, 87, 12);
      expect(starCentre.r, greaterThan(180), reason: 'star drawn: $starCentre');
      expect(starCentre.g, greaterThan(180), reason: '$starCentre');
      final img = await decodeRgba(result.file);
      var bright = 0;
      for (var y = 75; y < 100; y++) {
        for (var x = 0; x < 100; x++) {
          final px = pixelAt(img, x, y);
          if (px.r > 180 && px.g > 180 && px.b > 180) bright++;
        }
      }
      expect(bright, greaterThan(20), reason: 'text pixels drawn');
    });

    test('dimension mismatch + missing source fail honestly', () async {
      final source = await writeSourcePng(tempDir, 'src.png');
      await expectLater(
        const PhotoExporter().export(
          session: beauty.PhotoEditSession(
            imageRef: source.path,
            imageWidth: 41,
            imageHeight: 20,
          ),
          outputDir: Directory('${tempDir.path}/out'),
        ),
        throwsA(isA<PhotoExportException>()),
      );
      await expectLater(
        const PhotoExporter().export(
          session: beauty.PhotoEditSession(
            imageRef: '${tempDir.path}/nope.png',
            imageWidth: 40,
            imageHeight: 20,
          ),
          outputDir: Directory('${tempDir.path}/out'),
        ),
        throwsA(isA<PhotoExportException>()),
      );
    });

    test('oversize output scales with warning; names de-duplicate', () async {
      final source = await writeSourcePng(tempDir, 'src.png');
      final session = beauty.PhotoEditSession(
        imageRef: source.path,
        imageWidth: 40,
        imageHeight: 20,
      );
      final outDir = Directory('${tempDir.path}/out');
      const exporter = PhotoExporter(maxLongEdge: 10);
      final first = await exporter.export(
        session: session,
        outputDir: outDir,
        displayName: 'photo.jpg',
      );
      expect(first.width, 10);
      expect(first.height, 5);
      expect(first.warnings.join(' '), contains('scaled'));
      expect(first.file.path, endsWith('photo.png'));
      final second = await exporter.export(
        session: session,
        outputDir: outDir,
        displayName: 'photo.jpg',
      );
      expect(second.file.path, endsWith('photo-2.png'));
      expect(first.file.existsSync(), isTrue);
    });
  });

  group('photo export flow (file / gallery)', () {
    test('desktop writes PNG under <drafts>/exports', () async {
      final source = await writeSourcePng(tempDir, 'holiday.png');
      final store = DraftStore(Directory('${tempDir.path}/drafts'));
      final outcome = await exportPhotoSession(
        session: beauty.PhotoEditSession(
          imageRef: source.path,
          imageWidth: 40,
          imageHeight: 20,
        ),
        store: store,
        clock: () => DateTime.utc(2026, 12, 26, 10, 30),
      );
      expect(outcome.galleryId, isNull);
      expect(outcome.publishError, isNull);
      expect(
        outcome.result.file.path,
        startsWith('${tempDir.path}/drafts/exports/'),
      );
      expect(outcome.result.file.path, endsWith('.png'));
      expect(outcome.result.file.lengthSync(), greaterThan(0));
    });

    test('mobile renders to exports dir then publishes to gallery', () async {
      final source = await writeSourcePng(tempDir, 'holiday.png');
      final store = DraftStore(Directory('${tempDir.path}/drafts'));
      final bridge = FakeBridge(
        draftsPath: '${tempDir.path}/app-support/drafts',
        exportsPath: '${tempDir.path}/app-exports',
      );
      final outcome = await exportPhotoSession(
        session: beauty.PhotoEditSession(
          imageRef: source.path,
          imageWidth: 40,
          imageHeight: 20,
        ),
        store: store,
        bridge: bridge,
      );
      expect(outcome.galleryId, 'gallery-photo-id');
      expect(
        outcome.result.file.path,
        startsWith('${tempDir.path}/app-exports/'),
      );
      expect(bridge.publishedPhotos, hasLength(1));
      expect(bridge.publishedPhotos.single.$1, outcome.result.file.path);
      expect(bridge.publishedPhotos.single.$2, endsWith('.png'));
    });

    test('gallery publish failure keeps the rendered file', () async {
      final source = await writeSourcePng(tempDir, 'holiday.png');
      final store = DraftStore(Directory('${tempDir.path}/drafts'));
      final bridge = FakeBridge(
        draftsPath: '${tempDir.path}/app-support/drafts',
        exportsPath: '${tempDir.path}/app-exports',
        publishError: StateError('Photos permission denied'),
      );
      final outcome = await exportPhotoSession(
        session: beauty.PhotoEditSession(
          imageRef: source.path,
          imageWidth: 40,
          imageHeight: 20,
        ),
        store: store,
        bridge: bridge,
      );
      expect(outcome.galleryId, isNull);
      expect(outcome.publishError, isNotNull);
      expect(outcome.result.file.existsSync(), isTrue);
    });

    testWidgets('photo screen export button writes a real PNG', (tester) async {
      final store = DraftStore(Directory('${tempDir.path}/drafts'));
      late File source;
      await tester.runAsync(() async {
        source = await writeSourcePng(tempDir, 'pic.png');
      });
      tester.view.physicalSize = const Size(390, 2600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: tongCutTheme(),
          home: PhotoScreen(store: store, filterLoader: () async => const []),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('photo-path-field')),
        source.path,
      );
      await tester.runAsync(() async {
        await tester.tap(find.byKey(const Key('photo-load-button')));
        await Future<void>.delayed(const Duration(milliseconds: 500));
      });
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('photo-preview')), findsOneWidget);

      await tester.scrollUntilVisible(
        find.byKey(const Key('photo-export')),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(find.byKey(const Key('photo-export')));
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await tester.tap(find.byKey(const Key('photo-export')));
        await Future<void>.delayed(const Duration(milliseconds: 800));
      });
      await tester.pumpAndSettle();
      // Status line sits at the top of the (now longer) photo
      // screen list; scroll back to it.
      tester
          .state<ScrollableState>(find.byType(Scrollable).first)
          .position
          .jumpTo(0);
      await tester.pumpAndSettle();
      expect(find.textContaining('Photo exported 40×20px'), findsOneWidget);
      final exports = Directory('${tempDir.path}/drafts/exports');
      final pngs = exports
          .listSync()
          .whereType<File>()
          .where((f) => f.path.endsWith('.png'))
          .toList();
      expect(pngs, hasLength(1));
      expect(pngs.single.lengthSync(), greaterThan(0));
    });
  });
}
