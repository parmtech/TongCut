# Windows entry point (J3): delegates to build-windows.sh under MSYS2
# UCRT64 bash so there is ONE Windows configure definition, not two
# drifting copies. Requires MSYS2 (MSYS2_ROOT, default C:\msys64) with
# the UCRT64 toolchain + deps packages listed in
# .github/workflows/ffmpeg-ci.yml (windows-lgpl-build job), plus
# build-deps-pinned.sh output in TC_DEPS_PREFIX for kvazaar/NVENC/QSV.
param(
  [switch]$DryRun,
  [switch]$WithPrograms,
  [string]$Deps = "",
  [string]$DepsPrefix = ""
)
$ErrorActionPreference = "Stop"
$msys2 = if ($env:MSYS2_ROOT) { $env:MSYS2_ROOT } else { "C:\msys64" }
$bash = Join-Path $msys2 "usr\bin\bash.exe"
if (-not (Test-Path $bash)) {
  throw "MSYS2 bash not found at $bash (set MSYS2_ROOT)"
}
$script = Join-Path $PSScriptRoot "build-windows.sh"
$argsList = @($script)
if ($DryRun) { $argsList += "--dry-run" }
if ($WithPrograms) { $argsList += "--with-programs" }
if ($Deps) { $argsList += @("--deps", $Deps) }
if ($DepsPrefix) { $argsList += @("--deps-prefix", $DepsPrefix) }
$env:MSYSTEM = "UCRT64"
& $bash -lc ('"$@"') bash @argsList
exit $LASTEXITCODE
