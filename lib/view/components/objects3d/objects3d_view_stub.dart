// Dart VM stand-in for the 3D scene (widget tests): an empty box of the same size.

import 'package:flutter/widgets.dart';

import 'objects3d_view_controller.dart';

/// Nothing to preload without a browser.
Future<void> preloadObjects3D(List<Map<String, double>> points) async {}

class Objects3DView extends StatelessWidget {
  const Objects3DView({
    super.key,
    required this.controller,
    this.noWebglText = '',
    this.loadingText = '',
    this.failedText = '',
    this.progressMapText = '',
    this.progressModelsText = '',
    this.compact = false,
    this.active = true,
  });

  final Objects3DViewController controller;
  final String noWebglText;
  final String loadingText;
  final String failedText;
  final String progressMapText;
  final String progressModelsText;
  final bool compact;
  final bool active;

  @override
  Widget build(BuildContext context) => const SizedBox.expand();
}
