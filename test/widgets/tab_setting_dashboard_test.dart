// 설정 → 대시보드 관리: a switch per dashboard toolbar item.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:ivis/view/tabs/tab_setting_dashboard.dart';
import 'package:ivis/viewmodel/controller/dashboard_widgets_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late DashboardWidgetsController widgets;

  setUp(() async {
    Get.testMode = true;
    SharedPreferences.setMockInitialValues(<String, Object>{});
    widgets = Get.put(DashboardWidgetsController());
    await widgets.load();
  });

  tearDown(Get.deleteAll);

  Finder switchOf(DashboardWidget w) => find.byKey(ValueKey<String>('dashboard-widget-${w.name}'));
  Switch switchWidget(WidgetTester tester, DashboardWidget w) => tester.widget<Switch>(switchOf(w));

  Future<void> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: TabSettingDashboard())));
  }

  testWidgets('a switch per item, all on', (WidgetTester tester) async {
    await pump(tester);
    for (final DashboardWidget w in DashboardWidget.values) {
      expect(switchOf(w), findsOneWidget, reason: w.name);
      expect(switchWidget(tester, w).value, isTrue, reason: w.name);
    }
    expect(find.text('대시보드 관리'), findsOneWidget);
  });

  testWidgets('several switches off one after another, also both 차량 and 인프라', (WidgetTester tester) async {
    await pump(tester);
    for (final DashboardWidget w in <DashboardWidget>[
      DashboardWidget.infra,
      DashboardWidget.vehicle,
      DashboardWidget.map,
    ]) {
      expect(switchWidget(tester, w).onChanged, isNotNull, reason: w.name);
      await tester.tap(switchOf(w));
      await tester.pumpAndSettle();
    }

    expect(widgets.isShown(DashboardWidget.infra), isFalse);
    expect(widgets.isShown(DashboardWidget.vehicle), isFalse);
    expect(widgets.isShown(DashboardWidget.map), isFalse);
    expect(switchWidget(tester, DashboardWidget.vehicle).value, isFalse);
    expect(switchWidget(tester, DashboardWidget.objects3D).value, isTrue);
  });

  testWidgets('모두 끄기 turns everything off', (WidgetTester tester) async {
    await pump(tester);

    await tester.tap(find.text('모두 끄기'));
    await tester.pumpAndSettle();

    expect(widgets.allHidden, isTrue);
    for (final DashboardWidget w in DashboardWidget.values) {
      expect(switchWidget(tester, w).value, isFalse, reason: w.name);
    }
  });

  testWidgets('모두 켜기 turns everything back on', (WidgetTester tester) async {
    await pump(tester);
    await tester.tap(switchOf(DashboardWidget.map));
    await tester.tap(switchOf(DashboardWidget.objects3D));
    await tester.pumpAndSettle();
    expect(widgets.anyHidden, isTrue);

    await tester.tap(find.text('모두 켜기'));
    await tester.pumpAndSettle();

    expect(widgets.anyHidden, isFalse);
    expect(switchWidget(tester, DashboardWidget.map).value, isTrue);
  });
}
