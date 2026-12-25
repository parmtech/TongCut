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
DMG="TongCut-${VERSION}.dmg"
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
