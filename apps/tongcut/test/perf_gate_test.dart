import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tongcut/editor/animated_sticker.dart';
import 'package:tongcut/editor/export_planner.dart';
import 'package:tongcut/main.dart';
import 'package:tongcut/perf/perf_gate.dart';
import 'package:tongcut_colour/tongcut_colour.dart' as colour;
import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_export/tongcut_export.dart';
import 'package:tongcut_l10n/tongcut_l10n.dart';
import 'package:tongcut_media/tongcut_media.dart' as media;
import 'package:tongcut_render/tongcut_render.dart' as render;

/// Host perf regression harness (slice 14, blueprint 7.8).
///
/// Env-gated: runs only with TONGCUT_PERF_GATE=1 (the
/// perf-gates CI workflow), so the normal sharded flutter-ci
/// suite never pays for it and never flakes on it. Workloads are
/// deterministic synthetic inputs, warmup + median of N, JSON
/// results to TONGCUT_PERF_OUT (default build/perf-results.json),
/// gate vs tools/perf/baseline.json (fail only >2x + 5ms floor).
///
/// HOST ONLY: these numbers are not device fps, not hardware
/// export time, and the first-frame number is a widget-test pump
/// on the host, not a shipped-binary cold start (the Linux
/// bundle headless smoke in flutter-ci proves launch; timing it
/// on shared runners would be noise). Device: NOT RUN.
core.Project _bigProject(int clips) {
  final now = DateTime.utc(2026, 12, 29);
  return core.Project(
    id: 'perf',
    name: 'Perf synthetic',
    canvas: core.CanvasSettings(width: 1080, height: 1920),
    fps: 30,
    timeline: core.Timeline(
      tracks: [
        core.Track(
          id: 'v',
          type: core.TrackType.video,
          name: 'Video',
          clips: [
            for (var i = 0; i < clips; i++)
              core.Clip(
                id: 'c$i',
                start: Duration(seconds: i * 2),
                duration: const Duration(seconds: 2),
                sourceIn: Duration(seconds: i),
                mediaId: 'base',
                label: 'Clip $i',
                properties: const {'filter': 'warm', 'filterStrength': 0.7},
              ),
          ],
        ),
        core.Track(
          id: 'a',
          type: core.TrackType.audio,
          name: 'Audio',
          clips: [
            core.Clip(
              id: 'au0',
              start: Duration.zero,
              duration: Duration(seconds: clips * 2),
              mediaId: 'base',
              label: 'Audio',
            ),
          ],
        ),
      ],
    ),
    mediaAssets: [
      core.MediaAsset(
        id: 'base',
        uri: '/media/base.mp4',
        kind: core.MediaKind.video,
        duration: const Duration(hours: 1),
        width: 1920,
        height: 1080,
      ),
    ],
    createdAt: now,
    modifiedAt: now,
  );
}

media.ProbedMediaAsset _asset() => media.FfprobeParser.parseAsset(
  jsonEncode({
    'streams': [
      {
        'index': 0,
        'codec_name': 'h264',
        'codec_type': 'video',
        'width': 1920,
        'height': 1080,
        'pix_fmt': 'yuv420p',
        'r_frame_rate': '30/1',
        'avg_frame_rate': '30/1',
        'duration': '3600.000000',
        'disposition': {'attached_pic': 0},
      },
      {
        'index': 1,
        'codec_name': 'aac',
        'codec_type': 'audio',
        'sample_rate': '48000',
        'channels': 2,
        'duration': '3600.000000',
        'disposition': {'attached_pic': 0},
      },
    ],
    'format': {'format_name': 'mov,mp4', 'duration': '3600.000000'},
  }),
  id: 'base',
  uri: '/media/base.mp4',
  importedAt: DateTime.utc(2026),
);

render.RenderGraph _graph(double brightness) => render.RenderGraph(
  source: const render.SourceClip(
    inputPath: '/media/base.mp4',
    width: 1920,
    height: 1080,
    duration: Duration(seconds: 10),
  ),
  canvas: const render.RenderCanvas(width: 1080, height: 1920),
  nodes: [
    const render.TransformNode(scale: 1.1, rotationDegrees: 2),
    render.ColourGradeNode(
      adjustment: colour.ColourAdjustment(
        brightness: brightness,
        contrast: 12,
        saturation: 18,
        temperature: 8,
      ),
      hsl: colour.HslAdjustments(),
    ),
    const render.ColourEqNode(brightness: 0.02, contrast: 1.05),
    const render.BlurNode(sigma: 2),
  ],
);

void main() {
  final enabled = Platform.environment['TONGCUT_PERF_GATE'] == '1';
  final small = Platform.environment['TONGCUT_PERF_SMALL'] == '1';

  testWidgets('host perf gate (synthetic, median, baseline-compared)', (
    tester,
  ) async {
    final clips = small ? 60 : 500;
    final ops = small ? 30 : 100;
    final project = _bigProject(clips);
    final measurements = <PerfMeasurement>[];

    // First-frame pump (host widget test, labelled as such).
    measurements.add(
      await measurePerf(
        'first_frame_pump',
        'pump TongCutApp shell (empty home) to first frame, host widget test',
        () async {
          await tester.pumpWidget(const TongCutApp(home: SizedBoxShim()));
          await tester.pump();
          await tester.pumpWidget(const SizedBoxShim());
        },
        warmup: 1,
        iterations: small ? 3 : 5,
      ),
    );

    await tester.runAsync(() async {
      measurements.add(
        await measurePerf(
          'timeline_split_${clips}clips',
          '$ops splits on a $clips-clip timeline',
          () async {
            var timeline = project.timeline;
            for (var i = 0; i < ops; i++) {
              timeline = timeline.splitClip(
                'c$i',
                Duration(seconds: i * 2 + 1),
                newClipId: 's$i',
              );
            }
            expect(timeline.tracks.first.clips.length, clips + ops);
          },
        ),
      );
      measurements.add(
        await measurePerf(
          'timeline_trim_${clips}clips',
          '$ops tail trims on a $clips-clip timeline',
          () async {
            var timeline = project.timeline;
            for (var i = 0; i < ops; i++) {
              timeline = timeline.trimClipEnd(
                'c$i',
                const Duration(milliseconds: -250),
              );
            }
            expect(timeline.tracks.first.clips.length, clips);
          },
        ),
      );
      measurements.add(
        await measurePerf(
          'timeline_undo_${clips}clips',
          '50 split commands + 50 undos on $clips clips',
          () async {
            final session = core.EditorSession(project);
            for (var i = 0; i < 50; i++) {
              session.execute(
                core.SplitClipCommand(
                  'c$i',
                  Duration(seconds: i * 2 + 1),
                  newClipId: 'u$i',
                ),
              );
            }
            for (var i = 0; i < 50; i++) {
              session.undo();
            }
            expect(session.project.timeline.tracks.first.clips.length, clips);
          },
        ),
      );
      measurements.add(
        await measurePerf(
          'project_serialize_${clips}clips',
          '5x .tongcut encode+decode of $clips clips',
          () async {
            final format = core.TongcutFormat();
            for (var i = 0; i < 5; i++) {
              final text = format.encodeToString(project);
              final back = format.decodeString(text);
              expect(back.timeline.tracks.first.clips.length, clips);
            }
          },
        ),
      );
      var tick = 0;
      measurements.add(
        await measurePerf(
          'preview_resolve',
          '20x GPU program resolve + preview descriptor',
          () async {
            for (var i = 0; i < 20; i++) {
              final graph = _graph(4 + (tick++ % 7));
              final program = render.buildGpuPreviewProgram(graph);
              final descriptor = render.buildPreviewDescriptor(graph);
              expect(program.graphHash, descriptor.graphHash);
            }
          },
        ),
      );
      measurements.add(
        await measurePerf(
          'grade_bake',
          '1x 49^3 grade LUT bake (advanced grade point ops, slice F lattice)',
          () async {
            final grade = render.ColourGradeNode(
              adjustment: colour.ColourAdjustment(
                brightness: 6,
                contrast: 14,
                saturation: 20,
              ),
            );
            final lut = render.bakeGradeLut(
              (r, g, b) =>
                  render.applyColourGradeRgb(r, g, b, grade, pointOnly: true),
            );
            expect(lut.rgba.length, 49 * 49 * 49 * 4);
          },
          iterations: small ? 3 : 7,
        ),
      );
      final preset = ExportPreset(
        id: 'perf',
        label: '1080x1920',
        size: PlatformSize.vertical916,
        fps: 30,
        widthOverride: 1080,
        heightOverride: 1920,
      );
      measurements.add(
        await measurePerf(
          'export_planner_${clips}clips',
          '1x planExport graph build for $clips clips',
          () async {
            final plan = planExport(
              project: project,
              bin: {'base': _asset()},
              preset: preset,
              tempOutputPath: '/tmp/tongcut-perf-out.mp4.part',
            );
            expect(plan.args, isNotEmpty);
          },
          iterations: small ? 3 : 5,
        ),
      );
      final sticker = await loadAnimatedSticker('bounce-arrow');
      measurements.add(
        await measurePerf(
          'sticker_raster_480',
          '5x animated-sticker frame raster at 480px',
          () async {
            for (var i = 0; i < 5; i++) {
              final png = await rasterizeAnimatedStickerPng(
                sticker,
                Duration(milliseconds: i * 120),
              );
              expect(png.length, greaterThan(100));
            }
          },
        ),
      );
      measurements.add(
        await measurePerf(
          'catalog_lookup',
          '2000x PA catalog lookups (call + strict)',
          () async {
            const pa = UiStrings(TongLocale.pa);
            var total = 0;
            for (var i = 0; i < 1000; i++) {
              total += pa('Save crash reports on this device').length;
              total += pa.strict('Saved crash reports: 3').length;
            }
            expect(total, greaterThan(0));
          },
        ),
      );
    });

    final outPath =
        Platform.environment['TONGCUT_PERF_OUT'] ?? 'build/perf-results.json';
    final outFile = File(outPath);
    outFile.parent.createSync(recursive: true);
    outFile.writeAsStringSync(
      perfResultsJson(
        measurements: measurements,
        hostLabel:
            Platform.environment['TONGCUT_PERF_HOST'] ??
            '${Platform.operatingSystem} host (unlabelled)',
        measuredAt: DateTime.now(),
      ),
    );
    for (final m in measurements) {
      // ignore: avoid_print
      print(
        'PERF ${m.name} median=${m.medianMs.toStringAsFixed(3)}ms '
        'min=${m.minMs.toStringAsFixed(3)}ms n=${m.iterations} '
        '(${m.unit})',
      );
    }

    if (small) return; // smoke mode: numbers only, no gate
    final baselinePath =
        Platform.environment['TONGCUT_PERF_BASELINE'] ??
        '../../tools/perf/baseline.json';
    final baselineFile = File(baselinePath);
    expect(
      baselineFile.existsSync(),
      isTrue,
      reason: 'perf baseline missing at $baselinePath',
    );
    final results = comparePerfBaseline(
      measurements,
      parsePerfBaseline(baselineFile.readAsStringSync()),
    );
    for (final r in results) {
      // ignore: avoid_print
      print('PERF-GATE ${r.name}: ${r.note}');
    }
    expect(
      results.where((r) => r.regressed),
      isEmpty,
      reason: results
          .where((r) => r.regressed)
          .map((r) => '${r.name}: ${r.note}')
          .join('\n'),
    );
  }, skip: !enabled);
}

/// Clears the tree between first-frame pumps.
class SizedBoxShim extends StatelessWidget {
  const SizedBoxShim({super.key});
  @override
  Widget build(BuildContext context) =>
      const Directionality(textDirection: TextDirection.ltr, child: SizedBox());
}
