import 'package:tongcut_motion/tongcut_motion.dart' as motion;
import 'package:tongcut_render/tongcut_render.dart';

import '../fixtures.dart';
import '../harness.dart';

void registerCompilerSuite(Harness h) {
  h.test('full graph compiles to the expected filter sequence', () {
    final compiled = compileGraph(fullGraph(), const RenderTarget(640, 360));
    h.expectListEq(compiled.filterSequence, [
      'trim',
      'setpts',
      'crop',
      'colorbalance', // vivid preset @0.8 (LGPL chain, J1)
      'curves',
      'hue',
      'colorbalance', // manual EQ
      'curves',
      'hue',
      'scale',
      'format',
      'rotate',
      'colorchannelmixer',
      'color', // background canvas
      'overlay',
      'drawtext',
      'setsar',
      'format',
      'atrim',
      'asetpts',
      'volume',
      'afade',
      'afade',
    ]);
    h.expectEq(compiled.videoLabel, '[vout]');
    h.expectEq(compiled.audioLabel, '[aout]');
    h.expectEq(compiled.graphHash, fullGraph().graphHash);
  });

  h.test('crop fractions resolve to concrete source pixels', () {
    final compiled = compileGraph(fullGraph(), const RenderTarget(640, 360));
    // 0.9*640=576, 0.9*360=324, offset 0.05*640=32, 0.05*360=18.
    h.expectTrue(compiled.filterComplex.contains('crop=576:324:32:18'));
  });

  h.test('preset and equivalent manual EQ compile identically', () {
    RenderGraph graphWith(EffectNode node) => RenderGraph(
          source: bareGraph().source,
          canvas: bareGraph().canvas,
          nodes: [node],
        );
    final preset = compileGraph(
      graphWith(
        const FilterPresetNode(preset: FilterPreset.dramatic),
      ),
      const RenderTarget(640, 360),
    );
    final manual = compileGraph(
      graphWith(
        const ColourEqNode(brightness: -0.05, contrast: 1.3, saturation: 1.1),
      ),
      const RenderTarget(640, 360),
    );
    h.expectEq(preset.filterComplex, manual.filterComplex);
  });

  h.test('warm preset emits LGPL colour chain; identity emits nothing', () {
    final warm = compileGraph(
      RenderGraph(
        source: bareGraph().source,
        canvas: bareGraph().canvas,
        nodes: const [FilterPresetNode(preset: FilterPreset.warm)],
      ),
      const RenderTarget(640, 360),
    );
    // saturation 1.15 * hueSaturation 1.05 = 1.2075 in one hue filter.
    h.expectTrue(warm.filterComplex.contains('hue=h=-10:s=1.2075'));
    h.expectTrue(warm.filterComplex.contains('colorbalance='));
    h.expectTrue(warm.filterComplex.contains('curves='));

    final identity = compileGraph(
      RenderGraph(
        source: bareGraph().source,
        canvas: bareGraph().canvas,
        nodes: const [
          ColourEqNode(),
          FilterPresetNode(preset: FilterPreset.vivid, intensity: 0),
          AudioNode(),
        ],
      ),
      const RenderTarget(640, 360),
    );
    h.expectFalse(identity.filterComplex.contains('colorbalance='));
    h.expectFalse(identity.filterComplex.contains('curves='));
    h.expectFalse(identity.filterComplex.contains('hue='));
    h.expectFalse(identity.filterComplex.contains('volume='));
  });

  h.test('bare graph: trim + fit only, audio passed through', () {
    final compiled = compileGraph(bareGraph(), const RenderTarget(640, 360));
    h.expectListEq(compiled.filterSequence, [
      'trim',
      'setpts',
      'setsar',
      'format',
      'atrim',
      'asetpts',
    ]);
  });

  h.test('aspect mismatch pads with background colour', () {
    final graph = RenderGraph(
      source: bareGraph().source, // 640x360
      canvas: const RenderCanvas(width: 360, height: 640),
    );
    final compiled = compileGraph(graph, const RenderTarget(360, 640));
    h.expectTrue(compiled.filterComplex.contains('scale=360:202'));
    h.expectTrue(compiled.filterComplex.contains('pad=360:640'));
  });

  h.test('no-audio source produces no audio chain and -an args', () {
    final graph = bareGraph(hasAudio: false);
    final compiled = compileGraph(graph, const RenderTarget(640, 360));
    h.expectEq(compiled.audioLabel, null);
    final args = buildExportArgs(
      graph,
      const ExportSettings(outputPath: 'out.mp4'),
    );
    h.expectTrue(args.contains('-an'));
    h.expectFalse(args.contains('[aout]'));
  });

  h.test('export args are a complete ffmpeg argument list', () {
    final args = buildExportArgs(
      fullGraph(),
      const ExportSettings(outputPath: 'final cut.mp4'),
    );
    h.expectListEq(args.sublist(0, 4), [
      '-hide_banner',
      '-y',
      '-i',
      'input.mp4',
    ]);
    h.expectTrue(args.contains('-filter_complex'));
    h.expectTrue(args.contains('[vout]'));
    h.expectTrue(args.contains('[aout]'));
    h.expectTrue(args.contains('libx264'));
    h.expectTrue(args.contains('aac'));
    // Path with a space stays one argument (list form, no shell).
    h.expectEq(args.last, 'final cut.mp4');
  });

  h.test('unsupported export settings are honest errors', () {
    h.expectThrows<RenderValidationException>(
      () => buildExportArgs(
        bareGraph(),
        const ExportSettings(outputPath: 'o.mp4', videoCodec: 'libvpx-vp9'),
      ),
      'not supported',
    );
    h.expectThrows<RenderValidationException>(
      () => buildExportArgs(
        bareGraph(),
        const ExportSettings(outputPath: 'o.mp4', crf: 99),
      ),
      'crf',
    );
    h.expectThrows<RenderValidationException>(
      () => buildExportArgs(
        bareGraph(),
        const ExportSettings(outputPath: ''),
      ),
      'outputPath',
    );
  });

  h.test('drawtext escaping handles colon, quote, backslash', () {
    h.expectEq(escapeFilterQuoted(r"a:b'c\d"), r"a\:b'\''c\\d");
    final compiled = compileGraph(fullGraph(), const RenderTarget(640, 360));
    h.expectTrue(
      compiled.filterComplex.contains(r"text='TongCut\: S7'\''s parity'"),
      compiled.filterComplex,
    );
    h.expectTrue(compiled.filterComplex.contains('expansion=none'));
  });

  h.test('rotate uses even output dims (integral centring at any scale)', () {
    final compiled = compileGraph(fullGraph(), const RenderTarget(640, 360));
    h.expectTrue(
      compiled.filterComplex.contains(
        'ow=ceil(rotw(0.087266)/2)*2:oh=ceil(roth(0.087266)/2)*2',
      ),
      compiled.filterComplex,
    );
  });

  h.test('audio fades land at clip-local times', () {
    final compiled = compileGraph(fullGraph(), const RenderTarget(640, 360));
    h.expectTrue(compiled.filterComplex.contains('volume=0.8'));
    h.expectTrue(compiled.filterComplex.contains('afade=t=in:st=0:d=0.3'));
    // 2s clip, 0.4s fade-out -> starts at 1.6s.
    h.expectTrue(compiled.filterComplex.contains('afade=t=out:st=1.6:d=0.4'));
  });

  h.test('sourceIn offsets trim/atrim window', () {
    final graph = RenderGraph(
      source: const SourceClip(
        inputPath: 'in.mp4',
        width: 640,
        height: 360,
        duration: Duration(seconds: 2),
        sourceIn: Duration(milliseconds: 1500),
      ),
      canvas: const RenderCanvas(width: 640, height: 360),
    );
    final compiled = compileGraph(graph, const RenderTarget(640, 360));
    h.expectTrue(compiled.filterComplex.contains('trim=start=1.5:end=3.5'));
    h.expectTrue(compiled.filterComplex.contains('atrim=start=1.5:end=3.5'));
  });

  h.test('number formatting is deterministic', () {
    h.expectEq(formatFilterNumber(0), '0');
    h.expectEq(formatFilterNumber(-0.0), '0');
    h.expectEq(formatFilterNumber(1.5), '1.5');
    h.expectEq(formatFilterNumber(0.0872664626), '0.087266');
    h.expectEq(formatFilterNumber(-10), '-10');
  });

  h.test('shell quoting is display-safe', () {
    h.expectEq(
      shellQuoteArgs(['-i', 'a b.mp4', "it's", 'plain-1.mp4']),
      r"-i 'a b.mp4' 'it'\''s' plain-1.mp4",
    );
  });

  h.test('J1: blur compiles to gblur, denoise to nlmeans (LGPL)', () {
    final compiled = compileGraph(
      RenderGraph(
        source: bareGraph().source,
        canvas: bareGraph().canvas,
        nodes: const [BlurNode(sigma: 2.5), DenoiseNode(strength: 3)],
      ),
      const RenderTarget(640, 360),
    );
    h.expectTrue(compiled.filterComplex.contains('gblur=sigma=2.5'));
    h.expectTrue(compiled.filterComplex.contains('nlmeans=s=3'));
    final identity = compileGraph(
      RenderGraph(
        source: bareGraph().source,
        canvas: bareGraph().canvas,
        nodes: const [BlurNode(), DenoiseNode()],
      ),
      const RenderTarget(640, 360),
    );
    h.expectFalse(identity.filterComplex.contains('gblur='));
    h.expectFalse(identity.filterComplex.contains('nlmeans='));
  });

  h.test('J1: no GPL filter names in any compiled graph', () {
    for (final graph in [fullGraph(), bareGraph()]) {
      final chain =
          compileGraph(graph, const RenderTarget(640, 360)).filterComplex;
      for (final gpl in ['eq=', 'boxblur', 'hqdn3d']) {
        h.expectFalse(chain.contains(gpl), '$gpl in $chain');
      }
    }
    // Every preset at full intensity is LGPL-clean too.
    for (final preset in FilterPreset.values) {
      final filters = colourFiltersForParams(preset.params).join(',');
      for (final gpl in ['eq=', 'boxblur', 'hqdn3d']) {
        h.expectFalse(filters.contains(gpl), '$gpl in $filters');
      }
    }
  });

  h.test('J1: blur/denoise JSON round trip + validation ranges', () {
    final graph = RenderGraph(
      source: bareGraph().source,
      canvas: bareGraph().canvas,
      nodes: const [BlurNode(sigma: 1.5), DenoiseNode(strength: 2)],
    );
    final restored = RenderGraph.fromJson(graph.toJson());
    h.expectEq(restored.graphHash, graph.graphHash);
    final bad = RenderGraph(
      source: bareGraph().source,
      canvas: bareGraph().canvas,
      nodes: const [BlurNode(sigma: -1), DenoiseNode(strength: 31)],
    );
    h.expectEq(validateGraph(bad).errors.length, 2);
  });
  h.test('reversed source compiles chunked reverse/areverse + warning', () {
    final graph = RenderGraph(
      source: const SourceClip(
        inputPath: '/tmp/in.mp4',
        width: 640,
        height: 360,
        duration: Duration(seconds: 4),
        sourceIn: Duration(seconds: 2),
        reversed: true,
      ),
      canvas: bareGraph().canvas,
    );
    final compiled = compileGraph(graph, const RenderTarget(640, 360));
    h.expectTrue(compiled.filterComplex.contains('trim=start=2:end=6'));
    // 4s window = two 2s chunks, reversed and concatenated in
    // reverse chunk order; audio mirrors it. No whole-window
    // reverse remains.
    h.expectTrue(compiled.filterComplex.contains('split=2[revin0][revin1]'));
    h.expectTrue(compiled.filterComplex.contains('[revout1][revout0]concat'));
    h.expectTrue(
      compiled.filterComplex.contains('asplit=2[arevin0][arevin1]'),
    );
    h.expectTrue(
      compiled.filterComplex.contains('[arevout1][arevout0]concat'),
    );
    h.expectTrue(compiled.warnings.any((w) => w.message.contains('chunked')));
    final restored = RenderGraph.fromJson(graph.toJson());
    h.expectEq(restored.graphHash, graph.graphHash);
    h.expectEq(restored.source.reversed, true);
  });

  h.test('freeze source loops one frame, audio silent for hold', () {
    final graph = RenderGraph(
      source: const SourceClip(
        inputPath: '/tmp/in.mp4',
        width: 640,
        height: 360,
        duration: Duration(milliseconds: 34),
        sourceIn: Duration(seconds: 5),
        fps: 30,
        timelineDuration: Duration(seconds: 2),
        freezeFrame: true,
      ),
      canvas: bareGraph().canvas,
    );
    final compiled = compileGraph(graph, const RenderTarget(640, 360));
    h.expectTrue(compiled.filterComplex.contains('loop=loop=59:size=1:start=0'),
        compiled.filterComplex);
    h.expectTrue(compiled.filterComplex.contains('setpts=N/(30*TB)'));
    h.expectTrue(compiled.filterComplex.contains('volume=0,apad,atrim=0:2'));
    h.expectFalse(compiled.filterComplex.contains('reverse'));
  });

  h.test('reversed+freeze graph is refused', () {
    final graph = RenderGraph(
      source: const SourceClip(
        inputPath: '/tmp/in.mp4',
        width: 640,
        height: 360,
        duration: Duration(seconds: 1),
        reversed: true,
        freezeFrame: true,
      ),
      canvas: bareGraph().canvas,
    );
    h.expectFalse(validateGraph(graph).isValid);
    h.expectThrows<RenderValidationException>(
        () => compileGraph(graph, const RenderTarget(640, 360)));
  });

  h.test('reverseChunks bounds chunk length and count', () {
    h.expectEq(reverseChunks(1).length, 1);
    h.expectEq(reverseChunks(4).length, 2);
    h.expectEq(reverseChunks(5).length, 3);
    final long = reverseChunks(3600);
    h.expectEq(long.length, maxReverseChunks);
    h.expectClose(long.last.$2, 3600);
    for (final chunk in reverseChunks(7)) {
      h.expectTrue(chunk.$2 - chunk.$1 <= reverseChunkSeconds + 1e-9);
    }
  });

  h.test('effect keyframes node compiles blend stages + JSON', () {
    final graph = RenderGraph(
      source: bareGraph().source,
      canvas: bareGraph().canvas,
      nodes: [
        EffectKeyframesNode(
          blurTrack: motion.KeyframeTrack([
            const motion.Keyframe(0, 0,
                interpolation: motion.KeyframeInterpolation.linear),
            const motion.Keyframe(2, 20,
                interpolation: motion.KeyframeInterpolation.linear),
          ]),
          brightnessTrack: motion.KeyframeTrack([
            const motion.Keyframe(
              0,
              -50,
              interpolation: motion.KeyframeInterpolation.linear,
            ),
            const motion.Keyframe(2, 50,
                interpolation: motion.KeyframeInterpolation.linear),
          ]),
          saturationTrack: motion.KeyframeTrack([
            const motion.Keyframe(0, 0,
                interpolation: motion.KeyframeInterpolation.linear),
            const motion.Keyframe(
              2,
              -100,
              interpolation: motion.KeyframeInterpolation.linear,
            ),
          ]),
          effectOpacityTrack: motion.KeyframeTrack([
            const motion.Keyframe(0, 0,
                interpolation: motion.KeyframeInterpolation.linear),
            const motion.Keyframe(2, 1,
                interpolation: motion.KeyframeInterpolation.linear),
          ]),
          staticDenoise: 5,
        ),
      ],
    );
    final compiled = compileGraph(graph, const RenderTarget(640, 360));
    final fc = compiled.filterComplex;
    // Grade stage: per-frame geq + hue saturation expression.
    h.expectTrue(fc.contains('geq='), fc);
    h.expectTrue(fc.contains("hue=h=0:s='clip(1+"), fc);
    // Blur at track maximum, alpha-blended by sigma(t)/max.
    h.expectTrue(fc.contains('gblur=sigma=20'), fc);
    h.expectTrue(fc.contains('overlay=0:0:eof_action=pass'), fc);
    // Static denoise rides the same stack (blended by opacity).
    h.expectTrue(fc.contains('nlmeans=s=5'), fc);
    final node = graph.nodes.single as EffectKeyframesNode;
    h.expectClose(node.evaluateAt(1).blur, 10);
    h.expectClose(node.evaluateAt(1).brightness, 0);
    h.expectClose(node.evaluateAt(1).effectOpacity, 0.5);
    final restored = RenderGraph.fromJson(graph.toJson());
    h.expectEq(restored.graphHash, graph.graphHash);
    // Shader preview cannot carry it: graph-still routing.
    final program = buildGpuPreviewProgram(graph);
    h.expectTrue(
      program.unsupportedReasons.any((r) => r.contains('animated effect')),
    );
    h.expectEq(program.cpuCanHonour, false);
  });
}
