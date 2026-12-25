# Third-party notices — TongCut <VERSION> (TEMPLATE, fill per release)

> Fill every <…>, attach full licence texts in `licenses/`, ship in-app
> (Settings → About → Open-source licences) and beside desktop binaries.
> Counsel to review before first release. Do not ship with placeholders.

## FFmpeg
TongCut uses FFmpeg <9.1> libraries (libavcodec, libavformat, libavfilter,
libavutil, libswscale, libswresample), licensed under the GNU Lesser General
Public License v2.1 or later. FFmpeg is a trademark of Fabrice Bellard.
Build configuration: <paste exact configure line; must contain
--disable-gpl --disable-nonfree --disable-version3>.
Corresponding source: <URL to exact FFmpeg source + TongCut patches + build
scripts, kept available ≥3 years>. FFmpeg libraries are dynamically linked /
shipped as replaceable shared libraries/frameworks; you may replace them with
a compatible modified version <instructions per platform>.

## Other components (one row per shipped dep; delete unused)
| Component | Version | Licence | Source |
|---|---|---|---|
| libopus | <pin> | BSD-3-Clause | <url> |
| LAME (libmp3lame) | <pin> | LGPL-2.0-or-later | <url> |
| libvpx | <pin> | BSD-3-Clause | <url> |
| OpenH264 | <pin> | BSD-2-Clause | <url> |
| libass | <pin> | ISC | <url> |
| FreeType | <pin> | FTL / GPLv2 (FTL chosen) | <url> |
| FriBidi | <pin> | LGPL-2.1-or-later | <url> |
| HarfBuzz | <pin> | MIT | <url> |
| libwebp | <pin> | BSD-3-Clause | <url> |
| zlib | <pin> | zlib | <url> |
| Kvazaar (if shipped) | <pin> | BSD-3-Clause | <url> |
| nv-codec-headers / libvpl / AMF headers (if shipped) | <pin> | MIT | <url> |

## Explicitly not included
No GPL components (no libx264/libx265/libxvid/libvidstab/librubberband/frei0r),
no nonfree components (no libfdk-aac). <Confirm against final artifact scan.>

## Codec patents
H.264/HEVC/AAC patent licensing is separate from the copyright licences above:
<owner/counsel position + pool licence references>.
