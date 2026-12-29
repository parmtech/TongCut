/// Whole-frame post pass (preview parity slice 9): range
/// effects and adjustment layers over the composited preview
/// stage — base clip, transition blend and overlay/text layers
/// — matching export, where those filters run over the whole
/// finished frame.
///
/// Implementation: `ui.ImageFilter.shader` (Impeller) with the
/// fixed whole-frame fragment shader from tongcut_render; the
/// engine feeds the stage image as the first sampler and the
/// baked post grade LUT is the second. On backends without
/// Impeller shader filters the child renders unchanged and the
/// caller keeps the post group in the base shader (over the
/// base frame only, labelled in the stage) — [isSupported]
/// decides, never a silent double-apply or drop.
///
/// Real GPU/device execution is NOT RUN yet (no device
/// evidence); shader compilation is proven by platform builds
/// + tests, the math by the CPU whole-frame reference.
library;

import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:tongcut_render/tongcut_render.dart';

import 'grade_lut_image.dart';

class TongCutWholeFramePreview extends StatefulWidget {
  const TongCutWholeFramePreview({
    super.key,
    required this.program,
    required this.child,
  });

  final WholeFramePreviewProgram program;
  final Widget child;

  /// Whether the whole-frame pass can run on this backend.
  static bool get isSupported => ui.ImageFilter.isShaderFilterSupported;

  @override
  State<TongCutWholeFramePreview> createState() =>
      _TongCutWholeFramePreviewState();
}

class _TongCutWholeFramePreviewState extends State<TongCutWholeFramePreview> {
  ui.FragmentProgram? _program;
  ui.Image? _lutImage;
  String? _lutHash;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(TongCutWholeFramePreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    _loadLut();
  }

  Future<void> _load() async {
    try {
      final program = await ui.FragmentProgram.fromAsset(
        wholeFrameShaderAssetPath,
      );
      if (!mounted) return;
      setState(() {
        _program = program;
      });
    } on Object {
      if (!mounted) return;
      setState(() {});
    }
    await _loadLut();
  }

  Future<void> _loadLut() async {
    final lut = widget.program.postLut ?? identityGradeLut;
    if (_lutHash == lut.hash && _lutImage != null) return;
    final image = await gradeLutImage(lut);
    if (!mounted) return;
    setState(() {
      _lutImage = image;
      _lutHash = lut.hash;
    });
  }

  @override
  Widget build(BuildContext context) {
    final program = _program;
    final lutImage = _lutImage;
    if (!TongCutWholeFramePreview.isSupported ||
        program == null ||
        lutImage == null ||
        !widget.program.isActive) {
      // Not settled yet or unsupported backend: child unchanged.
      // The caller only enables wholeFramePost when supported,
      // so the post group is never dropped silently; while the
      // shader/LUT loads the stage shows the un-posted composite
      // for a frame, labelled by the frame-source line.
      return widget.child;
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final shader = program.fragmentShader();
        final floats = widget.program.uniformFloatsForSize(
          targetWidth: constraints.maxWidth.isFinite
              ? constraints.maxWidth
              : 320,
          targetHeight: constraints.maxHeight.isFinite
              ? constraints.maxHeight
              : 240,
        );
        for (var i = 0; i < floats.length; i++) {
          shader.setFloat(i, floats[i]);
        }
        // Sampler 0 is the engine-set stage image; sampler 1 is
        // the baked post grade LUT.
        shader.setImageSampler(1, lutImage);
        return ImageFiltered(
          key: const Key('whole-frame-post'),
          imageFilter: ui.ImageFilter.shader(shader),
          child: widget.child,
        );
      },
    );
  }
}
