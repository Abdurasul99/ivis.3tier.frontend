// The 3D scene widget. Web builds draw it with web/objects3d/objects3d.js (three.js) in a
// platform view; the Dart VM (tests) gets an empty box.
export 'objects3d_view_controller.dart';
export 'objects3d_view_stub.dart' if (dart.library.js_interop) 'objects3d_view_web.dart';
