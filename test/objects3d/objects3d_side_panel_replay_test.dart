// The vehicle 3D side panel: 실시간 / 기록 (timeline) mode.

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:ivis/view/components/objects3d/infra_replay_controller.dart';
import 'package:ivis/view/components/objects3d/objects3d_map_preview.dart';
import 'package:ivis/view/components/objects3d/objects3d_timeline_bar.dart';
import 'package:ivis/view/components/objects3d/vehicle_replay.dart';
import 'package:ivis/view/components/objects3d/vehicle_replay_controller.dart';
import 'package:ivis/viewmodel/controller/dashboard_controller.dart';
import 'package:ivis/viewmodel/repository/map_repository.dart';

final DateTime day = DateTime(2026, 10, 29);

class OneInfraDay implements InfraHistorySource {
  final List<int> asked = <int>[];

  @override
  Future<List<VehicleOperationDay>> objectDays(int infraId) async {
    asked.add(infraId);
    return <VehicleOperationDay>[InfraDay(day)];
  }

  @override
  Future<List<int>> objectHours(int infraId, int dayStartMs) async => List<int>.generate(24, (int h) => h == 10 ? 900 : 0);

  @override
  Future<VehicleObjectsWindow> objectsWindow(int infraId, int fromMs, int toMs, int limit) async =>
      const VehicleObjectsWindow(rows: <dynamic>[], truncated: false);
}

final OneInfraDay infraSource = OneInfraDay();

class OneDay implements VehicleHistorySource {
  final List<int> asked = <int>[];

  @override
  Future<List<VehicleOperationDay>> operationDays(int vehicleId) async {
    asked.add(vehicleId);
    return <VehicleOperationDay>[VehicleOperationDay(date: day, operationMin: 1, maxKph: 30, records: 100)];
  }

  @override
  Future<VehicleHistoryWindow> historyWindow(int vehicleId, int fromMs, int toMs, int limit) async {
    final int t0 = kstDayStartMs(day) + 10 * 3600 * 1000;
    final List<Map<String, dynamic>> rows = <Map<String, dynamic>>[
      for (int i = 0; i < 100; i++)
        <String, dynamic>{'time_stamp_ms': t0 + i * 100, 'pos_x_m': 445000.0 + i, 'pos_y_m': 3944000.0},
    ].where((Map<String, dynamic> r) => (r['time_stamp_ms'] as int) >= fromMs && (r['time_stamp_ms'] as int) <= toMs).toList();
    final List<Map<String, dynamic>> page = rows.reversed.take(limit).toList();
    return VehicleHistoryWindow(rows: page, bytes: page.length * 500, totalCount: rows.length);
  }

  @override
  Future<int> historyCount(int vehicleId, int fromMs, int toMs) async =>
      (await historyWindow(vehicleId, fromMs, toMs, 1)).totalCount;
}

void main() {
  setUp(() => Get.testMode = true);
  tearDown(() => Get.reset());

  MapRepository repo() => MapRepository(client: MockClient((http.Request request) async {
        return http.Response(jsonEncode(<String, dynamic>{'code': '0000', 'body': <String, dynamic>{'items': <dynamic>[]}}), 200);
      }));

  Future<OneDay> pump(WidgetTester tester, FmsEntityType type, {int? deviceId = 10}) async {
    tester.view.physicalSize = const Size(900, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final OneDay source = OneDay();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Objects3DSidePanel(
          entityType: type,
          deviceId: deviceId,
          onClose: () {},
          repository: repo(),
          registryLoader: () async => <Map<String, dynamic>>[],
          historySource: () => source,
          infraHistorySource: () => infraSource,
        ),
      ),
    ));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump();
    return source;
  }

  const Key replayChip = ValueKey<String>('objects3d-mode-replay');
  const Key liveChip = ValueKey<String>('objects3d-mode-live');

  testWidgets('vehicle: 기록 shows the timeline of that vehicle, 실시간 hides it', (WidgetTester tester) async {
    final OneDay source = await pump(tester, FmsEntityType.vehicle);
    expect(find.byType(Objects3DTimelineBar), findsNothing);

    await tester.tap(find.byKey(replayChip));
    // the timeline loads in the test's fake time: let it run
    for (int i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.byType(Objects3DTimelineBar), findsOneWidget);
    expect(source.asked, <int>[10]);
    expect(find.textContaining('2026-10-29'), findsOneWidget);

    await tester.tap(find.byKey(liveChip));
    await tester.pump();
    expect(find.byType(Objects3DTimelineBar), findsNothing);
    await tester.pumpWidget(const SizedBox());
    // the gap kept between two requests may still be waiting: it ends without a request
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('infra: 기록 shows the timeline of that infra', (WidgetTester tester) async {
    await pump(tester, FmsEntityType.infra, deviceId: 135);
    expect(find.byKey(replayChip), findsOneWidget);
    await tester.tap(find.byKey(replayChip));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pump();
    expect(find.byType(Objects3DTimelineBar), findsOneWidget);
    expect(infraSource.asked, contains(135));
    await tester.tap(find.byKey(liveChip));
    await tester.pump();
    expect(find.byType(Objects3DTimelineBar), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });
}
