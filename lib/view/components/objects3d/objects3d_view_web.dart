// Web: the 3D scene in a platform-view <div>, drawn by web/objects3d/objects3d.js.
// The module (and three.js with it) is loaded on first use only, so pages without the
// 3D view do not download it.

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:ui_web' as ui_web;

import 'package:flutter/widgets.dart';

import '../../../i18n/app_locale.dart';
import 'objects3d_pointer_region.dart';
import 'objects3d_view_controller.dart';

const String _viewType = 'ivis-objects3d';

// Bump when web/objects3d/*.js changes, so browsers fetch the new module.
const String _assetVersion = '20261210-1';

bool _factoryRegistered = false;
Future<bool>? _moduleLoad;
final Map<int, JSObject> _elements = <int, JSObject>{};

JSObject get _document => globalContext['document']! as JSObject;

void _registerFactory() {
  if (_factoryRegistered) return;
  _factoryRegistered = true;
  ui_web.platformViewRegistry.registerViewFactory(_viewType, (int viewId) {
    final JSObject el = _document.callMethod<JSObject>('createElement'.toJS, 'div'.toJS);
    final JSObject style = el['style']! as JSObject;
    style['width'] = '100%'.toJS;
    style['height'] = '100%'.toJS;
    _elements[viewId] = el;
    return el;
  });
}

Future<bool> _loadModule() => _moduleLoad ??= _injectModule();

/// Whether the browser can create a WebGL context at all (checked before loading anything,
/// so that "no WebGL" is only said when it is true). The test context is released at once.
bool _webglAvailable() {
  try {
    final JSObject canvas = _document.callMethod<JSObject>('createElement'.toJS, 'canvas'.toJS);
    JSObject? gl = canvas.callMethod<JSAny?>('getContext'.toJS, 'webgl2'.toJS) as JSObject?;
    gl ??= canvas.callMethod<JSAny?>('getContext'.toJS, 'webgl'.toJS) as JSObject?;
    if (gl == null) return false;
    final JSObject? lose = gl.callMethod<JSAny?>('getExtension'.toJS, 'WEBGL_lose_context'.toJS) as JSObject?;
    lose?.callMethod<JSAny?>('loseContext'.toJS);
    return true;
  } catch (_) {
    return true; // cannot tell: let the module try
  }
}

Future<bool> _injectModule() async {
  if (globalContext.has('ivis3d')) return true;
  // Up to 60 s per try: on a busy PC or a slow network the module (with three.js, ~670 KB)
  // can take long; a script that fails to load (network error) is tried once more.
  for (int attempt = 0; attempt < 2; attempt++) {
    bool failed = false;
    final JSObject script = _document.callMethod<JSObject>('createElement'.toJS, 'script'.toJS);
    script['type'] = 'module'.toJS;
    final String retry = attempt > 0 ? '&r=$attempt' : '';
    script['src'] = 'objects3d/objects3d.js?v=$_assetVersion$retry'.toJS;
    script['onerror'] = ((JSAny? _) {
      failed = true;
    }).toJS;
    (_document['head']! as JSObject).callMethod<JSAny?>('appendChild'.toJS, script);
    for (int i = 0; i < 1200 && !failed; i++) {
      if (globalContext.has('ivis3d')) return true;
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    if (globalContext.has('ivis3d')) return true;
    if (!failed) break; // still loading after 60 s: give up on this view
  }
  _moduleLoad = null; // let the next view try again
  return false;
}

JSObject? get _api => globalContext['ivis3d'] as JSObject?;

/// Loads the 3D module in the background and fetches the map tiles around [points] (UTM 52N,
/// {'e':..,'n':..}) and the object models, so that a 3D view opened later is ready at once.
/// Nothing is drawn; a failure only means the view loads them itself later.
Future<void> preloadObjects3D(List<Map<String, double>> points) async {
  if (!_webglAvailable()) return;
  final bool loaded = await _loadModule();
  if (!loaded) return;
  try {
    _api?.callMethod<JSAny?>('preload'.toJS, jsonEncode(<String, dynamic>{'points': points, 'radius': 400}).toJS);
  } catch (_) {
    // preloading is only a head start
  }
}

class Objects3DView extends StatefulWidget {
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

  /// The small preview on the map: smaller HUD, fewer labels, no compass or camera buttons.
  final bool compact;

  /// False while the view is hidden (the map preview is kept, not rebuilt): no frames are drawn.
  final bool active;

  /// Shown inside the view when the browser has no WebGL.
  final String noWebglText;

  /// Shown while the 3D module is loading.
  final String loadingText;

  /// Shown when the module did not load (network); a reload tries again.
  final String failedText;

  /// Words of the loading indicator inside the view ("map 5/16 · models 3/10").
  final String progressMapText;
  final String progressModelsText;

  @override
  State<Objects3DView> createState() => _Objects3DViewState();
}

class _Objects3DViewState extends State<Objects3DView> {
  int? _viewId;
  bool _ready = false;
  bool _failed = false;
  bool _noWebgl = false;

  /// Whether the mouse is over the view itself (not over a popup above it); see
  /// [Objects3DPointerRegion].
  bool _pointerInside = false;

  @override
  void initState() {
    super.initState();
    _registerFactory();
    widget.controller.attach(_push);
  }

  @override
  void didUpdateWidget(Objects3DView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      oldWidget.controller.detach(_push);
      widget.controller.attach(_push);
    }
    if (oldWidget.active != widget.active) _sendActive();
  }

  void _onPointer(bool inside) {
    _pointerInside = inside;
    _sendPointer();
  }

  void _sendPointer() {
    final int? id = _viewId;
    if (!mounted || !_ready || id == null) return;
    final JSObject? api = _api;
    // an older module without setPointer keeps its old behaviour
    if (api == null || !api.has('setPointer')) return;
    api.callMethod<JSAny?>('setPointer'.toJS, id.toJS, _pointerInside.toJS);
  }

  void _sendActive() {
    final int? id = _viewId;
    if (!_ready || id == null) return;
    _api?.callMethod<JSAny?>('setActive'.toJS, id.toJS, widget.active.toJS);
  }

  Future<void> _onCreated(int viewId) async {
    _viewId = viewId;
    if (!_webglAvailable()) {
      if (mounted) setState(() => _noWebgl = true);
      return;
    }
    final bool loaded = await _loadModule();
    if (!mounted || _viewId != viewId) return;
    final JSObject? api = _api;
    final JSObject? el = _elements[viewId];
    if (!loaded || api == null || el == null) {
      setState(() => _failed = true);
      return;
    }
    api.callMethod<JSAny?>(
      'mount'.toJS,
      el,
      viewId.toJS,
      jsonEncode(<String, dynamic>{
        'noWebgl': widget.noWebglText,
        'loading': widget.loadingText,
        'map': widget.progressMapText,
        'models': widget.progressModelsText,
        'compact': widget.compact,
        // language of the texts the view writes itself (situation panel, sign names)
        'lang': isEnglishLocale ? 'en' : 'ko',
      }).toJS,
    );
    setState(() => _ready = true);
    _sendPointer();
    if (!widget.active) _sendActive();
    final String? last = widget.controller.lastFrame;
    if (last != null) _push(last);
  }

  void _push(String json) {
    final int? id = _viewId;
    if (!_ready || id == null) return; // the controller keeps it; sent once ready
    _api?.callMethod<JSAny?>('update'.toJS, id.toJS, json.toJS);
  }

  @override
  void dispose() {
    widget.controller.detach(_push);
    final int? id = _viewId;
    if (id != null) {
      if (_ready) _api?.callMethod<JSAny?>('dispose'.toJS, id.toJS);
      _elements.remove(id);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final String note = _noWebgl
        ? widget.noWebglText
        : _failed
            ? widget.failedText
            : (_ready ? '' : widget.loadingText);
    return Objects3DPointerRegion(
      onChanged: _onPointer,
      child: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          HtmlElementView(viewType: _viewType, onPlatformViewCreated: _onCreated),
          if (note.isNotEmpty)
            Center(
              child: Text(
                note,
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 13, color: Color(0xFF52606D)),
              ),
            ),
        ],
      ),
    );
  }
}
