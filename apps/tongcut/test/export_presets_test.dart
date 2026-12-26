import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tongcut/design/theme.dart';
import 'package:tongcut/editor/editor_controller.dart';
import 'package:tongcut/editor/export_dialog.dart';
import 'package:tongcut/editor/export_planner.dart';
import 'package:tongcut/editor/media_gateway.dart';
import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_export/tongcut_export.dart';

/// N5a export breadth: dialog format/resolution/fps selection,
/// planner args per container/codec (incl. H.265/MOV/WebM/AV1/GIF/
/// MP3/WAV audio-only), honest capability refusal, and synthetic
/// real-FFmpeg export proofs per format (ffprobe-verified; skipped
/// only when no ffmpeg/ffprobe is available — CI runs them against
/// the pinned LGPL build). Real-device export remains NOT RUN.
class _FakeGateway implements MediaGateway {
  @override
  String? get exportVideoEncoder => null;

  List<String>? lastExportArgs;
  int probeCount = 0;

  static final _png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGN48aj8PwAIOANBjJBr7AAAAABJRU5ErkJggg==',
  );

  @override
  Future<String> probeJson(String path) async => jsonEncode({
    'streams': [
      {
        'index': 0,
        'codec_name': 'h264',
        'codec_type': 'video',
        'width': 320,
        'height': 240,
        'pix_fmt': 'yuv420p',
        'r_frame_rate': '30/1',
        'avg_frame_rate': '30/1',
        'duration': '2.000000',
        'disposition': {'attached_pic': 0},
      },
      {
        'index': 1,
        'codec_name': 'aac',
        'codec_type': 'audio',
        'sample_rate': '48000',
        'channels': 2,
        'duration': '2.000000',
        'disposition': {'attached_pic': 0},
      },
    ],
    'format': {'format_name': 'mov,mp4', 'duration': '2.000000', 'size': '1'},
  });

  @override
  Future<Uint8List?> extractFrame(
    String path, {
    required Duration at,
    int maxWidth = 480,
  }) async => Uint8List.fromList(_png);

  @override
  Future<String> generateSampleClip(
    String outputPath, {
    Duration duration = const Duration(seconds: 6),
    int width = 320,
    int height = 240,
    int fps = 30,
  }) async {
    File(outputPath).writeAsBytesSync([0, 1, 2, 3]);
    return outputPath;
  }

  @override
  Future<EncoderProbeResult> probeEncoders() async {
    probeCount++;
    return const EncoderProbeResult(
      encoders: {
        EncoderKind.h264,
        EncoderKind.h265,
        EncoderKind.vp9,
        EncoderKind.av1,
        EncoderKind.aac,
        EncoderKind.opus,
        EncoderKind.mp3,
        EncoderKind.pcmWav,
        EncoderKind.gif,
      },
      hardwareAccelerated: false,
      source: 'fake probe (all encoders)',
    );
  }

  @override
  Future<String> pickH264Encoder() async => 'libopenh264';

  @override
  ExportRun runExport(
    List<String> args, {
    required Duration totalDuration,
    void Function(double progress)? onProgress,
  }) {
    lastExportArgs = args;
    final done = () async {
      File(args.last).writeAsBytesSync(List.filled(1024, 7));
      onProgress?.call(1.0);
      return 0;
    }();
    return ExportRun(done, () {});
  }
}

bool _hasFfmpeg() {
  final ffmpeg = Platform.environment['TONGCUT_FFMPEG'] ?? 'ffmpeg';
  final ffprobe = Platform.environment['TONGCUT_FFPROBE'] ?? 'ffprobe';
  try {
    return Process.runSync(ffmpeg, ['-version']).exitCode == 0 &&
        Process.runSync(ffprobe, ['-version']).exitCode == 0;
  } catch (_) {
    return false;
  }
}

List<String> _argValues(List<String> args, String flag) => [
  for (var i = 0; i + 1 < args.length; i++)
    if (args[i] == flag) args[i + 1],
];

void main() {
  late Directory tempDir;
  late _FakeGateway gateway;
  late EditorController controller;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('tongcut-n5a-test');
    gateway = _FakeGateway();
    controller = EditorController(gateway: gateway);
    controller.setCanvas(core.CanvasSettings.horizontal16x9());
    await controller.importFile('/media/a.mp4');
  });

  tearDown(() async {
    controller.dispose();
    await tempDir.delete(recursive: true);
  });

  ExportPreset presetFor(ExportFormatOption format) =>
      controller.presetForExport(
        tier: ResolutionTier.p1080,
        fps: 60,
        videoCodec: format.codec,
        container: format.container,
        audioBitrateKbps: 320,
      );

  test('planner emits honest args for every dialog format', () {
    for (final format in exportFormatOptions) {
      final preset = presetFor(format);
      final plan = planExport(
        project: controller.project,
        bin: controller.binById,
        preset: preset,
        tempOutputPath: '/tmp/out.${format.container.extension}.part',
      );
      final args = plan.args;
      final joined = args.join(' ');
      expect(_argValues(args, '-f'), [
        format.container.extension,
      ], reason: format.id);
      expect(args.last, endsWith('.part'), reason: format.id);
      expect(joined, contains('fps=60'), reason: '${format.id} preset fps');
      if (format.isAudioOnly) {
        expect(_argValues(args, '-map'), ['[afinal]'], reason: format.id);
        expect(args, isNot(contains('-c:v')), reason: format.id);
        expect(
          plan.warnings.join(' '),
          contains('Audio-only'),
          reason: format.id,
        );
      } else if (format.container == ExportContainer.gif) {
        expect(_argValues(args, '-map'), ['[vfinal]']);
        expect(_argValues(args, '-c:v'), ['gif']);
        expect(joined, contains('palettegen'));
        expect(joined, contains('paletteuse'));
        expect(args, isNot(contains('-c:a')));
        expect(plan.warnings.join(' '), contains('no audio'));
      } else {
        expect(_argValues(args, '-map'), [
          '[vfinal]',
          '[afinal]',
        ], reason: format.id);
        expect(_argValues(args, '-c:v'), [
          format.codec.softwareEncoder,
        ], reason: format.id);
        expect(_argValues(args, '-c:a'), [
          format.container == ExportContainer.webm ? 'libopus' : 'aac',
        ], reason: format.id);
        if (format.codec == VideoCodec.h265) {
          expect(_argValues(args, '-tag:v'), ['hvc1'], reason: format.id);
        }
      }
    }
  });

  test('presetForCanvas covers 2K/4K and refuses invalid combos', () {
    final uhd = controller.presetForExport(
      tier: ResolutionTier.p4k,
      fps: 24,
      videoCodec: VideoCodec.h265,
      container: ExportContainer.mov,
    );
    expect((uhd.width, uhd.height, uhd.fps), (3840, 2160, 24));
    final k2 = controller.presetForExport(tier: ResolutionTier.p2k);
    expect((k2.width, k2.height), (2560, 1440));
    expect(
      () => controller.presetForExport(
        videoCodec: VideoCodec.vp9,
        container: ExportContainer.mp4,
      ),
      throwsArgumentError,
    );
    final mp3 = controller.presetForExport(
      videoCodec: VideoCodec.none,
      container: ExportContainer.mp3,
      audioBitrateKbps: 320,
    );
    expect(mp3.isAudioOnly, isTrue);
    expect(mp3.width, isNull);
  });

  test('controller export corrects a mismatched output extension', () async {
    final gif = exportFormatOptions.firstWhere((f) => f.id == 'gif');
    final ok = await controller.exportTo(
      finalOutputPath: '${tempDir.path}/clip.mp4',
      preset: presetFor(gif),
    );
    expect(ok, isTrue, reason: controller.status);
    expect(File('${tempDir.path}/clip.gif').existsSync(), isTrue);
    expect(File('${tempDir.path}/clip.mp4').existsSync(), isFalse);
    expect(gateway.lastExportArgs!.last, '${tempDir.path}/clip.gif.part');
  });

  test('capability probe is cached across dialog re-checks', () async {
    await controller.checkCapability(presetFor(exportFormatOptions.first));
    await controller.checkCapability(presetFor(exportFormatOptions[1]));
    expect(gateway.probeCount, 1);
  });

  Future<ExportSelection?> pumpDialog(
    WidgetTester tester, {
    CapabilityReport Function(ExportPreset)? verdict,
  }) async {
    ExportSelection? selection;
    tester.view.physicalSize = const Size(900, 1100);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: tongCutTheme(),
        home: Scaffold(
          body: Builder(
            builder: (context) => FilledButton(
              key: const Key('open-export'),
              onPressed: () async {
                selection = await showDialog<ExportSelection>(
                  context: context,
                  builder: (_) => ExportDialog(
                    initialPath: '/tmp/tongcut-export.mp4',
                    duration: const Duration(seconds: 12),
                    presetFor: (sel) => controller.presetForExport(
                      tier: sel.tier,
                      fps: sel.fps,
                      videoCodec: sel.format.codec,
                      container: sel.format.container,
                      audioBitrateKbps: sel.audioBitrateKbps,
                    ),
                    checkCapability: (preset) async =>
                        verdict?.call(preset) ??
                        controller.checkCapability(preset),
                  ),
                );
              },
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('open-export')));
    await tester.pumpAndSettle();
    return selection;
  }

  testWidgets('dialog offers format/resolution/fps and returns selection', (
    tester,
  ) async {
    await pumpDialog(tester);
    for (final format in exportFormatOptions) {
      expect(
        find.byKey(Key('export-format-${format.id}')),
        findsOneWidget,
        reason: format.id,
      );
    }
    for (final tier in ResolutionTier.values) {
      expect(find.byKey(Key('export-tier-${tier.label}')), findsOneWidget);
    }
    for (final fps in kOfferedFps) {
      expect(find.byKey(Key('export-fps-$fps')), findsOneWidget);
    }
    await tester.tap(find.byKey(const Key('export-format-mov-h265')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('export-tier-4K')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('export-fps-24')));
    await tester.pumpAndSettle();
    // Path extension follows the container; summary names the preset.
    final field = tester.widget<TextField>(
      find.byKey(const Key('export-path-field')),
    );
    expect(field.controller!.text, '/tmp/tongcut-export.mov');
    expect(
      tester.widget<Text>(find.byKey(const Key('export-summary'))).data,
      contains('H.265 MOV'),
    );
    await tester.tap(find.byKey(const Key('export-confirm')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('export-confirm')), findsNothing);
  });

  testWidgets('dialog disables resolution/fps for audio-only, shows bitrate', (
    tester,
  ) async {
    await pumpDialog(tester);
    await tester.tap(find.byKey(const Key('export-format-mp3')));
    await tester.pumpAndSettle();
    final tierChip = tester.widget<ChoiceChip>(
      find.byKey(const Key('export-tier-720p')),
    );
    expect(tierChip.onSelected, isNull);
    expect(find.byKey(const Key('export-audio-bitrate-320')), findsOneWidget);
    final field = tester.widget<TextField>(
      find.byKey(const Key('export-path-field')),
    );
    expect(field.controller!.text, '/tmp/tongcut-export.mp3');
  });

  testWidgets('dialog honestly refuses a preset the device cannot encode', (
    tester,
  ) async {
    await pumpDialog(
      tester,
      verdict: (preset) => CapabilityReport(
        preset: preset,
        verdict: preset.videoCodec == VideoCodec.h265
            ? CapabilityVerdict.refuse
            : CapabilityVerdict.ok,
        issues: preset.videoCodec == VideoCodec.h265
            ? const [
                CapabilityIssue(
                  IssueSeverity.refuse,
                  'missing_encoder',
                  'No h265 encoder reported by fake probe.',
                ),
              ]
            : const [],
      ),
    );
    await tester.tap(find.byKey(const Key('export-format-mp4-h265')));
    await tester.pumpAndSettle();
    expect(
      tester.widget<Text>(find.byKey(const Key('export-capability'))).data,
      contains('No h265 encoder'),
    );
    final confirm = tester.widget<FilledButton>(
      find.byKey(const Key('export-confirm')),
    );
    expect(confirm.onPressed, isNull);
  });

  test(
    'synthetic real-FFmpeg export proof per format (ffprobe-verified)',
    () async {
      final realGateway = ProcessMediaGateway();
      final real = EditorController(gateway: realGateway);
      addTearDown(real.dispose);
      real.setCanvas(core.CanvasSettings.horizontal16x9());
      final sample = '${tempDir.path}/sample.mp4';
      await realGateway.generateSampleClip(
        sample,
        duration: const Duration(seconds: 2),
      );
      expect(await real.importFile(sample), isTrue, reason: real.status);

      const expected = <String, List<String>>{
        'mp4-h264': ['h264', 'aac'],
        'mp4-h265': ['hevc', 'aac'],
        'mov-h264': ['h264', 'aac'],
        'mov-h265': ['hevc', 'aac'],
        'webm-vp9': ['vp9', 'opus'],
        'mp4-av1': ['av1', 'aac'],
        'gif': ['gif'],
        'mp3': ['mp3'],
        'wav': ['pcm_s16le'],
      };
      for (final format in exportFormatOptions) {
        final preset = ExportPreset(
          id: 'n5a-${format.id}',
          label: format.label,
          tier: ResolutionTier.p720,
          fps: 24,
          videoCodec: format.codec,
          container: format.container,
          audioBitrateKbps: 192,
          widthOverride: format.isAudioOnly ? null : 320,
          heightOverride: format.isAudioOnly ? null : 240,
        );
        final out =
            '${tempDir.path}/out-${format.id}.${format.container.extension}';
        final ok = await real.exportTo(finalOutputPath: out, preset: preset);
        expect(ok, isTrue, reason: '${format.id}: ${real.status}');
        expect(File(out).lengthSync(), greaterThan(500), reason: format.id);
        expect(File('$out.part').existsSync(), isFalse, reason: format.id);
        final probe = jsonDecode(await realGateway.probeJson(out)) as Map;
        final streams = (probe['streams'] as List).cast<Map>();
        expect(
          streams.map((s) => s['codec_name']).toList(),
          expected[format.id],
          reason: format.id,
        );
        final duration = double.parse(
          (probe['format'] as Map)['duration'].toString(),
        );
        expect(duration, closeTo(2.0, 0.6), reason: '${format.id} duration');
        if (!format.isAudioOnly) {
          final video = streams.firstWhere((s) => s['codec_type'] == 'video');
          expect(
            (video['width'], video['height']),
            (320, 240),
            reason: format.id,
          );
        }
        // ignore: avoid_print
        print(
          'N5a synthetic export ${format.id}: '
          '${streams.map((s) => s['codec_name']).join('+')} '
          '${duration.toStringAsFixed(2)}s '
          '${File(out).lengthSync()} bytes',
        );
      }
    },
    skip: _hasFfmpeg() ? false : 'ffmpeg/ffprobe not on PATH',
    timeout: const Timeout(Duration(minutes: 5)),
  );

  // Screenshot from actual code (opt-in, like design_screenshots):
  //   TONGCUT_SCREENSHOT_DIR=/tmp/shots flutter test \
  //     test/export_presets_test.dart --plain-name screenshot
  testWidgets('screenshot: export dialog from code', (tester) async {
    final outDir = Platform.environment['TONGCUT_SCREENSHOT_DIR'];
    if (outDir == null || outDir.isEmpty) {
      markTestSkipped('set TONGCUT_SCREENSHOT_DIR to capture');
      return;
    }
    TestWidgetsFlutterBinding.ensureInitialized();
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
    Directory(outDir).createSync(recursive: true);
    tester.view.physicalSize = const Size(430, 932);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    // Theme text pointed at bundled Noto Sans for the headless
    // render only (same approach as design_screenshots_test).
    final baseTheme = tongCutTheme();
    const family = 'Noto Sans';
    final theme = baseTheme.copyWith(
      textTheme: baseTheme.textTheme.apply(fontFamily: family),
      primaryTextTheme: baseTheme.primaryTextTheme.apply(fontFamily: family),
      chipTheme: baseTheme.chipTheme.copyWith(
        labelStyle: baseTheme.chipTheme.labelStyle?.copyWith(
          fontFamily: family,
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: baseTheme.filledButtonTheme.style?.copyWith(
          textStyle: const WidgetStatePropertyAll(
            TextStyle(fontFamily: family, fontWeight: FontWeight.w700),
          ),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          textStyle: const TextStyle(
            fontFamily: family,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: theme,
        home: RepaintBoundary(
          key: const Key('screenshot-boundary'),
          child: Scaffold(
            backgroundColor: const Color(0xFF0B0B0D),
            body: ExportDialog(
              initialPath: '/home/you/tongcut-export.mp4',
              duration: const Duration(seconds: 42),
              presetFor: (sel) => controller.presetForExport(
                tier: sel.tier,
                fps: sel.fps,
                videoCodec: sel.format.codec,
                container: sel.format.container,
                audioBitrateKbps: sel.audioBitrateKbps,
              ),
              checkCapability: controller.checkCapability,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const Key('screenshot-boundary')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2.0);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      final file = File('$outDir/tongcut-export-dialog-from-code.png');
      await file.writeAsBytes(bytes!.buffer.asUint8List(), flush: true);
      // ignore: avoid_print
      print('screenshot ${file.path} ${image.width}x${image.height}');
      image.dispose();
    });
  });
}
