import 'dart:typed_data';

import 'package:tongcut_motion/tongcut_motion.dart' as motion;
import 'package:tongcut_render/tongcut_render.dart';

import '../fixtures.dart';
import '../harness.dart';

/// N4b motion transform node: graph JSON, animated export
/// expressions (scale/rotate/opacity/position), preview program
/// resolution at a time, CPU reference offset, validation.
void registerMotionSuite(Harness h) {
  motion.KeyframeTrack track(
    List<(double, double)> keys, {
    motion.KeyframeInterpolation interpolation =
        motion.KeyframeInterpolation.easeInOut,
  }) =>
      motion.KeyframeTrack([
        for (final (t, v) in keys)
          motion.Keyframe(t, v, interpolation: interpolation),
      ]);

  MotionTransformNode animatedNode() => MotionTransformNode(
        base: const motion.TransformState(scale: 0.8, opacity: 0.9),
        tracks: motion.TransformKeyframeTracks(
          offsetX: track([(0, -0.25), (2, 0.25)]),
          offsetY: track([(0, 0), (2, 0.1)]),
          scale: track([(0, 0.5), (2, 1.5)]),
          rotationDegrees: track([(0, 0), (2, 90)]),
          opacity: track([(0, 0), (2, 1)]),
        ),
      );

  RenderGraph graphWith(List<EffectNode> nodes) => RenderGraph(
        source: bareGraph().source,
        canvas: bareGraph().canvas,
        nodes: nodes,
      );

  h.test('motion node JSON round-trips through the graph', () {
    final graph = graphWith([animatedNode()]);
    final restored = RenderGraph.fromJson(graph.toJson());
    h.expectEq(restored.graphHash, graph.graphHash);
    final node = restored.nodes.single as MotionTransformNode;
    h.expectEq(node, animatedNode());
    h.expectTrue(node.isAnimated);
    h.expectFalse(node.isIdentity);
  });

  h.test('evaluateAt resolves tracks over base, clamped', () {
    final node = animatedNode();
    final start = node.evaluateAt(0);
    h.expectClose(start.offsetX, -0.25);
    h.expectClose(start.scale, 0.5);
    h.expectClose(start.opacity, 0);
    final mid = node.evaluateAt(1);
    h.expectClose(mid.offsetX, 0);
    h.expectClose(mid.scale, 1);
    h.expectClose(mid.rotationDegrees, 45);
    h.expectClose(mid.opacity, 0.5);
    final after = node.evaluateAt(99);
    h.expectClose(after.offsetX, 0.25);
    h.expectClose(after.scale, 1.5);
    // No track -> base holds.
    const baseOnly = MotionTransformNode(
      base: motion.TransformState(offsetX: 0.2, scale: 2),
    );
    h.expectClose(baseOnly.evaluateAt(1).offsetX, 0.2);
    h.expectClose(baseOnly.evaluateAt(1).scale, 2);
  });

  h.test('animated node compiles per-frame expressions + canvas', () {
    final compiled = compileGraph(
      graphWith([animatedNode()]),
      const RenderTarget(640, 360),
    );
    final f = compiled.filterComplex;
    h.expectTrue(f.contains('eval=frame'), f);
    h.expectTrue(f.contains("rotate='"), f);
    h.expectTrue(f.contains('geq='), f);
    h.expectTrue(
      f.contains(':color=black@0:eval=frame'),
      'fixed transparent canvas pad for varying size',
    );
    h.expectTrue(f.contains("overlay=x='(W-w)/2+("), f);
    h.expectTrue(f.contains('if(lt(t,'), 'piecewise keyframe expression');
    // Preview descriptor compiles the identical graph.
    final preview = buildPreviewDescriptor(
      graphWith([animatedNode()]),
      proxyScale: 0.5,
    );
    h.expectEq(preview.graphHash, compiled.graphHash);
    h.expectTrue(preview.compiled.filterComplex.contains('eval=frame'));
  });

  h.test('scale-only keyframes still land on the fixed canvas', () {
    // Regression: scale-only used to skip the canvas, and FFmpeg's
    // overlay resampled the varying foreground back to its initial
    // size, so the export never shrank (docs/E2E_PROOF.md).
    final compiled = compileGraph(
      graphWith([
        MotionTransformNode(
          tracks: motion.TransformKeyframeTracks(
            scale: track([(0, 1), (2, 0.5)]),
          ),
        ),
      ]),
      const RenderTarget(640, 360),
    );
    final f = compiled.filterComplex;
    h.expectTrue(f.contains('eval=frame'), f);
    h.expectTrue(
      f.contains('pad=') && f.contains(':color=black@0:eval=frame'),
      'scale-only graph pads onto fixed canvas: $f',
    );
    h.expectFalse(f.contains('[mtc]'), 'no overlay-onto-canvas: $f');
  });

  h.test('static motion node compiles like a transform', () {
    final compiled = compileGraph(
      graphWith([
        const MotionTransformNode(
          base: motion.TransformState(
            offsetX: 0.25,
            scale: 0.5,
            rotationDegrees: 30,
            opacity: 0.5,
          ),
        ),
      ]),
      const RenderTarget(640, 360),
    );
    final f = compiled.filterComplex;
    h.expectFalse(f.contains('eval=frame'), f);
    h.expectTrue(f.contains('colorchannelmixer=aa=0.5'), f);
    h.expectTrue(f.contains('rotate='), f);
    h.expectTrue(f.contains('(0.25)*640'), 'position offset in overlay x');
  });

  h.test('track expression easings are exact polynomials', () {
    final linear = motionTrackExpression(
      track([(0, 0), (2, 10)],
          interpolation: motion.KeyframeInterpolation.linear),
      0,
    );
    h.expectTrue(linear.contains('((t-0)/2)'), linear);
    final easeIn = motionTrackExpression(
      track([(0, 0), (1, 1)],
          interpolation: motion.KeyframeInterpolation.easeIn),
      0,
    );
    h.expectTrue(easeIn.contains('*((t'), easeIn);
    h.expectEq(motionTrackExpression(null, 0.5), '0.5');
    final hold = motionTrackExpression(
      track([(0, 3), (1, 9)], interpolation: motion.KeyframeInterpolation.hold),
      0,
    );
    h.expectTrue(hold.contains('*0)'), hold);
  });

  h.test('preview program resolves motion at the playhead time', () {
    final graph = graphWith([animatedNode()]);
    final atStart = buildGpuPreviewProgram(graph);
    h.expectClose(atStart.scale, 0.5);
    h.expectClose(atStart.offsetX, -0.25);
    h.expectClose(atStart.opacity, 0);
    final atMid = buildGpuPreviewProgram(graph, timeSeconds: 1);
    h.expectClose(atMid.scale, 1);
    h.expectClose(atMid.rotationDegrees, 45);
    h.expectClose(atMid.offsetX, 0);
    h.expectTrue(atMid.supported, '${atMid.unsupportedReasons}');
    final floats = atMid.uniformFloatsForSize(
      targetWidth: 640,
      targetHeight: 360,
      textureWidth: 640,
      textureHeight: 360,
    );
    h.expectEq(floats.length, gpuUniformFloatCount);
    h.expectClose(floats[20], 0); // uOffset.x at midpoint
  });

  h.test('CPU reference honours motion offset', () {
    // Red 4x4 source, offset fully right: centre stays background,
    // right edge shows red.
    final pixels = <int>[];
    for (var i = 0; i < 16; i++) {
      pixels.addAll([255, 0, 0, 255]);
    }
    final graph = RenderGraph(
      source: const SourceClip(
        inputPath: 'clip.mp4',
        width: 4,
        height: 4,
        duration: Duration(seconds: 1),
        hasAudio: false,
      ),
      canvas: const RenderCanvas(width: 8, height: 4),
      nodes: const [
        MotionTransformNode(
          base: motion.TransformState(offsetX: 0.25, scale: 0.5),
        ),
      ],
    );
    final program = buildGpuPreviewProgram(graph);
    final out = renderCpuReference(
      program,
      RgbaImage(4, 4, Uint8List.fromList(pixels)),
      targetWidth: 8,
      targetHeight: 4,
    );
    h.expectEq(out.pixelAt(0, 2)[0], 0, 'left is background');
    h.expectEq(out.pixelAt(6, 2)[0], 255, 'right shows the clip');
  });

  h.test('validation rejects out-of-range motion values', () {
    final badScale = graphWith([
      MotionTransformNode(
        tracks: motion.TransformKeyframeTracks(
          scale: track([(0, 20), (1, 1)]),
        ),
      ),
    ]);
    h.expectFalse(validateGraph(badScale).isValid);
    final badTime = graphWith([
      MotionTransformNode(
        tracks: motion.TransformKeyframeTracks(
          opacity: track([(0, 0), (99, 1)]),
        ),
      ),
    ]);
    // bareGraph source is 3s; a 99s keyframe is outside the clip.
    h.expectFalse(validateGraph(badTime).isValid);
    final both = graphWith([
      const TransformNode(scale: 0.5),
      const MotionTransformNode(
        base: motion.TransformState(scale: 0.5),
      ),
    ]);
    h.expectFalse(
      validateGraph(both).isValid,
      'transform + motionTransform double-composites',
    );
  });

  h.test('timelineDuration sizes the background source', () {
    final graph = RenderGraph(
      source: const SourceClip(
        inputPath: 'clip.mp4',
        width: 640,
        height: 360,
        duration: Duration(seconds: 2),
        timelineDuration: Duration(seconds: 8),
      ),
      canvas: const RenderCanvas(width: 640, height: 360),
      nodes: const [
        MotionTransformNode(base: motion.TransformState(scale: 0.5)),
      ],
    );
    final compiled = compileGraph(graph, const RenderTarget(640, 360));
    h.expectTrue(
        compiled.filterComplex.contains(':d=8[bg]'), compiled.filterComplex);
    final restored = RenderGraph.fromJson(graph.toJson());
    h.expectEq(restored.graphHash, graph.graphHash);
  });
}
