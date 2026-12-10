import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:ivis/view/components/objects3d/objects3d_map_preview.dart';
import 'package:ivis/view/components/vehicle_marker_overlay.dart';
import 'package:ivis/viewmodel/controller/dashboard_controller.dart';
import 'package:ivis/viewmodel/repository/map_repository.dart';

const LatLng site = LatLng(35.6935, 128.4699);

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
            // infra 133 is not in the recent list: the clicked device must stay anyway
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

  OverlayCameraSnapshot camera({Size size = const Size(1000, 700)}) =>
      OverlayCameraSnapshot(target: site, zoom: 17, bearing: 0, containerSize: size);

  group('preview position', () {
    test('upper right of the marker by default', () {
      final Offset o = objects3DPreviewOrigin(const Offset(300, 400), const Size(1000, 700));
      expect(o.dx, 318);
      expect(o.dy, lessThan(400 - 18 - 219)); // fully above the marker
    });

    test('to the left near the right edge, below near the top, never outside', () {
      final Offset right = objects3DPreviewOrigin(const Offset(900, 400), const Size(1000, 700));
      expect(right.dx + kObjects3DPreviewWidth, lessThanOrEqualTo(900 - 18));
      final Offset top = objects3DPreviewOrigin(const Offset(300, 60), const Size(1000, 700));
      expect(top.dy, 60 + 18);
      final Offset corner = objects3DPreviewOrigin(const Offset(990, 690), const Size(1000, 700));
      expect(corner.dx, greaterThanOrEqualTo(8));
      expect(corner.dy, greaterThanOrEqualTo(8));
    });

    // 1000 x 700 map, marker at (500, 400): upper right = x 518..878, y 138..382
    test('another marker under the upper-right spot: the preview goes upper left', () {
      final Offset o = objects3DPreviewOrigin(const Offset(500, 400), const Size(1000, 700),
          others: const <Offset>[Offset(540, 300)]);
      expect(o, const Offset(500 - 18 - kObjects3DPreviewWidth, 138));
    });

    test('markers upper right and upper left: below right', () {
      final Offset o = objects3DPreviewOrigin(const Offset(500, 400), const Size(1000, 700),
          others: const <Offset>[Offset(540, 300), Offset(300, 300)]);
      expect(o, const Offset(518, 418));
    });

    test('every spot covers a marker: the default spot (upper right)', () {
      final Offset o = objects3DPreviewOrigin(const Offset(500, 400), const Size(1000, 700),
          others: const <Offset>[Offset(540, 300), Offset(300, 300), Offset(540, 500), Offset(300, 500)]);
      expect(o, const Offset(518, 138));
    });

    test('a marker counts by its 34 px hit area: just outside stays, just inside moves', () {
      final Offset outside = objects3DPreviewOrigin(const Offset(500, 400), const Size(1000, 700),
          others: const <Offset>[Offset(500, 300)]); // hit area x 483..517, preview from 518
      expect(outside.dx, 518);
      final Offset inside = objects3DPreviewOrigin(const Offset(500, 400), const Size(1000, 700),
          others: const <Offset>[Offset(505, 300)]); // hit area reaches 522
      expect(inside.dx, 500 - 18 - kObjects3DPreviewWidth);
    });

    test('keeps clear of the tracking panel on the right (map padding)', () {
      final Offset o = objects3DPreviewOrigin(const Offset(500, 400), const Size(1000, 700),
          padding: const EdgeInsets.only(right: 324));
      expect(o.dx + kObjects3DPreviewWidth, lessThanOrEqualTo(1000 - 324 - 8));
    });
  });

  testWidgets('marker targets: hover reports the device, leaving reports null, a click opens it',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final List<Objects3DPin?> hovered = <Objects3DPin?>[];
    final List<Objects3DPin> tapped = <Objects3DPin>[];
    const Objects3DPin pin = Objects3DPin(FmsEntityType.infra, 135, site);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 1000,
          height: 700,
          child: Objects3DPinLayer(
            pins: const <Objects3DPin>[pin],
            camera: ValueNotifier<OverlayCameraSnapshot>(camera()),
            onHover: hovered.add,
            onTap: tapped.add,
          ),
        ),
      ),
    ));
    final Offset centre = tester.getCenter(find.byType(Objects3DPinLayer));
    final TestGesture mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(1, 1));
    await mouse.moveTo(centre);
    await tester.pump();
    expect(hovered.last?.id, 135);
    await mouse.moveTo(centre + const Offset(200, 0));
    await tester.pump();
    expect(hovered.last, isNull);
    await tester.tapAt(centre);
    expect(tapped.single.id, 135);
    await mouse.removePointer();
  });

  testWidgets('preview: parked off the map while hidden, next to the marker when shown, compact, '
      'polls the hovered device even if it sent nothing recently', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final ValueNotifier<OverlayCameraSnapshot> cam = ValueNotifier<OverlayCameraSnapshot>(camera());
    final List<Objects3DPin> opened = <Objects3DPin>[];
    final MapRepository repository = repo();
    Widget layer(bool visible) => MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 1000,
              height: 700,
              child: Objects3DPreviewLayer(
                pin: const Objects3DPin(FmsEntityType.infra, 133, site),
                visible: visible,
                camera: cam,
                onHoverChanged: (_) {},
                onOpen: opened.add,
                repository: repository,
                registryLoader: () async => <Map<String, dynamic>>[],
              ),
            ),
          ),
        );

    await tester.pumpWidget(layer(false));
    expect(tester.getTopLeft(find.byType(Material).last).dx, lessThan(-5000));
    expect(requests, isEmpty); // hidden: no polling

    await tester.pumpWidget(layer(true));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pump();
    final Offset topLeft = tester.getTopLeft(find.text('클릭하면 크게 보기'));
    expect(topLeft.dx, greaterThan(500)); // right of the marker (map centre at x = 500)
    expect(topLeft.dy, lessThan(350)); // above it
    expect(find.text('3D 객체'), findsNothing); // compact: no side panel
    // the preview shows its device only: no device list, the infra objects of 133
    expect(requests.map((http.Request r) => r.url.path), isNot(contains('/api/infra/status')));
    final http.Request objects =
        requests.lastWhere((http.Request r) => r.url.path == '/api/detectedObjects/byInfraInfo');
    expect((jsonDecode(objects.body) as Map<String, dynamic>)['infra_id'], 133);

    await tester.tap(find.text('클릭하면 크게 보기'));
    expect(opened.single.id, 133);
    await tester.pumpWidget(const SizedBox());
  });
  // The side panel that replaced the window is tested in objects3d_split_test.dart.
}
