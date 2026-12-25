# Google Play Data safety — draft answers (verify against build)

- Does the app collect or share user data? **No** (offline-first; no
  account, no analytics/ads SDKs in the intended release build).
- Data types collected: none. Shared: none.
- Security practices: data is processed on-device; no data leaves the
  device for editing/beauty/export. Deletion: uninstalling removes app
  data; exports remain where the user saved them.
- If opt-in diagnostics ever ship, this form and PRIVACY.md must be
  updated first and the diagnostics declared here.
- Privacy policy URL: [OWNER TO HOST — stable HTTPS URL]
- Category: Video Players & Editors. Content rating: answer the
  questionnaire for user-generated media, no bundled unlicensed music.
- Target API level: meet Play's current requirement at submission time
  (check then; it rises yearly). 64-bit native libraries: yes.
