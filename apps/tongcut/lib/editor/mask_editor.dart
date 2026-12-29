/// Custom-shape (polygon) mask + manual brush cutout editor canvas.
///
/// The user taps polygon points or paints brush strokes (keep /
/// erase) over a frame-shaped canvas; Apply returns the
/// [colour.PolygonMask] / [colour.BrushMask] the Effects sheet
/// commits as one undoable clip-property write. The same stored
/// points/strokes drive preview (labelled FFmpeg graph still, geq
/// alpha) and export — this canvas only edits the geometry, it
/// never fakes a rendered cutout. Brush strokes are simplified on
/// capture (points closer than 0.01 frame units dropped) so the
/// stored JSON and the geq expression stay bounded.
library;

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:tongcut_colour/tongcut_colour.dart' as colour;

import '../design/tokens.dart';
import '../l10n/app_locale.dart';

/// Opens the mask editor dialog. Returns the edited mask, or null
/// when cancelled / not enough points to form a mask.
Future<colour.Mask?> showMaskEditor(
  BuildContext context, {
  required colour.Mask initial,
  required double aspectRatio,
}) {
  return showDialog<colour.Mask>(
    context: context,
    builder: (context) =>
        _MaskEditorDialog(initial: initial, aspectRatio: aspectRatio),
  );
}

class _MaskEditorDialog extends StatefulWidget {
  const _MaskEditorDialog({required this.initial, required this.aspectRatio});

  final colour.Mask initial;
  final double aspectRatio;

  @override
  State<_MaskEditorDialog> createState() => _MaskEditorDialogState();
}

class _MaskEditorDialogState extends State<_MaskEditorDialog> {
  late final bool _isBrush = widget.initial is colour.BrushMask;
  late List<colour.MaskPoint> _polygonPoints = switch (widget.initial) {
    colour.PolygonMask(:final points) => List.of(points),
    _ => [],
  };
  late List<colour.BrushStroke> _strokes = switch (widget.initial) {
    colour.BrushMask(:final strokes) => List.of(strokes),
    _ => [],
  };
  List<colour.MaskPoint> _currentStroke = [];
  bool _erase = false;
  double _brushRadius = 0.08;

  colour.MaskPoint _normalised(Offset local, Size size) => (
    x: (local.dx / size.width).clamp(0.0, 1.0).toDouble(),
    y: (local.dy / size.height).clamp(0.0, 1.0).toDouble(),
  );

  void _addStrokePoint(colour.MaskPoint point) {
    if (_currentStroke.isNotEmpty) {
      final last = _currentStroke.last;
      final dx = point.x - last.x;
      final dy = point.y - last.y;
      if (math.sqrt(dx * dx + dy * dy) < 0.01) return;
    }
    if (_currentStroke.length >= 128) return;
    setState(() => _currentStroke = [..._currentStroke, point]);
  }

  void _finishStroke() {
    if (_currentStroke.isEmpty) return;
    setState(() {
      if (_strokes.length < 32) {
        _strokes = [
          ..._strokes,
          colour.BrushStroke(
            points: _currentStroke,
            radius: _brushRadius,
            erase: _erase,
          ),
        ];
      }
      _currentStroke = [];
    });
  }

  bool get _canApply =>
      _isBrush ? _strokes.isNotEmpty : _polygonPoints.length >= 3;

  colour.Mask _result() => _isBrush
      ? colour.BrushMask(
          strokes: _strokes,
          feather: widget.initial.feather,
          invert: widget.initial.invert,
        )
      : colour.PolygonMask(
          points: _polygonPoints,
          feather: widget.initial.feather,
          invert: widget.initial.invert,
        );

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(
        _isBrush ? context.t('Brush cutout') : context.t('Custom-shape mask'),
      ),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                _isBrush
                    ? 'Paint keep strokes over the subject to cut it '
                          'out; erase strokes punch holes. Unpainted '
                          'areas are removed when keep strokes exist.'
                    : 'Tap to add shape points (at least 3). The mask '
                          'keeps the inside of the shape.',
                style: TcType.caption,
              ),
              const SizedBox(height: TcSpacing.sm),
              Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 420),
                  child: AspectRatio(
                    aspectRatio: widget.aspectRatio,
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        final size = Size(
                          constraints.maxWidth,
                          constraints.maxHeight,
                        );
                        return GestureDetector(
                          key: const Key('mask-editor-canvas'),
                          onTapDown: _isBrush
                              ? null
                              : (details) {
                                  if (_polygonPoints.length >= 64) return;
                                  setState(
                                    () => _polygonPoints = [
                                      ..._polygonPoints,
                                      _normalised(details.localPosition, size),
                                    ],
                                  );
                                },
                          onPanStart: _isBrush
                              ? (details) => _addStrokePoint(
                                  _normalised(details.localPosition, size),
                                )
                              : null,
                          onPanUpdate: _isBrush
                              ? (details) => _addStrokePoint(
                                  _normalised(details.localPosition, size),
                                )
                              : null,
                          onPanEnd: _isBrush ? (_) => _finishStroke() : null,
                          child: CustomPaint(
                            painter: _MaskPainter(
                              polygonPoints: _polygonPoints,
                              strokes: _strokes,
                              currentStroke: _currentStroke,
                              currentRadius: _brushRadius,
                              currentErase: _erase,
                              isBrush: _isBrush,
                            ),
                            child: const SizedBox.expand(),
                          ),
                        );
                      },
                    ),
                  ),
                ),
              ),
              if (_isBrush) ...[
                Row(
                  children: [
                    ChoiceChip(
                      key: const Key('mask-brush-keep'),
                      label: Text(context.t('Keep')),
                      selected: !_erase,
                      onSelected: (_) => setState(() => _erase = false),
                    ),
                    const SizedBox(width: TcSpacing.xs),
                    ChoiceChip(
                      key: const Key('mask-brush-erase'),
                      label: Text(context.t('Erase')),
                      selected: _erase,
                      onSelected: (_) => setState(() => _erase = true),
                    ),
                  ],
                ),
                Row(
                  children: [
                    Text(context.t('Brush size'), style: TcType.label),
                    Expanded(
                      child: Slider(
                        key: const Key('mask-brush-size'),
                        value: _brushRadius,
                        min: 0.02,
                        max: 0.25,
                        divisions: 23,
                        onChanged: (v) => setState(() => _brushRadius = v),
                      ),
                    ),
                  ],
                ),
              ],
              Text(
                _isBrush
                    ? '${_strokes.length} stroke(s)'
                    : '${_polygonPoints.length} point(s)',
                key: const Key('mask-editor-count'),
                style: TcType.caption,
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          key: const Key('mask-editor-clear'),
          onPressed: () => setState(() {
            _polygonPoints = [];
            _strokes = [];
            _currentStroke = [];
          }),
          child: Text(context.t('Clear')),
        ),
        TextButton(
          key: const Key('mask-editor-undo'),
          onPressed: () => setState(() {
            if (_isBrush) {
              if (_strokes.isNotEmpty) {
                _strokes = _strokes.sublist(0, _strokes.length - 1);
              }
            } else if (_polygonPoints.isNotEmpty) {
              _polygonPoints = _polygonPoints.sublist(
                0,
                _polygonPoints.length - 1,
              );
            }
          }),
          child: Text(context.t('Undo point/stroke')),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(context.t('Cancel')),
        ),
        FilledButton(
          key: const Key('mask-editor-apply'),
          onPressed: _canApply
              ? () => Navigator.of(context).pop(_result())
              : null,
          child: Text(context.t('Apply mask')),
        ),
      ],
    );
  }
}

class _MaskPainter extends CustomPainter {
  const _MaskPainter({
    required this.polygonPoints,
    required this.strokes,
    required this.currentStroke,
    required this.currentRadius,
    required this.currentErase,
    required this.isBrush,
  });

  final List<colour.MaskPoint> polygonPoints;
  final List<colour.BrushStroke> strokes;
  final List<colour.MaskPoint> currentStroke;
  final double currentRadius;
  final bool currentErase;
  final bool isBrush;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = TcColors.carbon900);
    Offset toOffset(colour.MaskPoint point) =>
        Offset(point.x * size.width, point.y * size.height);
    if (isBrush) {
      void paintStroke(
        List<colour.MaskPoint> points,
        double radius,
        bool erase,
      ) {
        if (points.isEmpty) return;
        final paint = Paint()
          ..color = (erase ? Colors.redAccent : TcColors.matteLemon).withValues(
            alpha: 0.55,
          )
          ..strokeWidth = radius * 2 * size.width
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round
          ..style = PaintingStyle.stroke;
        if (points.length == 1) {
          canvas.drawCircle(
            toOffset(points.single),
            radius * size.width,
            Paint()..color = paint.color,
          );
          return;
        }
        final path = Path()
          ..moveTo(toOffset(points.first).dx, toOffset(points.first).dy);
        for (final point in points.skip(1)) {
          final offset = toOffset(point);
          path.lineTo(offset.dx, offset.dy);
        }
        canvas.drawPath(path, paint);
      }

      for (final stroke in strokes) {
        paintStroke(stroke.points, stroke.radius, stroke.erase);
      }
      paintStroke(currentStroke, currentRadius, currentErase);
    } else {
      if (polygonPoints.isNotEmpty) {
        final path = Path()
          ..moveTo(
            toOffset(polygonPoints.first).dx,
            toOffset(polygonPoints.first).dy,
          );
        for (final point in polygonPoints.skip(1)) {
          final offset = toOffset(point);
          path.lineTo(offset.dx, offset.dy);
        }
        if (polygonPoints.length >= 3) {
          path.close();
          canvas.drawPath(
            path,
            Paint()
              ..color = TcColors.matteLemon.withValues(alpha: 0.35)
              ..style = PaintingStyle.fill,
          );
        }
        canvas.drawPath(
          path,
          Paint()
            ..color = TcColors.matteLemon
            ..strokeWidth = 2
            ..style = PaintingStyle.stroke,
        );
        for (final point in polygonPoints) {
          canvas.drawCircle(
            toOffset(point),
            5,
            Paint()..color = TcColors.matteLemon,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(_MaskPainter oldDelegate) =>
      oldDelegate.polygonPoints != polygonPoints ||
      oldDelegate.strokes != strokes ||
      oldDelegate.currentStroke != currentStroke ||
      oldDelegate.currentRadius != currentRadius ||
      oldDelegate.currentErase != currentErase;
}
