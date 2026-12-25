/// Import validation tests: supported formats and honest errors.
library;

import '../../lib/tongcut_media.dart';
import '../fixtures.dart';
import '../harness.dart';

bool _hasCode(ImportValidation result, String code) =>
    result.issues.any((issue) => issue.code == code);

/// Registers the import suite.
void registerImportSuite(Harness h) {
  h.test('extension extraction handles paths, case, queries, dotfiles', () {
    h.expectEq(ImportValidator.extensionOf('/a/b/clip.MP4'), 'mp4');
    h.expectEq(ImportValidator.extensionOf(r'C:\v\song.mp3'), 'mp3');
    h.expectEq(ImportValidator.extensionOf('content://media/123?x=1'), '');
    h.expectEq(ImportValidator.extensionOf('/a/photo.jpeg#frag'), 'jpeg');
    h.expectEq(ImportValidator.extensionOf('/a/.hidden'), '');
    h.expectEq(ImportValidator.extensionOf('/a/noext'), '');
    h.expectEq(ImportValidator.extensionOf('/a/archive.tar.gz'), 'gz');
  });

  h.test('known media extensions pass the pre-probe gate cleanly', () {
    for (final uri in [
      '/v/clip.mp4',
      '/v/clip.mov',
      '/v/clip.mkv',
      '/v/clip.webm',
      '/a/song.mp3',
      '/a/song.flac',
      '/a/voice.m4a',
      '/p/photo.jpg',
      '/p/photo.heic',
      '/p/photo.webp',
    ]) {
      final result = ImportValidator.checkExtension(uri);
      h.expectTrue(result.isAccepted, uri);
      h.expectFalse(result.hasWarnings, uri);
      h.expectTrue(result.kind != null, uri);
    }
  });

  h.test('non-media and wrong-door files are rejected with directions', () {
    final srt = ImportValidator.checkExtension('/subs/movie.srt');
    h.expectFalse(srt.isAccepted);
    h.expectTrue(_hasCode(srt, 'not_media'));
    h.expectTrue(srt.summary.contains('caption track'));

    final lut = ImportValidator.checkExtension('/luts/teal.cube');
    h.expectFalse(lut.isAccepted);
    h.expectTrue(lut.summary.contains('colour'));

    final project = ImportValidator.checkExtension('/p/my.tongcut');
    h.expectFalse(project.isAccepted);
    h.expectTrue(project.summary.contains('project'));
  });

  h.test('unknown/missing extension warns but does not reject', () {
    final unknown = ImportValidator.checkExtension('/v/clip.xyz');
    h.expectTrue(unknown.isAccepted);
    h.expectTrue(_hasCode(unknown, 'unknown_extension'));

    final none = ImportValidator.checkExtension('/v/clip');
    h.expectTrue(none.isAccepted);
    h.expectTrue(_hasCode(none, 'no_extension'));
  });

  h.test('empty name and zero-byte file are errors', () {
    h.expectFalse(ImportValidator.checkExtension('').isAccepted);
    final empty = ImportValidator.checkExtension('/v/clip.mp4', sizeBytes: 0);
    h.expectFalse(empty.isAccepted);
    h.expectTrue(_hasCode(empty, 'empty_file'));
  });

  h.test('clean 1080p video probe validates with no issues', () {
    final result = ImportValidator.validateProbe(
      '/media/clip.mp4',
      videoAsset().probe,
    );
    h.expectTrue(result.isAccepted);
    h.expectEq(result.issues.length, 0);
    h.expectEq(result.kind, MediaKind.video);
    h.expectEq(result.summary, 'Ready to import.');
  });

  h.test('zero-duration video/audio are rejected honestly', () {
    final video = ImportValidator.validateProbe(
      '/v/broken.mp4',
      FfprobeParser.parse(zeroDurationVideoJson),
    );
    h.expectFalse(video.isAccepted);
    h.expectTrue(_hasCode(video, 'zero_duration'));
    h.expectTrue(video.summary.contains('corrupt'));

    final audio = ImportValidator.validateProbe(
      '/a/broken.mp3',
      MediaProbe(
        kind: MediaKind.audio,
        duration: Duration.zero,
        audio: AudioStreamInfo(index: 0, codec: 'mp3'),
      ),
    );
    h.expectFalse(audio.isAccepted);
  });

  h.test('rotated HDR HEVC phone video warns: heavy codec + HDR', () {
    final result = ImportValidator.validateProbe(
      '/dcim/IMG_0001.MOV',
      FfprobeParser.parse(rotatedPhoneVideoJson),
    );
    h.expectTrue(result.isAccepted);
    h.expectTrue(_hasCode(result, 'heavy_codec'));
    h.expectTrue(_hasCode(result, 'hdr_video'));
    h.expectFalse(_hasCode(result, 'variable_frame_rate'));
  });

  h.test('VFR and silent video warn', () {
    final result = ImportValidator.validateProbe(
      '/v/screen.mp4',
      FfprobeParser.parse(vfrScreenRecordingJson),
    );
    h.expectTrue(result.isAccepted);
    h.expectTrue(_hasCode(result, 'variable_frame_rate'));
    h.expectTrue(_hasCode(result, 'no_audio'));
  });

  h.test('multi-track MKV warns about extra audio + subtitles', () {
    final result = ImportValidator.validateProbe(
      '/v/movie.mkv',
      FfprobeParser.parse(multiTrackMkvJson),
    );
    h.expectTrue(result.isAccepted);
    h.expectTrue(_hasCode(result, 'multiple_audio_tracks'));
    h.expectTrue(_hasCode(result, 'subtitles_not_imported'));
    h.expectTrue(_hasCode(result, 'surround_audio'));
  });

  h.test('extension/content mismatch warns, probe kind wins', () {
    final result = ImportValidator.validateProbe(
      '/a/song.mp3',
      videoAsset().probe,
    );
    h.expectTrue(result.isAccepted);
    h.expectTrue(_hasCode(result, 'extension_mismatch'));
    h.expectEq(result.kind, MediaKind.video);
  });

  h.test('unknown codec warns instead of falsely rejecting', () {
    final result = ImportValidator.validateProbe(
      '/v/odd.mkv',
      MediaProbe(
        kind: MediaKind.video,
        duration: const Duration(seconds: 5),
        video: VideoStreamInfo(
          index: 0,
          codec: 'futurecodec',
          width: 640,
          height: 360,
          fps: 30,
        ),
        audio: AudioStreamInfo(index: 1, codec: 'aac'),
      ),
    );
    h.expectTrue(result.isAccepted);
    h.expectTrue(_hasCode(result, 'unknown_codec'));
  });

  h.test('full validate: probe classification drops unknown-ext warning', () {
    final result = ImportValidator.validate(
      '/v/clip.xyz',
      sizeBytes: 20000000,
      probe: videoAsset().probe,
    );
    h.expectTrue(result.isAccepted);
    h.expectFalse(_hasCode(result, 'unknown_extension'));
    // But a zero-byte file stays rejected even with a probe.
    final empty = ImportValidator.validate(
      '/v/clip.mp4',
      sizeBytes: 0,
      probe: videoAsset().probe,
    );
    h.expectFalse(empty.isAccepted);
  });

  h.test('duplicate detection: strong fingerprint only', () {
    final strong = SourceFingerprint(contentHash: 'sha256:abc');
    final weak = SourceFingerprint(sizeBytes: 100, modifiedAt: testNow);
    h.expectTrue(ImportValidator.isDuplicate(strong, [strong]));
    h.expectFalse(
      ImportValidator.isDuplicate(strong, [
        SourceFingerprint(contentHash: 'sha256:other'),
      ]),
    );
    h.expectFalse(ImportValidator.isDuplicate(weak, [weak]));
    h.expectFalse(ImportValidator.isDuplicate(null, [strong]));
    h.expectFalse(ImportValidator.isDuplicate(strong, [null, weak]));
  });
}
