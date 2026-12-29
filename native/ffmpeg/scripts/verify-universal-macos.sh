#!/usr/bin/env bash
# CI proof that a built macOS .app is universal (slice 15,
# blueprint 9.5): EVERY Mach-O that ships in the bundle -- the app
# executable, every framework binary, and the bundled
# ffmpeg/ffprobe + their dylibs -- must contain BOTH arm64 and
# x86_64 slices (lipo -archs), or this fails closed naming the
# single-arch file. A universal app linking a single-arch bundled
# dylib would crash on the other arch; that must never ship
# silently.
#
# Usage: verify-universal-macos.sh <path-to-tongcut.app>
#
# Honest scope: arch presence + link shape only. Execution proof
# is verify-desktop-bundle.sh (in-bundle encode, host arch) and
# the headless launch smoke -- both host-arch only in CI. The
# non-host slice is NOT executed in CI (no runner of that arch).
# NOTE: macOS /bin/bash is 3.2 -- no associative arrays.
set -euo pipefail

APP="${1:?usage: verify-universal-macos.sh <tongcut.app>}"
[[ -d "$APP/Contents/MacOS" ]] || {
  echo "ERROR: $APP is not a macOS app bundle" >&2; exit 1; }
command -v lipo >/dev/null || { echo "ERROR: lipo not found" >&2; exit 1; }

fail=0
checked=0
check_file() { # $1=file (Mach-O expected)
  local archs
  archs="$(lipo -archs "$1" 2>/dev/null || echo not-mach-o)"
  checked=$((checked + 1))
  case " $archs " in
    *" arm64 "*)
      case " $archs " in
        *" x86_64 "*) echo "OK universal ($archs) $1"; return 0 ;;
      esac
      ;;
  esac
  echo "FAIL: not universal (archs: $archs): $1" >&2
  fail=1
}

# App executable(s).
for f in "$APP"/Contents/MacOS/*; do
  [[ -f "$f" && ! -L "$f" ]] && check_file "$f"
done

# Framework binaries: Contents/Frameworks/<Name>.framework/
# Versions/A/<Name> (or <Name> at the framework root). Symlinks
# (Versions/Current, root <Name> -> Versions/Current/<Name>) are
# skipped so each real binary is checked once.
if [[ -d "$APP/Contents/Frameworks" ]]; then
  while IFS= read -r f; do
    check_file "$f"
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

# Bundled FFmpeg: programs + every dylib must be universal, and
# the bundle manifest/notices must be present (same contract as
# verify-desktop-bundle.sh).
FFDIR="$APP/Contents/Resources/ffmpeg"
for f in "$FFDIR/ffmpeg" "$FFDIR/ffprobe" \
         "$FFDIR/LICENCE_NOTICES.md" "$FFDIR/BUNDLED_FFMPEG.txt" \
         "$FFDIR/tongcut-ffmpeg-build-info.txt"; do
  [[ -f "$f" ]] || { echo "FAIL: bundled file missing: $f" >&2; fail=1; }
done
[[ -f "$FFDIR/ffmpeg" ]] && check_file "$FFDIR/ffmpeg"
[[ -f "$FFDIR/ffprobe" ]] && check_file "$FFDIR/ffprobe"
shopt -s nullglob
dylibs=("$FFDIR"/lib/*.dylib)
shopt -u nullglob
if [[ ${#dylibs[@]} -eq 0 ]]; then
  echo "FAIL: no bundled dylibs under $FFDIR/lib" >&2
  fail=1
fi
for f in ${dylibs[@]+"${dylibs[@]}"}; do
  [[ -L "$f" ]] || check_file "$f"
done
grep -q "archs=arm64 x86_64" "$FFDIR/tongcut-ffmpeg-build-info.txt" || {
  echo "FAIL: bundled build-info does not record universal archs" >&2
  fail=1; }

[[ $checked -gt 0 ]] || { echo "ERROR: nothing checked" >&2; exit 1; }
[[ $fail -eq 0 ]] || {
  echo "ERROR: macOS bundle is NOT universal ($checked Mach-O files checked)" >&2
  exit 1; }
echo "OK universal macOS bundle: $checked Mach-O files, all arm64+x86_64"
echo "note: execution proof is host-arch only (verify-desktop-bundle.sh)"
