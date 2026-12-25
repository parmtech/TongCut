/// Before/after comparison state (S15).
library;

/// How the preview compares original vs edited.
enum BeforeAfterMode {
  /// Show the edited result only.
  edited,

  /// Show the original only (e.g. press-and-hold).
  original,

  /// Split view: original on one side of [BeforeAfterState.splitPosition].
  split,
}

/// Immutable comparison state; the UI holds one and replaces it.
class BeforeAfterState {
  const BeforeAfterState({
    this.mode = BeforeAfterMode.edited,
    this.splitPosition = 0.5,
  }) : assert(splitPosition >= 0 && splitPosition <= 1);

  final BeforeAfterMode mode;

  /// Split divider position, 0.0 = left/top edge, 1.0 = right/bottom.
  final double splitPosition;

  /// Value for the `uBeforeAfterMix` uniform in non-split modes.
  /// In split mode the shader mixes per-pixel by [splitPosition], so
  /// this returns 1.0 and the divider uniform carries the split.
  double get mix => switch (mode) {
        BeforeAfterMode.edited => 1.0,
        BeforeAfterMode.original => 0.0,
        BeforeAfterMode.split => 1.0,
      };

  BeforeAfterState holdOriginal() => BeforeAfterState(
      mode: BeforeAfterMode.original, splitPosition: splitPosition);

  BeforeAfterState releaseHold() => BeforeAfterState(
      mode: BeforeAfterMode.edited, splitPosition: splitPosition);

  BeforeAfterState withSplit(double position) {
    if (position.isNaN || position < 0 || position > 1) {
      throw ArgumentError.value(position, 'position', 'must be 0.0..1.0');
    }
    return BeforeAfterState(
        mode: BeforeAfterMode.split, splitPosition: position);
  }

  BeforeAfterState toggleSplit() => mode == BeforeAfterMode.split
      ? releaseHold()
      : BeforeAfterState(
          mode: BeforeAfterMode.split, splitPosition: splitPosition);

  @override
  bool operator ==(Object other) =>
      other is BeforeAfterState &&
      mode == other.mode &&
      splitPosition == other.splitPosition;

  @override
  int get hashCode => Object.hash(mode, splitPosition);
}
