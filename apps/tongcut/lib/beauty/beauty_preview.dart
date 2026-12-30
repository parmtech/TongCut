import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:tongcut_beauty/tongcut_beauty.dart';

/// CPU-reference beauty preview rendering (K3).
///
/// Slice 18: the panel previews beauty on a real clip frame via
/// face_landmarker_service.dart when one can be extracted and a
/// face detected. This synthetic renderer remains only as the
/// labelled fallback (no frame / no face / detector unavailable)
/// and for tests; it must be labelled synthetic wherever shown.
class BeautyPreviewRenderer {
  BeautyPreviewRenderer({this.size = 192});

  /// Square preview edge in pixels. Small on purpose: the CPU
  /// reference runs per slider tick.
  final int size;

  static const BeautyPipeline _pipeline = BeautyPipeline();

  late final RgbaImage originalImage = syntheticFaceImage(
    width: size,
    height: size,
  );
  late final FaceLandmarkSet _face = syntheticFace();
  late final LandmarkTopology _topology = syntheticTopology();

  /// Edited fixture pixels for [settings] (CPU reference).
  RgbaImage renderEdited(BeautySettings settings) => _pipeline.applyCpu(
    originalImage,
    settings,
    face: _face,
    topology: _topology,
  );

  /// Pipeline plan for [settings] on the synthetic face: which
  /// passes would run, with fail-closed notes.
  BeautyPipelinePlan planFor(BeautySettings settings) =>
      _pipeline.plan(settings, face: _face);

  /// Original fixture as displayable bytes (cached).
  late final Uint8List originalBytes = encodeBmp(originalImage);

  /// Edited fixture as displayable bytes for [settings].
  Uint8List renderEditedBytes(BeautySettings settings) =>
      encodeBmp(renderEdited(settings));
}

/// Encodes [image] as a 32bpp BMP (BGRA, bottom-up). Synchronous and
/// dependency-free, so slider ticks render without async decode
/// races; Flutter's image codec displays BMP directly.
Uint8List encodeBmp(RgbaImage image) {
  final pixelBytes = image.width * image.height * 4;
  final out = Uint8List(54 + pixelBytes);
  final view = ByteData.sublistView(out);
  out[0] = 0x42; // 'B'
  out[1] = 0x4D; // 'M'
  view.setUint32(2, out.length, Endian.little);
  view.setUint32(10, 54, Endian.little); // pixel offset
  view.setUint32(14, 40, Endian.little); // BITMAPINFOHEADER size
  view.setInt32(18, image.width, Endian.little);
  view.setInt32(22, image.height, Endian.little); // bottom-up
  view.setUint16(26, 1, Endian.little); // planes
  view.setUint16(28, 32, Endian.little); // bits per pixel
  view.setUint32(34, pixelBytes, Endian.little);
  var o = 54;
  for (var y = image.height - 1; y >= 0; y--) {
    for (var x = 0; x < image.width; x++) {
      final i = (y * image.width + x) * 4;
      out[o++] = image.pixels[i + 2]; // B
      out[o++] = image.pixels[i + 1]; // G
      out[o++] = image.pixels[i]; // R
      out[o++] = image.pixels[i + 3]; // A
    }
  }
  return out;
}

/// Mean absolute per-channel difference (0..255) between two RGBA
/// images of equal size. Test/diagnostic helper: identity settings
/// must give exactly 0.
double beautyMeanAbsDiff(RgbaImage a, RgbaImage b) {
  if (a.width != b.width || a.height != b.height) {
    throw ArgumentError('image sizes differ');
  }
  var sum = 0;
  for (var i = 0; i < a.pixels.length; i++) {
    if (i % 4 == 3) continue; // alpha
    sum += (a.pixels[i] - b.pixels[i]).abs();
  }
  return sum / (a.width * a.height * 3);
}

/// Decodes a [ui.Image] to the pipeline's RGBA form (slice 18).
Future<RgbaImage?> uiImageToRgba(ui.Image image) async {
  final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  if (data == null) return null;
  return RgbaImage(
    image.width,
    image.height,
    data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
  );
}

/// Builds a [ui.Image] from pipeline RGBA pixels (slice 18).
Future<ui.Image> rgbaToUiImage(RgbaImage image) {
  final completer = Completer<ui.Image>();
  ui.decodeImageFromPixels(
    Uint8List.fromList(image.pixels),
    image.width,
    image.height,
    ui.PixelFormat.rgba8888,
    completer.complete,
  );
  return completer.future;
}
