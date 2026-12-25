# Device smoke harness

Synthetic media + checklist automation for honest device runs.
Runbook: `docs/DEVICE_SMOKE.md`. Evidence record:
`docs/DEVICE_MATRIX.md`. Screen-reader pass:
`docs/SCREEN_READER_TRAVERSAL.md`.

| File | What |
|---|---|
| `make_synthetic_media.sh` | FFmpeg lavfi test-pattern clips/photo/tone/SRT + ffprobe-verified manifest. No third-party media. |
| `smoke_checklist.py` | init/set/show/validate/summary/list for one device run (JSON record, 10 lines, evidence enforced, NOT RUN blocks validation). Stdlib Python 3. |
| `test_smoke_checklist.py` | Self-tests (exact tally, exit 1 on failure). Proves harness mechanics only — never a device result. |

CI: `.github/workflows/device-smoke-ci.yml` runs the self-tests and
generates synthetic media on an Ubuntu runner. That is harness
evidence, not device evidence; every DEVICE_MATRIX cell stays
NOT RUN until a validated record from a real device lands.
