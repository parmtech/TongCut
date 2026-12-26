# Preview audio playback (M1)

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
  `fadeInMs`/`fadeOutMs` linear fades are applied as a per-frame
  gain expression; overlapping fades multiply.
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
- EQ/ducking/loudness/voice effects from the S10 audio model
  are not in the editor clip properties yet, so preview (like
  export) does not apply them.
- Device playback is **NOT RUN** on Android/iOS/macOS/Windows/
  Linux hardware. Local proof is planner/controller tests with
  a fake player plus a real-FFmpeg rendered-mix RMS check
  (half volume measures 0.5x, muted measures silent); native
  player code is compile-checked by CI builds only.
