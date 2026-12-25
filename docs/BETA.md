# TongCut — Beta Test Matrix

Status: plan only. No beta build has been distributed yet and no device
results are recorded below — every cell starts as NOT RUN. Fill results
only from real runs on the stated build; an emulator/simulator run is
labelled as such and never counts as a real-device pass.

## Beta channels per platform

| Platform | Channel | Notes |
|---|---|---|
| Android | Google Play internal testing → closed testing | Owner has Play developer account. Internal track first (fast, no review), then closed beta. |
| iOS | TestFlight internal → external | Owner has Apple Developer account + Mac. External TestFlight needs beta review. |
| macOS | TestFlight (Mac App Store route) or notarized DMG to named testers | Direct DMG must be Developer ID signed + notarized even for beta, or Gatekeeper blocks testers. |
| Windows | Microsoft Store package flight / private audience, or signed MSIX to named testers | Unsigned MSIX will not install normally; sign beta packages too. |
| Linux | AppImage prerelease download / Flatpak beta repo | Publish checksums with every beta artefact. |

Beta builds: same signing identity as release (so testers update cleanly
to production), version suffixed in notes (e.g. `1.0.0-beta.3`), crash/
diagnostics only if opt-in per `PRIVACY.md`, feedback route stated in the
beta notes (email/form owned by owner), known-issues list in every build.

## Device classes

Test at least one real device per class before a production release;
record exact model + OS version per run.

| # | Class | Example targets | Why it matters |
|---|---|---|---|
| 1 | Low-end Android | 3–4 GB RAM, older SoC, Android 11–13 | Memory pressure, software encode fallback, timeline jank |
| 2 | Mid Android (Samsung) | Galaxy A-series, current One UI | Samsung codec/gallery quirks, SAF behaviour |
| 3 | Pixel | Recent Pixel, current Android | Reference Android, hardware encoder behaviour |
| 4 | Android tablet | Galaxy Tab / Pixel Tablet | Large-screen layout, split-screen |
| 5 | iPhone (older) | Oldest iOS version we claim to support | Minimum-OS gate, performance floor |
| 6 | iPhone (current) | Current model + current iOS | ProMotion/HDR media, latest permissions behaviour |
| 7 | iPad | iPad + Apple Pencil if supported | Tablet layout, drag-and-drop, files app |
| 8 | Windows laptop | Intel/AMD integrated GPU, Windows 11 | MSIX install, GPU preview, SmartScreen |
| 9 | Windows desktop / discrete GPU | NVIDIA/AMD GPU | Hardware encode paths |
| 10 | Mac Apple Silicon | M-series MacBook/iMac, current macOS | Primary macOS target, notarization/Gatekeeper |
| 11 | Mac Intel (if supported) | Intel Mac, oldest supported macOS | Universal binary correctness; drop class only by recorded decision |
| 12 | Linux (Debian/Ubuntu) | Ubuntu LTS, Wayland + X11 | AppImage/Flatpak install, portal file picking |
| 13 | Linux (Fedora-family) | Current Fedora, Wayland | glibc/library differences, GPU drivers |

## Smoke test script (every device, every beta candidate)

Record pass/fail + notes per step; attach exported file properties
(resolution, fps, codec, duration, audio sync) for export steps.

1. Install from the beta channel (not a dev build); first launch, no
   account required, works in aeroplane mode / offline.
2. Create project; import video + photo + audio from device storage.
3. Timeline: trim, split, reorder, multi-track layering, text + sticker.
4. Preview playback: smooth, audio in sync, scrubbing, zoom timeline.
5. Effects: transition, filter/adjustment, chroma key, keyframes.
6. Beauty/retouch on a photo/video — confirm on-device (offline) works.
7. Audio: voiceover (if shipped), volume keyframes, fade, mute/solo.
8. Captions: add, style, time; export with captions burned in / sidecar
   as designed.
9. Save project, force-close app, reopen — project intact (autosave).
10. Export 1080p vertical + 1080p widescreen; play exports in the
    platform's default player and one third-party player; check A/V sync,
    colour, no watermark unless designed and disclosed.
11. Export long/heavy project (≥ 5 min, multiple layers) — memory,
    thermals, progress UI, cancel export cleanly.
12. Permissions: deny media/camera/mic — app degrades gracefully, no crash,
    clear explanation.
13. Accessibility basics: screen reader on main screens, large text,
    touch targets (record honestly; full traversal is a release gate).
14. Update from previous beta build — projects survive the update.
15. Uninstall/reinstall — no leftover crash state; exports remain where
    the user saved them.

## Results record (template — copy per beta build)

```markdown
### Build <version+build> — <git commit> — <date>
| Class | Device / OS | Tester | Smoke 1–15 | Export check | Result | Notes / bug links |
|---|---|---|---|---|---|---|
| 1 Low-end Android |  |  | NOT RUN | NOT RUN | NOT RUN |  |
| 2 Samsung mid |  |  | NOT RUN | NOT RUN | NOT RUN |  |
| 3 Pixel |  |  | NOT RUN | NOT RUN | NOT RUN |  |
| 4 Android tablet |  |  | NOT RUN | NOT RUN | NOT RUN |  |
| 5 iPhone older |  |  | NOT RUN | NOT RUN | NOT RUN |  |
| 6 iPhone current |  |  | NOT RUN | NOT RUN | NOT RUN |  |
| 7 iPad |  |  | NOT RUN | NOT RUN | NOT RUN |  |
| 8 Windows laptop |  |  | NOT RUN | NOT RUN | NOT RUN |  |
| 9 Windows dGPU |  |  | NOT RUN | NOT RUN | NOT RUN |  |
| 10 Mac Apple Silicon |  |  | NOT RUN | NOT RUN | NOT RUN |  |
| 11 Mac Intel |  |  | NOT RUN | NOT RUN | NOT RUN |  |
| 12 Linux Ubuntu |  |  | NOT RUN | NOT RUN | NOT RUN |  |
| 13 Linux Fedora |  |  | NOT RUN | NOT RUN | NOT RUN |  |
```

## Beta exit criteria (before production submission)

- [ ] All device classes above run on the release candidate, or a class
      is explicitly waived with reason recorded (never silently skipped).
- [ ] No open crash/data-loss/export-corruption bugs.
- [ ] Export verified playable outside TongCut on every platform.
- [ ] Offline behaviour verified (aeroplane mode) incl. beauty tools.
- [ ] Store-delivered build (Play/TestFlight/Store) smoke-tested, not
      only locally built artefacts.
- [ ] Known issues documented in release notes honestly.
