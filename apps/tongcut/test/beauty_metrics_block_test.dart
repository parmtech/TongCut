import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart' show Utf8, StringUtf8Pointer, Utf8Pointer;
import 'package:flutter_test/flutter_test.dart';
import 'package:tongcut/beauty/face_landmarker_service.dart';
import 'package:tongcut_beauty/tongcut_beauty.dart';

/// Slice 20: desktop MediaPipe metrics block (dead-proxy env set
/// in-process before the runtime starts), adapted from the
/// parallel slice-18 worker's verified implementation onto the
/// landed slice-18 code. The network-capture evidence that this
/// stops the metrics connection on Linux is recorded in
/// docs/BEAUTY_METRICS_CAPTURE.md; this test proves the block is
/// actually applied to the native process environment the
/// runtime's metrics client reads. Windows/macOS capture NOT RUN.
void main() {
  test('desktop metrics block sets dead proxy in native env', () {
    if (!(Platform.isLinux || Platform.isWindows || Platform.isMacOS)) {
      // No desktop block on mobile: Android is blocked by the
      // missing INTERNET permission; iOS metrics are disclosed.
      expect(blockMediaPipeMetricsOnDesktop(), isFalse);
      return;
    }
    expect(blockMediaPipeMetricsOnDesktop(), isTrue);
    // Dart's Platform.environment is a startup snapshot; read the
    // native environment the runtime's metrics client will see.
    if (!Platform.isWindows) {
      final getenv = DynamicLibrary.process()
          .lookupFunction<
            Pointer<Utf8> Function(Pointer<Utf8>),
            Pointer<Utf8> Function(Pointer<Utf8>)
          >('getenv');
      for (final key in kMetricsProxyKeys) {
        final value = getenv(key.toNativeUtf8());
        expect(value.address, isNot(0), reason: '$key must be set');
        expect(value.toDartString(), kDeadProxyUrl, reason: key);
      }
      // Proxy-bypass list cleared so the metrics host cannot be
      // routed around the dead proxy.
      expect(getenv('no_proxy'.toNativeUtf8()).toDartString(), isEmpty);
      expect(getenv('NO_PROXY'.toNativeUtf8()).toDartString(), isEmpty);
    }
  });

  test('dead proxy is loopback discard, never a real proxy', () {
    expect(kDeadProxyUrl, 'http://127.0.0.1:9');
    expect(kMetricsProxyKeys, contains('https_proxy'));
    expect(kMetricsProxyKeys, contains('HTTPS_PROXY'));
  });

  test('metrics disclosure is honest per platform', () {
    // Blocked where possible, iOS remainder disclosed, media
    // never uploaded; never "nothing leaves the device".
    expect(mediaPipeMetricsDisclosure, contains('never uploaded'));
    expect(mediaPipeMetricsDisclosure, contains('dead-proxy block'));
    expect(mediaPipeMetricsDisclosure, contains('iPhone/iPad'));
    expect(mediaPipeMetricsDisclosure, contains('may be sent to Google'));
    expect(
      mediaPipeMetricsDisclosure,
      isNot(contains('nothing leaves the device')),
    );
  });
}
