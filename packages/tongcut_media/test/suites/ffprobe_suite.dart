/// ffprobe JSON parsing tests: hand-written fixture strings plus the
/// real ffprobe output generated locally with ffmpeg testsrc
/// (test/fixtures/*.json).
library;

import 'dart:io';

import '../../lib/tongcut_media.dart';
import '../fixtures.dart';
import '../harness.dart';

String _fixtureFile(String name) {
  // Resolve relative to this test file so the runner works from any
  // working directory.
  final here = File.fromUri(Platform.script).parent;
  final candidates = [
    File('${here.path}/fixtures/$name'),
    File('${here.path}/../fixtures/$name'),
    File('test/fixtures/$name'),
  ];
  for (final candidate in candidates) {
    if (candidate.existsSync()) return candidate.readAsStringSync();
  }
  throw StateError(
    'Fixture $name not found (tried '
    '${candidates.map((c) => c.path).join(', ')})',
  );
}

/// Registers the ffprobe suite.
void registerFfprobeSuite(Harness h) {
  h.test('real fixture: testsrc video + sine audio (ffmpeg-generated)', () {
    final probe = FfprobeParser.parse(
      _fixtureFile('ffprobe_testsrc_video.json'),
    );
    h.expectEq(probe.kind, MediaKind.video);
    h.expectEq(probe.video?.codec, 'h264');
    h.expectEq(probe.video?.width, 640);
    h.expectEq(probe.video?.height, 360);
    h.expectEq(probe.video?.displayWidth, 640);
    h.expectEq(probe.video?.rotationDegrees, 0);
    h.expectClose(probe.video!.fps!, 30, 1e-9);
    h.expectFalse(probe.video!.isVariableFrameRate);
    h.expectEq(probe.audio?.codec, 'aac');
    h.expectEq(probe.audio?.sampleRate, 48000);
    h.expectEq(probe.duration, const Duration(seconds: 2));
    h.expectTrue(probe.sizeBytes != null && probe.sizeBytes! > 0);
    h.expectTrue(probe.containerFormat!.contains('mp4'));
    h.expectEq(probe.streams.length, 2);
  });

  h.test('real fixture: sine tone WAV is audio', () {
    final probe = FfprobeParser.parse(_fixtureFile('ffprobe_tone_audio.json'));
    h.expectEq(probe.kind, MediaKind.audio);
    h.expectEq(probe.audio?.codec, 'pcm_s16le');
    h.expectEq(probe.audio?.sampleRate, 44100);
    h.expectEq(probe.audio?.channels, 1);
    h.expectEq(probe.duration, const Duration(seconds: 1));
    h.expectEq(probe.video, null);
    h.expectEq(probe.coverArt, null);
  });

  h.test('real fixture: testsrc PNG still is an image, no fps/duration', () {
    final probe = FfprobeParser.parse(_fixtureFile('ffprobe_still_image.json'));
    h.expectEq(probe.kind, MediaKind.image);
    h.expectEq(probe.video?.codec, 'png');
    h.expectEq(probe.displayWidth, 320);
    h.expectEq(probe.displayHeight, 240);
    h.expectEq(probe.duration, null);
    h.expectEq(probe.video?.fps, null);
  });

  h.test('rotated phone video: display dims, fps, HDR, codecs', () {
    final probe = FfprobeParser.parse(rotatedPhoneVideoJson);
    h.expectEq(probe.kind, MediaKind.video);
    h.expectEq(probe.video?.codec, 'hevc');
    h.expectEq(probe.video?.profile, 'Main 10');
    h.expectEq(probe.video?.width, 1920);
    h.expectEq(probe.video?.displayWidth, 1080);
    h.expectEq(probe.video?.displayHeight, 1920);
    h.expectEq(probe.video?.rotationDegrees, 90);
    h.expectTrue(probe.video!.isPortrait);
    h.expectTrue(probe.video!.isHdr);
    h.expectClose(probe.video!.fps!, 30000 / 1001, 1e-9);
    h.expectEq(probe.audio?.codec, 'aac');
    h.expectEq(probe.duration, const Duration(milliseconds: 12500));
  });

  h.test('legacy rotate tag is honoured', () {
    final probe = FfprobeParser.parse(legacyRotateTagJson);
    h.expectEq(probe.video?.rotationDegrees, 90);
    h.expectEq(probe.displayWidth, 720);
    h.expectEq(probe.displayHeight, 1280);
    h.expectFalse(probe.hasAudio);
  });

  h.test('VFR screen recording is flagged, avg fps wins', () {
    final probe = FfprobeParser.parse(vfrScreenRecordingJson);
    h.expectTrue(probe.video!.isVariableFrameRate);
    h.expectClose(probe.video!.fps!, 24, 1e-9);
  });

  h.test('MP3 cover art is audio with coverArt, not video', () {
    final probe = FfprobeParser.parse(mp3CoverArtJson);
    h.expectEq(probe.kind, MediaKind.audio);
    h.expectEq(probe.video, null);
    h.expectEq(probe.coverArt?.codec, 'mjpeg');
    h.expectEq(probe.coverArt?.width, 500);
    h.expectEq(probe.audio?.language, 'pan');
    h.expectFalse(probe.hasMovingVideo);
  });

  h.test('animated gif is video; single-frame webp is image', () {
    final gif = FfprobeParser.parse(animatedGifJson);
    h.expectEq(gif.kind, MediaKind.video);
    h.expectEq(gif.duration, const Duration(milliseconds: 2400));
    h.expectClose(gif.video!.fps!, 20, 1e-9);

    final webp = FfprobeParser.parse(stillWebpJson);
    h.expectEq(webp.kind, MediaKind.image);
    h.expectEq(webp.video?.fps, null);
    h.expectEq(webp.duration, null);
  });

  h.test('multi-track MKV: default audio wins, extras counted', () {
    final probe = FfprobeParser.parse(multiTrackMkvJson);
    h.expectEq(probe.kind, MediaKind.video);
    h.expectEq(probe.audio?.language, 'eng');
    h.expectEq(probe.audio?.channels, 6);
    h.expectEq(probe.audioStreamCount, 2);
    h.expectEq(probe.subtitleCount, 1);
    h.expectEq(probe.streams.length, 4);
  });

  h.test('rational parsing: fractions, 0/0, junk', () {
    h.expectClose(FfprobeParser.parseRational('30000/1001')!, 29.97, 0.001);
    h.expectEq(FfprobeParser.parseRational('30/1'), 30.0);
    h.expectEq(FfprobeParser.parseRational('0/0'), null);
    h.expectEq(FfprobeParser.parseRational('N/A'), null);
    h.expectEq(FfprobeParser.parseRational(''), null);
    h.expectEq(FfprobeParser.parseRational(null), null);
    h.expectEq(FfprobeParser.parseRational('-30/1'), null);
  });

  h.test('corrupt and unusable inputs throw ProbeException honestly', () {
    h.expectThrows<ProbeException>(() => FfprobeParser.parse('not json'));
    h.expectThrows<ProbeException>(() => FfprobeParser.parse('[]'));
    h.expectThrows<ProbeException>(
      () => FfprobeParser.parse('{"streams": [], "format": {}}'),
      'no video, audio or image',
    );
    h.expectThrows<ProbeException>(
      () => FfprobeParser.parse(subtitleOnlyJson),
      'no video',
    );
    h.expectThrows<ProbeException>(
      () => FfprobeParser.parse('{"format": {"format_name": "mp4"}}'),
    );
  });

  h.test('zero-duration video parses (validation rejects it later)', () {
    final probe = FfprobeParser.parse(zeroDurationVideoJson);
    h.expectEq(probe.kind, MediaKind.video);
    h.expectEq(probe.duration, Duration.zero);
  });

  h.test('parseAsset wraps probe with identity', () {
    final asset = FfprobeParser.parseAsset(
      rotatedPhoneVideoJson,
      id: 'media-9',
      uri: '/dcim/IMG_0001.MOV',
      importedAt: testNow,
    );
    h.expectEq(asset.kind, MediaKind.video);
    h.expectEq(asset.displayName, 'IMG_0001.MOV');
    h.expectEq(asset.probe.displayWidth, 1080);
    h.expectEq(asset.importedAt, testNow);
  });

  h.test('stream duration fallback when container has none', () {
    const json = '''
    {"streams": [
       {"index": 0, "codec_name": "h264", "codec_type": "video",
        "width": 320, "height": 240, "avg_frame_rate": "15/1",
        "r_frame_rate": "15/1", "duration": "4.500000",
        "disposition": {"default": 1, "attached_pic": 0}}],
     "format": {"format_name": "mov,mp4", "size": "500000"}}
    ''';
    final probe = FfprobeParser.parse(json);
    h.expectEq(probe.duration, const Duration(milliseconds: 4500));
  });
}
