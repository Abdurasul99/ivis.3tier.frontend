import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:ivis/view/components/objects3d/objects3d_map_preview.dart';
import 'package:ivis/view/components/objects3d/objects3d_split.dart';
import 'package:ivis/viewmodel/controller/dashboard_controller.dart';
import 'package:ivis/viewmodel/repository/map_repository.dart';

const Key childKey = ValueKey<String>('child');
const Key sideKey = ValueKey<String>('side');
const Key handleKey = ValueKey<String>('objects3d-split-handle');

String envelope(dynamic body) => jsonEncode(<String, dynamic>{'code': '0000', 'body': body});

void main() {
  late List<http.Request> requests;

  setUp(() {
    Get.testMode = true;
    requests = <http.Request>[];
  });

  tearDown(() => Get.reset());

  MapRepository repo() => MapRepository(client: MockClient((http.Request request) async {
        requests.add(request);
        switch (request.url.path) {
          case '/api/infra/status':
            return http.Response(
                envelope(<String, dynamic>{
                  'items': <dynamic>[
                    <String, dynamic>{'infra_id': 135, 'time_stamp_ms': DateTime.now().millisecondsSinceEpoch},
                  ],
                }),
                200);
          case '/api/detectedObjects/byInfraInfo':
            return http.Response(envelope(<dynamic>[]), 200);
        }
        return http.Response('{}', 404);
      }));

  Future<void> pumpSplit(WidgetTester tester, double width, {bool side = true, ValueNotifier<double?>? memory}) async {
    tester.view.physicalSize = const Size(1600, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: width,
            height: 600,
            child: Objects3DSplit(
              widthMemory: memory ?? ValueNotifier<double?>(null),
              side: side ? const ColoredBox(key: sideKey, color: Colors.green) : null,
              child: const ColoredBox(key: childKey, color: Colors.blue),
            ),
          ),
        ),
      ),
    ));
  }

  group('split', () {
    testWidgets('no side: the child fills the width', (WidgetTester tester) async {
      await pumpSplit(tester, 1200, side: false);
      expect(tester.getSize(find.byKey(childKey)).width, 1200);
      expect(find.byKey(handleKey), findsNothing);
    });

    testWidgets('side: half of the row each, handle between', (WidgetTester tester) async {
      await pumpSplit(tester, 1200);
      final double child = tester.getSize(find.byKey(childKey)).width;
      final double side = tester.getSize(find.byKey(sideKey)).width;
      final double handle = tester.getSize(find.byKey(handleKey)).width;
      expect(child + handle + side, 1200);
      expect(side, child);
      expect(tester.getTopLeft(find.byKey(sideKey)).dx, greaterThan(tester.getTopLeft(find.byKey(childKey)).dx));
    });

    testWidgets('narrow 600 px: side clamped so the child keeps 320', (WidgetTester tester) async {
      await pumpSplit(tester, 600);
      expect(tester.takeException(), isNull);
      expect(tester.getSize(find.byKey(childKey)).width, greaterThanOrEqualTo(320));
    });

    testWidgets('side never below 420 while there is room', (WidgetTester tester) async {
      await pumpSplit(tester, 900, memory: ValueNotifier<double?>(0.05));
      expect(tester.getSize(find.byKey(sideKey)).width, 420);
    });

    testWidgets('drag the handle 100 px left: side 100 px wider, width remembered', (WidgetTester tester) async {
      final ValueNotifier<double?> memory = ValueNotifier<double?>(null);
      await pumpSplit(tester, 1200, memory: memory);
      final double before = tester.getSize(find.byKey(sideKey)).width;
      await tester.drag(find.byKey(handleKey), const Offset(-100, 0));
      await tester.pump();
      expect(tester.getSize(find.byKey(sideKey)).width, before + 100);

      // closed and opened again: same width
      await pumpSplit(tester, 1200, side: false, memory: memory);
      await pumpSplit(tester, 1200, memory: memory);
      expect(tester.getSize(find.byKey(sideKey)).width, before + 100);
    });
  });

  group('side panel', () {
    Future<void> pumpPanel(WidgetTester tester, int? deviceId, VoidCallback onClose) async {
      tester.view.physicalSize = const Size(900, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Objects3DSidePanel(
            entityType: FmsEntityType.infra,
            deviceId: deviceId,
            onClose: onClose,
            repository: repo(),
            registryLoader: () async => <Map<String, dynamic>>[],
          ),
        ),
      ));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
    }

    testWidgets('title of the device, polls that device, 3D only, close calls onClose', (WidgetTester tester) async {
      int closed = 0;
      await pumpPanel(tester, 133, () => closed++);
      expect(find.text('인프라 133 · 3D 객체'), findsOneWidget);
      // no info column: no device selector, no object list
      expect(find.byType(DropdownButton<int>), findsNothing);
      expect(find.text('가까운 순'), findsNothing);
      final http.Request objects =
          requests.lastWhere((http.Request r) => r.url.path == '/api/detectedObjects/byInfraInfo');
      expect((jsonDecode(objects.body) as Map<String, dynamic>)['infra_id'], 133);
      await tester.tap(find.byIcon(Icons.close_rounded));
      expect(closed, 1);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('no device: the title names the latest device the panel picked', (WidgetTester tester) async {
      await pumpPanel(tester, null, () {});
      final http.Request objects =
          requests.lastWhere((http.Request r) => r.url.path == '/api/detectedObjects/byInfraInfo');
      expect((jsonDecode(objects.body) as Map<String, dynamic>)['infra_id'], 135);
      expect(find.text('인프라 135 · 3D 객체'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  });
}
