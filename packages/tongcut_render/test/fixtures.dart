import 'package:tongcut_render/tongcut_render.dart';

/// A graph exercising every node kind, in a realistic order.
RenderGraph fullGraph() => RenderGraph(
      source: const SourceClip(
        inputPath: 'input.mp4',
        width: 640,
        height: 360,
        duration: Duration(seconds: 2),
      ),
      canvas: const RenderCanvas(
        width: 640,
        height: 360,
        backgroundColorArgb: 0xFF101418,
      ),
      nodes: const [
        CropNode(left: 0.05, top: 0.05, width: 0.9, height: 0.9),
        FilterPresetNode(preset: FilterPreset.vivid, intensity: 0.8),
        ColourEqNode(brightness: 0.05, contrast: 1.1, saturation: 1.2),
        TransformNode(scale: 0.9, rotationDegrees: 5, opacity: 0.95),
        TextOverlayNode(
          text: "TongCut: S7's parity",
          fontFile: '/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf',
        ),
        AudioNode(
          volume: 0.8,
          fadeIn: Duration(milliseconds: 300),
          fadeOut: Duration(milliseconds: 400),
        ),
      ],
    );

/// Minimal valid graph: no nodes at all.
RenderGraph bareGraph({bool hasAudio = true}) => RenderGraph(
      source: SourceClip(
        inputPath: 'clip.mp4',
        width: 640,
        height: 360,
        duration: const Duration(seconds: 3),
        hasAudio: hasAudio,
      ),
      canvas: const RenderCanvas(width: 640, height: 360),
    );
