# TongCut — Licences and Asset Records

Status: working policy + record template. No signed build exists yet; the
notices below must be complete and shipped in-app (Settings → Open-source
licences / About) before any store submission.

## App licence

TongCut's own source code is licensed under the MIT License, as in the
repository `LICENSE` file. Copyright holder and year as stated there.
Third-party components keep their own licences; MIT for our code does not
relicense them.

## FFmpeg — LGPL configuration (decision)

- TongCut uses FFmpeg for media decode/encode/export, built in an LGPL
  configuration: do NOT enable `--enable-gpl` or `--enable-nonfree`, and
  do not link GPL-only libraries (e.g. libx264/libx265 in GPL builds)
  unless a separate, recorded licence decision is made by the owner.
  Rationale: keep the app's licence position clean and store-safe.
- Record for every shipped FFmpeg build: version/tag, source origin,
  full configure flags, patches applied, per-platform build script,
  and artefact checksum. Pin the version; upgrading FFmpeg is a
  deliberate change with export regression tests, not a drive-by bump.
- LGPL obligations when distributing binaries that link FFmpeg:
  - Ship the LGPL licence text and FFmpeg copyright notices in-app and
    with desktop downloads.
  - Provide the corresponding FFmpeg source (or a valid written offer /
    link to the exact source + build scripts) for the version shipped.
  - Dynamic linking preferred; if static linking is used on any platform,
    provide relinkable object files / build instructions as the LGPL
    requires for that platform, and record the approach here before
    release. Get this checked before first submission — do not assume.
  - Do not add terms that restrict users' LGPL rights in the FFmpeg parts.
- Encoder availability consequence: without GPL encoders, use
  platform/hardware encoders and LGPL-compatible encoders available in
  the pinned build; document per-platform export codec support honestly
  in release notes. Never advertise a codec the shipped build cannot
  encode.

## Other third-party code

- Flutter/Dart packages: each package's licence (commonly BSD/MIT/Apache)
  recorded via `pubspec.lock` + generated licence page; review new
  dependencies for copyleft (GPL/AGPL) before adding — default answer is
  no copyleft dependencies without an owner decision recorded here.
- Native libraries / models (e.g. on-device face-landmark or beauty
  models): only permissively licensed (MIT/BSD/Apache-2.0 or equivalent)
  models/weights may ship; record model name, version, source, licence,
  and any attribution requirement. No model with non-commercial or
  unclear terms.
- Keep a generated `THIRD_PARTY_NOTICES` (or in-app equivalent) in sync
  with the lockfiles at every release.

## Fonts — OFL

- Bundle only fonts under the SIL Open Font License (OFL) or similarly
  permissive terms that allow embedding/redistribution in an app.
- Ship each font's OFL text + copyright notice with the app; do not sell
  fonts standalone; respect Reserved Font Names (do not rename a modified
  font to a reserved name).
- Record every bundled font in the asset register below (family, version,
  source, licence file path).

## Assets — music, stickers, templates, LUTs, effects, sample media

Rule: no asset ships without a licence record. "Found online", "free
download", or another editor's bundled asset is not a licence. In
particular, no assets, templates, sounds, fonts, or UI artwork from any
other commercial video editor may be copied into TongCut.

Acceptable sources, in order of preference:
1. Created by us (record creator + date; owned outright).
2. Public domain / CC0 (record source + evidence link + date captured).
3. Licensed stock/asset packs whose terms allow in-app redistribution to
   end users and use in exported videos (record licence tier, seat/scope,
   receipt/invoice reference, expiry/renewal if any).
4. Commissioned work with written assignment/licence (record agreement
   reference).

Watch for: music licences that allow listening but not redistribution or
sync in user exports; "free for personal use" fonts/stickers; template
licences that forbid use in a competing editor product. If terms are
ambiguous, the asset does not ship.

## Asset licence record template

Copy one block per asset (or one row per asset in a CSV register kept
beside this file). Every field required; `UNKNOWN` means not shippable.

```markdown
### <asset-id> — <name>
- Type: font | music | sfx | sticker | template | lut | effect | icon | sample-media | model | other
- File(s) in repo/app: <paths>
- Creator / rights holder: <name>
- Source: <URL or "created in-house" or vendor + order reference>
- Licence: <MIT / OFL-1.1 / CC0 / vendor licence name + tier>
- Licence text location: <path in repo or URL + date captured>
- Redistribution in app allowed: yes/no + basis
- Use in user exports allowed: yes/no + basis
- Attribution required: <exact attribution text, or "none">
- Commercial use allowed: yes/no
- Expiry / renewal: <date or "perpetual">
- Added by / date: <name, YYYY-MM-DD>
- Notes: <restrictions, territory, seat limits, etc.>
```

CSV alternative header:

```csv
asset_id,name,type,files,creator,source,licence,licence_text,redistribute,export_use,attribution,commercial,expiry,added_by,date,notes
```

## Release gate

- [ ] `LICENSE` (MIT) present and correct.
- [ ] FFmpeg pin, configure flags, source offer/link, LGPL text in-app.
- [ ] Third-party notices generated from actual lockfiles, reviewed.
- [ ] Every bundled font/asset/model has a complete record above.
- [ ] No `UNKNOWN` licence fields in shipped assets.
- [ ] Store metadata/screenshots use only recorded assets.
