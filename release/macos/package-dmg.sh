#!/bin/sh
# TongCut macOS direct-download packaging: sign (Developer ID, hardened
# runtime) -> DMG -> notarize -> staple -> verify. Run on the owner's
# Mac only. Credentials come from the environment / keychain, never the
# repo:
#   TONGCUT_DEVELOPER_ID   e.g. "Developer ID Application: NAME (TEAMID)"
#   ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_PATH   App Store Connect API key
# Usage: package-dmg.sh <path-to-tongcut.app> <version>
set -eu
APP="${1:?path to tongcut.app required}"
VERSION="${2:?version required}"
: "${TONGCUT_DEVELOPER_ID:?set TONGCUT_DEVELOPER_ID}"
: "${ASC_KEY_ID:?set ASC_KEY_ID}"
: "${ASC_ISSUER_ID:?set ASC_ISSUER_ID}"
: "${ASC_KEY_PATH:?set ASC_KEY_PATH (path to .p8 outside repo)}"
# Slice K (9.5) honest arch gate: the macOS app is universal
# (arm64 + x86_64); beauty exists only in the arm64 slice
# (mediapipe_vision ships no macos/x64 library) and is labelled
# unavailable on Intel. Refuse to package anything that is not
# universal, and name the DMG universal so the beauty limit is
# stated in the release notes, not discovered by Intel users.
APP_BIN="$(find "$APP/Contents/MacOS" -type f | head -1)"
[ -n "$APP_BIN" ] || { echo "ERROR: no app executable in $APP" >&2; exit 1; }
ARCHS="$(lipo -archs "$APP_BIN")"
case " $ARCHS " in
  *" arm64 "*) ;;
  *) echo "ERROR: app has no arm64 slice (archs: $ARCHS)" >&2; exit 1 ;;
esac
case " $ARCHS " in
  *" x86_64 "*) ;;
  *) echo "ERROR: app has no x86_64 slice (archs: $ARCHS); universal build required (tools/patch_mediapipe_macos_x64.py + flutter build macos --release)" >&2; exit 1 ;;
esac
echo "Arch gate OK: universal ($ARCHS); beauty unavailable on Intel Macs (labelled in app)."
DMG="TongCut-${VERSION}-universal.dmg"
codesign --force --deep --options runtime --timestamp \
  --sign "$TONGCUT_DEVELOPER_ID" "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"
hdiutil create -volname "TongCut" -srcfolder "$APP" -ov -format UDZO "$DMG"
codesign --force --timestamp --sign "$TONGCUT_DEVELOPER_ID" "$DMG"
xcrun notarytool submit "$DMG" --wait \
  --key "$ASC_KEY_PATH" --key-id "$ASC_KEY_ID" --issuer "$ASC_ISSUER_ID"
xcrun stapler staple "$DMG"
spctl --assess --type open --context context:primary-signature -vv "$DMG"
shasum -a 256 "$DMG"
echo "OK: $DMG signed, notarized, stapled. Upload only on owner go-ahead."
