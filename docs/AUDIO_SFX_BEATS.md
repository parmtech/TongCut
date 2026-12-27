# Audio slice 3 — own SFX library, beat markers/detection, Windows/Linux voiceover

Blueprint tally 2026-12-28 slice 3 (rows 6.3, 6.8, 6.4). AI
skipped throughout; device proof NOT RUN.

## Own sound-effects library (6.3)

- Starter pack **1.2.0, 172 assets**: +24 own synthesised sound
  effects (`assets/starter/sfx/*.wav`, mono 22050 Hz WAV) in 5
  categories — transition 6 (whoosh up/down, soft swoosh, riser,
  fall, swell hit), ui 6 (click, pop, ding, success chime, error
  buzz, notification), impact 6 (boom, thud, crash, punch, drum
  hit, bass drop), nature 3 (wind gust, rain burst, thunder
  rumble), fun 3 (boing, slide whistle, sparkle).
- Generated in-house by `generate_assets.py` (deterministic
  seeded noise + sine glides + one-pole filters + tanh
  soft-clip; regeneration `--check` PASS 172). No samples, no
  third-party audio. Every effect carries its own licence record
  in `manifest.json` (creator TongCut (Parmtech), MIT,
  redistribution + user-export use allowed, perpetual, added
  2026-12-28).
- Byte-identical copies bundled in the app
  (`apps/tongcut/assets/starter/sfx/`, drift-tested). Audio sheet
  **Own sound effects**: category filter chips, preview play/stop,
  Add at playhead. Install verifies size + SHA-256 + WAV header
  against the manifest and fails closed, like the music library.
  The placed clip is an ordinary audio clip recording
  `bundledSfxId`/`sfxCategory`/`sfxLicence`; preview mix and
  export read the same installed file (preview = export), one
  undoable command.

## Beat markers + beat detection (6.8)

- **Manual**: Audio sheet *Beat markers* — Add beat at playhead,
  Snap to nearest beat, Clear beat markers. Beat markers are
  timeline markers with additive `kind: "beat"` in the
  `.tongcut` format (old projects parse as ordinary markers;
  ordinary markers omit the field and round-trip unchanged),
  rendered teal with a music-note chip + ruler tick, jumpable
  like ordinary markers, every change undoable.
- **Detection (classic DSP, no AI)**: *Detect beats on selected
  clip* decodes the clip's source window with the bundled FFmpeg
  to mono PCM, then spectral-flux onset envelope (Hann FFT,
  adaptive local-mean threshold) → autocorrelation tempo
  (40–200 BPM, mild 120 BPM prior, octave correction) → grid
  phase search → per-beat onset refinement
  (`lib/editor/beat_detection.dart`). Beats map through
  trim/speed/reverse onto the timeline and land as beat markers
  in one undoable command (previous *detected* markers replaced,
  manual markers kept); detected BPM + confidence are recorded
  on the clip for beat-grid trim. Silence, a steady pad, too
  little audio or low confidence (< 18%) is refused honestly —
  nothing is placed.
- Honest limits (stated in the sheet): a steady pulse is heard
  well (drums/clicks/most pop); rubato/swung/sparse material can
  land half/double tempo or refuse. Manual markers remain.

## Windows/Linux voiceover (6.4)

- Same `au.parmtech.tongcut/voice_recorder` channel on all five
  platforms now. **Windows**: runner WinMM `waveIn` capture
  (`voice_recorder_windows.cpp`, winmm.lib) to 44.1 kHz mono
  16-bit WAV in temp; no-device / access-denied errors are
  user-readable. **Linux**: runner ALSA capture
  (`voice_recorder_linux.cc`) via `dlopen("libasound.so.2")` —
  no link dependency, so a system without ALSA refuses honestly
  instead of failing to launch — same WAV format.
- Stop returns `{path, durationMs}`; the controller probes and
  places the take at the playhead as a `voice` clip exactly like
  Android/iOS/macOS. Empty captures are refused and deleted.
- **Real-microphone proof on Windows/Linux hardware: NOT RUN**
  (device layer, baad vich). CI compile + Dart channel-contract
  tests are the evidence in this slice.

## Verification (local, this slice)

- `audio_sfx_beats_test.dart` 15/15: DSP tempo/phase at
  70/90(+hats)/120/160 BPM, silence/pad/short refusal, SFX
  catalogue/categories/licences, verified install + tamper
  refusal, add/undo/redo, manual beat add/snap/clear/undo,
  detect places markers+BPM one undo, silence refusal, voice
  channel contract + native-error refusal, Audio-sheet widget
  flow, real-FFmpeg beat decode of a synthetic 120 BPM WAV
  through the controller + SFX mix render measured by RMS
  (silence before, boom energy after).
- `tongcut_assets` 41/41 (2242 assertions), `tongcut_core`
  85/85 (475 assertions), generator `--check` PASS 172,
  screenshots from code: `tongcut-audio-sfx-phone-from-code`,
  `tongcut-audio-beats-phone-from-code` (headless renders, not
  device screenshots).
- Exact CI tallies are in the PR on the exact head.
