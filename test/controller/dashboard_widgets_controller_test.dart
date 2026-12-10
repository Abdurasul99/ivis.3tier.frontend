// Dashboard toolbar items the user can switch off in 설정 → 대시보드 관리 (kept in this browser).

import 'package:flutter_test/flutter_test.dart';
import 'package:ivis/viewmodel/controller/dashboard_widgets_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));

  Future<DashboardWidgetsController> loaded() async {
    final DashboardWidgetsController c = DashboardWidgetsController();
    await c.load();
    return c;
  }

  test('everything is shown by default', () async {
    final DashboardWidgetsController c = await loaded();
    for (final DashboardWidget w in DashboardWidget.values) {
      expect(c.isShown(w), isTrue, reason: w.name);
    }
    expect(c.anyHidden, isFalse);
  });

  test('hiding the infra button is saved and loaded again', () async {
    final DashboardWidgetsController c = await loaded();
    await c.setShown(DashboardWidget.infra, false);
    expect(c.isShown(DashboardWidget.infra), isFalse);

    final DashboardWidgetsController again = await loaded();
    expect(again.isShown(DashboardWidget.infra), isFalse);
    expect(again.isShown(DashboardWidget.vehicle), isTrue);
    expect(again.isShown(DashboardWidget.map), isTrue);
  });

  test('any items can be off together, also both 차량 and 인프라', () async {
    final DashboardWidgetsController c = await loaded();
    await c.setShown(DashboardWidget.vehicle, false);
    await c.setShown(DashboardWidget.infra, false);
    await c.setShown(DashboardWidget.map, false);

    expect(c.isShown(DashboardWidget.vehicle), isFalse);
    expect(c.isShown(DashboardWidget.infra), isFalse);
    expect(c.isShown(DashboardWidget.map), isFalse);
    expect(c.isShown(DashboardWidget.objects3D), isTrue);
  });

  test('hideAll turns everything off and saves it, with one notice', () async {
    final DashboardWidgetsController c = await loaded();
    int notices = 0;
    c.addListener(() => notices++);

    await c.hideAll();

    expect(notices, 1);
    expect(c.allHidden, isTrue);
    expect((await loaded()).allHidden, isTrue);
  });

  test('showAll turns everything back on and saves it', () async {
    final DashboardWidgetsController c = await loaded();
    await c.setShown(DashboardWidget.map, false);
    await c.setShown(DashboardWidget.objects3D, false);

    await c.showAll();

    expect(c.anyHidden, isFalse);
    expect((await loaded()).anyHidden, isFalse);
  });

  test('each change notifies listeners once; no change, no notice', () async {
    final DashboardWidgetsController c = await loaded();
    int notices = 0;
    c.addListener(() => notices++);

    await c.setShown(DashboardWidget.objectsStatus, false);
    await c.setShown(DashboardWidget.objectsStatus, false);

    expect(notices, 1);
  });

  test('a stored state with both entities off loads as stored', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'dashboardHiddenWidgets': <String>['vehicle', 'infra'],
    });
    final DashboardWidgetsController c = await loaded();
    expect(c.isShown(DashboardWidget.vehicle), isFalse);
    expect(c.isShown(DashboardWidget.infra), isFalse);
  });

  test('unknown stored names are ignored', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'dashboardHiddenWidgets': <String>['radar', 'map'],
    });
    final DashboardWidgetsController c = await loaded();
    expect(c.isShown(DashboardWidget.map), isFalse);
    expect(c.isShown(DashboardWidget.objectsStatus), isTrue);
  });
}
