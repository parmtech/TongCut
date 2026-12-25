# Salvage inventory (S0, 2026-12-25)

Old Android work is preserved, not blind-merged. Every pre-blueprint branch has an archive tag `archive/<branch>-20261225`; main alpha is tagged `legacy/android-alpha`. Branches are NOT deleted (owner approval required).

| Branch | Head | Archive tag |
|---|---|---|
| agent/A03-overlay-lut-persistence | 33a8fb98 | archive/agent/A03-overlay-lut-persistence-20261225 |
| agent/A05-motion-core | 344a57da | archive/agent/A05-motion-core-20261225 |
| agent/A05-primary-transition-core | efb352ab | archive/agent/A05-primary-transition-core-20261225 |
| agent/A07-colour-luts | c82bd12c | archive/agent/A07-colour-luts-20261225 |
| agent/A07-layer-lut-controls | bd1ee13d | archive/agent/A07-layer-lut-controls-20261225 |
| agent/A08-caption-entrances | 34995567 | archive/agent/A08-caption-entrances-20261225 |
| agent/A09-face-reshape | eb8b9648 | archive/agent/A09-face-reshape-20261225 |
| agent/A09-image-beauty-integration | 1564308e | archive/agent/A09-image-beauty-integration-20261225 |
| agent/A09-video-beauty | a745902f | archive/agent/A09-video-beauty-20261225 |
| agent/A11-image-lut-render | 7f8dc1e8 | archive/agent/A11-image-lut-render-20261225 |
| agent/A11-image-offline-presets | 7863e17a | archive/agent/A11-image-offline-presets-20261225 |
| agent/A11-layer-lut-controls | 4c3f1b74 | archive/agent/A11-layer-lut-controls-20261225 |
| agent/A11-photo-lut-adapter | f271d0b0 | archive/agent/A11-photo-lut-adapter-20261225 |
| agent/A12-video-lut | 58105866 | archive/agent/A12-video-lut-20261225 |
| agent/A13-vfr-pts-indexer | fe145b2c | archive/agent/A13-vfr-pts-indexer-20261225 |
| agent/A15-effects-packs | 3cdc541c | archive/agent/A15-effects-packs-20261225 |
| agent/A15-primary-looks | 2d08c51a | archive/agent/A15-primary-looks-20261225 |
| agent/A15-video-overlay-presets | 052ee04f | archive/agent/A15-video-overlay-presets-20261225 |
| agent/A20-integration | 7ecf33ab | archive/agent/A20-integration-20261225 |
| agent/master | fb175eaa | archive/agent/master-20261225 |
| agent/worker-1 | fb175eaa | archive/agent/worker-1-20261225 |
| agent/worker-2 | fb175eaa | archive/agent/worker-2-20261225 |
| archive/a09-gpu-experiment-20261020 | 805372f6 | archive/archive/a09-gpu-experiment-20261020-20261225 |
| audit/source-recovery-handoff-20261112 | 876de1db | archive/audit/source-recovery-handoff-20261112-20261225 |
| build/current-debug-apk-20261020 | c9943ca5 | archive/build/current-debug-apk-20261020-20261225 |
| codex/p3-primary-transition | 7eb9dd22 | archive/codex/p3-primary-transition-20261225 |
| codex/p5-caption-animations | be1f74b8 | archive/codex/p5-caption-animations-20261225 |
| codex/p5-overlay-lut | ae0ef21b | archive/codex/p5-overlay-lut-20261225 |
| development/capcut-parity | ca57147e | archive/development/capcut-parity-20261225 |
| development/capcut-parity-offline | cde25e3a | archive/development/capcut-parity-offline-20261225 |
| fix/compile-regressions-20261021 | a679be23 | archive/fix/compile-regressions-20261021-20261225 |
| fix/development-qa-20261021 | eee42cb7 | archive/fix/development-qa-20261021-20261225 |
| qa/android-emulator-20261021 | 0ed8473f | archive/qa/android-emulator-20261021-20261225 |

Salvage rule: read old Kotlin for design lessons only; new cross-platform code is written fresh per docs/BLUEPRINT.md. Largest branch: development/capcut-parity-offline (396 ahead, 143 Kotlin files at audit).
