import 'package:tongcut_export/tongcut_export.dart';

import '../harness.dart';

void runFfmpegArgsSuite(Harness h) {
  const builder = FfmpegArgsBuilder();

  h.test('1080p h264 mp4 args', () {
    final args = builder.build(
      preset: ExportPreset(id: 'x', label: 'x'),
      inputPath: 'in.mp4',
      outputPath: 'out.mp4.part',
    );
    h.expectEq(args.first, '-y');
    h.expectArgPair(args, '-i', 'in.mp4');
    h.expectArgPair(args, '-c:v', 'libopenh264');
    h.expectArgPair(args, '-pix_fmt', 'yuv420p');
    h.expectArgPair(args, '-r', '30');
    h.expectArgPair(args, '-c:a', 'aac');
    h.expectArgPair(args, '-movflags', '+faststart');
    h.expectEq(
        args.last, 'out.mp4.part', 'writes to temp path, not gallery path');
    final vf = args[args.indexOf('-vf') + 1];
    h.expectContains(vf, 'scale=1920:1080');
    h.expectContains(vf, 'pad=1920:1080');
    h.expectContains(vf, 'fps=30');
    h.expectFalse(args.contains('-tag:v'), 'no hvc1 for h264');
    h.expectFalse(args.contains('-af'), 'no chain, no -af');
  });

  h.test(
      'h265 gets libkvazaar (LGPL-clean, not GPL libx265) + hvc1 tag; vertical dims in scale',
      () {
    final args = builder.build(
      preset: ExportPreset(
        id: 'v',
        label: 'v',
        size: PlatformSize.vertical916,
        videoCodec: VideoCodec.h265,
        fps: 60,
      ),
      inputPath: 'in.mp4',
      outputPath: 'out.mp4.part',
    );
    h.expectArgPair(args, '-c:v', 'libkvazaar');
    h.expectArgPair(args, '-tag:v', 'hvc1');
    h.expectContains(args[args.indexOf('-vf') + 1], 'scale=1080:1920');
    h.expectArgPair(args, '-r', '60');
  });

  h.test('bitrate, maxrate, bufsize derived from preset', () {
    final args = builder.build(
      preset: ExportPreset(id: 'x', label: 'x', videoBitrateKbps: 8000),
      inputPath: 'in.mp4',
      outputPath: 'out.mp4.part',
    );
    h.expectArgPair(args, '-b:v', '8000k');
    h.expectArgPair(args, '-maxrate', '12000k');
    h.expectArgPair(args, '-bufsize', '24000k');
  });

  h.test('gif: no audio, gif encoder, loop', () {
    final gif = builtInPresets().firstWhere((p) => p.id == 'gif720');
    final args = builder.build(
        preset: gif, inputPath: 'in.mp4', outputPath: 'out.gif.part');
    h.expectListContains(args, '-an');
    h.expectArgPair(args, '-c:v', 'gif');
    h.expectArgPair(args, '-loop', '0');
    h.expectFalse(args.contains('-c:a'));
    h.expectContains(args[args.indexOf('-vf') + 1], 'scale=720:404');
  });

  h.test('mp3 audio-only: -vn, libmp3lame, bitrate', () {
    final mp3 = builtInPresets().firstWhere((p) => p.id == 'audio_mp3');
    final args = builder.build(
        preset: mp3, inputPath: 'in.mp4', outputPath: 'out.mp3.part');
    h.expectListContains(args, '-vn');
    h.expectArgPair(args, '-c:a', 'libmp3lame');
    h.expectArgPair(args, '-b:a', '320k');
    h.expectFalse(args.contains('-c:v'));
    h.expectFalse(args.contains('-vf'));
  });

  h.test('wav audio-only: pcm_s16le, no bitrate flag', () {
    final wav = builtInPresets().firstWhere((p) => p.id == 'audio_wav');
    final args = builder.build(
        preset: wav, inputPath: 'in.mp4', outputPath: 'out.wav.part');
    h.expectListContains(args, '-vn');
    h.expectArgPair(args, '-c:a', 'pcm_s16le');
    h.expectFalse(args.contains('-b:a'));
    h.expectArgPair(args, '-ar', '48000');
    h.expectArgPair(args, '-ac', '2');
  });

  h.test('audio chain lands in -af for video and audio-only', () {
    final chain = AudioChain(
      eqBands: [EqBand(frequencyHz: 3000, gainDb: 3)],
      loudness: LoudnessTarget.streaming,
    );
    final video = builder.build(
      preset: ExportPreset(id: 'x', label: 'x'),
      inputPath: 'in.mp4',
      outputPath: 'out.mp4.part',
      audioChain: chain,
      clipDuration: const Duration(seconds: 4),
    );
    h.expectContains(video[video.indexOf('-af') + 1], 'equalizer=f=3000');
    h.expectContains(video[video.indexOf('-af') + 1], 'loudnorm');
    final mp3 = builder.build(
      preset: builtInPresets().firstWhere((p) => p.id == 'audio_mp3'),
      inputPath: 'in.mp4',
      outputPath: 'out.mp3.part',
      audioChain: chain,
      clipDuration: const Duration(seconds: 4),
    );
    h.expectTrue(mp3.contains('-af'));
  });

  h.test('encodingArgs tail has no input spec (lavfi smoke path)', () {
    final tail = builder.encodingArgs(
      preset: ExportPreset(id: 'x', label: 'x'),
      outputPath: 'out.mp4',
    );
    h.expectFalse(tail.contains('-i'));
    h.expectFalse(tail.contains('-y'));
    h.expectEq(tail.last, 'out.mp4');
  });

  h.test('overwrite off drops -y; shell preview quotes spaces', () {
    final args = builder.build(
      preset: ExportPreset(id: 'x', label: 'x'),
      inputPath: 'my clip.mp4',
      outputPath: 'out.mp4.part',
      overwrite: false,
    );
    h.expectFalse(args.contains('-y'));
    final preview = builder.shellPreview(args);
    h.expectTrue(preview.startsWith('ffmpeg '));
    h.expectContains(preview, "'my clip.mp4'");
  });

  h.test('every built-in preset builds args ending at output', () {
    for (final preset in builtInPresets()) {
      final args = builder.build(
        preset: preset,
        inputPath: 'in.mp4',
        outputPath: 'out.${preset.container.extension}.part',
      );
      h.expectEq(
          args.last, 'out.${preset.container.extension}.part', preset.id);
      h.expectTrue(args.length > 5, preset.id);
    }
  });

  h.test('N5a planner tail: no -vf, explicit muxer for .part temp path', () {
    for (final preset in builtInPresets()) {
      final tail = builder.encodingArgs(
        preset: preset,
        outputPath: 'out.${preset.container.extension}.part',
        fitToFrame: false,
        muxerFormat: preset.container.extension,
      );
      h.expectFalse(tail.contains('-vf'), preset.id);
      h.expectArgPair(tail, '-f', preset.container.extension);
      h.expectEq(
          tail.last, 'out.${preset.container.extension}.part', preset.id);
    }
  });

  h.test('N5a webm vp9: libvpx-vp9 + opus, no faststart', () {
    final preset =
        builtInPresets().firstWhere((p) => p.id == 'vp9_webm1080_30');
    final args = builder.build(
        preset: preset, inputPath: 'in.mp4', outputPath: 'out.webm.part');
    h.expectArgPair(args, '-c:v', 'libvpx-vp9');
    h.expectArgPair(args, '-c:a', 'libopus');
    h.expectFalse(args.contains('-movflags'));
  });

  h.test('N5a av1 mp4: libsvtav1 without maxrate/bufsize', () {
    final preset = builtInPresets().firstWhere((p) => p.id == 'av1_1080_30');
    final args = builder.build(
        preset: preset, inputPath: 'in.mp4', outputPath: 'out.mp4.part');
    h.expectArgPair(args, '-c:v', 'libsvtav1');
    h.expectFalse(args.contains('-maxrate'));
    h.expectFalse(args.contains('-bufsize'));
  });

  h.test('N5a GPL encoders refused unless distro-system fallback allowed', () {
    final h264 = ExportPreset(id: 'x', label: 'x');
    var threw = false;
    try {
      builder.encodingArgs(
          preset: h264, outputPath: 'o.mp4', videoEncoder: 'libx264');
    } on ArgumentError {
      threw = true;
    }
    h.expectTrue(threw, 'libx264 refused by default');
    final allowed = builder.encodingArgs(
      preset: h264,
      outputPath: 'o.mp4',
      videoEncoder: 'libx264',
      allowSystemGplEncoder: true,
    );
    h.expectArgPair(allowed, '-c:v', 'libx264');
    // Wrong-codec GPL name stays refused even with the allowance.
    threw = false;
    try {
      builder.encodingArgs(
        preset: h264,
        outputPath: 'o.mp4',
        videoEncoder: 'libx265',
        allowSystemGplEncoder: true,
      );
    } on ArgumentError {
      threw = true;
    }
    h.expectTrue(threw, 'libx265 for an H.264 preset refused');
  });
}
