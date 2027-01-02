/// GPU shader preview widget (integration slice I2).
///
/// Renders the export [RenderGraph] live through the fixed fragment
/// shader in `shaders/tongcut_preview.frag` (uniforms resolved by
/// tongcut_render's `buildGpuPreviewProgram`), so filters, colour
/// and transforms in preview are the same graph export compiles to
/// FFmpeg — preview = export by construction.
///
/// The shader also carries per-clip blur, base-clip mask/chroma
/// with green despill, range-effect blur/preset, grade
/// vignette/sharpen/grain, bilateral denoise (labelled nlmeans
/// approximation), canvas blur/image backgrounds, and the
/// advanced grade (HSL/curves/wheels/LUT/adjustment layers)
/// baked into lattice textures it samples live (measured
/// parity in docs/PREVIEW_PARITY.md). Blue despill / despill
/// expand, missing LUT/background data and text graphs route
/// to the labelled FFmpeg graph still in the controller, never
/// a faked shader. Range/adjustment post effects run over the
/// whole composited stage through the whole-frame pass when
/// [TongCutGpuPreview.wholeFramePost] is on; otherwise over
/// the base frame only, labelled in the stage.
///
/// Honest paths, decided by `decideGpuFallback`:
/// - shader loaded + source frame -> GPU fragment shader;
/// - shader unavailable + CPU frame -> CPU reference render of the
///   same graph (labelled as fallback);
/// - otherwise -> an explicit unsupported panel with the reason.
/// The unfiltered clip is never shown as "preview".
///
/// The source frame is a decoded [ui.Image] here: Flutter
/// fragment shaders cannot sample an external decoder texture, so
/// frame-source selection (frame_source.dart) uses the Android
/// decoder texture only for visually-identity graphs (shown via
/// the Texture widget in the editor stage) and feeds this shader
/// the FFmpeg still frame otherwise, with the reason labelled.
/// Real GPU/device execution is NOT RUN yet (no device evidence);
/// shader compilation is proven by platform builds + tests.
library;

import 'dart:async';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:tongcut_colour/tongcut_colour.dart' as colour;
import 'package:tongcut_render/tongcut_render.dart';

import '../design/tokens.dart';
import 'grade_lut_image.dart';
import '../l10n/app_locale.dart';

class TongCutGpuPreview extends StatefulWidget {
  const TongCutGpuPreview({
    super.key,
    required this.graph,
    this.sourceImage,
    this.cpuFrame,
    this.lut,
    this.lutsByPath = const {},
    this.backgroundImage,
    this.wholeFramePost = false,
    this.forceCpuFallback = false,
    this.timeSeconds = 0,
    this.effects = const ShaderPreviewEffects(),
  });

  /// The export render graph to preview.
  final RenderGraph graph;

  /// Decoded source frame for the GPU shader sampler.
  final ui.Image? sourceImage;

  /// Same source frame as pixels, for the CPU fallback path.
  final RgbaImage? cpuFrame;

  /// Parsed `.cube` LUT for the graph's colour grade (CPU
  /// fallback), when the grade carries one.
  final colour.CubeLut? lut;

  /// Parsed LUTs by path for every grade (clip + adjustment
  /// layers); the baked shader grade is built from these.
  final Map<String, colour.CubeLut> lutsByPath;

  /// Decoded canvas background image (sampler 3), when the
  /// canvas background is an image.
  final ui.Image? backgroundImage;

  /// Whole-frame post pass owns range/adjustment effects; the
  /// base shader skips the post group.
  final bool wholeFramePost;

  /// Test/debug hook: pretend the shader failed to load.
  final bool forceCpuFallback;

  /// Clip-local timeline seconds motion keyframes resolve at
  /// (N4b playhead); export compiles the whole animation.
  final double timeSeconds;

  /// Base-clip mask/chroma + active range effect, from the same
  /// stored state export compiles (previewShaderEffectsAt).
  final ShaderPreviewEffects effects;

  @override
  State<TongCutGpuPreview> createState() => _TongCutGpuPreviewState();
}

class _TongCutGpuPreviewState extends State<TongCutGpuPreview> {
  ui.FragmentProgram? _program;
  String? _shaderError;
  bool _shaderSettled = false;
  final Map<String, ui.Image> _lutImages = {};

  @override
  void initState() {
    super.initState();
    _loadShader();
  }

  Future<void> _loadShader() async {
    try {
      final program = await ui.FragmentProgram.fromAsset(gpuShaderAssetPath);
      if (!mounted) return;
      setState(() {
        _program = program;
        _shaderSettled = true;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _shaderError = '$error';
        _shaderSettled = true;
      });
    }
  }

  ui.Image? _maskImage;
  String? _maskHash;

  void _ensureMaskImage(GpuPreviewProgram program) {
    final baked = program.maskAlphaBaked;
    if (baked == null) {
      _maskImage = null;
      _maskHash = null;
      return;
    }
    if (_maskHash == baked.hash && _maskImage != null) return;
    _maskHash = baked.hash;
    _maskImage = cachedMaskAlphaImage(baked);
    if (_maskImage == null) {
      maskAlphaImage(baked).then((image) {
        if (!mounted || _maskHash != baked.hash) return;
        setState(() => _maskImage = image);
      });
    }
  }

  void _ensureLutImages(GpuPreviewProgram program) {
    for (final lut in [program.preLut, program.postLut]) {
      if (lut == null || _lutImages.containsKey(lut.hash)) continue;
      final cached = cachedGradeLutImage(lut);
      if (cached != null) {
        _lutImages[lut.hash] = cached;
        continue;
      }
      gradeLutImage(lut).then((image) {
        if (!mounted) return;
        setState(() => _lutImages[lut.hash] = image);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final GpuPreviewProgram program;
    try {
      program = buildGpuPreviewProgram(
        widget.graph,
        timeSeconds: widget.timeSeconds,
        effects: widget.effects,
        lutsByPath: widget.lutsByPath,
        backgroundImageWidth: widget.backgroundImage?.width ?? 0,
        backgroundImageHeight: widget.backgroundImage?.height ?? 0,
        wholeFramePost: widget.wholeFramePost,
      );
      _ensureLutImages(program);
      _ensureMaskImage(program);
    } on RenderValidationException catch (error) {
      return _UnsupportedPanel(
        reason:
            'Preview graph is invalid: '
            '${error.report.errors.join('; ')}',
      );
    }

    final hasFrame = widget.sourceImage != null || widget.cpuFrame != null;
    if (!_shaderSettled && hasFrame && program.supported) {
      return Center(
        key: Key('gpu-preview-loading'),
        child: Text(
          context.t('Loading preview shader…'),
          style: TcType.bodySecondary,
        ),
      );
    }

    final decision = decideGpuFallback(
      program: program,
      shaderLoaded: _program != null && !widget.forceCpuFallback,
      hasSourceFrame: hasFrame,
      cpuFallbackAvailable: widget.cpuFrame != null,
    );

    switch (decision.path) {
      case GpuPreviewPath.gpuShader:
        final image = widget.sourceImage;
        if (image == null) {
          // Shader ready but only CPU pixels supplied: fall through
          // to the CPU render rather than showing nothing.
          return _CpuPreview(
            program: program,
            frame: widget.cpuFrame!,
            lut: widget.lut,
            lutsByPath: widget.lutsByPath,
          );
        }
        final preLutImage = program.preLut == null
            ? null
            : _lutImages[program.preLut!.hash];
        final postLutImage = program.postLut == null
            ? null
            : _lutImages[program.postLut!.hash];
        if ((program.maskAlphaBaked != null && _maskImage == null) ||
            (program.preLut != null && preLutImage == null) ||
            (!widget.wholeFramePost &&
                program.postLut != null &&
                postLutImage == null)) {
          return Center(
            key: Key('gpu-preview-loading'),
            child: Text(
              context.t('Loading preview grade…'),
              style: TcType.bodySecondary,
            ),
          );
        }
        return Semantics(
          label: context.t('GPU shader preview of the export graph'),
          child: CustomPaint(
            key: const Key('gpu-preview-shader'),
            painter: _ShaderPainter(
              program: _program!,
              preview: program,
              image: image,
              preLutImage: preLutImage,
              postLutImage: postLutImage,
              backgroundImage: widget.backgroundImage,
              maskAlphaImage: _maskImage,
            ),
            size: Size.infinite,
          ),
        );
      case GpuPreviewPath.cpuReference:
        return _CpuPreview(
          program: program,
          frame: widget.cpuFrame!,
          lut: widget.lut,
          lutsByPath: widget.lutsByPath,
          note: !program.supported
              ? decision.reason
              : _shaderError == null
              ? 'CPU preview fallback (same export graph)'
              : 'CPU preview fallback — shader failed to load: '
                    '$_shaderError',
        );
      case GpuPreviewPath.unsupported:
        return _UnsupportedPanel(reason: decision.reason);
    }
  }
}

class _ShaderPainter extends CustomPainter {
  _ShaderPainter({
    required this.program,
    required this.preview,
    required this.image,
    this.preLutImage,
    this.postLutImage,
    this.backgroundImage,
    this.maskAlphaImage,
  });

  final ui.FragmentProgram program;
  final GpuPreviewProgram preview;
  final ui.Image image;
  final ui.Image? preLutImage;
  final ui.Image? postLutImage;
  final ui.Image? backgroundImage;
  final ui.Image? maskAlphaImage;

  @override
  void paint(Canvas canvas, Size size) {
    final shader = program.fragmentShader();
    final floats = preview.uniformFloatsForSize(
      targetWidth: size.width,
      targetHeight: size.height,
      textureWidth: image.width.toDouble(),
      textureHeight: image.height.toDouble(),
    );
    for (var i = 0; i < floats.length; i++) {
      shader.setFloat(i, floats[i]);
    }
    shader.setImageSampler(0, image);
    // Baked grade LUTs + canvas background image. Dummy
    // samplers (the source frame) when a group is not baked:
    // the shader only samples them when the uniform enables it.
    shader.setImageSampler(1, preLutImage ?? image);
    shader.setImageSampler(2, postLutImage ?? image);
    shader.setImageSampler(3, backgroundImage ?? image);
    // Baked polygon/brush mask alpha (slice F); dummy source
    // frame when the mask is SDF/none (never sampled then).
    shader.setImageSampler(4, maskAlphaImage ?? image);
    canvas.drawRect(Offset.zero & size, Paint()..shader = shader);
  }

  @override
  bool shouldRepaint(_ShaderPainter oldDelegate) =>
      oldDelegate.preview.graphHash != preview.graphHash ||
      oldDelegate.preview.mask != preview.mask ||
      oldDelegate.preview.chromaKey != preview.chromaKey ||
      oldDelegate.preview.blurSigma != preview.blurSigma ||
      oldDelegate.preview.rangeBlurSigma != preview.rangeBlurSigma ||
      oldDelegate.preview.vignetteAngle != preview.vignetteAngle ||
      oldDelegate.preview.sharpnessAmount != preview.sharpnessAmount ||
      oldDelegate.preview.stages.length != preview.stages.length ||
      oldDelegate.preview.scale != preview.scale ||
      oldDelegate.preview.rotationDegrees != preview.rotationDegrees ||
      oldDelegate.preview.opacity != preview.opacity ||
      oldDelegate.preview.offsetX != preview.offsetX ||
      oldDelegate.preview.offsetY != preview.offsetY ||
      oldDelegate.preview.preLut?.hash != preview.preLut?.hash ||
      oldDelegate.preview.postLut?.hash != preview.postLut?.hash ||
      oldDelegate.preview.preGrainAmplitude != preview.preGrainAmplitude ||
      oldDelegate.preview.postGrainAmplitude != preview.postGrainAmplitude ||
      oldDelegate.preview.grainSeed != preview.grainSeed ||
      oldDelegate.preview.denoiseStrength != preview.denoiseStrength ||
      oldDelegate.preview.canvasBackgroundKind !=
          preview.canvasBackgroundKind ||
      oldDelegate.preview.wholeFramePost != preview.wholeFramePost ||
      Object.hashAll(oldDelegate.preview.libraryOps) !=
          Object.hashAll(preview.libraryOps) ||
      Object.hashAll(oldDelegate.preview.rangeLibraryOps) !=
          Object.hashAll(preview.rangeLibraryOps) ||
      oldDelegate.image != image ||
      oldDelegate.preLutImage != preLutImage ||
      oldDelegate.postLutImage != postLutImage ||
      oldDelegate.backgroundImage != backgroundImage ||
      oldDelegate.maskAlphaImage != maskAlphaImage ||
      oldDelegate.program != program;
}

/// CPU reference render of the same graph, labelled as fallback.
class _CpuPreview extends StatefulWidget {
  const _CpuPreview({
    required this.program,
    required this.frame,
    this.lut,
    this.lutsByPath = const {},
    this.note,
  });

  final GpuPreviewProgram program;
  final RgbaImage frame;
  final colour.CubeLut? lut;
  final Map<String, colour.CubeLut> lutsByPath;
  final String? note;

  @override
  State<_CpuPreview> createState() => _CpuPreviewState();
}

class _CpuPreviewState extends State<_CpuPreview> {
  ui.Image? _image;
  String? _renderKey;
  String? _error;

  void _render(Size size) {
    // Cap the CPU render size; it is a fallback, not the GPU path.
    final scale = (480 / size.width).clamp(0.05, 1.0);
    final width = (size.width * scale).round().clamp(2, 480);
    final height = (size.height * scale).round().clamp(2, 480);
    final program = widget.program;
    final key =
        '${program.graphHash}:${width}x$height:${widget.lut?.size}:'
        '${widget.lut?.title}:${program.mask?.toJson()}:'
        '${program.chromaKey?.toJson()}:${program.blurSigma}:'
        '${program.rangeBlurSigma}:${program.vignetteAngle}:'
        '${program.sharpnessAmount}:${program.stages.length}';
    if (key == _renderKey) return;
    _renderKey = key;
    final RgbaImage rendered;
    try {
      rendered = renderCpuReference(
        widget.program,
        widget.frame,
        targetWidth: width,
        targetHeight: height,
        lut: widget.lut,
        lutsByPath: widget.lutsByPath,
      );
    } on StateError {
      // Grade LUT data unavailable: show the honest unsupported
      // panel, never the ungraded frame as the result.
      _renderKey = key;
      _image = null;
      _error =
          'Colour grade LUT could not be read for preview; '
          're-import it in Filters > LUT. Export will refuse '
          'until the LUT file is back.';
      return;
    }
    _error = null;
    ui.decodeImageFromPixels(
      rendered.pixels,
      width,
      height,
      ui.PixelFormat.rgba8888,
      (image) {
        if (!mounted) return;
        setState(() => _image = image);
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = Size(
          constraints.maxWidth.isFinite ? constraints.maxWidth : 320,
          constraints.maxHeight.isFinite ? constraints.maxHeight : 240,
        );
        _render(size);
        if (_error != null) return _UnsupportedPanel(reason: _error!);
        return Stack(
          fit: StackFit.expand,
          children: [
            if (_image != null)
              RawImage(
                key: const Key('gpu-preview-cpu-fallback'),
                image: _image,
                fit: BoxFit.fill,
              )
            else
              const Center(child: CircularProgressIndicator()),
            if (widget.note != null)
              Positioned(
                left: TcSpacing.sm,
                bottom: TcSpacing.sm,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: TcColors.carbon900.withValues(alpha: 0.85),
                    borderRadius: BorderRadius.circular(TcRadius.sm),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(TcSpacing.xs),
                    child: Text(widget.note!, style: TcType.bodySecondary),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

class _UnsupportedPanel extends StatelessWidget {
  const _UnsupportedPanel({required this.reason});

  final String reason;

  @override
  Widget build(BuildContext context) {
    return Center(
      key: const Key('gpu-preview-unsupported'),
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(TcSpacing.md),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.movie_creation_outlined,
              size: 48,
              color: TcColors.textMuted,
            ),
            const SizedBox(height: TcSpacing.sm),
            Text(
              reason,
              textAlign: TextAlign.center,
              style: TcType.bodySecondary,
            ),
          ],
        ),
      ),
    );
  }
}
