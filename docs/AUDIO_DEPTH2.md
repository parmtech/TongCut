# Audio depth 2 — waveform, loudness, extract, WebVTT

Slice after N4e (EQ / noise / voice / ducking / fades). Owner
priority: 100% working version first, templates later. No AI
anywhere in this slice: peaks are PCM maths, loudness is FFmpeg's
EBU R128 `loudnorm` measurement, extraction is a decode, captions
stay manual.

## Waveform on timeline clips

- Each bin file with audio is decoded once by the bundled FFmpeg
  (`-map 0:a:0 -ac 1 -ar 8000 -c:a pcm_s16le -f s16le`) and
  reduced in Dart to min/max peaks at 50 buckets/second
  (`peaksFromPcm16`, `apps/tongcut/lib/editor/audio_depth2.dart`).
- Peaks cache on disk as `<hash>.wave.json` keyed by a
  sampled-content SHA-256 (size + head/middle/tail 64 KiB, the
  generated-proxy trade-off). Corrupt cache entries regenerate;
  a changed source lands on a different key.
- Generation triggers on import / music add / voiceover place /
  extract, and for clips already on the timeline when the editor
  opens. It never blocks editing or export.
- The timeline paints the clip's actual source window (trim,
  speed via source span, reverse) as Matte Lemon min/max
  verticals. While peaks generate the clip says
  `waveform generating…`; on failure `waveform unavailable` —
  never a fake flat line. Freeze frames paint no waveform (held
  silence). Semantics label carries the same state.

## Loudness normalisation (measured gain)

- Targets: Streaming -14 / Podcast -16 / Broadcast -23 LUFS,
  per clip and per project (final mix).
- Measure runs a real `loudnorm=I=…:TP=-1:LRA=11:print_format=json`
  analysis pass over the clip's played window (project: over the
  rendered preview mix, so the measurement describes what
  preview/export play). Integrated loudness + true peak are
  stored on the clip (`loudnessMeasuredLufs`,
  `loudnessTruePeakDb`) / project properties.
- The applied correction is the exact measured linear gain
  `volume=<gain>dB`, capped so true peak stays ≤ -1 dBTP and
  clamped to ±24 dB. One filter in the shared `audio_fx.dart`
  chain (clip) / appended to the final mix (project), identical
  string in preview mix and export — preview = export, and the
  preview gain maths includes it.
- A target without a measurement applies **nothing** and both
  planners warn. Changing a target clears the stale measurement.
  Every step is one undoable command.
- This is measured-gain normalisation, not loudnorm's dynamic
  second pass: no dynamics processing, no duration change, exact
  parity. EQ/voice changes after measuring make the measurement
  stale in the same way any gain staging is — re-measure.

## Extract audio

- Audio sheet → *Extract to audio track*: renders the selected
  video clip's played window (trim/speed/reverse honoured) to a
  48 kHz stereo WAV, places it on the audio track at the clip's
  position inheriting its editable volume/fades/EQ/noise/voice/
  ducking/loudness properties, and mutes the original clip so
  audio is not doubled — one undoable command.
- *Extract to WAV file* writes the same render to a chosen path
  (temp + rename; failure writes nothing). Volume/fades/EQ are
  not baked in either way.
- Audio clips and freeze frames refuse honestly.

## WebVTT captions (alongside SRT)

- `tongcut_text` gains `parseWebVtt` (BOM, header text,
  NOTE/STYLE/REGION blocks skipped, cue ids, cue settings, voice
  speakers, markup stripped to plain text, entities unescaped;
  malformed files throw with the line named).
- Captions sheet: WebVTT import by path / picker / paste and
  export to file / preview, same fail-closed one-undoable-command
  contract as SRT (overlap/clash rejected, nothing imported).
  Export carries the current style block + align/line settings
  and keeps cue ids/speakers; SRT export of the same clips is
  unchanged (VTT settings are stored separately).

## Fade curves (verified, already shipped in N4e)

Linear (`tri`) and smooth (`qsin`) fade curves were re-verified
numerically on real FFmpeg: RMS at the fade midpoint ratio
qsin/tri ≈ 0.707/0.5, matching `fadeCurveGain` preview maths.

## Verification

- `packages/tongcut_core`: project `properties` bag (optional in
  schema v1, serialized only when non-empty) round-trip test.
- `packages/tongcut_text`: WebVTT parse/export round-trip +
  malformed-line tests.
- `apps/tongcut/test/audio_depth2_test.dart`: peaks numeric,
  store cache/corrupt/missing, loudness parse/gain cap/clamp,
  preview/export graph parity + unmeasured warnings, controller
  measure/extract/WebVTT undoable, timeline + sheet widgets, and
  real-FFmpeg numeric checks (loudnorm measure → gain → re-measure
  lands near -14 LUFS with true peak ≤ -0.5 dBTP; waveform peak
  amplitude; extract ffprobe audio-only/duration; fade-curve RMS
  ratio). Exact tallies are in the PR.
- Screenshot from actual code (headless, synthetic clip):
  `tongcut-audio-waveform-loudness-phone-from-code.png` +
  `tongcut-audio-extract-phone-from-code.png` via the
  design-screenshots harness.

## NOT RUN

- Real-device waveform generation/playback, loudness measure and
  extract on Android/iOS/macOS/Windows (gateway capture is
  wired for Process/Android-delegate/iOS-serial; CI compile +
  host tests only).
- Screen-reader traversal of the new sheet sections / waveform
  semantics on a device.
- Very long files' waveform decode time on low-end devices.
