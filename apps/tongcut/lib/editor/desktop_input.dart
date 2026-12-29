import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/gestures.dart'
    show PointerEvent, PointerHoverEvent, kSecondaryButton;
import 'package:flutter/services.dart' show LogicalKeyboardKey, MethodChannel;
import 'package:material_ui/material_ui.dart';

import '../design/tokens.dart';
import '../l10n/app_locale.dart';

/// Desktop / tablet input (slice 8, blueprint §6, tally 1.14/1.15):
/// keyboard shortcuts, drag-drop import/timeline, native + in-app
/// menus, inspector/media-bin panels and stylus/Pencil pointer
/// handling. Own code; every shortcut/menu entry drives the same
/// editor actions as the touch UI (no parallel model).
///
/// Decisions recorded (standing "do what seems right"):
/// - Ctrl and Cmd (meta) variants are both bound, so the same
///   catalogue works on Windows/Linux/Android tablets and on
///   macOS/iPad hardware keyboards.
/// - OS file drag-drop is an own method channel
///   (`au.parmtech.tongcut/file_drop`) with a thin native receiver
///   per platform — no third-party drop package, no new dependency.
///   Dropped paths go through the exact probe/validate/import path
///   as picked files; refusals are reported, never silent.
/// - Stylus pressure below [StylusPointerInfo.finePressureThreshold]
///   is a fine-trim mode on the timeline (delta scaled down);
///   hover shows the would-be playhead; a touch pointer that lands
///   while a stylus is down is palm-rejected. Hardware Pencil/
///   stylus behaviour itself is NOT RUN (device layer).

/// Every editor action reachable from keyboard and menus.
enum EditorActionId {
  undo,
  redo,
  split,
  deleteClip,
  rippleDelete,
  duplicate,
  playPause,
  seekBack,
  seekForward,
  frameBack,
  frameForward,
  seekStart,
  seekEnd,
  zoomIn,
  zoomOut,
  zoomReset,
  importMedia,
  exportMedia,
  saveTemplate,
  addMarker,
  previousMarker,
  nextMarker,
  previousClip,
  nextClip,
  shortcutsHelp,
}

/// One catalogue row: label + the activators bound to it + the
/// human-readable shortcut shown in menus and the help dialog.
class EditorShortcut {
  const EditorShortcut(this.id, this.label, this.display, this.activators);

  final EditorActionId id;
  final String label;

  /// Display form, e.g. `Ctrl/Cmd+Z`. Menus/help show this.
  final String display;
  final List<ShortcutActivator> activators;
}

SingleActivator _key(
  LogicalKeyboardKey key, {
  bool control = false,
  bool meta = false,
  bool shift = false,
  bool alt = false,
}) =>
    SingleActivator(key, control: control, meta: meta, shift: shift, alt: alt);

/// Ctrl+key and Cmd+key variants of one binding.
List<ShortcutActivator> _mod(LogicalKeyboardKey key, {bool shift = false}) => [
  _key(key, control: true, shift: shift),
  _key(key, meta: true, shift: shift),
];

/// The shortcut catalogue. Order is the help-dialog order.
final List<EditorShortcut> editorShortcuts = [
  EditorShortcut(
    EditorActionId.undo,
    'Undo',
    'Ctrl/Cmd+Z',
    _mod(LogicalKeyboardKey.keyZ),
  ),
  EditorShortcut(EditorActionId.redo, 'Redo', 'Ctrl/Cmd+Shift+Z', [
    ..._mod(LogicalKeyboardKey.keyZ, shift: true),
    ..._mod(LogicalKeyboardKey.keyY),
  ]),
  EditorShortcut(
    EditorActionId.importMedia,
    'Import media',
    'Ctrl/Cmd+O',
    _mod(LogicalKeyboardKey.keyO),
  ),
  EditorShortcut(
    EditorActionId.saveTemplate,
    'Save as template',
    'Ctrl/Cmd+S',
    _mod(LogicalKeyboardKey.keyS),
  ),
  EditorShortcut(
    EditorActionId.exportMedia,
    'Export',
    'Ctrl/Cmd+E',
    _mod(LogicalKeyboardKey.keyE),
  ),
  EditorShortcut(EditorActionId.playPause, 'Play / pause', 'Space or K', [
    _key(LogicalKeyboardKey.space),
    _key(LogicalKeyboardKey.keyK),
  ]),
  EditorShortcut(EditorActionId.seekBack, 'Seek back 5s', 'J', [
    _key(LogicalKeyboardKey.keyJ),
  ]),
  EditorShortcut(EditorActionId.seekForward, 'Seek forward 5s', 'L', [
    _key(LogicalKeyboardKey.keyL),
  ]),
  EditorShortcut(EditorActionId.frameBack, 'One frame back', '←', [
    _key(LogicalKeyboardKey.arrowLeft),
  ]),
  EditorShortcut(EditorActionId.frameForward, 'One frame forward', '→', [
    _key(LogicalKeyboardKey.arrowRight),
  ]),
  EditorShortcut(EditorActionId.seekStart, 'Go to start', 'Home', [
    _key(LogicalKeyboardKey.home),
  ]),
  EditorShortcut(EditorActionId.seekEnd, 'Go to end', 'End', [
    _key(LogicalKeyboardKey.end),
  ]),
  EditorShortcut(EditorActionId.split, 'Split at playhead', 'S', [
    _key(LogicalKeyboardKey.keyS),
  ]),
  EditorShortcut(
    EditorActionId.duplicate,
    'Duplicate clip',
    'Ctrl/Cmd+D',
    _mod(LogicalKeyboardKey.keyD),
  ),
  EditorShortcut(EditorActionId.deleteClip, 'Delete clip', 'Delete', [
    _key(LogicalKeyboardKey.delete),
    _key(LogicalKeyboardKey.backspace),
  ]),
  EditorShortcut(
    EditorActionId.rippleDelete,
    'Ripple delete clip',
    'Shift+Delete',
    [
      _key(LogicalKeyboardKey.delete, shift: true),
      _key(LogicalKeyboardKey.backspace, shift: true),
    ],
  ),
  EditorShortcut(EditorActionId.addMarker, 'Add marker at playhead', 'M', [
    _key(LogicalKeyboardKey.keyM),
  ]),
  EditorShortcut(EditorActionId.previousMarker, 'Previous marker', '[', [
    _key(LogicalKeyboardKey.bracketLeft),
  ]),
  EditorShortcut(EditorActionId.nextMarker, 'Next marker', ']', [
    _key(LogicalKeyboardKey.bracketRight),
  ]),
  EditorShortcut(EditorActionId.previousClip, 'Select previous clip', '↑', [
    _key(LogicalKeyboardKey.arrowUp),
  ]),
  EditorShortcut(EditorActionId.nextClip, 'Select next clip', '↓', [
    _key(LogicalKeyboardKey.arrowDown),
  ]),
  EditorShortcut(EditorActionId.zoomIn, 'Zoom timeline in', '+', [
    _key(LogicalKeyboardKey.equal),
    _key(LogicalKeyboardKey.numpadAdd),
    ..._mod(LogicalKeyboardKey.equal),
  ]),
  EditorShortcut(EditorActionId.zoomOut, 'Zoom timeline out', '-', [
    _key(LogicalKeyboardKey.minus),
    _key(LogicalKeyboardKey.numpadSubtract),
    ..._mod(LogicalKeyboardKey.minus),
  ]),
  EditorShortcut(
    EditorActionId.zoomReset,
    'Reset timeline zoom',
    'Ctrl/Cmd+0',
    _mod(LogicalKeyboardKey.digit0),
  ),
  EditorShortcut(EditorActionId.shortcutsHelp, 'Keyboard shortcuts', '?', [
    _key(LogicalKeyboardKey.slash, shift: true),
    ..._mod(LogicalKeyboardKey.slash),
  ]),
];

EditorShortcut shortcutFor(EditorActionId id) =>
    editorShortcuts.firstWhere((s) => s.id == id);

/// Intent carrying one [EditorActionId] through Shortcuts/Actions.
class EditorActionIntent extends Intent {
  const EditorActionIntent(this.id);
  final EditorActionId id;
}

/// Wraps the editor in the shortcut map. The [Focus] is autofocused
/// so shortcuts work without a first tap; text fields keep their
/// own keys because the focused EditableText handles characters
/// (and its own Ctrl+Z) before the event bubbles to this map, and
/// dialogs live in a different route entirely.
class EditorShortcuts extends StatelessWidget {
  const EditorShortcuts({
    super.key,
    required this.onAction,
    required this.child,
  });

  final void Function(EditorActionId id) onAction;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Shortcuts(
      shortcuts: {
        for (final shortcut in editorShortcuts)
          for (final activator in shortcut.activators)
            activator: EditorActionIntent(shortcut.id),
      },
      child: Actions(
        actions: {
          EditorActionIntent: CallbackAction<EditorActionIntent>(
            onInvoke: (intent) {
              onAction(intent.id);
              return null;
            },
          ),
        },
        child: Focus(
          key: const Key('editor-shortcut-focus'),
          autofocus: true,
          child: child,
        ),
      ),
    );
  }
}

/// Help dialog listing the whole catalogue (menu + `?` key).
Future<void> showShortcutsHelp(BuildContext context) {
  return showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      key: const Key('shortcuts-help-dialog'),
      title: Text(context.t('Keyboard shortcuts')),
      content: SizedBox(
        width: 420,
        child: ListView(
          shrinkWrap: true,
          children: [
            for (final shortcut in editorShortcuts)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        context.tKnown(shortcut.label),
                        style: TcType.body,
                      ),
                    ),
                    Text(
                      shortcut.display,
                      key: Key('shortcut-${shortcut.id.name}'),
                      style: TcType.bodySecondary,
                    ),
                  ],
                ),
              ),
            const SizedBox(height: TcSpacing.sm),
            Text(
              context.t(
                'Drag media files from your file manager onto the editor to import them, or drag a media-bin item onto the timeline to place it. With a stylus or Pencil, hover shows the playhead position and a light-pressure drag trims finely.',
              ),
              style: TcType.caption,
            ),
          ],
        ),
      ),
      actions: [
        FilledButton(
          key: const Key('shortcuts-help-close'),
          onPressed: () => Navigator.of(context).pop(),
          child: Text(context.t('Done')),
        ),
      ],
    ),
  );
}

/// Drag payload for an in-app media-bin drag onto the timeline.
class BinDragData {
  const BinDragData(this.mediaId);
  final String mediaId;
}

/// Stylus/Pencil facts extracted from one pointer event.
class StylusPointerInfo {
  const StylusPointerInfo({
    required this.kind,
    required this.pressure,
    required this.tilt,
    required this.orientation,
    required this.barrelButtonDown,
  });

  factory StylusPointerInfo.fromEvent(PointerEvent event) {
    final range = event.pressureMax - event.pressureMin;
    final pressure = range <= 0
        ? 1.0
        : ((event.pressure - event.pressureMin) / range).clamp(0.0, 1.0);
    return StylusPointerInfo(
      kind: event.kind,
      pressure: pressure.toDouble(),
      tilt: event.tilt,
      orientation: event.orientation,
      // Apple Pencil / S Pen barrel (side) button arrives as the
      // secondary button on stylus pointers.
      barrelButtonDown:
          event.kind == PointerDeviceKind.stylus &&
          (event.buttons & kSecondaryButton) != 0,
    );
  }

  final PointerDeviceKind kind;

  /// Normalised pressure 0..1 (1 when the device reports no range).
  final double pressure;
  final double tilt;
  final double orientation;
  final bool barrelButtonDown;

  bool get isStylus =>
      kind == PointerDeviceKind.stylus ||
      kind == PointerDeviceKind.invertedStylus;

  /// Below this pressure a stylus drag is a fine trim/scrub.
  static const finePressureThreshold = 0.35;

  bool get fineMode => isStylus && pressure < finePressureThreshold;

  /// Drag-delta scale for this pointer: light stylus pressure
  /// moves at quarter speed for frame-accurate trimming; every
  /// other pointer (touch/mouse/firm stylus) is 1:1.
  double get dragScale => fineMode ? 0.25 : 1.0;

  String get describe => isStylus
      ? 'stylus pressure ${(pressure * 100).round()}%'
            '${fineMode ? ' (fine trim)' : ''}'
            '${barrelButtonDown ? ' + barrel button' : ''}'
      : kind.name;
}

/// True for pointers that show a hover position (mouse, stylus,
/// trackpad) as opposed to touch, which has no hover.
bool pointerHovers(PointerHoverEvent event) =>
    event.kind == PointerDeviceKind.mouse ||
    event.kind == PointerDeviceKind.stylus ||
    event.kind == PointerDeviceKind.invertedStylus ||
    event.kind == PointerDeviceKind.trackpad;

/// OS file drag-drop bridge. Native receivers (macOS window drag
/// destination, Windows WM_DROPFILES, Linux Gtk drag dest, iOS
/// UIDropInteraction, Android drag listener) copy where the OS
/// requires it and then invoke:
/// - `filesDropped` {paths: [String]} — real filesystem paths.
/// - `dragState` {active: bool} — hover overlay on/off where the
///   platform reports drag enter/exit.
class FileDropBridge {
  FileDropBridge([MethodChannel? channel])
    : _channel = channel ?? const MethodChannel(channelName);

  static const channelName = 'au.parmtech.tongcut/file_drop';

  /// Hard cap per drop: a runaway multi-select cannot queue
  /// unbounded imports. Extra files are counted as refused by the
  /// caller-visible summary, not silently dropped.
  static const maxFilesPerDrop = 64;

  final MethodChannel _channel;

  void listen({
    required void Function(List<String> paths, int refusedOverCap) onFiles,
    required void Function(bool active) onDragState,
  }) {
    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'filesDropped':
          final parsed = parseDroppedPaths(call.arguments);
          onFiles(parsed.paths, parsed.refusedOverCap);
        case 'dragState':
          final args = call.arguments;
          onDragState(args is Map && args['active'] == true);
      }
      return null;
    });
  }

  void dispose() => _channel.setMethodCallHandler(null);

  /// Validates an untrusted native payload: only non-empty string
  /// paths survive, duplicates collapse, the cap refuses the rest
  /// by count. Also accepts a `uriList` string (text/uri-list) so
  /// receivers that cannot pre-parse still land real paths.
  static ({List<String> paths, int refusedOverCap}) parseDroppedPaths(
    Object? arguments,
  ) {
    final raw = <String>[];
    var refusedExtra = 0;
    if (arguments is Map) {
      final paths = arguments['paths'];
      if (paths is List) {
        for (final entry in paths) {
          if (entry is String && entry.trim().isNotEmpty) {
            raw.add(entry.trim());
          }
        }
      }
      final uriList = arguments['uriList'];
      if (uriList is String) raw.addAll(parseUriList(uriList));
      // Native receivers that copy dropped files into app
      // storage (macOS/iOS/Android sandbox rules) report copy
      // failures here so they are refused by count, not lost.
      final nativeRefused = arguments['nativeRefused'];
      if (nativeRefused is int && nativeRefused > 0) {
        refusedExtra = nativeRefused;
      }
    } else if (arguments is List) {
      for (final entry in arguments) {
        if (entry is String && entry.trim().isNotEmpty) {
          raw.add(entry.trim());
        }
      }
    }
    final seen = <String>{};
    final unique = [
      for (final path in raw)
        if (seen.add(path)) path,
    ];
    if (unique.length <= maxFilesPerDrop) {
      return (paths: unique, refusedOverCap: refusedExtra);
    }
    return (
      paths: unique.sublist(0, maxFilesPerDrop),
      refusedOverCap: unique.length - maxFilesPerDrop + refusedExtra,
    );
  }

  /// Parses a text/uri-list payload (RFC 2483): comment lines and
  /// non-file URIs are refused, `file://` URIs decode to paths
  /// (percent-decoding included, host must be empty/localhost).
  static List<String> parseUriList(String uriList) {
    final paths = <String>[];
    for (final line in uriList.split(RegExp(r'\r\n|\n|\r'))) {
      final trimmed = line.trim();
      if (trimmed.isEmpty || trimmed.startsWith('#')) continue;
      final uri = Uri.tryParse(trimmed);
      if (uri == null || uri.scheme != 'file') continue;
      if (uri.host.isNotEmpty && uri.host != 'localhost') continue;
      try {
        paths.add(uri.toFilePath());
      } on Object {
        // Malformed file URI: refused, never guessed.
      }
    }
    return paths;
  }
}
