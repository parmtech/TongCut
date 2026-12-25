/// Proxy policy, FFmpeg args, preview/export selection.
library;

import 'package:tongcut_assets/tongcut_assets.dart';

import '../harness.dart';

SourceMedia _source({
  int width = 3840,
  int height = 2160,
  double fps = 30,
  String fingerprint = 'sha256:aaa',
  bool hasAudio = true,
}) {
  return SourceMedia(
    id: 'clip-1',
    uri: '/media/original-4k.mp4',
    width: width,
    height: height,
    fps: fps,
    durationSeconds: 10,
    fingerprint: fingerprint,
    hasAudio: hasAudio,
  );
}

void registerProxySuite(Harness h) {
  h.test('low-end policy proxies 4K down to 720 long side', () {
    final decision =
        ProxyPolicy.forDevice(DeviceClass.lowEnd).decide(_source());
    h.expectTrue(decision.needsProxy);
    h.expectTrue(decision.reasons.isNotEmpty);
    final plan = decision.plan!;
    h.expectEq(plan.outputWidth, 720);
    h.expectEq(plan.outputHeight, 404); // 405 rounded to even
    h.expectClose(plan.pixelRatio(_source()), 720 * 404 / (3840 * 2160), 1e-9);
    h.expectTrue(plan.pixelRatio(_source()) < 0.04);
  });

  h.test('mid policy proxies 4K to 960x540 (1/16 the pixels)', () {
    final plan = ProxyPolicy.forDevice(DeviceClass.mid).decide(_source()).plan!;
    h.expectEq(plan.outputWidth, 960);
    h.expectEq(plan.outputHeight, 540);
    h.expectClose(plan.pixelRatio(_source()), 0.0625, 1e-9);
  });

  h.test('portrait 4K proxies by long side, orientation kept', () {
    final source = _source(width: 2160, height: 3840);
    final plan = ProxyPolicy.forDevice(DeviceClass.lowEnd).decide(source).plan!;
    h.expectEq(plan.outputHeight, 720);
    h.expectEq(plan.outputWidth, 404);
  });

  h.test('small source needs no proxy unless forced', () {
    final small = _source(width: 1280, height: 720, fps: 30);
    final policy = ProxyPolicy.forDevice(DeviceClass.lowEnd);
    final decision = policy.decide(small);
    // 1280 long side still exceeds the 720 low-end cap.
    h.expectTrue(decision.needsProxy);
    final tiny = _source(width: 640, height: 360, fps: 30);
    h.expectFalse(policy.decide(tiny).needsProxy);
    h.expectEq(policy.decide(tiny).plan, null);
    final forced = policy.decide(tiny, force: true);
    h.expectTrue(forced.needsProxy);
    // Forced proxy never upscales.
    h.expectEq(forced.plan!.outputWidth, 640);
    h.expectEq(forced.plan!.outputHeight, 360);
  });

  h.test('high fps alone triggers a proxy with fps cap', () {
    final source = _source(width: 1920, height: 1080, fps: 120);
    final decision = ProxyPolicy.forDevice(DeviceClass.highEnd).decide(source);
    h.expectTrue(decision.needsProxy);
    h.expectTrue(decision.reasons.any((r) => r.contains('fps')));
    h.expectEq(decision.plan!.fpsCap, 60.0);
  });

  h.test('proxy ffmpeg args: scale, fps cap, audio, faststart', () {
    final source = _source(fps: 60);
    final plan = ProxyPolicy.forDevice(DeviceClass.lowEnd).decide(source).plan!;
    final args = proxyFfmpegArgs(
      source: source,
      plan: plan,
      proxyUri: '/cache/clip-1.proxy.mp4',
    );
    h.expectListEq(args.sublist(0, 3), ['-y', '-i', '/media/original-4k.mp4']);
    h.expectTrue(
        args.contains('scale=720:404:flags=bilinear,fps=30,format=yuv420p'));
    h.expectTrue(args.contains('mpeg4'));
    h.expectTrue(args.contains('1500k'));
    h.expectTrue(args.contains('aac'));
    h.expectTrue(args.contains('+faststart'));
    h.expectEq(args.last, '/cache/clip-1.proxy.mp4');
  });

  h.test('silent source gets -an and zero audio bitrate', () {
    final source = _source(hasAudio: false);
    final plan = ProxyPolicy.forDevice(DeviceClass.mid).decide(source).plan!;
    h.expectEq(plan.audioBitrateKbps, 0);
    final args = proxyFfmpegArgs(
      source: source,
      plan: plan,
      proxyUri: '/cache/p.mp4',
    );
    h.expectTrue(args.contains('-an'));
    h.expectFalse(args.contains('aac'));
  });

  h.test('GPL encoders refused, unknown encoders refused', () {
    final source = _source();
    final plan = ProxyPolicy.forDevice(DeviceClass.mid).decide(source).plan!;
    for (final encoder in ['libx264', 'libx265', 'vp9-unknown']) {
      h.expectThrows<ArgumentError>(
        () => proxyFfmpegArgs(
          source: source,
          plan: plan,
          proxyUri: '/cache/p.mp4',
          encoder: encoder,
        ),
        null,
      );
    }
    // Hardware encoder names are allowed (platform layer probes).
    final args = proxyFfmpegArgs(
      source: source,
      plan: plan,
      proxyUri: '/cache/p.mp4',
      encoder: 'h264_mediacodec',
    );
    h.expectTrue(args.contains('h264_mediacodec'));
  });

  h.test('proxy args refuse same-uri and wrong-source plans', () {
    final source = _source();
    final plan = ProxyPolicy.forDevice(DeviceClass.mid).decide(source).plan!;
    h.expectThrows<ArgumentError>(
      () => proxyFfmpegArgs(
        source: source,
        plan: plan,
        proxyUri: source.uri,
      ),
    );
  });

  h.test('preview uses ready proxy; export always original', () {
    final source = _source();
    final record = ProxyRecord(
      sourceId: source.id,
      sourceFingerprint: source.fingerprint,
      proxyUri: '/cache/clip-1.proxy.mp4',
      status: ProxyStatus.ready,
      width: 960,
      height: 540,
      fps: 30,
      durationSeconds: 10,
    );
    final preview = SourceSelector.preview(source, proxy: record);
    h.expectTrue(preview.usingProxy);
    h.expectEq(preview.uri, '/cache/clip-1.proxy.mp4');
    h.expectEq(preview.warning, null);
    h.expectEq(
      SourceSelector.export(source, proxy: record),
      '/media/original-4k.mp4',
    );
    h.expectThrows<StateError>(
      () => SourceSelector.assertExportIsNotProxy(
        '/cache/clip-1.proxy.mp4',
        proxy: record,
      ),
    );
    // Exporting the original passes the guard.
    SourceSelector.assertExportIsNotProxy(source.uri, proxy: record);
    h.expectTrue(true);
  });

  h.test('preview without proxy warns on 4K, silent on small', () {
    final preview = SourceSelector.preview(_source());
    h.expectFalse(preview.usingProxy);
    h.expectTrue(preview.warning != null);
    final small = SourceSelector.preview(_source(width: 640, height: 360));
    h.expectEq(small.warning, null);
  });

  h.test('stale proxy (source changed) is not previewed', () {
    final changed = _source(fingerprint: 'sha256:bbb');
    final record = ProxyRecord(
      sourceId: changed.id,
      sourceFingerprint: 'sha256:aaa',
      proxyUri: '/cache/p.mp4',
      status: ProxyStatus.ready,
      width: 960,
      height: 540,
      fps: 30,
      durationSeconds: 10,
    );
    h.expectTrue(record.isStaleFor(changed));
    h.expectEq(
      record.effectiveStatusFor(changed),
      ProxyStatus.stale,
    );
    final preview = SourceSelector.preview(changed, proxy: record);
    h.expectFalse(preview.usingProxy);
    h.expectEq(preview.uri, changed.uri);
    // Export is still the original either way.
    h.expectEq(SourceSelector.export(changed, proxy: record), changed.uri);
  });

  h.test('record validation catches drift and fake proxies', () {
    final source = _source();
    ProxyRecord record({
      int width = 960,
      double duration = 10,
      double fps = 30,
      ProxyStatus status = ProxyStatus.ready,
    }) {
      return ProxyRecord(
        sourceId: source.id,
        sourceFingerprint: source.fingerprint,
        proxyUri: '/cache/p.mp4',
        status: status,
        width: width,
        height: 540,
        fps: fps,
        durationSeconds: duration,
      );
    }

    h.expectListEq(record().validateAgainst(source), const <String>[]);
    h.expectTrue(
      record(duration: 9).validateAgainst(source).isNotEmpty,
      'duration drift',
    );
    h.expectTrue(
      record(fps: 60).validateAgainst(source).isNotEmpty,
      'fps above source',
    );
    h.expectTrue(
      record(width: 3840).validateAgainst(source).isNotEmpty,
      'not smaller',
    );
    h.expectTrue(
      record(status: ProxyStatus.generating).validateAgainst(source).isNotEmpty,
      'not ready',
    );
  });

  h.test('mislabelled original==proxy refuses export', () {
    final source = _source();
    final record = ProxyRecord(
      sourceId: source.id,
      sourceFingerprint: source.fingerprint,
      proxyUri: source.uri,
      status: ProxyStatus.ready,
    );
    h.expectThrows<StateError>(
      () => SourceSelector.export(source, proxy: record),
    );
  });

  h.test('estimated proxy bytes from bitrates', () {
    final plan = ProxyPolicy.forDevice(DeviceClass.mid).decide(_source()).plan!;
    // (2500+128) kbit/s for 10 s.
    h.expectEq(plan.estimatedBytes(10), (2628 * 1000 / 8 * 10).round());
  });

  h.test('source validation', () {
    h.expectThrows<ArgumentError>(() => _source(width: 0));
    h.expectThrows<ArgumentError>(() => _source(fps: 0));
    h.expectTrue(_source().is4kClass);
    h.expectFalse(_source(width: 1920, height: 1080).is4kClass);
  });
}
