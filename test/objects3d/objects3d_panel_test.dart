import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:ivis/view/components/objects3d/objects3d_panel.dart';
import 'package:ivis/view/components/objects3d/objects3d_view.dart';
import 'package:ivis/viewmodel/controller/dashboard_controller.dart';
import 'package:ivis/viewmodel/repository/map_repository.dart';

const double e0 = 452054.70;
const double n0 = 3950099.97;

String envelope(dynamic body) => jsonEncode(<String, dynamic>{'code': '0000', 'body': body});

Map<String, dynamic> obj(int id, int type, double de, double dn) => <String, dynamic>{
      'object_id': id,
      'object_type': type,
      'position_x': e0 + de,
      'position_y': n0 + dn,
      'orientation_heading': 90,
      'width': 1800,
      'depth': 4500,
      'height': 1500,
      'time_stamp': DateTime.now().millisecondsSinceEpoch,
    };

void main() {
  late List<http.Request> requests;

  setUp(() {
    Get.testMode = true;
    requests = <http.Request>[];
  });

  tearDown(() => Get.reset());

  MapRepository repo() => MapRepository(client: MockClient((http.Request request) async {
        requests.add(request);
        final int ts = DateTime.now().millisecondsSinceEpoch;
        switch (request.url.path) {
          case '/api/vehicle/status':
            return http.Response(
                envelope(<String, dynamic>{
                  'items': <dynamic>[
                    <String, dynamic>{
                      'vehicle_id': 60,
                      'pos_x_m': e0,
                      'pos_y_m': n0,
                      'heading_deg': 90,
                      'velocity_kph': 25.2,
                      'time_stamp_ms': ts,
                    },
                  ],
                }),
                200);
          case '/api/detectedObjects/byMultipleVehicles':
            return http.Response(
                envelope(<String, dynamic>{
                  '60': <dynamic>[obj(1, 1, 0, 12), obj(2, 7, 4, 0)],
                }),
                200);
          case '/api/infra/status':
            return http.Response(
                envelope(<String, dynamic>{
                  'items': <dynamic>[
                    <String, dynamic>{'infra_id': 135, 'time_stamp_ms': ts},
                  ],
                }),
                200);
          case '/api/detectedObjects/byInfraInfo':
            return http.Response(envelope(<dynamic>[obj(9, 2, -6, 0), obj(10, 4, 6, 0)]), 200);
        }
        return http.Response('{}', 404);
      }));

  Future<void> pumpPanel(
    WidgetTester tester,
    FmsEntityType type, {
    Size size = const Size(1600, 1000),
    ValueChanged<int>? onDeviceChanged,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Objects3DPanel(
          entityType: type,
          repository: repo(),
          registryLoader: () async => <Map<String, dynamic>>[],
          pollInterval: const Duration(hours: 1),
          onDeviceChanged: onDeviceChanged,
        ),
      ),
    ));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pump();
  }

  Map<String, dynamic> lastScene(WidgetTester tester) {
    final String? json = tester.state<Objects3DPanelState>(find.byType(Objects3DPanel)).lastSceneJson;
    expect(json, isNotNull);
    return jsonDecode(json!) as Map<String, dynamic>;
  }

  testWidgets('vehicle: picks the newest vehicle, sends its objects to the 3D view', (WidgetTester tester) async {
    final List<int> shown = <int>[];
    await pumpPanel(tester, FmsEntityType.vehicle, onDeviceChanged: shown.add);

    expect(requests.map((http.Request r) => r.url.path), contains('/api/detectedObjects/byMultipleVehicles'));
    final http.Request one = requests.lastWhere((http.Request r) =>
        r.url.path == '/api/vehicle/status' && (jsonDecode(r.body) as Map<String, dynamic>)['vehicle_id'] == 60);
    expect((jsonDecode(one.body) as Map<String, dynamic>)['limit'], 1);
    // the side panel titles itself with the device the panel picked
    expect(shown, <int>[60]);
    final Map<String, dynamic> scene = lastScene(tester);
    expect((scene['objects'] as List<dynamic>).length, 2);
    expect((scene['hud'] as Map<String, dynamic>)['title'], '차량 60');

    await tester.pumpWidget(const SizedBox());
  });

  // User 2026-12-07: the info column (device selector, type list, nearest list) is not needed.
  testWidgets('full panel: only the 3D view, over the whole area', (WidgetTester tester) async {
    await pumpPanel(tester, FmsEntityType.vehicle);
    expect(tester.takeException(), isNull);
    expect(tester.getSize(find.byType(Objects3DView)).width, greaterThan(1590));
    expect(find.byType(DropdownButton<int>), findsNothing);
    expect(find.text('가까운 순'), findsNothing);
    expect(find.text('객체 종류'), findsNothing);
    expect(find.text('타입 7  #2'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('narrow and short: still only the 3D view, no overflow', (WidgetTester tester) async {
    await pumpPanel(tester, FmsEntityType.vehicle, size: const Size(480, 360));
    expect(tester.takeException(), isNull);
    expect(tester.getSize(find.byType(Objects3DView)).width, greaterThan(470));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('infra: asks for the latest packet only and shows its object count', (WidgetTester tester) async {
    final List<int> shown = <int>[];
    await pumpPanel(tester, FmsEntityType.infra, onDeviceChanged: shown.add);
    final http.Request objects =
        requests.lastWhere((http.Request r) => r.url.path == '/api/detectedObjects/byInfraInfo');
    expect(jsonDecode(objects.body), <String, dynamic>{'infra_id': 135, 'latest_only': true, 'limit': 500, 'offset': 0});
    expect(shown, <int>[135]);
    final Map<String, dynamic> hud = lastScene(tester)['hud'] as Map<String, dynamic>;
    expect(hud['title'], '인프라 135');
    expect(hud['big'], '2');
    await tester.pumpWidget(const SizedBox());
  });
}
