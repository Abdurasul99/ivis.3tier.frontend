// Hands scene frames (JSON) from the panel to the 3D view. Keeps the last frame so a view
// that is created or becomes ready later still shows the current state.

class Objects3DViewController {
  String? _last;
  void Function(String json)? _sink;

  String? get lastFrame => _last;

  void push(String json) {
    _last = json;
    _sink?.call(json);
  }

  void attach(void Function(String json) sink) {
    _sink = sink;
  }

  void detach(void Function(String json) sink) {
    if (identical(_sink, sink)) _sink = null;
  }
}
