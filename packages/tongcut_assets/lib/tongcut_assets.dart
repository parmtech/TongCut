/// TongCut starter assets + proxy editing (worker K4).
///
/// Own assets only: every template, transition, filter preset,
/// sticker, music loop and LUT in `assets/starter` is generated
/// programmatically in-house by `generate_assets.py` and recorded in
/// `assets/starter/manifest.json` with a full licence record. No
/// third-party or other-editor asset is used.
///
/// Proxy rule (blueprint): preview may use a low-resolution proxy so
/// low-end devices stay smooth; export always uses the original
/// full-resolution source. [SourceSelector] enforces that split.
library;

export 'src/library_index.dart';
export 'src/manifest.dart';
export 'src/perf.dart';
export 'src/presets.dart';
export 'src/proxy.dart';
export 'src/sha256.dart';
