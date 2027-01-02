/// Slice H: library-stack shader preview, cross-patch NLM
/// denoise model, and split grade lattice routing/uniforms.
/// FFmpeg parity numbers live in tool/preview_parity_check.dart
/// and docs/PREVIEW_PARITY.md; these tests pin behaviour and
/// honest fallback reasons.
library;

import 'package:tongcut_render/tongcut_render.dart';

import '../harness.dart';

RenderGraph _graph({int width = 32, int height = 24}) => RenderGraph(
      source: SourceClip(
        inputPath: 'clip.mp4',
        width: width,
        height: height,
        duration: const Duration(seconds: 2),
      ),
      canvas: RenderCanvas(
        width: width,
        height: height,
        backgroundColorArgb: 0xFF0000FF,
      ),
      nodes: const [],
    );

LibraryPreviewOp _op(LibraryPreviewOpKind kind, [double strength = 0.7]) =>
    LibraryPreviewOp(kind, strength);

void registerLibraryPreviewSuite(Harness h) {
  h.test('library stack capacity and spatial limits are explicit', () {
    h.expectEq(maxLibraryPreviewOps, 4);
    h.expectEq(
      libraryStackUnsupportedReason([
        _op(LibraryPreviewOpKind.sepia),
        _op(LibraryPreviewOpKind.pixelate),
        _op(LibraryPreviewOpKind.invert),
        _op(LibraryPreviewOpKind.posterize),
      ]),
      null,
    );
    final oversized = libraryStackUnsupportedReason([
      for (var i = 0; i < 5; i++) _op(LibraryPreviewOpKind.sepia),
    ]);
    h.expectTrue(
      oversized?.contains('graph still') ?? false,
      '$oversized',
    );
    final multiSpatial = libraryStackUnsupportedReason([
      _op(LibraryPreviewOpKind.pixelate),
      _op(LibraryPreviewOpKind.sketch),
    ]);
    h.expectTrue(
      multiSpatial?.contains('one spatial') ?? false,
      '$multiSpatial',
    );
  });

  h.test('base library stack is shader-carried and changes CPU frame', () {
    final program = buildGpuPreviewProgram(
      _graph(),
      effects: ShaderPreviewEffects(
        libraryOps: [_op(LibraryPreviewOpKind.invert, 1)],
      ),
    );
    h.expectTrue(program.supported, '${program.unsupportedReasons}');
    h.expectEq(program.libraryOps.length, 1);
    h.expectTrue(
      program.warnings.any((w) => w.contains('library')),
      program.warnings.join(';'),
    );
    final frame = renderCpuReference(
      program,
      RgbaImage.solid(32, 24, 200, 40, 90),
      targetWidth: 32,
      targetHeight: 24,
    );
    final pixel = frame.pixelAt(16, 12);
    h.expectTrue((pixel[0] - 55).abs() <= 2, 'got $pixel');
    h.expectTrue((pixel[1] - 215).abs() <= 2, 'got $pixel');
    h.expectTrue((pixel[2] - 165).abs() <= 2, 'got $pixel');
    final floats = program.uniformFloatsForSize(
      targetWidth: 32,
      targetHeight: 24,
      textureWidth: 32,
      textureHeight: 24,
    );
    h.expectEq(floats.length, 158);
    h.expectEq(gpuUniformFloatCount, 158);
  });

  h.test('unsupported library stack fails closed with graph-still reason', () {
    final program = buildGpuPreviewProgram(
      _graph(),
      effects: ShaderPreviewEffects(
        libraryOps: [
          _op(LibraryPreviewOpKind.pixelate),
          _op(LibraryPreviewOpKind.sketch),
        ],
      ),
    );
    h.expectFalse(program.supported);
    h.expectTrue(
      program.unsupportedReasons.any((r) => r.contains('graph still')),
      program.unsupportedReasons.join(';'),
    );
  });

  h.test('range library stack needs and uses whole-frame pass', () {
    final effects = ShaderPreviewEffects(
      rangeLibraryOps: [_op(LibraryPreviewOpKind.sepia)],
    );
    final withoutPass = buildGpuPreviewProgram(_graph(), effects: effects);
    h.expectFalse(withoutPass.supported);
    h.expectTrue(
      withoutPass.unsupportedReasons.any(
        (r) => r.contains('whole-frame'),
      ),
      withoutPass.unsupportedReasons.join(';'),
    );

    final withPass = buildGpuPreviewProgram(
      _graph(),
      effects: effects,
      wholeFramePost: true,
    );
    h.expectTrue(withPass.supported, '${withPass.unsupportedReasons}');
    h.expectTrue(withPass.wholeFrame != null);
    h.expectTrue(withPass.wholeFrame!.isActive);
    h.expectEq(withPass.wholeFrame!.rangeLibraryOps.length, 1);
    final floats = withPass.wholeFrame!.uniformFloatsForSize(
      targetWidth: 32,
      targetHeight: 24,
    );
    h.expectEq(floats.length, 34);
    h.expectEq(wholeFrameUniformFloatCount, 34);
    final out = renderWholeFrameCpuReference(
      withPass.wholeFrame!,
      RgbaImage.solid(32, 24, 200, 40, 90),
    );
    final pixel = out.pixelAt(16, 12);
    h.expectTrue(pixel[0] != 200 || pixel[1] != 40, 'got $pixel');
  });

  h.test('point-op prefix applies before spatial library op', () {
    final source = RgbaImage.solid(32, 24, 200, 40, 90);
    final plainSpatial = buildGpuPreviewProgram(
      _graph(),
      effects: ShaderPreviewEffects(
        libraryOps: [_op(LibraryPreviewOpKind.pixelate, 1)],
      ),
    );
    final prefixed = buildGpuPreviewProgram(
      _graph(),
      effects: ShaderPreviewEffects(
        libraryOps: [
          _op(LibraryPreviewOpKind.invert, 1),
          _op(LibraryPreviewOpKind.pixelate, 1),
        ],
      ),
    );
    final a = renderCpuReference(
      plainSpatial,
      source,
      targetWidth: 32,
      targetHeight: 24,
    ).pixelAt(16, 12);
    final b = renderCpuReference(
      prefixed,
      source,
      targetWidth: 32,
      targetHeight: 24,
    ).pixelAt(16, 12);
    h.expectTrue((a[0] - 200).abs() <= 2, 'plain $a');
    h.expectTrue((b[0] - 55).abs() <= 2, 'prefixed $b');
  });

  h.test('cross-patch denoise model parameters are pinned', () {
    final s6 = denoiseModelFor(6);
    h.expectClose(s6.blend, 1, 1e-9);
    h.expectClose(s6.rangeSigma, 0.07, 1e-9);
    final s10 = denoiseModelFor(10);
    h.expectClose(s10.rangeSigma, 0.11, 1e-9);
    final s20 = denoiseModelFor(20);
    h.expectClose(s20.rangeSigma, 0.21, 1e-9);
    h.expectClose(denoiseModelFor(0).blend, 0, 1e-9);
  });
}
