/// TongCut core: the pure-Dart project model.
///
/// Zero platform dependencies and zero pub dependencies — this package
/// is the testable heart of the editor (blueprint slice S2):
///
/// - **Model:** [Project], [Timeline], [Track] (video / overlay / text /
///   sticker / audio / caption / effect), [Clip], [Transition],
///   [CanvasSettings], [MediaAsset], [TimelineMarker].
/// - **Edits:** split / trim / move / reorder / duplicate / ripple
///   delete / speed / replace-media, all immutable and validated.
/// - **Keyframes:** position / scale / rotation / opacity / volume with
///   linear and eased interpolation ([KeyframeTrack]).
/// - **Undo/redo:** command pattern over immutable snapshots
///   ([EditorSession], [Command] and concrete commands), with
///   coalescing and transactions.
/// - **Format:** versioned `.tongcut` JSON, schema v1, step migrations
///   ([TongcutFormat]).
/// - **Autosave:** snapshot model + debounce policy ([AutosavePolicy]).
/// - **AI hooks:** [AiProvider] interface only; AI itself is Phase 5
///   and [DisabledAiProvider] is the shipped implementation.
/// - **Media depth (slice 11):** link/copy identity, missing-media
///   health, relink validation and folder matching
///   ([evaluateMediaHealth], [validateRelink], [planFolderRelink]).
/// - **Effect plugins (slice 11):** declarative-only plugin API
///   ([EffectPluginRegistry]); no dynamic code loading, ever.
library;

export 'src/ai_provider.dart';
export 'src/autosave.dart';
export 'src/canvas.dart';
export 'src/clip.dart';
export 'src/commands.dart';
export 'src/effect_plugin.dart';
export 'src/format.dart';
export 'src/ids.dart';
export 'src/keyframes.dart';
export 'src/media_link.dart';
export 'src/project.dart';
export 'src/timeline.dart';
export 'src/track.dart';
export 'src/transition.dart';
