# Workflow

- Never push direct to main. Every slice: branch `slice/<name>`, PR, CI green, tests, then merge.
- Feature done = test + evidence, not source alone. Preview must equal export (same render graph).
- Own code/assets only; CapCut-inspired UX, no CapCut code/assets/branding.
- AI features skipped for now; keep AiProvider hooks.
- iOS builds need Mac + Apple Developer account; never fake iOS evidence.
- Exact test tallies in every PR; disclose NOT RUN.
