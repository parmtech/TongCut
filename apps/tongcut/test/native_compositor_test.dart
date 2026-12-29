/// Native-compositor seam tests (slice 10 spike): capability
/// parsing defaults to the honest "no", the probe never throws,
/// and effected decoder texture needs BOTH a native claim and
/// measured parity. No platform enables it today.
library;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tongcut/preview/native_compositor.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('NativeCompositorCapabilities.fromMap', () {
    test('null and empty maps are all-false', () {
      for (final caps in [
        NativeCompositorCapabilities.fromMap(null),
        NativeCompositorCapabilities.fromMap(const {}),
      ]) {
        expect(caps.identityDecoderTexture, isFalse);
        expect(caps.effectedLivePreview, isFalse);
      }
    });

    test('only literal true counts as a capability', () {
      final caps = NativeCompositorCapabilities.fromMap(const {
        'identityDecoderTexture': true,
        'effectedLivePreview': 'yes',
        'backend': 'AVPlayerItemVideoOutput/CVPixelBuffer',
        'reason': 'No Metal compositor yet.',
      });
      expect(caps.identityDecoderTexture, isTrue);
      expect(caps.effectedLivePreview, isFalse);
      expect(caps.backend, contains('AVPlayerItemVideoOutput'));
      expect(caps.reason, contains('Metal'));
    });
  });

  group('effectedDecoderTextureAllowed gate', () {
    const claiming = NativeCompositorCapabilities(
      identityDecoderTexture: true,
      effectedLivePreview: true,
    );
    const honest = NativeCompositorCapabilities(
      identityDecoderTexture: true,
      effectedLivePreview: false,
    );

    test('claim without measured parity is not allowed', () {
      expect(
        effectedDecoderTextureAllowed(
          capabilities: claiming,
          parityMeasuredWithinBudget: false,
        ),
        isFalse,
      );
    });

    test('measured parity without a claim is not allowed', () {
      expect(
        effectedDecoderTextureAllowed(
          capabilities: honest,
          parityMeasuredWithinBudget: true,
        ),
        isFalse,
      );
    });

    test('claim plus measured parity is allowed (seam only)', () {
      expect(
        effectedDecoderTextureAllowed(
          capabilities: claiming,
          parityMeasuredWithinBudget: true,
        ),
        isTrue,
      );
    });
  });

  group('MethodChannelNativeCompositorProbe', () {
    const channel = MethodChannel('test/decoder_texture');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    tearDown(() => messenger.setMockMethodCallHandler(channel, null));

    test('parses the honest iOS/macOS-style reply', () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'compositorCapabilities');
        return {
          'identityDecoderTexture': true,
          'effectedLivePreview': false,
          'backend': 'AVPlayerItemVideoOutput/CVPixelBuffer',
          'reason': 'No Metal compositor yet.',
        };
      });
      final caps = await MethodChannelNativeCompositorProbe(channel)
          .capabilities();
      expect(caps.identityDecoderTexture, isTrue);
      expect(caps.effectedLivePreview, isFalse);
    });

    test('missing native side returns all-false, never throws', () async {
      messenger.setMockMethodCallHandler(channel, null);
      final caps = await MethodChannelNativeCompositorProbe(channel)
          .capabilities();
      expect(caps.identityDecoderTexture, isFalse);
      expect(caps.effectedLivePreview, isFalse);
      expect(caps.reason, contains('labelled still'));
    });

    test('platform error returns all-false with the failure', () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        throw PlatformException(code: 'decoder_texture', message: 'boom');
      });
      final caps = await MethodChannelNativeCompositorProbe(channel)
          .capabilities();
      expect(caps.effectedLivePreview, isFalse);
      expect(caps.reason, contains('boom'));
    });
  });
}
