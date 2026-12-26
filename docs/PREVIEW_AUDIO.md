# Preview audio playback (M1) + audio depth (N4e)

Play/pause in the editor now plays audio synced to the timeline
playhead. Implementation: `apps/tongcut/lib/preview/preview_audio.dart`
(planner + players), wired in `EditorController.play/pause`,
status line under the preview stage (`preview-audio-status`).

## How it works

The playhead is the master clock. On play, the audible mix from
the playhead to the timeline end is rendered once as a WAV with
the same FFmpeg gateway export uses, then played; the playhead
timer starts only after playback starts, so audio and playhead
begin together instead of drifting by the render time.

Mix rules mirror the export planner:

- Hidden, muted, and solo-excluded tracks are silent (solo: any
  solo track with clips excludes every non-solo track).
- Video, overlay, sticker-with-media, and audio track clips with
  an audio stream contribute; text/caption/effect clips do not.
- Clip volume (base value and volume keyframes with easing) and
  `fadeInMs`/`fadeOutMs` fades are applied as a per-frame gain
  expression shaped by `fadeCurve` (`tri` linear, `qsin` smooth —
  the same curves export's `afade` applies); overlapping fades
  multiply.
- N4e per-clip processing, compiled by the same
  `lib/editor/audio_fx.dart` export uses (identical filter
  strings, asserted in tests): 3-band EQ (`equalizer`
  100Hz/1kHz/8kHz, ±12 dB), noise reduction (`afftdn`), own
  voice-effect presets (deep/chipmunk pitch, echo, hall, robot,
  telephone), and sidechain ducking (`sidechaincompress`):
  duck-marked clips dip under the mix of every non-ducking
  audible source (voiceover / talking clip). Voice-role clips
  never duck. Base-track ducking in export is bus-level (the
  whole concatenated base bus); preview ducks per clip.
- Source trim (`sourceIn`), speed (`atempo` chain), and reversed
  clips (`areverse`) are honoured; clips are delayed to their
  timeline position (`adelay`) and mixed with
  `amix=normalize=0` (levels preserved, same as export).

Pause stops the player. Seeking while playing stops the stale
mix and re-renders from the new playhead (300 ms debounce for
scrub bursts). Editing while playing holds the playhead,
debounces the edit burst, and re-renders. Starting an export
pauses preview playback first (frees the FFmpeg gateway,
including the serial iOS in-process queue).

Players (`au.parmtech.tongcut/preview_audio` channel):
Android `MediaPlayer`, iOS/macOS `AVAudioPlayer`. Windows/Linux
use the first OS player on PATH (Windows PowerShell
`SoundPlayer`, Linux `paplay`/`aplay`/`ffplay`); if none exists
the preview status says so and the playhead plays silently —
never a fake "playing" claim. A silent mix (nothing audible)
also reports `Preview silent: ...` instead of rendering.

## Honest limits

- Rendered-mix preview, not a realtime audio engine: starting,
  seeking, or editing re-renders the remaining mix, which takes
  a moment on long timelines. No scrub audio.
- No per-sample drift correction after start; the 250 ms
  playhead timer and the player clock can drift slightly on
  long plays.
- Freeze-frame clips are silent; clips whose media is missing
  from the bin or has no audio stream are skipped with a
  warning in the status/warnings.
- Seeking into a clip restarts `afftdn`/echo state at the
  rendered segment; export runs the whole clip. EQ, pitch and
  ducking are exact either way. Loudness normalisation and beat
  markers are not wired yet.
- Voiceover recording (N4e): real microphone capture on
  Android (`MediaRecorder`), iOS and macOS (`AVAudioRecorder`)
  over `au.parmtech.tongcut/voice_recorder`, permission asked
  only on the Record tap, take placed at the playhead as a
  `voice` clip. Linux/Windows desktop builds refuse honestly
  in-sheet (import a voice file instead). Real-microphone
  capture on any device is **NOT RUN**; local proof is a fake
  recorder placing a take + the refusal path, native code
  compile-checked by CI only.
- Device playback is **NOT RUN** on Android/iOS/macOS/Windows/
  Linux hardware. Local proof is planner/controller tests with
  a fake player plus a real-FFmpeg rendered-mix RMS check
  (half volume measures 0.5x, muted measures silent); native
  player code is compile-checked by CI builds only.
