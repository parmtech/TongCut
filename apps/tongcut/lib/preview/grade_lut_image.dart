/// Decoded textures for baked grade LUTs (preview parity
/// slice 9): the render package bakes the composed point grade
/// into a lattice strip; the app decodes it once per content
/// hash into a [ui.Image] the fragment shaders sample.
library;

import 'dart:async';
import 'dart:ui' as ui;

import 'package:tongcut_render/tongcut_render.dart';

final Map<String, ui.Image> _cache = {};
final Map<String, Future<ui.Image>> _pending = {};

/// The decoded strip image for [lut], cached by content hash.
/// Identity LUT is the dummy sampler content when a group is
/// not baked (the shader only samples it when baked).
Future<ui.Image> gradeLutImage(BakedGradeLut lut) {
  final cached = _cache[lut.hash];
  if (cached != null) return Future.value(cached);
  return _pending.putIfAbsent(lut.hash, () {
    final completer = Completer<ui.Image>();
    ui.decodeImageFromPixels(
      lut.rgba,
      lut.stripWidth,
      lut.stripHeight,
      ui.PixelFormat.rgba8888,
      (image) {
        if (_cache.length > 16) _cache.clear();
        _cache[lut.hash] = image;
        _pending.remove(lut.hash);
        completer.complete(image);
      },
    );
    return completer.future;
  });
}

/// Synchronous cache peek (null until [gradeLutImage] decoded).
ui.Image? cachedGradeLutImage(BakedGradeLut lut) => _cache[lut.hash];

final Map<String, ui.Image> _maskCache = {};
final Map<String, Future<ui.Image>> _maskPending = {};

/// Decoded baked polygon/brush mask alpha (slice F), cached
/// by content hash; sampled by the base shader as mask type 4.
Future<ui.Image> maskAlphaImage(BakedMaskAlpha baked) {
  final cached = _maskCache[baked.hash];
  if (cached != null) return Future.value(cached);
  return _maskPending.putIfAbsent(baked.hash, () {
    final completer = Completer<ui.Image>();
    ui.decodeImageFromPixels(
      baked.rgba,
      baked.width,
      baked.height,
      ui.PixelFormat.rgba8888,
      (image) {
        if (_maskCache.length > 4) _maskCache.clear();
        _maskCache[baked.hash] = image;
        _maskPending.remove(baked.hash);
        completer.complete(image);
      },
    );
    return completer.future;
  });
}

/// Synchronous cache peek (null until [maskAlphaImage] decoded).
ui.Image? cachedMaskAlphaImage(BakedMaskAlpha baked) => _maskCache[baked.hash];
