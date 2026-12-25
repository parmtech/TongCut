# Windows entry point (I3): delegates to build-windows.sh under MSYS2
# bash so there is ONE Windows configure definition, not two drifting
# copies. Requires MSYS2 (MSYS2_ROOT, default C:\msys64) + VS Build
# Tools for the MSVC toolchain. NOT RUN on Linux prep host.
param(
  [switch]$DryRun,
  [switch]$WithPrograms,
  [string]$Deps = ""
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
& $bash -lc ('"$@"' ) bash @argsList
exit $LASTEXITCODE
