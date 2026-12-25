import 'package:tongcut_export/tongcut_export.dart';

import '../harness.dart';

EncoderProbeResult fullProbe({
  int maxW = 3840,
  int maxH = 2160,
  int maxFps = 60,
  bool hw = true,
  Set<EncoderKind>? encoders,
}) =>
    EncoderProbeResult(
      encoders: encoders ?? EncoderKind.values.toSet(),
      maxWidth: maxW,
      maxHeight: maxH,
      maxFps: maxFps,
      hardwareAccelerated: hw,
      source: 'test probe',
    );

void runPresetsCapabilitySuite(Harness h) {
  // --- Dimensions -------------------------------------------------------
  h.test('tier x size dimensions', () {
    final cases = <(ResolutionTier, PlatformSize, int, int)>[
      (ResolutionTier.p720, PlatformSize.landscape169, 1280, 720),
      (ResolutionTier.p1080, PlatformSize.landscape169, 1920, 1080),
      (ResolutionTier.p2k, PlatformSize.landscape169, 2560, 1440),
      (ResolutionTier.p4k, PlatformSize.landscape169, 3840, 2160),
      (ResolutionTier.p720, PlatformSize.vertical916, 720, 1280),
      (ResolutionTier.p1080, PlatformSize.vertical916, 1080, 1920),
      (ResolutionTier.p4k, PlatformSize.vertical916, 2160, 3840),
      (ResolutionTier.p1080, PlatformSize.square11, 1080, 1080),
      (ResolutionTier.p720, PlatformSize.square11, 720, 720),
    ];
    for (final (tier, size, w, ht) in cases) {
      final p = ExportPreset(id: 'x', label: 'x', tier: tier, size: size);
      h.expectEq(p.width, w, '$tier $size width');
      h.expectEq(p.height, ht, '$tier $size height');
      h.expectTrue(w.isEven && ht.isEven);
    }
  });

  h.test('fps range 24..60 enforced, offered set inside it', () {
    for (final fps in kOfferedFps) {
      h.expectEq(ExportPreset(id: 'x', label: 'x', fps: fps).fps, fps);
    }
    h.expectThrows<ArgumentError>(
        () => ExportPreset(id: 'x', label: 'x', fps: 23));
    h.expectThrows<ArgumentError>(
        () => ExportPreset(id: 'x', label: 'x', fps: 61));
    h.expectThrows<ArgumentError>(
        () => ExportPreset(id: 'x', label: 'x', fps: 120));
  });

  h.test('container/codec coherence enforced', () {
    h.expectThrows<ArgumentError>(() =>
        ExportPreset(id: 'x', label: 'x', container: ExportContainer.mp3));
    h.expectThrows<ArgumentError>(
        () => ExportPreset(id: 'x', label: 'x', videoCodec: VideoCodec.none));
    h.expectThrows<ArgumentError>(() => ExportPreset(
        id: 'x',
        label: 'x',
        container: ExportContainer.gif,
        videoCodec: VideoCodec.h265));
    final mp3 = ExportPreset(
        id: 'a',
        label: 'a',
        videoCodec: VideoCodec.none,
        container: ExportContainer.mp3);
    h.expectEq(mp3.width, null);
    h.expectTrue(mp3.isAudioOnly);
    h.expectFalse(mp3.hasAudio); // hasAudio = audio track alongside video
  });

  h.test('recommended bitrate scales with tier/fps, h265 cheaper', () {
    int rec(ResolutionTier t, int fps, VideoCodec c) =>
        ExportPreset.recommendedVideoBitrateKbps(
            tier: t, size: PlatformSize.landscape169, fps: fps, codec: c);
    h.expectTrue(rec(ResolutionTier.p4k, 30, VideoCodec.h264) >
        rec(ResolutionTier.p1080, 30, VideoCodec.h264));
    h.expectTrue(rec(ResolutionTier.p1080, 60, VideoCodec.h264) >
        rec(ResolutionTier.p1080, 30, VideoCodec.h264));
    h.expectTrue(rec(ResolutionTier.p1080, 30, VideoCodec.h265) <
        rec(ResolutionTier.p1080, 30, VideoCodec.h264));
    // 1920x1080x30 @0.10bpp = 6221 kbps.
    h.expectEq(rec(ResolutionTier.p1080, 30, VideoCodec.h264), 6221);
  });

  h.test('estimateBytes: mp4, wav pcm, mp3', () {
    final mp4 = ExportPreset(
        id: 'x', label: 'x', videoBitrateKbps: 8000, audioBitrateKbps: 192);
    // (8192 kbps /8 *10s *1.02) = 10,444,800
    h.expectEq(mp4.estimateBytes(const Duration(seconds: 10)), 10444800);
    final wav = ExportPreset(
        id: 'w',
        label: 'w',
        videoCodec: VideoCodec.none,
        container: ExportContainer.wav);
    h.expectEq(wav.estimateBytes(const Duration(seconds: 10)),
        48000 * 2 * 2 * 10 + 44);
    final mp3 = ExportPreset(
        id: 'm',
        label: 'm',
        videoCodec: VideoCodec.none,
        container: ExportContainer.mp3,
        audioBitrateKbps: 320);
    h.expectEq(mp3.estimateBytes(const Duration(seconds: 10)),
        (320 * 1000 / 8 * 10 * 1.02).round());
  });

  h.test('built-in presets are all valid and cover the matrix', () {
    final presets = builtInPresets();
    h.expectTrue(presets.length >= 12);
    final ids = presets.map((p) => p.id).toSet();
    h.expectEq(ids.length, presets.length, 'ids unique');
    h.expectTrue(presets.any((p) => p.tier == ResolutionTier.p4k));
    h.expectTrue(presets.any((p) => p.tier == ResolutionTier.p2k));
    h.expectTrue(presets.any((p) => p.size == PlatformSize.vertical916));
    h.expectTrue(presets.any((p) => p.size == PlatformSize.square11));
    h.expectTrue(presets.any((p) => p.container == ExportContainer.gif));
    h.expectTrue(presets.any((p) => p.container == ExportContainer.mp3));
    h.expectTrue(presets.any((p) => p.container == ExportContainer.wav));
    h.expectTrue(presets.any((p) => p.container == ExportContainer.mov));
    h.expectTrue(presets.any((p) => p.fps == 24));
    h.expectTrue(presets.any((p) => p.fps == 60));
  });

  h.test('json round-trip and equality', () {
    for (final p in builtInPresets()) {
      h.expectEq(ExportPreset.fromJson(p.toJson()), p, p.id);
    }
    h.expectThrows<FormatException>(() => ExportPreset.fromJson(
        {...builtInPresets().first.toJson(), 'tier': 'p8k'}));
  });

  h.test('copyWith recomputes bitrate on shape change only', () {
    final base = ExportPreset(id: 'x', label: 'x');
    final pinned = base.copyWith(videoBitrateKbps: 1234);
    h.expectEq(pinned.videoBitrateKbps, 1234);
    final bigger = pinned.copyWith(tier: ResolutionTier.p4k);
    h.expectTrue(bigger.videoBitrateKbps > 1234);
    final relabelled = pinned.copyWith(label: 'new');
    h.expectEq(relabelled.videoBitrateKbps, 1234);
  });

  // --- Capability ---------------------------------------------------------
  const checker = CapabilityChecker();

  h.test('capable device: 1080p h264 mp4 is ok, no fallback', () {
    final report =
        checker.check(ExportPreset(id: 'x', label: 'x'), fullProbe());
    h.expectEq(report.verdict, CapabilityVerdict.ok);
    h.expectTrue(report.issues.isEmpty);
    h.expectEq(report.suggestedFallback, null);
    h.expectTrue(report.canExport);
  });

  h.test('unknown probe is warn, never ok, no invented fallback', () {
    final report = checker.check(
        ExportPreset(id: 'x', label: 'x'), const EncoderProbeResult.unknown());
    h.expectEq(report.verdict, CapabilityVerdict.warn);
    h.expectTrue(report.issues.any((i) => i.code == 'probe_unknown'));
    h.expectEq(report.suggestedFallback, null);
  });

  h.test('missing h265 encoder refuses, fallback is h264', () {
    final preset =
        ExportPreset(id: 'x', label: 'x', videoCodec: VideoCodec.h265);
    final probe = fullProbe(
        encoders: EncoderKind.values.toSet()..remove(EncoderKind.h265));
    final report = checker.check(preset, probe);
    h.expectEq(report.verdict, CapabilityVerdict.refuse);
    h.expectFalse(report.canExport);
    h.expectEq(report.suggestedFallback?.videoCodec, VideoCodec.h264);
    // Fallback itself must not be refused.
    final fb = checker.check(report.suggestedFallback!, probe);
    h.expectTrue(fb.canExport);
  });

  h.test('frame too large refuses, fallback drops a tier', () {
    final preset = ExportPreset(
        id: 'x',
        label: 'x',
        tier: ResolutionTier.p4k,
        videoCodec: VideoCodec.h265);
    final probe = fullProbe(maxW: 1920, maxH: 1080);
    final report = checker.check(preset, probe);
    h.expectEq(report.verdict, CapabilityVerdict.refuse);
    h.expectTrue(report.issues.any((i) => i.code == 'frame_too_large'));
    // Ladder: 4K -> 2K (still too large) -> 1080p fits.
    h.expectEq(report.suggestedFallback?.tier, ResolutionTier.p1080);
    h.expectTrue(checker.check(report.suggestedFallback!, probe).canExport);
  });

  h.test('vertical 4K fits a landscape 4K probe (long/short sides)', () {
    final preset = ExportPreset(
        id: 'x',
        label: 'x',
        tier: ResolutionTier.p4k,
        size: PlatformSize.vertical916);
    final report = checker.check(preset, fullProbe());
    h.expectFalse(report.issues.any((i) => i.code == 'frame_too_large'));
  });

  h.test('fps above max refuses, fallback lowers fps', () {
    final preset = ExportPreset(id: 'x', label: 'x', fps: 60);
    final report = checker.check(preset, fullProbe(maxFps: 30));
    h.expectEq(report.verdict, CapabilityVerdict.refuse);
    h.expectEq(report.suggestedFallback?.fps, 30);
  });

  h.test('software-only encoding warns (stronger at 2K+)', () {
    final hd =
        checker.check(ExportPreset(id: 'x', label: 'x'), fullProbe(hw: false));
    h.expectEq(hd.verdict, CapabilityVerdict.warn);
    h.expectTrue(hd.issues.any((i) => i.code == 'software_encoding'));
    h.expectTrue(hd.canExport);
    final uhd = checker.check(
        ExportPreset(id: 'x', label: 'x', tier: ResolutionTier.p2k),
        fullProbe(hw: false));
    h.expectTrue(uhd.issues.any((i) => i.code == 'software_encoding_slow'));
  });

  h.test('h265 + mov + 4k compatibility warnings stack', () {
    final preset = ExportPreset(
        id: 'x',
        label: 'x',
        tier: ResolutionTier.p4k,
        videoCodec: VideoCodec.h265,
        container: ExportContainer.mov);
    final report = checker.check(preset, fullProbe());
    final codes = report.issues.map((i) => i.code).toSet();
    h.expectTrue(codes.contains('h265_compatibility'));
    h.expectTrue(codes.contains('mov_compatibility'));
    h.expectTrue(codes.contains('uhd_cost'));
    h.expectEq(report.verdict, CapabilityVerdict.warn);
  });

  h.test('storage: refuse when estimate exceeds free, warn when tight', () {
    final preset = ExportPreset(id: 'x', label: 'x');
    const duration = Duration(minutes: 10);
    final estimate = preset.estimateBytes(duration);
    final refuse = checker.check(preset, fullProbe(),
        duration: duration, availableBytes: estimate - 1);
    h.expectEq(refuse.verdict, CapabilityVerdict.refuse);
    h.expectTrue(refuse.issues.any((i) => i.code == 'insufficient_storage'));
    final tight = checker.check(preset, fullProbe(),
        duration: duration, availableBytes: (estimate / 0.9).round());
    h.expectTrue(tight.issues.any((i) => i.code == 'storage_tight'));
    final roomy = checker.check(preset, fullProbe(),
        duration: duration, availableBytes: estimate * 4);
    h.expectFalse(roomy.issues.any((i) => i.code.contains('storage')));
  });

  h.test('audio-only preset needs only its audio encoder', () {
    final mp3 = ExportPreset(
        id: 'm',
        label: 'm',
        videoCodec: VideoCodec.none,
        container: ExportContainer.mp3);
    final probe = fullProbe(encoders: {EncoderKind.mp3});
    h.expectEq(checker.check(mp3, probe).verdict, CapabilityVerdict.ok);
    final noMp3 = fullProbe(encoders: {EncoderKind.h264, EncoderKind.aac});
    h.expectEq(checker.check(mp3, noMp3).verdict, CapabilityVerdict.refuse);
  });

  h.test('no encoders at all: refuse with no fallback', () {
    final probe = fullProbe(encoders: {EncoderKind.gif});
    final report = checker.check(ExportPreset(id: 'x', label: 'x'), probe);
    h.expectEq(report.verdict, CapabilityVerdict.refuse);
    h.expectEq(report.suggestedFallback, null);
  });

  h.test('bitrate above encoder max refuses, fallback clamps/drops', () {
    final preset = ExportPreset(id: 'x', label: 'x', videoBitrateKbps: 50000);
    final probe = EncoderProbeResult(
      encoders: EncoderKind.values.toSet(),
      maxWidth: 3840,
      maxHeight: 2160,
      maxFps: 60,
      maxVideoBitrateKbps: 20000,
      hardwareAccelerated: true,
      source: 'test probe',
    );
    final report = checker.check(preset, probe);
    h.expectEq(report.verdict, CapabilityVerdict.refuse);
    h.expectTrue(report.suggestedFallback != null);
    h.expectTrue(checker.check(report.suggestedFallback!, probe).canExport);
  });
}
