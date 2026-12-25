import 'package:tongcut_export/tongcut_export.dart';

import '../harness.dart';

void runEncoderMatrixSuite(Harness h) {
  h.test('catalogue is LGPL-clean: no GPL/nonfree encoder anywhere', () {
    for (final c in kEncoderCatalogue) {
      h.expectFalse(isForbiddenEncoder(c.ffmpegName), c.ffmpegName);
      h.expectFalse(c.licence.contains('GPL-2.0-or-later (x'), c.ffmpegName);
    }
    for (final codec in [
      VideoCodec.h264,
      VideoCodec.h265,
      VideoCodec.vp9,
      VideoCodec.av1,
    ]) {
      h.expectFalse(isForbiddenEncoder(codec.softwareEncoder),
          '${codec.label} software fallback must not be GPL');
      // Every codec has a software fallback and hardware on each
      // platform family that can have it.
      h.expectTrue(
          kEncoderCatalogue
              .any((c) => c.codec == codec && c.accel == EncoderAccel.software),
          '${codec.label} software fallback exists');
    }
    h.expectEq(VideoCodec.h264.softwareEncoder, 'libopenh264');
    h.expectEq(VideoCodec.h265.softwareEncoder, 'libkvazaar');
    h.expectEq(VideoCodec.vp9.softwareEncoder, 'libvpx-vp9');
    h.expectEq(VideoCodec.av1.softwareEncoder, 'libsvtav1');
  });

  h.test('per-platform candidates: Apple VT, Android MC, no cross-leak', () {
    final iosH264 = candidatesFor(VideoCodec.h264, TongPlatform.ios)
        .map((c) => c.ffmpegName);
    h.expectListContains(iosH264.toList(), 'h264_videotoolbox');
    h.expectFalse(iosH264.contains('h264_mediacodec'));
    h.expectFalse(iosH264.contains('h264_nvenc'));
    final androidAv1 = candidatesFor(VideoCodec.av1, TongPlatform.android)
        .map((c) => c.ffmpegName)
        .toList();
    h.expectListContains(androidAv1, 'av1_mediacodec');
    h.expectListContains(androidAv1, 'libsvtav1');
    // FFmpeg 9.1 has no AV1 VideoToolbox encoder — matrix must not
    // invent one.
    final macAv1 = candidatesFor(VideoCodec.av1, TongPlatform.macos)
        .map((c) => c.ffmpegName)
        .toList();
    h.expectFalse(macAv1.contains('av1_videotoolbox'));
    h.expectListContains(macAv1, 'libsvtav1');
    final winHevc = candidatesFor(VideoCodec.h265, TongPlatform.windows)
        .map((c) => c.ffmpegName)
        .toList();
    h.expectListContains(winHevc, 'hevc_mf');
    h.expectListContains(winHevc, 'hevc_amf');
    h.expectFalse(winHevc.contains('hevc_vaapi'));
  });

  h.test('parseFfmpegEncoders parses rows, not substrings', () {
    const sample = '''
Encoders:
 V..... = Video
 A..... = Audio
 ------
 V....D libx264              libx264 H.264 (codec h264)
 V..... h264_videotoolbox    VideoToolbox H.264 (codec h264)
 A....D aac                  AAC (codec aac)
 V....D libvpx-vp9           libvpx VP9 (codec vp9)
''';
    final names = parseFfmpegEncoders(sample);
    h.expectEq(names.length, 4);
    h.expectTrue(names.contains('h264_videotoolbox'));
    h.expectTrue(names.contains('libvpx-vp9'));
    h.expectFalse(names.contains('h264'), 'codec name in description');
    h.expectEq(parseFfmpegEncoders('no table here').length, 0);
  });

  h.test('selection: trial-passed HW beats SW; failed HW falls through', () {
    final m = EncoderMatrix({
      'h264_vaapi': ProbeStatus.trialFailed, // listed but broken driver
      'h264_nvenc': ProbeStatus.trialPassed,
      'libopenh264': ProbeStatus.trialPassed,
    });
    final sel = m.select(VideoCodec.h264, TongPlatform.linux);
    h.expectEq(sel.candidate?.ffmpegName, 'h264_nvenc');
    h.expectTrue(sel.proven);

    final swOnly = EncoderMatrix({
      'h264_vaapi': ProbeStatus.trialFailed,
      'h264_nvenc': ProbeStatus.trialFailed,
      'h264_qsv': ProbeStatus.trialFailed,
      'h264_v4l2m2m': ProbeStatus.absent,
      'libopenh264': ProbeStatus.trialPassed,
    });
    final sel2 = swOnly.select(VideoCodec.h264, TongPlatform.linux);
    h.expectEq(sel2.candidate?.ffmpegName, 'libopenh264');
    h.expectEq(sel2.candidate?.accel, EncoderAccel.software);
  });

  h.test('listed != proven: unproven only when explicitly allowed', () {
    final m = EncoderMatrix.fromListing({'h264_videotoolbox', 'libopenh264'});
    final strict = m.select(VideoCodec.h264, TongPlatform.macos);
    h.expectFalse(strict.usable, 'listing alone must not select');
    final lax =
        m.select(VideoCodec.h264, TongPlatform.macos, allowUnproven: true);
    h.expectEq(lax.candidate?.ffmpegName, 'h264_videotoolbox');
    h.expectFalse(lax.proven);
    h.expectContains(lax.reason, 'NOT trial-encoded');
  });

  h.test('GPL build detected and never selected', () {
    // A system GPL ffmpeg: libx264/libx265 present and even "working".
    final m = EncoderMatrix({
      'libx264': ProbeStatus.trialPassed,
      'libx265': ProbeStatus.trialPassed,
      'libvpx-vp9': ProbeStatus.trialPassed,
      'libsvtav1': ProbeStatus.trialPassed,
    });
    h.expectEq(m.forbiddenPresent.join(','), 'libx264,libx265');
    final h264 = m.select(VideoCodec.h264, TongPlatform.linux);
    h.expectFalse(h264.usable, 'GPL encoder must not be the H.264 path');
    h.expectEq(
        m.select(VideoCodec.vp9, TongPlatform.linux).candidate?.ffmpegName,
        'libvpx-vp9');
    h.expectEq(
        m.select(VideoCodec.av1, TongPlatform.linux).candidate?.ffmpegName,
        'libsvtav1');
  });

  h.test('no encoder at all: honest refusal with per-candidate detail', () {
    final m = EncoderMatrix(const {});
    final sel = m.select(VideoCodec.h265, TongPlatform.android);
    h.expectFalse(sel.usable);
    h.expectContains(sel.reason, 'hevc_mediacodec=absent');
    h.expectContains(sel.reason, 'libkvazaar=absent');
    h.expectEq(m.summary(TongPlatform.android).length, 4);
  });

  h.test('args builder refuses GPL and wrong-codec encoders', () {
    const builder = FfmpegArgsBuilder();
    final preset = ExportPreset(id: 'x', label: 'x');
    h.expectThrows<ArgumentError>(() => builder.build(
        preset: preset,
        inputPath: 'in.mp4',
        outputPath: 'out.mp4',
        videoEncoder: 'libx264'));
    h.expectThrows<ArgumentError>(() => builder.build(
        preset: preset,
        inputPath: 'in.mp4',
        outputPath: 'out.mp4',
        videoEncoder: 'libvpx-vp9'));
    final hw = builder.build(
        preset: preset,
        inputPath: 'in.mp4',
        outputPath: 'out.mp4',
        videoEncoder: 'h264_videotoolbox');
    h.expectArgPair(hw, '-c:v', 'h264_videotoolbox');
  });

  h.test('vp9/webm and av1/mp4 presets: opus vs aac, faststart scope', () {
    const builder = FfmpegArgsBuilder();
    final webm = builtInPresets().firstWhere((p) => p.id == 'vp9_webm1080_30');
    final args = builder.build(
        preset: webm, inputPath: 'in.mp4', outputPath: 'out.webm.part');
    h.expectArgPair(args, '-c:v', 'libvpx-vp9');
    h.expectArgPair(args, '-c:a', 'libopus');
    h.expectFalse(args.contains('-movflags'));
    final av1 = builtInPresets().firstWhere((p) => p.id == 'av1_1080_30');
    final av1Args = builder.build(
        preset: av1, inputPath: 'in.mp4', outputPath: 'out.mp4.part');
    h.expectArgPair(av1Args, '-c:v', 'libsvtav1');
    h.expectArgPair(av1Args, '-c:a', 'aac');
    h.expectArgPair(av1Args, '-movflags', '+faststart');
    h.expectFalse(av1Args.contains('-maxrate'),
        'SVT-AV1 gets target bitrate only (maxrate breaks some builds)');
    h.expectFalse(av1Args.contains('-bufsize'));
  });

  h.test('container/codec honesty: webm and vp9 rules', () {
    h.expectThrows<ArgumentError>(() => ExportPreset(
        id: 'x', label: 'x', container: ExportContainer.webm)); // h264 in webm
    h.expectThrows<ArgumentError>(() => ExportPreset(
        id: 'x', label: 'x', videoCodec: VideoCodec.vp9)); // vp9 in mp4
    h.expectThrows<ArgumentError>(() => ExportPreset(
        id: 'x',
        label: 'x',
        container: ExportContainer.gif,
        videoCodec: VideoCodec.av1));
    final ok = ExportPreset(
        id: 'x',
        label: 'x',
        videoCodec: VideoCodec.av1,
        container: ExportContainer.webm);
    h.expectEq(ok.container.extension, 'webm');
  });

  h.test('capability: webm needs opus+vp9; fallback moves to h264/mp4', () {
    const checker = CapabilityChecker();
    final webm = builtInPresets().firstWhere((p) => p.id == 'vp9_webm1080_30');
    final noVp9 = const EncoderProbeResult(
      encoders: const {EncoderKind.h264, EncoderKind.aac, EncoderKind.opus},
      maxWidth: 3840,
      maxHeight: 2160,
      maxFps: 60,
      hardwareAccelerated: true,
      source: 'test',
    );
    final report = checker.check(webm, noVp9);
    h.expectEq(report.verdict, CapabilityVerdict.refuse);
    h.expectEq(report.suggestedFallback?.videoCodec, VideoCodec.h264);
    h.expectEq(report.suggestedFallback?.container, ExportContainer.mp4);

    final noOpus = const EncoderProbeResult(
      encoders: const {EncoderKind.vp9, EncoderKind.aac},
      maxWidth: 3840,
      maxHeight: 2160,
      maxFps: 60,
      hardwareAccelerated: true,
      source: 'test',
    );
    final report2 = checker.check(webm, noOpus);
    h.expectEq(report2.verdict, CapabilityVerdict.refuse);
    h.expectTrue(report2.issues.any((i) => i.message.contains('opus')),
        'missing opus named');
  });
}
