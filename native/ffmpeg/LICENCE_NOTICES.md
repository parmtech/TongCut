# Third-party notices — TongCut (FFmpeg components, I3)

Ship in-app (Settings → About → Open-source licences) and beside desktop
binaries. Per-release: fill versions from the build artifact's
`tongcut-ffmpeg-build-info.txt` + `DEPS_PIN.txt`, attach full licence
texts, and have counsel review before first release. Do not ship a
build whose components differ from this list without updating it.

## FFmpeg 9.1
TongCut uses FFmpeg 9.1 libraries (libavcodec, libavformat, libavfilter,
libavutil, libswscale, libswresample), licensed under the GNU Lesser
General Public License v2.1 or later. FFmpeg is a trademark of Fabrice
Bellard. Build configuration (exact line recorded per artifact) contains
`--disable-gpl --disable-nonfree --disable-version3 --disable-autodetect`:
no GPL, nonfree or version3 components are included. Corresponding
source: the pinned `ffmpeg-9.1.tar.xz` (SHA-256 in `VERSION_PIN.txt`)
plus TongCut's build scripts in `native/ffmpeg/`, kept available for at
least 3 years from distribution. FFmpeg libraries are dynamically
linked / shipped as replaceable shared libraries or frameworks; users
may replace them with a compatible modified version (per-platform
instructions to be included with each release).

## Other components (only those in the shipped build)
| Component | Licence | Used for |
|---|---|---|
| OpenH264 | BSD-2-Clause | H.264 software encode fallback |
| Kvazaar | BSD-3-Clause | H.265 software encode fallback |
| libvpx | BSD-3-Clause | VP9 encode/decode |
| SVT-AV1 | BSD-3-Clause + patent grant | AV1 encode |
| libaom (only if enabled) | BSD-2-Clause | AV1 encode alternative |
| dav1d | BSD-2-Clause | AV1 software decode |
| Opus (libopus) | BSD-3-Clause | WebM audio |
| LAME (libmp3lame) | LGPL-2.0-or-later | MP3 encode |
| libass | ISC | subtitle rendering |
| FreeType | FreeType License (FTL) | text rendering |
| FriBidi | LGPL-2.1-or-later | bidi text |
| HarfBuzz | MIT | text shaping |
| Fontconfig (where libass needs it) | MIT-style | font discovery |
| libwebp / libsharpyuv | BSD-3-Clause | WebP |
| zlib | zlib licence | compression |
| libc++ (Android NDK runtime, staged as libc++_shared.so) | Apache-2.0 WITH LLVM-exception | C++ runtime for bundled deps on Android |
| nv-codec-headers / libvpl / AMF headers (opt-in HW) | MIT | NVENC / QSV / AMF |
| libva / libdrm (Linux VAAPI) | MIT/X11 | VAAPI |

## Bundled fonts (OFL-1.1)
Noto Sans, Noto Sans Gurmukhi and Noto Sans Devanagari (Noto Project
Authors) and Bebas Neue (Dharma Type), all SIL Open Font License
1.1, ship in the app under `assets/fonts/` with their full licence
texts in `assets/fonts/licenses/` (record + SHA-256 in
`assets/fonts/FONT_PACK.md`). Reserved Font Names apply.

## Explicitly not included
No GPL components (no libx264, libx265, libxvid, libvidstab,
librubberband, frei0r, libdvdread/nav, libcdio), no nonfree components
(no libfdk-aac, no OpenSSL/GnuTLS with FFmpeg). Enforced by
`scripts/check-no-gpl.sh` in CI on every build.

## Codec patents
H.264/HEVC/AAC patent licensing is separate from the copyright licences
above and is an owner/counsel item to resolve before commercial release.
