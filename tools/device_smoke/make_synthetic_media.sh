#!/bin/sh
# Generate synthetic smoke-test media with FFmpeg lavfi sources.
# No copyrighted/third-party media: test patterns + tones only, so
# the same files can be made on any machine and shared freely.
# Usage: make_synthetic_media.sh [output-dir]   (default ./smoke-media)
set -eu
OUT="${1:-./smoke-media}"
mkdir -p "$OUT"
command -v ffmpeg >/dev/null || { echo "ffmpeg not found in PATH" >&2; exit 1; }
command -v ffprobe >/dev/null || { echo "ffprobe not found in PATH" >&2; exit 1; }

# Landscape clip with moving pattern + 440 Hz tone, 6 s, 720p30.
# (Dev-machine test-file generation only; the app itself never uses
# GPL encoders — see native/ffmpeg. Falls back to mpeg4.)
ffmpeg -y -v error -f lavfi -i testsrc2=size=1280x720:rate=30:duration=6 \
  -f lavfi -i sine=frequency=440:duration=6 \
  -c:v libx264 -pix_fmt yuv420p -c:a aac -shortest \
  "$OUT/clip_landscape_720p.mp4" 2>/dev/null || \
ffmpeg -y -v error -f lavfi -i testsrc2=size=1280x720:rate=30:duration=6 \
  -f lavfi -i sine=frequency=440:duration=6 \
  -c:v mpeg4 -pix_fmt yuv420p -c:a aac -shortest \
  "$OUT/clip_landscape_720p.mp4"

# Portrait clip (phone canvas), different tone so order is audible.
ffmpeg -y -v error -f lavfi -i testsrc2=size=720x1280:rate=30:duration=4 \
  -f lavfi -i sine=frequency=660:duration=4 \
  -c:v mpeg4 -pix_fmt yuv420p -c:a aac -shortest \
  "$OUT/clip_portrait_720x1280.mp4"

# Still photo + audio-only file + caption file.
ffmpeg -y -v error -f lavfi -i testsrc2=size=1024x1024:duration=1 \
  -frames:v 1 "$OUT/photo_1024.png"
ffmpeg -y -v error -f lavfi -i sine=frequency=880:duration=3 \
  "$OUT/tone_880.wav"
cat > "$OUT/captions.srt" <<'SRT'
1
00:00:00,000 --> 00:00:02,000
TongCut smoke caption one

2
00:00:02,000 --> 00:00:04,000
TongCut smoke caption two
SRT

# Verify every generated file probes cleanly; fail loudly otherwise.
: > "$OUT/MANIFEST.txt"
for f in clip_landscape_720p.mp4 clip_portrait_720x1280.mp4 \
         photo_1024.png tone_880.wav; do
  info=$(ffprobe -v error -show_entries stream=codec_type,codec_name,width,height \
         -show_entries format=duration -of compact=p=0 "$OUT/$f")
  [ -n "$info" ] || { echo "ffprobe empty for $f" >&2; exit 1; }
  echo "$f  $info" >> "$OUT/MANIFEST.txt"
done
echo "captions.srt  2 cues" >> "$OUT/MANIFEST.txt"
cat "$OUT/MANIFEST.txt"
echo "synthetic media ready in $OUT"
