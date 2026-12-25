# Real ffprobe fixtures

Generated locally (2026-12-25, ffmpeg/ffprobe 9.1) from synthetic
sources — no user media. Regenerate with:

```sh
ffmpeg -f lavfi -i testsrc2=size=640x360:rate=30:duration=2 \
       -f lavfi -i sine=frequency=440:sample_rate=48000:duration=2 \
       -shortest -c:v libx264 -pix_fmt yuv420p -c:a aac testsrc.mp4
ffmpeg -f lavfi -i sine=frequency=880:sample_rate=44100:duration=1 \
       -c:a pcm_s16le tone.wav
ffmpeg -f lavfi -i testsrc2=size=320x240:duration=0.04:rate=25 \
       -frames:v 1 still.png

ffprobe -show_format -show_streams -of json testsrc.mp4 > ffprobe_testsrc_video.json
ffprobe -show_format -show_streams -of json tone.wav    > ffprobe_tone_audio.json
ffprobe -show_format -show_streams -of json still.png   > ffprobe_still_image.json
```

The media files themselves are not committed; only ffprobe's JSON
output is, which is what `FfprobeParser` consumes.
