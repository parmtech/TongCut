# TongCut — Privacy Policy (Draft)

Status: DRAFT. Not yet published. Before any store submission this text
must be reviewed against the actual release build (every SDK, permission,
and network call), hosted at a stable public URL, and given an effective
date and a working contact address. If the build's behaviour differs from
this draft, change the build or change the policy — never submit a policy
that does not match the app.

Last updated: [DATE — set on publication]
Contact: [SUPPORT EMAIL — owner-controlled address, set on publication]

## Summary

TongCut is an offline-first video editor. Editing, preview, beauty and
retouch tools, effects, and export run on your device. TongCut does not
upload your videos, photos, audio, or projects to us or to any cloud
service for editing. You do not need an account to edit.

## What TongCut does not collect

- No account, name, email, or password is required to use the editor.
- Your media (video, photo, audio), projects, captions, and exports stay
  on your device or in locations you choose (for example a folder or
  drive you save to). We do not receive copies.
- Beauty/retouch and face-related processing, where present, runs
  on-device. Images are not sent to a server for processing, and no face
  data is collected, stored by us, or used to identify anyone.
- No advertising SDKs, no ad tracking, no sale of personal data.

Crash reporting is opt-in and local-only (see below); there is no
TongCut analytics. One exception is disclosed in full below and
must be reflected in store labels: Google MediaPipe
performance/utilisation metrics when you use beauty — blocked
where the platform allows, disclosed where it cannot be. Store
data-safety/privacy labels must still be checked against the
release build before submission.

## Beauty and Google MediaPipe metrics (disclosed)

Beauty tools detect face landmarks on your device using Google's
MediaPipe Face Landmarker, bundled inside the app at build time
(never downloaded). Your photos, video frames and face landmarks
are processed on-device and are never uploaded by TongCut or
sent to Google.

Google's MediaPipe Tasks privacy notice says the MediaPipe APIs
send metrics about the performance and utilisation of the APIs
in the app to Google (for example that the landmarker ran,
timing and device/runtime characteristics — not your media or
landmarks), and Google provides no switch to turn this off. We
block it where the platform allows:

- Android: the app has no Internet permission, so these metrics
  cannot leave the device.
- Mac: the app sandbox has no network-client permission, and
  the desktop build also blocks the metrics connection
  in-process (below).
- Linux: the desktop build blocks the metrics connection
  in-process by pointing the app's own proxy settings at a
  dead loopback address before the MediaPipe runtime starts
  (verified on Linux by network capture; see
  `docs/BEAUTY_METRICS_CAPTURE.md`). If that block cannot be
  applied, beauty does not start and the app says so.
- Windows: the same block is applied, but our capture testing
  showed the Windows MediaPipe metrics client can still reach
  Google despite it, so when you use beauty on Windows these
  performance/utilisation metrics may be sent to Google and
  processed under Google's Privacy Policy. If you do not want
  that, do not use the beauty tools on Windows; every other
  feature works fully offline.
- iPhone/iPad: iOS gives apps no equivalent block, so when you
  use beauty on iOS these performance/utilisation metrics may
  be sent to Google and processed under Google's Privacy
  Policy. If you do not want that, do not use the beauty tools
  on iOS; every other feature works fully offline.

We do not claim that "nothing leaves the device" — the
statement above is the exact position, per platform.

## Optional crash reports (opt-in, on-device only)

TongCut can save a crash log **on your device** if you turn it on in
Settings → Privacy ("Save crash reports on this device"). It is
**off by default**. When on, an uncaught error is recorded locally
(error message and stack trace, app version, OS version, time) with
file paths, media file names and email addresses removed before
saving. No media, project contents, captions or clip names are
included. At most 10 reports are kept on the device.

**TongCut never uploads crash reports** — there is no server and no
third-party crash/analytics provider. A report leaves your device
only if you explicitly tap "Share report" and choose where to send
it. You can view or delete saved reports at any time in
Settings → Privacy, and turning the setting off stops capture
immediately.

## Permissions and why they are requested

Permissions are requested only when a feature needs them, and denying one
only disables that feature:

- Photos / media library / files: to let you pick media to edit and choose
  where exports are saved.
- Camera: only if you record video/photo inside TongCut. [Remove if the
  build has no in-app capture.]
- Microphone: only when you tap Record voiceover in the Audio sheet
  (Android/iPhone/iPad/Mac). The take is stored in app-private storage
  on your device and is never uploaded.
- Notifications: only if you enable export-complete or similar alerts.
  [Remove if not shipped.]
- Network: the editor works offline and needs no network
  permission on Android. The only network flow in the app is the
  disclosed Google MediaPipe metrics above, blocked where the
  platform allows. [Re-verify against the release build before
  publishing.]

## Your files and project data

Projects, autosaves, caches, and exports are stored locally in app storage
or locations you select. Deleting the app deletes its local app data;
exports you saved elsewhere remain where you saved them. Back up projects
you care about — we hold no copy and cannot recover deleted files.

## Children

TongCut is a general-purpose editor and is not directed at children under
13 (or the minimum age in your country). We do not knowingly collect
personal data from children; as described above, the editor itself does
not collect personal data. Store age ratings are set from the store
questionnaires at submission.

## Third-party components

TongCut includes open-source components (see in-app licence notices and
`LICENCES.md` in the source repository). Those components run on-device as
part of the app. If any third-party service is ever integrated (for
example optional cloud features), this policy will be updated and the
feature will be opt-in before it is enabled.

## Changes to this policy

We will update the "Last updated" date when this policy changes and, for
material changes (new data collection, new third parties), note the change
in the app's release notes. Continued use after an update means you accept
the updated policy; if you do not, stop using the app and delete it.

## Contact

Questions about privacy: [SUPPORT EMAIL].
Developer: [LEGAL NAME / BUSINESS NAME — set on publication; must match
store developer account details].

## Pre-publication checklist (internal — remove before publishing)

- [ ] Audit release build: all SDKs, permissions, network endpoints.
- [ ] Confirm beauty/face processing is on-device in the build
      and the MediaPipe metrics position per platform matches
      this policy (Android merged manifest has no INTERNET;
      macOS sandbox; desktop dead-proxy block, Linux
      capture-verified, Windows capture showed external
      connection (disclose), iOS disclosed —
      do not declare Apple "Data Not Collected" while iOS beauty
      can send metrics). Re-verify on release build.
- [x] No analytics/ads SDKs; crash capture is opt-in, local-only,
      no provider (docs/CRASH_REPORTING.md). Re-verify on release build.
- [ ] Fill date, contact email, developer legal name.
- [ ] Host at stable HTTPS URL; link from every store listing and in-app
      (Settings → Privacy).
- [ ] Play Data safety form and Apple privacy labels match this text.
- [ ] Have the final text reviewed for the jurisdictions of release
      (e.g. Australia Privacy Act, GDPR, CCPA) — this draft is not legal
      advice.
