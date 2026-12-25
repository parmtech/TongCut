# TongCut — Release and Signing

Status: DRAFT / PRE-RELEASE. No signed production build exists yet for any
platform. Nothing in this document claims a build has been signed, submitted,
approved, or published. It is the checklist to follow when the first signed
builds are made.

Owner readiness (confirmed by owner, 2026-12-25):
- Apple Developer account: yes.
- Android developer account (Google Play Console): yes.
- Mac available for iOS/macOS builds: yes.
- Windows code-signing certificate: not confirmed — see Windows section.
- Linux distribution account (e.g. Flathub): not confirmed — see Linux section.

## Golden rules (all platforms)

1. Secrets never in the repo. Keystores, private keys, certificates,
   provisioning profiles with private keys, passwords, API keys, and
   notarization credentials must never be committed to git, pasted into
   issues/PRs, or bundled in a handoff archive. `.gitignore` must cover at
   least: `*.jks`, `*.keystore`, `*.p12`, `*.pfx`, `*.cer`, `*.key`,
   `key.properties`, `*.mobileprovision`, `.env*`.
2. Secrets live in exactly two places: (a) the owner's password manager /
   secure vault, and (b) CI secret storage (masked, scoped to release jobs
   only). Local release machines read them from outside the repo tree
   (e.g. `~/keys/tongcut/`, permissions `0600`).
3. Every release build records: version name + build number, git commit,
   platform, signing identity used (name only, never the secret), FFmpeg
   build pin + checksum, and the artefact SHA-256. Record in the release
   notes / changelog, not in a secrets file.
4. Versioning: semantic version `MAJOR.MINOR.PATCH` + monotonically
   increasing build number per platform store. Never reuse a build number
   that was uploaded to a store, even if rejected.
5. A debug-signed or ad-hoc-signed build is never a release. Label
   prerelease/debug artefacts clearly as such.
6. Before any store submission: licence notices complete (see
   `LICENCES.md`), privacy policy published at a stable URL (see
   `PRIVACY.md`), store listing final (see `STORE_LISTINGS.md`), beta
   matrix run (see `BETA.md`).

## Android — keystore + Google Play

- Create one upload keystore (once, by owner, on a trusted machine):
  `keytool -genkeypair -v -keystore tongcut-upload.jks -keyalg RSA
  -keysize 4096 -validity 10000 -alias tongcut-upload`
  Store the keystore file + passwords in the password manager and CI
  secrets only. Back it up encrypted in a second location; losing the
  upload key requires a Play Console key-reset request and delays releases.
- Enrol in Play App Signing (Google holds the app signing key; we hold the
  upload key). This is the default for new apps and the recommended path.
- Build a signed Android App Bundle (`.aab`) for Play:
  `flutter build appbundle --release` with `android/key.properties`
  pointing outside the repo (file itself git-ignored; template
  `key.properties.example` with placeholder values may be committed).
- Also produce a signed universal `.apk` only if direct distribution is
  wanted; note it must use the same signing key as Play builds to allow
  in-place updates, and sideloading warnings are expected.
- Play Console checklist: app created under owner's developer account,
  package name final before first upload (cannot change later), target API
  level meets current Play requirement at submission time (check at
  submission — requirement rises yearly), 64-bit native libraries included,
  Data safety form matches `PRIVACY.md`, content rating questionnaire,
  privacy policy URL, store listing (see `STORE_LISTINGS.md`), internal
  testing track first, then closed/open testing, then production with
  staged rollout.
- Verify before upload: `apksigner verify --print-certs` on a built APK
  (or bundletool on the AAB), install on a real device, smoke-test export.

## iOS — Apple Developer + App Store

- Requires the owner's Mac + Apple Developer account (both confirmed).
  No iOS release build can be produced or signed without them; CI must use
  a macOS runner or the owner's Mac.
- In Apple Developer portal: register App ID / bundle identifier (final
  before first submission), create distribution certificate, App Store
  provisioning profile. Prefer Xcode automatic signing with the owner's
  team for the first release; export certificates/profiles to the password
  manager, never to the repo.
- Build: `flutter build ipa --release` (or Xcode Archive), upload via
  Xcode Organizer / Transporter / `xcrun altool` or App Store Connect API
  key (API key `.p8` is a secret — vault + CI secrets only).
- App Store Connect checklist: app record, privacy nutrition labels
  matching `PRIVACY.md` (expect "Data Not Collected" if offline-first
  holds — re-verify against actual build behaviour before declaring),
  age rating, screenshots per required device sizes, review notes
  explaining offline/on-device processing, export-compliance answer
  (standard encryption only, if true at submission).
- TestFlight first: internal testers, then external beta (requires beta
  review), then submit for App Review. See `BETA.md`.

## macOS — Apple Developer + notarization

- Two routes; pick per release, do not mix identities casually:
  1. Mac App Store: same Apple Developer team, Mac App Store distribution
     certificate + provisioning, sandbox entitlements, upload via Xcode.
  2. Direct download (DMG/ZIP): Developer ID Application certificate,
     hardened runtime enabled, notarization required or Gatekeeper will
     block the app on user machines.
- Notarization flow (direct route): sign with Developer ID + hardened
  runtime + secure timestamp → `xcrun notarytool submit --wait` with
  App Store Connect API key or app-specific password (secret — vault/CI
  only) → `xcrun stapler staple` the ticket to the app/DMG → verify with
  `spctl --assess --type execute -vv` and `codesign --verify --deep
  --strict` on a clean Mac/user account.
- Universal binary (Apple Silicon + Intel) unless a decision to drop Intel
  is recorded. FFmpeg and any native libraries must be signed as part of
  the bundle (inside-out signing; do not sign with `--deep` as a shortcut
  for final builds — sign nested code explicitly, then the app).
- Entitlements kept minimal: file access via user-selected files / sandbox
  bookmarks as applicable; camera/microphone only if a shipped feature
  needs them, with usage-description strings.

## Windows — MSIX + signing

- Preferred: Microsoft Store MSIX. Store signs the package after
  certification, so no purchased certificate is needed for the Store route;
  developer account registration is required (owner account not yet
  confirmed — confirm before planning submission dates).
- Direct distribution (installer/MSIX outside Store): requires an OV or EV
  code-signing certificate from a public CA (EV gives immediate SmartScreen
  reputation; OV builds reputation over downloads). Certificate + password
  are secrets — vault/CI only, hardware token / cloud HSM if the CA
  requires it. Sign with `signtool sign /fd SHA256 /tr <timestamp-url>
  /td SHA256`; always timestamp so signatures survive certificate expiry.
- MSIX packaging: package identity (publisher name must match the Store /
  certificate subject exactly), version in `x.y.z.0` form, assets for
  tiles, `runFullTrust` only if genuinely needed (declare and justify for
  Store certification).
- Verify: install the signed package on a clean Windows VM/user, check
  SmartScreen behaviour, uninstall cleanliness, file-association and
  protocol claims only if implemented.

## Linux — AppImage / Flatpak

- AppImage: build on an old-enough base (glibc compatibility), bundle
  FFmpeg and non-system libraries, test on at least one Debian/Ubuntu and
  one Fedora-family system. Optional but recommended: GPG-sign the
  AppImage / publish SHA-256 checksums alongside downloads; signing key is
  a secret (vault only), public key published with the release.
- Flatpak: manifest with pinned runtime (e.g. Freedesktop runtime),
  minimal permissions (no blanket `--filesystem=home`; use portals for
  file picking), FFmpeg built/bundled under LGPL terms (see
  `LICENCES.md`). Flathub submission requires a Flathub account/repo and
  review; self-hosted Flatpak repo requires GPG signing of the repo.
- Also acceptable: `.tar.gz` portable build with checksums. `.deb`/`.rpm`
  only if maintenance cost is accepted and recorded.
- Verify: clean-container/VM install, Wayland + X11 launch, GPU preview
  fallback to software rendering, export smoke test.

## Release sequence (per version)

1. Freeze features; bump version + build numbers; update changelog.
2. Run beta matrix (`BETA.md`) on release-candidate builds.
3. Confirm licence notices + asset records complete (`LICENCES.md`).
4. Confirm privacy policy URL live and accurate for this build.
5. Build + sign each platform from a clean checkout of the release commit.
6. Record artefact hashes + signing identities (names only).
7. Upload to internal/beta tracks first (Play internal, TestFlight,
   Store package flight, Linux prerelease). Smoke-test the store-delivered
   build, not just the local one.
8. Submit for review / staged rollout. Never announce availability before
   the store confirms it.
9. Tag the release commit after stores accept; archive artefacts +
   checksums outside the repo.

## Open items before first signed build

- [ ] Android upload keystore created + backed up (owner).
- [ ] Play Console app record + final package name.
- [ ] Apple App IDs (iOS + macOS) + distribution certificates on owner's Mac.
- [ ] Decide macOS route: Mac App Store, direct notarized, or both.
- [ ] Confirm Microsoft Store developer account; decide Store-only vs
      direct Windows signing certificate purchase.
- [ ] Decide Linux channels: AppImage, Flatpak/Flathub, or both; GPG key
      if signing.
- [ ] CI secret storage configured for release jobs only.
- [ ] Privacy policy hosted at stable public URL.
