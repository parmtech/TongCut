#!/usr/bin/env bash
# CI proof that a built macOS .app is arm64-only with a working
# arm64 bundled FFmpeg (slice 18, replacing the slice-15 universal
# assertion in verify-universal-macos.sh).
#
# Why arm64-only: mediapipe_vision 0.7.0 ships no macos/x64
# MediaPipe library and its native-assets hook throws for the
# Intel slice of a universal build, so the app is built
# ARCHS=arm64 / EXCLUDED_ARCHS=x86_64
# (apps/tongcut/macos/Runner/Configs/AppInfo.xcconfig). Intel
# Macs no longer launch TongCut. Bundled FFmpeg is still built
# universal (slice 15 recipe unchanged); its x86_64 slice is
# inert in an arm64 app and may be dropped in a follow-up.
#
# Assertions, fail-closed:
# - app executable + every framework Mach-O: arm64 present,
#   x86_64 absent (a stray Intel slice would mean the arch
#   restriction silently stopped applying);
# - bundled ffmpeg/ffprobe + every dylib: arm64 present
#   (x86_64 may also be present while FFmpeg stays universal);
# - bundle manifest/notices present (same contract as
#   verify-desktop-bundle.sh).
#
# Honest scope: arch presence + link shape only. Execution proof
# is verify-desktop-bundle.sh (in-bundle encode, host arch) and
# the headless launch smoke -- both host-arch only in CI.
# NOTE: macOS /bin/bash is 3.2 -- no associative arrays.
set -euo pipefail

APP="${1:?usage: verify-macos-arm64.sh <tongcut.app>}"
[[ -d "$APP/Contents/MacOS" ]] || {
  echo "ERROR: $APP is not a macOS app bundle" >&2; exit 1; }
command -v lipo >/dev/null || { echo "ERROR: lipo not found" >&2; exit 1; }

fail=0
checked=0
# App/framework binaries: exactly arm64, no x86_64.
check_arm64_only() { # $1=file (Mach-O expected)
  local archs
  archs="$(lipo -archs "$1" 2>/dev/null || echo not-mach-o)"
  checked=$((checked + 1))
  case " $archs " in
    *" arm64 "*)
      case " $archs " in
        *" x86_64 "*)
          echo "FAIL: x86_64 slice present in arm64-only app (archs: $archs): $1" >&2
          fail=1; return 0 ;;
      esac
      echo "OK arm64-only ($archs) $1"; return 0 ;;
  esac
  echo "FAIL: no arm64 slice (archs: $archs): $1" >&2
  fail=1
}
# Bundled FFmpeg: arm64 required, x86_64 tolerated (universal
# staging kept from slice 15 until a follow-up drops it).
check_has_arm64() { # $1=file (Mach-O expected)
  local archs
  archs="$(lipo -archs "$1" 2>/dev/null || echo not-mach-o)"
  checked=$((checked + 1))
  case " $archs " in
    *" arm64 "*) echo "OK has arm64 ($archs) $1"; return 0 ;;
  esac
  echo "FAIL: no arm64 slice (archs: $archs): $1" >&2
  fail=1
}

# App executable(s).
for f in "$APP"/Contents/MacOS/*; do
  [[ -f "$f" && ! -L "$f" ]] && check_arm64_only "$f"
done

# Framework binaries: Contents/Frameworks/<Name>.framework/
# Versions/A/<Name> (or <Name> at the framework root). Symlinks
# (Versions/Current, root <Name> -> Versions/Current/<Name>) are
# skipped so each real binary is checked once.
if [[ -d "$APP/Contents/Frameworks" ]]; then
  while IFS= read -r f; do
    check_arm64_only "$f"
  done < <(find "$APP/Contents/Frameworks" -type f \
             ! -name "*.plist" ! -name "*.json" ! -name "*.txt" \
             ! -name "*.md" ! -name "*.nib" ! -name "*.car" \
             ! -name "*.metallib" ! -name "*.png" ! -name "*.icns" \
             | while IFS= read -r candidate; do
                 # Only files lipo recognises as Mach-O.
                 if lipo -archs "$candidate" >/dev/null 2>&1; then
                   echo "$candidate"
                 fi
               done | sort)
fi

# Bundled FFmpeg: programs + every dylib must carry arm64, and
# the bundle manifest/notices must be present (same contract as
# verify-desktop-bundle.sh).
FFDIR="$APP/Contents/Resources/ffmpeg"
for f in "$FFDIR/ffmpeg" "$FFDIR/ffprobe" \
         "$FFDIR/LICENCE_NOTICES.md" "$FFDIR/BUNDLED_FFMPEG.txt" \
         "$FFDIR/tongcut-ffmpeg-build-info.txt"; do
  [[ -f "$f" ]] || { echo "FAIL: bundled file missing: $f" >&2; fail=1; }
done
[[ -f "$FFDIR/ffmpeg" ]] && check_has_arm64 "$FFDIR/ffmpeg"
[[ -f "$FFDIR/ffprobe" ]] && check_has_arm64 "$FFDIR/ffprobe"
shopt -s nullglob
dylibs=("$FFDIR"/lib/*.dylib)
shopt -u nullglob
if [[ ${#dylibs[@]} -eq 0 ]]; then
  echo "FAIL: no bundled dylibs under $FFDIR/lib" >&2
  fail=1
fi
for f in ${dylibs[@]+"${dylibs[@]}"}; do
  [[ -L "$f" ]] || check_has_arm64 "$f"
done
grep -q "archs=" "$FFDIR/tongcut-ffmpeg-build-info.txt" || {
  echo "FAIL: bundled build-info does not record archs" >&2
  fail=1; }

[[ $checked -gt 0 ]] || { echo "ERROR: nothing checked" >&2; exit 1; }
[[ $fail -eq 0 ]] || {
  echo "ERROR: macOS bundle is NOT arm64-clean ($checked Mach-O files checked)" >&2
  exit 1; }
echo "OK arm64 macOS bundle: $checked Mach-O files checked (app/frameworks arm64-only, FFmpeg has arm64)"
echo "note: execution proof is host-arch only (verify-desktop-bundle.sh)"
echo "note: Intel Macs are unsupported (arm64-only app; beauty labelled unavailable on Intel — slice E 9.5)"
