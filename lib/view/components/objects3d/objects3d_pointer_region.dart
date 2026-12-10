// Tells the 3D view whether the mouse is over it or over something Flutter draws above it.
//
// The 3D scene is an HTML element below Flutter's layer: the browser hands it the wheel and the
// clicks even where a Flutter popup (the notification list, a menu, a dialog) covers it, so
// scrolling such a popup also zoomed the scene (2026-12-09). Flutter's own hit test knows what
// is on top: this region reports it, and the scene ignores mouse input while it is false.

import 'package:flutter/widgets.dart';

class Objects3DPointerRegion extends StatefulWidget {
  const Objects3DPointerRegion({super.key, required this.onChanged, required this.child});

  /// Called with true when the mouse comes onto the view, false when it leaves it or a popup
  /// opens over it; only on a change.
  final ValueChanged<bool> onChanged;

  final Widget child;

  @override
  State<Objects3DPointerRegion> createState() => _Objects3DPointerRegionState();
}

class _Objects3DPointerRegionState extends State<Objects3DPointerRegion> {
  bool _inside = false;

  void _set(bool inside) {
    if (inside == _inside) return;
    _inside = inside;
    widget.onChanged(inside);
  }

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      // regions behind the view keep their own hover
      opaque: false,
      onEnter: (_) => _set(true),
      // also on hover: a missed enter is caught by the next mouse move
      onHover: (_) => _set(true),
      onExit: (_) => _set(false),
      child: widget.child,
    );
  }
}
