// The 3D panel in timeline (replay) mode: recorded positions instead of live polling.

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:ivis/view/components/objects3d/objects3d_panel.dart';
import 'package:ivis/view/components/objects3d/vehicle_replay.dart';
import 'package:ivis/view/components/objects3d/vehicle_replay_controller.dart';
import 'package:ivis/viewmodel/controller/dashboard_controller.dart';
import 'package:ivis/viewmodel/repository/map_repository.dart';

final DateTime day = DateTime(2026, 10, 29);
final int t0 = kstDayStartMs(day) + 10 * 3600 * 1000;

class OneDrive implements VehicleHistorySource, VehicleObjectsSource {
  final List<Map<String, dynamic>> rows = <Map<String, dynamic>>[
    for (int i = 0; i < 600; i++)
      <String, dynamic>{
        'time_stamp_ms': t0 + i * 100,
        'pos_x_m': 445000 + i * 1.0,
        'pos_y_m': 3944000.0,
        'heading_deg': 0.0,
        'velocity_kph': 36.0,
        'number_of_objects': 4,
      },
  ];

  @override
  Future<List<VehicleOperationDay>> operationDays(int vehicleId) async =>
      <VehicleOperationDay>[VehicleOperationDay(date: day, operationMin: 1, maxKph: 36, records: 600)];

  // two objects 15 m ahead of the vehicle in every packet
  @override
  Future<VehicleObjectsWindow> objectsWindow(int vehicleId, int fromMs, int toMs, int limit) async {
    final List<Map<String, dynamic>> objs = <Map<String, dynamic>>[
      for (final Map<String, dynamic> r in rows)
        if ((r['time_stamp_ms'] as int) >= fromMs && (r['time_stamp_ms'] as int) <= toMs)
          for (int k = 1; k <= 2; k++)
            <String, dynamic>{
              'time_stamp_ms': r['time_stamp_ms'],
              'object_id': k,
              'object_type': 1,
              'position_x': (r['pos_x_m'] as double) + 15,
              'position_y': 3944000.0 + 4 * k,
              'orientation_heading': 0,
              'width': 1800,
              'depth': 4500,
              'height': 1500,
            },
    ];
    return VehicleObjectsWindow(rows: objs, truncated: false);
  }

  @override
  Future<VehicleHistoryWindow> historyWindow(int vehicleId, int fromMs, int toMs, int limit) async {
    final List<Map<String, dynamic>> inRange = rows.where((Map<String, dynamic> r) {
      final int t = r['time_stamp_ms'] as int;
      return t >= fromMs && t <= toMs;
    }).toList();
    final List<Map<String, dynamic>> newest = inRange.reversed.take(limit).toList();
    return VehicleHistoryWindow(rows: newest, bytes: newest.length * 600, totalCount: inRange.length);
  }

  @override
  Future<int> historyCount(int vehicleId, int fromMs, int toMs) async => rows.where((Map<String, dynamic> r) {
        final int t = r['time_stamp_ms'] as int;
        return t >= fromMs && t <= toMs;
      }).length;
}

void main() {
  late List<http.Request> requests;

  setUp(() {
    Get.testMode = true;
    requests = <http.Request>[];
  });

  tearDown(() => Get.reset());

  MapRepository repo() => MapRepository(client: MockClient((http.Request request) async {
        requests.add(request);
        return http.Response(jsonEncode(<String, dynamic>{'code': '0000', 'body': <String, dynamic>{'items': <dynamic>[]}}), 200);
      }));

  Future<void> pump(WidgetTester tester, VehicleReplayController? replay) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Objects3DPanel(
          entityType: FmsEntityType.vehicle,
          initialDeviceId: 60,
          repository: repo(),
          registryLoader: () async => <Map<String, dynamic>>[],
          pollInterval: const Duration(hours: 1),
          replay: replay,
        ),
      ),
    ));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
    await tester.pump();
  }

  Map<String, dynamic> scene(WidgetTester tester) =>
      jsonDecode(tester.state<Objects3DPanelState>(find.byType(Objects3DPanel)).lastSceneJson!) as Map<String, dynamic>;

  testWidgets('replay: no live polling; the recorded vehicle, its trail and the replay status', (WidgetTester tester) async {
    final VehicleReplayController replay =
        VehicleReplayController(vehicleId: 60, source: OneDrive(), minRequestGap: Duration.zero);
    await tester.runAsync(() => replay.selectDay(day));
    await pump(tester, replay);

    expect(requests.where((http.Request r) => r.url.path == '/api/vehicle/status'), isEmpty);
    Map<String, dynamic> s = scene(tester);
    expect(s['ego'], isNotNull);
    final Map<String, dynamic> hud = s['hud'] as Map<String, dynamic>;
    expect(hud['status'] as String, contains('기록 재생'));
    expect(hud['live'], isFalse);
    // the recorded objects of that moment are drawn
    expect((s['objects'] as List<dynamic>).length, 2);
    expect((hud['lines'] as List<dynamic>).join(' '), contains('객체 2'));

    replay.play();
    replay.advance(const Duration(seconds: 3));
    await tester.pump();
    s = scene(tester);
    expect((s['trail'] as List<dynamic>?)?.length ?? 0, greaterThanOrEqualTo(2));

    await tester.pumpWidget(const SizedBox());
    replay.dispose();
  });

  testWidgets('leaving replay: live polling again', (WidgetTester tester) async {
    final VehicleReplayController replay =
        VehicleReplayController(vehicleId: 60, source: OneDrive(), minRequestGap: Duration.zero);
    await tester.runAsync(() => replay.selectDay(day));
    await pump(tester, replay);
    expect(requests.where((http.Request r) => r.url.path == '/api/vehicle/status'), isEmpty);

    await pump(tester, null);
    expect(requests.where((http.Request r) => r.url.path == '/api/vehicle/status'), isNotEmpty);

    await tester.pumpWidget(const SizedBox());
    replay.dispose();
  });
}
