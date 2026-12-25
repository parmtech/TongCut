/// Media asset / probe model tests.
library;

import '../../lib/tongcut_media.dart';
import '../fixtures.dart';
import '../harness.dart';

/// Registers the model suite.
void registerModelSuite(Harness h) {
  h.test('rotation normalizes to quarter turns', () {
    h.expectEq(VideoStreamInfo.normalizeRotation(0), 0);
    h.expectEq(VideoStreamInfo.normalizeRotation(90), 90);
    h.expectEq(VideoStreamInfo.normalizeRotation(-90), 270);
    h.expectEq(VideoStreamInfo.normalizeRotation(180), 180);
    h.expectEq(VideoStreamInfo.normalizeRotation(360), 0);
    h.expectEq(VideoStreamInfo.normalizeRotation(-180), 180);
    h.expectEq(VideoStreamInfo.normalizeRotation(89), 90);
  });

  h.test('display dimensions apply rotation', () {
    final portrait = VideoStreamInfo(
      index: 0,
      codec: 'hevc',
      width: 1920,
      height: 1080,
      rotationDegrees: 90,
    );
    h.expectEq(portrait.displayWidth, 1080);
    h.expectEq(portrait.displayHeight, 1920);
    h.expectTrue(portrait.isPortrait);
    h.expectEq(portrait.longSide, 1920);
    h.expectClose(portrait.aspectRatio, 1080 / 1920, 1e-12);

    final flipped = portrait.copyWith(rotationDegrees: 180);
    h.expectEq(flipped.displayWidth, 1920);
    h.expectFalse(flipped.isPortrait);
  });

  h.test('HDR detection from transfer function', () {
    VideoStreamInfo withTransfer(String? transfer) => VideoStreamInfo(
      index: 0,
      codec: 'hevc',
      width: 3840,
      height: 2160,
      colorTransfer: transfer,
    );
    h.expectTrue(withTransfer('smpte2084').isHdr);
    h.expectTrue(withTransfer('arib-std-b67').isHdr);
    h.expectFalse(withTransfer('bt709').isHdr);
    h.expectFalse(withTransfer(null).isHdr);
  });

  h.test('video stream validation rejects nonsense', () {
    h.expectThrows<ArgumentError>(
      () => VideoStreamInfo(index: 0, codec: 'h264', width: 0, height: 1080),
    );
    h.expectThrows<ArgumentError>(
      () => VideoStreamInfo(
        index: 0,
        codec: 'h264',
        width: 1920,
        height: 1080,
        fps: 0,
      ),
    );
    h.expectThrows<ArgumentError>(
      () => VideoStreamInfo(
        index: 0,
        codec: 'h264',
        width: 1920,
        height: 1080,
        rotationDegrees: 45,
      ),
    );
    h.expectThrows<ArgumentError>(
      () => VideoStreamInfo(index: 0, codec: '', width: 1, height: 1),
    );
  });

  h.test('probe kind/stream consistency is enforced', () {
    h.expectThrows<ArgumentError>(() => MediaProbe(kind: MediaKind.video));
    h.expectThrows<ArgumentError>(() => MediaProbe(kind: MediaKind.audio));
    h.expectThrows<ArgumentError>(
      () => MediaProbe(
        kind: MediaKind.audio,
        audio: AudioStreamInfo(index: 0, codec: 'mp3'),
        video: VideoStreamInfo(
          index: 1,
          codec: 'h264',
          width: 640,
          height: 360,
        ),
      ),
    );
    h.expectThrows<ArgumentError>(
      () => MediaProbe(
        kind: MediaKind.video,
        duration: const Duration(seconds: -1),
        video: VideoStreamInfo(
          index: 0,
          codec: 'h264',
          width: 640,
          height: 360,
        ),
      ),
    );
  });

  h.test('fingerprint canonical identity: strong ignores mtime', () {
    final strong = SourceFingerprint(
      sizeBytes: 100,
      modifiedAt: testNow,
      contentHash: 'sha256:abc',
    );
    h.expectTrue(strong.isStrong);
    h.expectEq(strong.canonical, 'hash:sha256:abc');

    final weak = SourceFingerprint(sizeBytes: 100, modifiedAt: testNow);
    h.expectFalse(weak.isStrong);
    h.expectTrue(weak.canonical.startsWith('weak:100:'));
    h.expectNotEq(
      weak.canonical,
      SourceFingerprint(
        sizeBytes: 100,
        modifiedAt: testNow.add(const Duration(seconds: 1)),
      ).canonical,
    );
    h.expectThrows<ArgumentError>(() => SourceFingerprint());
  });

  h.test('asset display name defaults to file name', () {
    h.expectEq(videoAsset().displayName, 'clip.mp4');
    final windows = ProbedMediaAsset(
      id: 'x',
      uri: r'C:\Users\me\Videos\My Clip.MOV',
      probe: videoAsset().probe,
    );
    h.expectEq(windows.displayName, 'My Clip.MOV');
  });

  h.test('needsProxy: 1080p no, 4K yes, audio/image never', () {
    h.expectFalse(videoAsset().needsProxy());
    h.expectTrue(uhdAsset().needsProxy());
    h.expectFalse(audioAsset().needsProxy());
    h.expectFalse(imageAsset().needsProxy());
    // Bit-rate trigger when a threshold is supplied.
    h.expectTrue(videoAsset().needsProxy(bitRateThreshold: 4000000));
    h.expectFalse(videoAsset().needsProxy(bitRateThreshold: 16000000));
  });

  h.test('cache identity falls back to uri without fingerprint', () {
    h.expectEq(videoAsset().cacheIdentity, 'hash:sha256:clip-one');
    h.expectEq(imageAsset().cacheIdentity, 'uri:/media/photo.webp');
  });

  h.test('toCoreMediaJson matches core MediaAsset shape', () {
    final json = videoAsset().toCoreMediaJson(proxyUri: '/cache/proxy.mp4');
    h.expectEq(json['id'], 'media-1');
    h.expectEq(json['uri'], '/media/clip.mp4');
    h.expectEq(json['kind'], 'video');
    h.expectEq(json['mode'], 'linked');
    h.expectEq(json['durationUs'], 20000000);
    h.expectEq(json['width'], 1920);
    h.expectEq(json['height'], 1080);
    h.expectEq(json['proxyUri'], '/cache/proxy.mp4');
    h.expectEq(json['displayName'], 'clip.mp4');
    h.expectThrows<ArgumentError>(
      () => videoAsset().toCoreMediaJson(mode: 'moved'),
    );
  });

  h.test('asset JSON round-trips exactly', () {
    for (final asset in [
      videoAsset(),
      uhdAsset(),
      audioAsset(),
      imageAsset(),
    ]) {
      final restored = ProbedMediaAsset.fromJson(asset.toJson());
      h.expectEq(restored, asset, asset.id);
      h.expectEq(restored.hashCode, asset.hashCode, asset.id);
    }
  });

  h.test('probe JSON round-trips streams and cover art', () {
    final probe = FfprobeParser.parse(multiTrackMkvJson);
    h.expectEq(MediaProbe.fromJson(probe.toJson()), probe);
    final mp3 = FfprobeParser.parse(mp3CoverArtJson);
    h.expectEq(MediaProbe.fromJson(mp3.toJson()), mp3);
  });

  h.test('copyWith can clear fingerprint explicitly', () {
    final cleared = videoAsset().copyWith(fingerprint: null);
    h.expectEq(cleared.fingerprint, null);
    h.expectEq(
      videoAsset().copyWith().fingerprint?.contentHash,
      'sha256:clip-one',
    );
  });

  h.test('fromJson fails loudly on corrupt shapes', () {
    h.expectThrows<FormatException>(
      () => ProbedMediaAsset.fromJson({'id': 'x'}),
    );
    h.expectThrows<FormatException>(
      () => MediaProbe.fromJson({'kind': 'banana', 'streams': const []}),
    );
  });
}
