# Windows: MSVC toolchain (preferred for TongCut desktop) or MSYS2/clang64 fallback.
# NOT RUN in prep (no MSVC/Windows here). CI: windows runner, pinned VS + Windows SDK.
# FFmpeg MSVC: configure under MSYS2 bash with --toolchain=msvc, deps built with
# MSVC (vcpkg manifest, pinned baseline) into prefix; ship DLLs beside exe (LGPL relink).
# HW: --enable-mediafoundation --enable-encoder=h264_mf,hevc_mf
#     --enable-d3d11va --enable-nvenc (nv-codec-headers) --enable-libvpl (QSV)
#     --enable-amf (AMF headers, MIT) for AMD.
# Sign DLLs+exe (Authenticode), test on clean VM without dev tools.
Write-Error "TODO CI: implement per BUILD_PLAN.md Windows section"; exit 2
