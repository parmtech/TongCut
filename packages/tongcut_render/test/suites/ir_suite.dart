import 'dart:convert';

import 'package:tongcut_render/tongcut_render.dart';

import '../fixtures.dart';
import '../harness.dart';

void registerIrSuite(Harness h) {
  h.test('graph JSON round-trips through canonical form', () {
    final graph = fullGraph();
    final restored = RenderGraph.fromJson(
      jsonDecode(graph.canonicalJson) as Map<String, Object?>,
    );
    h.expectEq(restored.canonicalJson, graph.canonicalJson);
    h.expectEq(restored.graphHash, graph.graphHash);
    h.expectEq(restored.nodes.length, 6);
  });

  h.test('graphHash is stable, 16 hex chars, and changes with the graph', () {
    final a = fullGraph();
    final b = fullGraph();
    h.expectEq(a.graphHash, b.graphHash);
    h.expectEq(a.graphHash.length, 16);
    h.expectTrue(RegExp(r'^[0-9a-f]{16}$').hasMatch(a.graphHash));
    h.expectNotEq(a.graphHash, bareGraph().graphHash);
  });

  h.test('preset resolves through intensity interpolation', () {
    final half = const FilterPresetNode(
      preset: FilterPreset.mono,
      intensity: 0.5,
    ).resolvedParams;
    // mono: contrast 1.1, saturation 0 -> halfway from identity.
    h.expectClose(half.contrast, 1.05);
    h.expectClose(half.saturation, 0.5);
    final zero = const FilterPresetNode(
      preset: FilterPreset.vivid,
      intensity: 0,
    ).resolvedParams;
    h.expectTrue(zero.isIdentity);
    final full =
        const FilterPresetNode(preset: FilterPreset.warm).resolvedParams;
    h.expectClose(full.hueDegrees, -10);
    h.expectFalse(full.hueIsIdentity);
  });

  h.test('unknown node type / preset / version are honest errors', () {
    h.expectThrows<FormatException>(
      () => EffectNode.fromJson({'type': 'sparkles'}),
      'Unknown effect node type',
    );
    h.expectThrows<FormatException>(
      () => FilterPreset.byName('nope'),
      'Unknown filter preset',
    );
    final json = bareGraph().toJson()..['version'] = 99;
    h.expectThrows<FormatException>(
      () => RenderGraph.fromJson(json),
      'Unsupported render graph version',
    );
  });

  h.test('wrong-typed JSON fields are honest errors, not casts', () {
    final json = bareGraph().toJson();
    (json['source']! as Map<String, Object?>)['width'] = 'wide';
    h.expectThrows<FormatException>(
      () => RenderGraph.fromJson(json),
      'must be an int',
    );
  });

  h.test('nodes list is unmodifiable', () {
    h.expectThrows<UnsupportedError>(
      () => bareGraph().nodes.add(const ColourEqNode()),
    );
  });
}
