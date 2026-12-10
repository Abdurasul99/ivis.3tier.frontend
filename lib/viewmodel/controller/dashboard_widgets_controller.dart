// Which dashboard toolbar items the user switched off in 설정 → 대시보드 관리.
// Kept in this browser (SharedPreferences), like the language: nothing goes to the server, so
// another browser or PC shows everything. The dashboard listens and applies a change at once.

import 'package:get/get.dart';

import '../repository/local_repository.dart';

/// The items of the dashboard toolbar that can be switched off.
/// [map]: the map chip, the map placement chip, the 지도 열기/닫기 button and the map itself.
/// [objects3D]: the 3D chip and the 3D preview / panel from the map markers.
enum DashboardWidget { vehicle, infra, map, objects3D, objectsStatus }

class DashboardWidgetsController extends GetxController {
  DashboardWidgetsController({LocalRepository? repository}) : _repo = repository ?? LocalRepository();

  final LocalRepository _repo;
  final Set<DashboardWidget> _hidden = <DashboardWidget>{};

  bool isShown(DashboardWidget w) => !_hidden.contains(w);

  bool get anyHidden => _hidden.isNotEmpty;

  bool get allHidden => _hidden.length == DashboardWidget.values.length;

  Future<void> load() async {
    List<String> names = const <String>[];
    try {
      names = await _repo.getHiddenDashboardWidgets();
    } catch (_) {
      // unreadable storage: everything shown
    }
    _hidden
      ..clear()
      ..addAll(DashboardWidget.values.where((DashboardWidget w) => names.contains(w.name)));
    update();
  }

  Future<void> setShown(DashboardWidget w, bool shown) async {
    if (shown == isShown(w)) return;
    if (shown) {
      _hidden.remove(w);
    } else {
      _hidden.add(w);
    }
    update();
    await _save();
  }

  Future<void> hideAll() async {
    if (allHidden) return;
    _hidden.addAll(DashboardWidget.values);
    update();
    await _save();
  }

  Future<void> showAll() async {
    if (_hidden.isEmpty) return;
    _hidden.clear();
    update();
    await _save();
  }

  Future<void> _save() async {
    try {
      await _repo.saveHiddenDashboardWidgets(_hidden.map((DashboardWidget w) => w.name).toList()..sort());
    } catch (_) {
      // not saved: the change still holds until the page is reloaded
    }
  }
}
