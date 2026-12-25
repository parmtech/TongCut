/// Shared test fixtures: hand-written ffprobe JSON strings for the
/// shapes real files take (rotated phone video, VFR screen recording,
/// MP3 cover art, animated gif, multi-track MKV), plus asset builders.
///
/// Real ffprobe output generated locally with ffmpeg testsrc lives in
/// test/fixtures/*.json (see test/fixtures/README.md) and is parsed
/// by the ffprobe suite from disk.
library;

import '../lib/tongcut_media.dart';

/// Portrait phone video: stored 1920x1080, display-matrix rotation
/// -90 (ffprobe side-data convention), HEVC HDR, 29.97 fps, AAC.
const String rotatedPhoneVideoJson = '''
{
  "streams": [
    {
      "index": 0, "codec_name": "hevc", "profile": "Main 10",
      "codec_type": "video", "width": 1920, "height": 1080,
      "coded_width": 1920, "coded_height": 1088,
      "pix_fmt": "yuv420p10le", "color_space": "bt2020nc",
      "color_transfer": "smpte2084", "color_primaries": "bt2020",
      "r_frame_rate": "30000/1001", "avg_frame_rate": "30000/1001",
      "duration": "12.500000", "bit_rate": "20000000",
      "disposition": {"default": 1, "attached_pic": 0},
      "side_data_list": [
        {"side_data_type": "Display Matrix", "rotation": -90}
      ]
    },
    {
      "index": 1, "codec_name": "aac", "profile": "LC",
      "codec_type": "audio", "sample_rate": "48000", "channels": 2,
      "channel_layout": "stereo", "duration": "12.500000",
      "bit_rate": "128000",
      "disposition": {"default": 1, "attached_pic": 0},
      "tags": {"language": "und"}
    }
  ],
  "format": {
    "format_name": "mov,mp4,m4a,3gp,3g2,mj2",
    "duration": "12.500000", "size": "31250000", "bit_rate": "20000000"
  }
}
''';

/// Legacy QuickTime rotation tag instead of display matrix.
const String legacyRotateTagJson = '''
{
  "streams": [
    {
      "index": 0, "codec_name": "h264", "codec_type": "video",
      "width": 1280, "height": 720,
      "r_frame_rate": "30/1", "avg_frame_rate": "30/1",
      "duration": "3.000000",
      "disposition": {"default": 1, "attached_pic": 0},
      "tags": {"rotate": "90"}
    }
  ],
  "format": {"format_name": "mov,mp4,m4a,3gp,3g2,mj2",
             "duration": "3.000000", "size": "1000000"}
}
''';

/// Screen recording: nominal 60 fps container, 24 fps average.
const String vfrScreenRecordingJson = '''
{
  "streams": [
    {
      "index": 0, "codec_name": "h264", "codec_type": "video",
      "width": 2560, "height": 1440,
      "r_frame_rate": "60/1", "avg_frame_rate": "24/1",
      "duration": "30.000000",
      "disposition": {"default": 1, "attached_pic": 0}
    }
  ],
  "format": {"format_name": "mov,mp4,m4a,3gp,3g2,mj2",
             "duration": "30.000000", "size": "9000000"}
}
''';

/// MP3 with embedded cover art: audio, not video.
const String mp3CoverArtJson = '''
{
  "streams": [
    {
      "index": 0, "codec_name": "mp3", "codec_type": "audio",
      "sample_rate": "44100", "channels": 2,
      "channel_layout": "stereo", "duration": "180.000000",
      "bit_rate": "320000",
      "disposition": {"default": 1, "attached_pic": 0},
      "tags": {"title": "Song", "language": "pan"}
    },
    {
      "index": 1, "codec_name": "mjpeg", "codec_type": "video",
      "width": 500, "height": 500,
      "r_frame_rate": "90000/1", "avg_frame_rate": "0/0",
      "disposition": {"default": 0, "attached_pic": 1}
    }
  ],
  "format": {"format_name": "mp3", "duration": "180.000000",
             "size": "7200000", "bit_rate": "320000"}
}
''';

/// Animated GIF: many frames + real duration = moving video.
const String animatedGifJson = '''
{
  "streams": [
    {
      "index": 0, "codec_name": "gif", "codec_type": "video",
      "width": 480, "height": 270, "pix_fmt": "bgra",
      "r_frame_rate": "20/1", "avg_frame_rate": "20/1",
      "duration": "2.400000", "nb_frames": "48",
      "disposition": {"default": 1, "attached_pic": 0}
    }
  ],
  "format": {"format_name": "gif", "duration": "2.400000",
             "size": "400000"}
}
''';

/// Single-frame WebP: a still image.
const String stillWebpJson = '''
{
  "streams": [
    {
      "index": 0, "codec_name": "webp", "codec_type": "video",
      "width": 1600, "height": 1200, "pix_fmt": "yuv420p",
      "r_frame_rate": "25/1", "avg_frame_rate": "25/1",
      "nb_frames": "1",
      "disposition": {"default": 0, "attached_pic": 0}
    }
  ],
  "format": {"format_name": "webp_pipe", "size": "250000"}
}
''';

/// MKV with two audio tracks and a subtitle track.
const String multiTrackMkvJson = '''
{
  "streams": [
    {
      "index": 0, "codec_name": "h264", "codec_type": "video",
      "width": 1920, "height": 1080,
      "r_frame_rate": "24/1", "avg_frame_rate": "24/1",
      "duration": "5400.000000",
      "disposition": {"default": 1, "attached_pic": 0}
    },
    {
      "index": 1, "codec_name": "aac", "codec_type": "audio",
      "sample_rate": "48000", "channels": 6,
      "channel_layout": "5.1", "duration": "5400.000000",
      "disposition": {"default": 1, "attached_pic": 0},
      "tags": {"language": "eng", "title": "English 5.1"}
    },
    {
      "index": 2, "codec_name": "aac", "codec_type": "audio",
      "sample_rate": "48000", "channels": 2,
      "channel_layout": "stereo", "duration": "5400.000000",
      "disposition": {"default": 0, "attached_pic": 0},
      "tags": {"language": "pan", "title": "Punjabi"}
    },
    {
      "index": 3, "codec_name": "subrip", "codec_type": "subtitle",
      "disposition": {"default": 0, "attached_pic": 0},
      "tags": {"language": "eng"}
    }
  ],
  "format": {"format_name": "matroska,webm",
             "duration": "5400.000000", "size": "4000000000"}
}
''';

/// Video stream with zero duration (truncated/corrupt file shape).
const String zeroDurationVideoJson = '''
{
  "streams": [
    {
      "index": 0, "codec_name": "h264", "codec_type": "video",
      "width": 640, "height": 360,
      "r_frame_rate": "30/1", "avg_frame_rate": "30/1",
      "duration": "0.000000",
      "disposition": {"default": 1, "attached_pic": 0}
    }
  ],
  "format": {"format_name": "mov,mp4,m4a,3gp,3g2,mj2",
             "duration": "0.000000", "size": "1024"}
}
''';

/// Subtitle-only file: nothing the media bin can use.
const String subtitleOnlyJson = '''
{
  "streams": [
    {"index": 0, "codec_name": "subrip", "codec_type": "subtitle",
     "tags": {"language": "eng"}}
  ],
  "format": {"format_name": "srt", "duration": "60.000000"}
}
''';

/// Fixed "now" for deterministic job/cache tests.
final DateTime testNow = DateTime.utc(2026, 12, 25, 12);

/// A plain 1080p30 H.264 + AAC video asset (no proxy needed).
ProbedMediaAsset videoAsset({String id = 'media-1'}) {
  return ProbedMediaAsset(
    id: id,
    uri: '/media/clip.mp4',
    probe: MediaProbe(
      kind: MediaKind.video,
      containerFormat: 'mov,mp4,m4a,3gp,3g2,mj2',
      duration: const Duration(seconds: 20),
      sizeBytes: 20000000,
      video: VideoStreamInfo(
        index: 0,
        codec: 'h264',
        width: 1920,
        height: 1080,
        fps: 30,
        bitRate: 8000000,
      ),
      audio: AudioStreamInfo(
        index: 1,
        codec: 'aac',
        sampleRate: 48000,
        channels: 2,
        channelLayout: 'stereo',
      ),
      streams: const [
        MediaStreamSummary(
          index: 0,
          kind: StreamKind.video,
          codec: 'h264',
          isDefault: true,
        ),
        MediaStreamSummary(
          index: 1,
          kind: StreamKind.audio,
          codec: 'aac',
          isDefault: true,
        ),
      ],
    ),
    fingerprint: SourceFingerprint(
      sizeBytes: 20000000,
      contentHash: 'sha256:clip-one',
    ),
    importedAt: testNow,
  );
}

/// A 4K HEVC asset (proxy recommended).
ProbedMediaAsset uhdAsset({String id = 'media-uhd'}) {
  return ProbedMediaAsset(
    id: id,
    uri: '/media/uhd.mov',
    probe: MediaProbe(
      kind: MediaKind.video,
      duration: const Duration(minutes: 2),
      video: VideoStreamInfo(
        index: 0,
        codec: 'hevc',
        width: 3840,
        height: 2160,
        fps: 60,
        bitRate: 60000000,
      ),
      audio: AudioStreamInfo(index: 1, codec: 'aac', channels: 2),
    ),
    fingerprint: SourceFingerprint(contentHash: 'sha256:uhd-one'),
  );
}

/// An MP3 asset with cover art.
ProbedMediaAsset audioAsset({String id = 'media-audio'}) {
  return ProbedMediaAsset(
    id: id,
    uri: '/media/song.mp3',
    probe: FfprobeParser.parse(mp3CoverArtJson),
    fingerprint: SourceFingerprint(contentHash: 'sha256:song-one'),
  );
}

/// A still-image asset.
ProbedMediaAsset imageAsset({String id = 'media-image'}) {
  return ProbedMediaAsset(
    id: id,
    uri: '/media/photo.webp',
    probe: FfprobeParser.parse(stillWebpJson),
  );
}
