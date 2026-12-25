# TongCut — Signed Builds (config ready, nothing submitted)

Status 2026-12-25 (I4): configuration and docs are ready. **No signed
production build has been made, and nothing has been submitted to any
store. Store submission happens only on the owner's explicit go-ahead.**
Owner readiness: Apple Developer account yes, Google Play developer
account yes, Mac available yes. Windows code-signing certificate: not
confirmed. Linux store account (Flathub): not confirmed.

See also `docs/RELEASE.md` (checklists), `docs/STORE_LISTINGS.md`,
`docs/PRIVACY.md`, `release/store/` (paste-ready listing/data-safety
drafts), `docs/DEVICE_MATRIX.md` (what is/isn't device-proven).

## Golden rules

- No credential in the repo, ever: keystores, `.p12/.pfx`, provisioning
  profiles, passwords, API keys. `.gitignore` covers the patterns;
  `release/validate_release_configs.py` scans for violations in CI.
- Secrets live in the owner's password manager + GitHub Actions secrets
  (names below). Release artefacts record version, commit, signing
  identity *name*, and SHA-256 — never secret values.
- Debug/unsigned artefacts are labelled as such and never distributed
  as releases.

## CI secret names (values set by owner in GitHub → Settings → Secrets)

| Secret name | Platform | What it is |
|---|---|---|
| `ANDROID_KEYSTORE_BASE64` | Android | Base64 of the upload keystore `.jks` |
| `ANDROID_KEYSTORE_PASSWORD` | Android | Keystore password |
| `ANDROID_KEY_ALIAS` | Android | Key alias (e.g. `tongcut-upload`) |
| `ANDROID_KEY_PASSWORD` | Android | Key password |
| `APPLE_TEAM_ID` | iOS/macOS | Apple Developer Team ID |
| `APPLE_CERTIFICATE_BASE64` | iOS/macOS | Base64 of distribution `.p12` |
| `APPLE_CERTIFICATE_PASSWORD` | iOS/macOS | `.p12` password |
| `APPLE_PROVISIONING_PROFILE_BASE64` | iOS | Base64 of App Store `.mobileprovision` |
| `WINDOWS_CERT_BASE64` | Windows | Base64 of code-signing `.pfx` (optional until cert exists) |
| `WINDOWS_CERT_PASSWORD` | Windows | `.pfx` password |

Local equivalents: `apps/tongcut/android/key.properties` (copy
`key.properties.example`, git-ignored) or env `TONGCUT_KEYSTORE_PATH`,
`TONGCUT_KEYSTORE_PASSWORD`, `TONGCUT_KEY_ALIAS`, `TONGCUT_KEY_PASSWORD`.
Release CI sets `TONGCUT_REQUIRE_RELEASE_SIGNING=true` so a missing
keystore fails the build instead of silently debug-signing.

## Per platform

### Android (Google Play)
- One upload keystore created once by the owner on a trusted machine
  (`keytool -genkeypair -keystore tongcut-upload.jks -keyalg RSA
  -keysize 4096 -validity 10000 -alias tongcut-upload`), backed up
  encrypted; enrol in Play App Signing.
- Build: Actions → `release-builds` → platform `android` (manual), or
  locally `flutter build appbundle --release` with `key.properties`.
- Verify: `apksigner verify --print-certs` on a universal APK from the
  bundle (bundletool), install on a real device (matrix: NOT RUN yet).
- Package name `au.parmtech.tongcut` is final-before-first-upload;
  owner confirms before any submission.

### iOS (App Store / TestFlight)
- Owner's Mac + Apple Developer account. Bundle ID final before first
  submission; automatic signing with owner's team for first release.
- `apps/tongcut/ios/ExportOptions.plist.example` → copy to
  `ExportOptions.plist` (git-ignored), set `teamID`.
- Build: Actions → `release-builds` → `ios` (imports cert/profile from
  secrets into a throwaway keychain), or on the Mac:
  `flutter build ipa --release --export-options-plist=ios/ExportOptions.plist`.
- Upload to TestFlight/App Store Connect: **owner go-ahead only**, not
  automated in CI.

### macOS (Developer ID + notarization, or Mac App Store)
- `apps/tongcut/macos/ExportOptions.plist.example` (developer-id).
- Direct route: `release/macos/package-dmg.sh` signs with Developer ID,
  hardened runtime, submits for notarization with
  `xcrun notarytool` using an App Store Connect API key from the owner's
  vault (env names in the script), staples, and verifies with
  `spctl`/`codesign`. Run on the owner's Mac.
- CI `macos` job currently produces an explicitly UNSIGNED zip for
  inspection only.

### Windows (Microsoft Store / direct installer)
- CI builds release; signs with `signtool` (SHA-256 + timestamp) only
  if `WINDOWS_CERT_BASE64` exists, else artefact is labelled UNSIGNED.
- Installer template: `release/windows/tongcut.iss` (Inno Setup) —
  unsigned until a certificate is bought/issued; SmartScreen warnings
  expected for unsigned direct downloads. Microsoft Store route uses
  MSIX packaging + Store signing (account decision pending).

### Linux (tarball / AppImage / Flatpak)
- CI produces a release tarball + SHA-256. Desktop entry and AppStream
  metadata: `release/linux/au.parmtech.tongcut.desktop`,
  `release/linux/au.parmtech.tongcut.metainfo.xml`. Flatpak manifest
  template: `release/linux/au.parmtech.TongCut.yml` (runtime/build
  details to finalise before any Flathub submission).
- No Linux signing identity exists yet; checksums are the integrity
  story until a GPG/Flathub decision is made.

## Submission gate (all must be true, owner decides)

1. Owner explicitly says submit (per store).
2. Device matrix smoke recorded for that platform (docs/DEVICE_MATRIX.md).
3. Listing copy re-checked against the actual build; privacy policy
   hosted at a stable URL; data-safety/privacy labels match build.
4. Licence notices complete; every bundled asset licence recorded.
5. Signed artefact checksum + commit recorded in release notes.
