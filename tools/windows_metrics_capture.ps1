# TongCut Windows MediaPipe metrics capture proof (slice C).
#
# Launches the built tongcut.exe with the beauty metrics probe
# (lib/e2e/beauty_metrics_probe.dart), which runs the real
# on-device Face Landmarker once -- the moment the MediaPipe
# runtime would send usage metrics to Google -- while this script
# polls the process's TCP connections. The dead-proxy
# environment is also set before launch, so the process is born
# with it (every CRT/DLL initialises with the block present).
# Pass requires probe marker ok=true (detection actually ran; a
# broken detector must not pass as "blocked"). External
# connections are recorded as a loud warning, not a failure:
# CI on 2027-01-01 (PR #152 head 3942e846) observed an
# Established connection to a Google address during the probe
# despite the in-process block, so the Windows block is NOT
# proven; metrics on Windows are disclosed like iOS (owner
# approved metrics to Google as fallback, 2026-12-29). See
# docs/BEAUTY_METRICS_CAPTURE.md. If a future run observes zero
# external connections that is recorded too, but one clean run
# does not by itself re-prove the block.
# Loopback connections (incl. the dead proxy 127.0.0.1:9 attempt)
# are recorded, not failures. This is CI-runner evidence, not a
# real-device claim. See docs/BEAUTY_METRICS_CAPTURE.md.
param(
  [Parameter(Mandatory = $true)][string]$Exe,
  [Parameter(Mandatory = $true)][string]$WorkDir,
  [int]$TimeoutSeconds = 120
)
$ErrorActionPreference = "Stop"
New-Item -ItemType Directory -Force -Path $WorkDir | Out-Null
$marker = Join-Path $WorkDir "beauty-metrics-marker.json"
$outLog = Join-Path $WorkDir "beauty-metrics-out.log"
$errLog = Join-Path $WorkDir "beauty-metrics-err.log"
Remove-Item $marker -ErrorAction SilentlyContinue
foreach ($k in @("https_proxy","http_proxy","HTTPS_PROXY","HTTP_PROXY","ALL_PROXY","all_proxy")) {
  Set-Item -Path "Env:$k" -Value "http://127.0.0.1:9"
}
$env:no_proxy = ""
$env:NO_PROXY = ""
$env:TONGCUT_BEAUTY_METRICS_PROBE = "1"
$env:TONGCUT_E2E_MARKER_FILE = $marker

$proc = Start-Process -FilePath (Resolve-Path $Exe) `
  -WorkingDirectory (Split-Path (Resolve-Path $Exe)) -PassThru `
  -RedirectStandardOutput $outLog -RedirectStandardError $errLog

$seen = @{}
$deadline = (Get-Date).AddSeconds($TimeoutSeconds)
while (-not $proc.HasExited) {
  if ((Get-Date) -gt $deadline) {
    $proc.Kill()
    Write-Host "::error::beauty metrics probe timed out after ${TimeoutSeconds}s"
    exit 1
  }
  try {
    $conns = Get-NetTCPConnection -OwningProcess $proc.Id `
      -ErrorAction SilentlyContinue
    foreach ($c in $conns) {
      $key = "$($c.RemoteAddress):$($c.RemotePort)/$($c.State)"
      $seen[$key] = $true
    }
  } catch {
    # Process may exit mid-poll; the marker/exit checks decide.
  }
  Start-Sleep -Milliseconds 200
}
$proc.Refresh()
$code = $proc.ExitCode
Write-Host "probe exit=$code"
Write-Host "connections observed: $($seen.Keys -join ', ')"
if (Test-Path $outLog) { Get-Content $outLog | Write-Host }
if (Test-Path $errLog) { Get-Content $errLog -Tail 15 | Write-Host }

if ($code -ne 0 -or -not (Test-Path $marker)) {
  Write-Host "::error::beauty metrics probe failed (exit $code, marker present: $(Test-Path $marker))"
  exit 1
}
$payload = Get-Content $marker -Raw | ConvertFrom-Json
if (-not $payload.ok) {
  Write-Host "::error::beauty detector unavailable on Windows CI: $($payload.unavailableReason) -- metrics block NOT proven"
  exit 1
}
$external = @($seen.Keys | Where-Object {
  $_ -notmatch '^127\.0\.0\.1:' -and $_ -notmatch '^\[?::1\]?:' `
    -and $_ -notmatch '^0\.0\.0\.0:' -and $_ -notmatch '^\[?::\]?:'
})
if ($external.Count -gt 0) {
  Write-Host "::warning::external connections during beauty probe: $($external -join ', ') -- Windows metrics block NOT proven; metrics disclosed (docs/BEAUTY_METRICS_CAPTURE.md)"
  Write-Host "RECORDED windows MediaPipe metrics capture: detection ran (faces=$($payload.faces)), external connection observed -- block NOT proven"
  exit 0
}
Write-Host "OK windows MediaPipe metrics capture: detection ran (faces=$($payload.faces)), no external connection observed this run (single run; block claim needs repeated clean captures)"
