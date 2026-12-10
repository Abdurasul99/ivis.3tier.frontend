// The 3D side panel right of the map (or of the table when the map is off):
// [child | drag handle | side]. Without a side the child keeps the whole width.

import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

/// Side width as a fraction of the row, kept for the page session (until reload).
final ValueNotifier<double?> objects3DSplitWidthMemory = ValueNotifier<double?>(null);

class Objects3DSplit extends StatefulWidget {
  const Objects3DSplit({
    super.key,
    required this.child,
    this.side,
    this.minSide = 420,
    this.minChild = 320,
    this.widthMemory,
  });

  final Widget child;
  final Widget? side;

  /// The side gets at least this width while the child keeps [minChild].
  final double minSide;
  final double minChild;

  /// Where the side width is kept; by default [objects3DSplitWidthMemory] (shared, per session).
  final ValueNotifier<double?>? widthMemory;

  @override
  State<Objects3DSplit> createState() => _Objects3DSplitState();
}

class _Objects3DSplitState extends State<Objects3DSplit> {
  static const double _handleWidth = 8;
  static const double _defaultFraction = 0.5;

  ValueNotifier<double?> get _memory => widget.widthMemory ?? objects3DSplitWidthMemory;

  // [width] kept inside the limits for a row of [available] px (handle excluded).
  double _clampSide(double width, double available) {
    final double hi = math.max(0.0, available - widget.minChild);
    final double lo = math.min(widget.minSide, hi);
    return width.clamp(lo, hi);
  }

  double _sideWidth(double available) => _clampSide((_memory.value ?? _defaultFraction) * available, available);

  @override
  Widget build(BuildContext context) {
    final Widget? side = widget.side;
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double available = math.max(0.0, constraints.maxWidth - _handleWidth);
        // Always the same Row, so the child (map / table) is not rebuilt when the side opens.
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Expanded(child: widget.child),
            if (side != null) ...<Widget>[
              MouseRegion(
                cursor: SystemMouseCursors.resizeColumn,
                child: GestureDetector(
                  key: const ValueKey<String>('objects3d-split-handle'),
                  behavior: HitTestBehavior.translucent,
                  dragStartBehavior: DragStartBehavior.down,
                  onHorizontalDragUpdate: (DragUpdateDetails d) {
                    if (available <= 0) return;
                    // dragging left widens the side
                    final double next = _clampSide(_sideWidth(available) - d.delta.dx, available);
                    setState(() => _memory.value = next / available);
                  },
                  child: Container(width: _handleWidth, color: const Color(0xFFD0D7E2)),
                ),
              ),
              SizedBox(width: _sideWidth(available), child: ClipRect(child: side)),
            ],
          ],
        );
      },
    );
  }
}
