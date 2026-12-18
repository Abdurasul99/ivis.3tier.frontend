import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:ivis/constants/object_type_codes.dart';
import 'package:ivis/view/components/infra_vehicle_map.dart' show mapObjectTypeBucket;
import 'package:ivis/view/components/objects3d/objects3d_infra_sites.dart';
import 'package:ivis/view/components/objects3d/objects3d_scene.dart';
import 'package:ivis/view/components/objects3d/objects3d_types.dart';

// Rows as the APIs return them: positions in UTM metres, sizes in millimetres, yaw degrees.
Map<String, dynamic> obj(int id, int type, double e, double n,
        {double yaw = 0, int w = 1800, int d = 4500, int h = 1500, double vx = 0, int? ts}) =>
    <String, dynamic>{
      'object_id': id,
      'object_type': type,
      'position_x': e,
      'position_y': n,
      'orientation_heading': yaw,
      'width': w,
      'depth': d,
      'height': h,
      'linear_velocity_x': vx,
      'linear_velocity_y': 0,
      if (ts != null) 'time_stamp': ts,
    };

const double e0 = 452054.70;
const double n0 = 3950099.97;
const int now = 1796186930410;

Map<String, dynamic> status({double e = e0, double n = n0, double yaw = 90, int ts = now}) => <String, dynamic>{
      'vehicle_id': 60,
      'pos_x_m': e,
      'pos_y_m': n,
      'heading_deg': yaw,
      'velocity_kph': 25.2,
      'transmission_gear': 3,
      'signal_light': 0,
      'time_stamp_ms': ts,
    };

void main() {
  group('types', () {
    test('spec 261217 codes 0-7 with the map names and colours, 8 and up named by number', () {
      expect(objects3DTypes.length, 8);
      expect(objects3DTypeFor(1).name, '승용차');
      expect(objects3DTypeFor(1).colorHex, '#1565C0');
      expect(objects3DTypeFor(4).name, '트레일러');
      expect(objects3DTypeFor(4).figure, Objects3DFigure.trailer);
      expect(objects3DTypeFor(5).figure, Objects3DFigure.twoWheeler);
      expect(objects3DTypeFor(6).name, '자전거');
      expect(objects3DTypeFor(6).figure, Objects3DFigure.bicycle);
      expect(objects3DTypeFor(7).name, '보행자');
      expect(objects3DTypeFor(7).colorHex, '#E8A000');
      expect(objects3DTypeFor(7).figure, Objects3DFigure.pedestrian);
      expect(objects3DTypeFor(8).name, '타입 8');
      expect(objects3DTypeFor(8).figure, Objects3DFigure.generic);
      expect(objects3DTypeFor(42).name, '타입 42');
    });

    test('map buckets: codes 0-7 keep their code, anything else counts as unknown', () {
      expect(mapObjectTypeBucket(5), 5);
      expect(mapObjectTypeBucket(7), 7);
      expect(mapObjectTypeBucket(8), 0);
      expect(mapObjectTypeBucket(-1), 0);
    });

    test('a code-4 object under 1.5 x 1.5 m is an old-table pedestrian, a large one a trailer', () {
      expect(objectTypeCode(4, widthMm: 900, depthMm: 900), 7);
      expect(objectTypeCode(4, widthMm: 3000, depthMm: 12500), 4);
      expect(objectTypeCode(4, widthMm: 900, depthMm: 2000), 4);
      expect(objectTypeCode(4), 4);
      expect(objectTypeCode(4, widthMm: 0, depthMm: 0), 4);
      expect(objectTypeCode(7, widthMm: 600, depthMm: 600), 7);
      expect(objectTypeCode(null), 0);
    });

    test('every infra uses the same classes: 6 bicycle, 7 pedestrian, 4 trailer', () {
      final List<dynamic> rows = <dynamic>[
        obj(1, 6, e0 + 3, n0, w: 840, d: 2100, h: 1600),
        obj(2, 7, e0 + 6, n0, w: 700, d: 700, h: 1700),
        obj(3, 4, e0 + 12, n0, w: 3000, d: 12500, h: 3900),
      ];
      for (final int id in <int>[3, 132, 135, 231]) {
        final Objects3DFrame f = Objects3DSceneBuilder().infraFrame(infraId: id, objects: rows, nowMs: now);
        expect(f.typeCounts, <int, int>{6: 1, 7: 1, 4: 1}, reason: 'infra $id');
        // the order follows the distance from the infra's own anchor, so compare by object id
        expect(<int?, Objects3DFigure>{for (final Objects3DObject o in f.objects) o.objectId: o.type.figure},
            <int?, Objects3DFigure>{1: Objects3DFigure.bicycle, 2: Objects3DFigure.pedestrian, 3: Objects3DFigure.trailer},
            reason: 'infra $id');
      }
    });

    test('vehicles: code 7 is a pedestrian; a small code 4 (old table, e.g. ETRI 60) too', () {
      final List<dynamic> rows = <dynamic>[
        obj(1, 7, e0 + 5, n0, w: 600, d: 600, h: 1700),
        obj(2, 4, e0 + 9, n0, w: 900, d: 900, h: 1700),
      ];
      for (final int id in <int>[10, 11, 60, 231]) {
        final Objects3DFrame f =
            Objects3DSceneBuilder().vehicleFrame(vehicleId: id, status: status(), objects: rows, nowMs: now);
        expect(f.objects.map((Objects3DObject o) => o.type.code).toList(), <int>[7, 7], reason: 'vehicle $id');
        expect(f.objects.first.type.name, '보행자');
      }
    });
  });

  group('vehicle frame', () {
    test('objects are placed relative to the first vehicle position, nearest first', () {
      final Objects3DSceneBuilder b = Objects3DSceneBuilder();
      // vehicle 20 sends yaw (0 = east, counter-clockwise), like KIAPI and the simulator
      final Objects3DFrame f = b.vehicleFrame(
        vehicleId: 20,
        status: status(),
        objects: <dynamic>[obj(1, 1, e0 + 30, n0), obj(2, 7, e0, n0 + 5, w: 600, d: 600, h: 1700)],
        nowMs: now,
      );
      expect(f.session, 'vehicle:20');
      expect(f.ego!.x, 0);
      expect(f.ego!.y, 0);
      expect(f.ego!.yawRad, closeTo(math.pi / 2, 1e-9));
      expect(f.ego!.speedKph, 25.2);
      expect(f.objects.map((Objects3DObject o) => o.key), <String>['o:2', 'o:1']);
      expect(f.objects.first.y, closeTo(5, 1e-6));
      expect(f.objects.first.distanceM, closeTo(5, 1e-6));
      expect(f.objects.last.x, closeTo(30, 1e-6));
      expect(f.objects.first.label, '보행자 · 5.0 m');

      // the vehicle moves 10 m east: the origin stays, distances follow the vehicle
      final Objects3DFrame g = b.vehicleFrame(
        vehicleId: 20,
        status: status(e: e0 + 10),
        objects: <dynamic>[obj(1, 1, e0 + 30, n0)],
        nowMs: now + 1000,
      );
      expect(g.ego!.x, closeTo(10, 1e-6));
      expect(g.objects.single.x, closeTo(30, 1e-6));
      expect(g.objects.single.distanceM, closeTo(20, 1e-6));
    });

    test('ETRI vehicles (ids 50-99) send compass bearings: the vehicle and its objects get yaw', () {
      expect(<int>[49, 50, 60, 99, 100].map(objects3DHeadingIsBearing).toList(), <bool>[false, true, true, true, false]);
      // bearing 90 = east, bearing 0 = north
      final Objects3DFrame f = Objects3DSceneBuilder().vehicleFrame(
          vehicleId: 60, status: status(yaw: 90), objects: <dynamic>[obj(1, 1, e0 + 10, n0, yaw: 0)], nowMs: now);
      expect(f.ego!.yawRad, closeTo(0, 1e-9));
      expect(f.ego!.headingYawDeg, closeTo(0, 1e-9));
      expect(objects3DHeadingText(f.ego!.headingYawDeg), startsWith('90°'));
      expect(f.objects.single.yawRad, closeTo(math.pi / 2, 1e-9));
      // the same numbers from KIAPI are yaw already
      final Objects3DFrame k = Objects3DSceneBuilder().vehicleFrame(
          vehicleId: 11, status: status(yaw: 90), objects: <dynamic>[obj(1, 1, e0 + 10, n0, yaw: 0)], nowMs: now);
      expect(k.ego!.yawRad, closeTo(math.pi / 2, 1e-9));
      expect(k.objects.single.yawRad, closeTo(0, 1e-9));
    });

    test('an ETRI vehicle is moved to the packet time of its objects along its bearing', () {
      // bearing 0 = north: 10 m/s for 0.5 s moves the vehicle 5 m north, not east
      final Objects3DFrame f = Objects3DSceneBuilder().vehicleFrame(
        vehicleId: 60,
        status: <String, dynamic>{...status(yaw: 0, ts: now), 'velocity_kph': 36.0},
        objects: <dynamic>[obj(1, 1, e0 + 20, n0, ts: now + 500)],
        nowMs: now + 600,
      );
      expect(f.ego!.x, closeTo(0, 1e-6));
      expect(f.ego!.y, closeTo(5, 1e-6));
    });

    test('sizes: millimetres to metres, missing size uses the type default, kept in 0.3-25 m', () {
      final Objects3DFrame f = Objects3DSceneBuilder().vehicleFrame(
        vehicleId: 60,
        status: status(),
        objects: <dynamic>[
          obj(1, 1, e0 + 1, n0, w: 1762, d: 4073, h: 1299),
          obj(2, 1, e0 + 2, n0, w: 0, d: 0, h: 0),
          obj(3, 0, e0 + 3, n0, w: 1, d: 1, h: 99999),
        ],
        nowMs: now,
      );
      final Objects3DObject car = f.objects[0];
      expect(car.lengthM, closeTo(4.073, 1e-9));
      expect(car.widthM, closeTo(1.762, 1e-9));
      expect(car.heightM, closeTo(1.299, 1e-9));
      expect(f.objects[1].lengthM, 4.5);
      expect(f.objects[2].widthM, 0.3);
      expect(f.objects[2].heightM, 25.0);
    });

    test('repeated object ids get unique keys; bad positions are skipped; 0 is a real id', () {
      final Objects3DFrame f = Objects3DSceneBuilder().vehicleFrame(
        vehicleId: 60,
        status: status(),
        objects: <dynamic>[
          obj(0, 1, e0 + 1, n0),
          obj(7, 1, e0 + 2, n0),
          obj(7, 1, e0 + 3, n0),
          obj(8, 1, 0, 0),
        ],
        nowMs: now,
      );
      expect(f.objects.map((Objects3DObject o) => o.key), <String>['o:0', 'o:7', 'o:7#1']);
    });

    test('speed of an object from its velocity vector', () {
      final Objects3DFrame f = Objects3DSceneBuilder()
          .vehicleFrame(vehicleId: 60, status: status(), objects: <dynamic>[obj(1, 7, e0 + 4, n0, vx: 1.28)], nowMs: now);
      expect(f.objects.single.speedKph, closeTo(4.608, 1e-9));
    });

    test('no status yet: no vehicle in the frame, not live', () {
      final Objects3DFrame f =
          Objects3DSceneBuilder().vehicleFrame(vehicleId: 11, status: null, objects: <dynamic>[], nowMs: now);
      expect(f.ego, isNull);
      expect(f.live, isFalse);
    });

    test('live while the packet time keeps changing, stale 5 s after it stops', () {
      final Objects3DSceneBuilder b = Objects3DSceneBuilder();
      expect(b.vehicleFrame(vehicleId: 60, status: status(ts: now), objects: <dynamic>[], nowMs: now + 300).live, isTrue);
      expect(b.vehicleFrame(vehicleId: 60, status: status(ts: now), objects: <dynamic>[], nowMs: now + 4000).live, isTrue);
      expect(b.vehicleFrame(vehicleId: 60, status: status(ts: now), objects: <dynamic>[], nowMs: now + 5400).live, isFalse);
      expect(b.vehicleFrame(vehicleId: 60, status: status(ts: now + 6000), objects: <dynamic>[], nowMs: now + 6100).live,
          isTrue);
    });

    test('an old first packet (vehicle offline for days) is not live', () {
      final Objects3DFrame f = Objects3DSceneBuilder().vehicleFrame(
          vehicleId: 11, status: status(ts: now - 8 * 86400000), objects: <dynamic>[], nowMs: now);
      expect(f.live, isFalse);
    });

    test('a device clock that is off: live as soon as the packet time changes', () {
      final Objects3DSceneBuilder b = Objects3DSceneBuilder();
      final int skewed = now - 120000; // device clock 2 min behind
      expect(b.vehicleFrame(vehicleId: 60, status: status(ts: skewed), objects: <dynamic>[], nowMs: now).live, isFalse);
      expect(b.vehicleFrame(vehicleId: 60, status: status(ts: skewed + 1000), objects: <dynamic>[], nowMs: now + 1000).live,
          isTrue);
    });
  });

  group('infra frame', () {
    test('without a registered or estimated location the infra stands at the centre of its objects', () {
      final Objects3DSceneBuilder b = Objects3DSceneBuilder();
      final Objects3DFrame f = b.infraFrame(
        infraId: 900,
        objects: <dynamic>[obj(1, 1, e0 - 10, n0, ts: now), obj(2, 7, e0 + 10, n0, ts: now)],
        nowMs: now,
      );
      expect(f.session, 'infra:900');
      expect(f.anchorFromRegistry, isFalse);
      expect(f.anchorEstimated, isFalse);
      expect(f.anchorX, closeTo(0, 1e-6));
      expect(f.objects.first.distanceM, closeTo(10, 1e-6));
      expect(f.live, isTrue);

      // a small drift keeps the centre still; a big one (> 80 m) moves it
      final Objects3DFrame g = b.infraFrame(
          infraId: 900, objects: <dynamic>[obj(1, 1, e0 + 20, n0, ts: now + 100)], nowMs: now + 100);
      expect(g.anchorX, closeTo(0, 1e-6));
      final Objects3DFrame h = b.infraFrame(
          infraId: 900, objects: <dynamic>[obj(1, 1, e0 + 200, n0, ts: now + 200)], nowMs: now + 200);
      expect(h.anchorX, closeTo(200, 1e-6));
      expect(h.objects.single.distanceM, closeTo(0, 1e-6));
    });

    test('a registered location wins over the centre of the objects', () {
      final Objects3DFrame f = Objects3DSceneBuilder().infraFrame(
        infraId: 150,
        objects: <dynamic>[obj(1, 1, e0, n0)],
        nowMs: now,
        registryLat: 35.8764,
        registryLng: 128.5978,
      );
      expect(f.anchorFromRegistry, isTrue);
      expect(f.anchorX, closeTo(0, 1e-6)); // the origin is the registered location
      expect(f.objects.single.distanceM, greaterThan(1000));
      final Map<String, dynamic> rsu =
          f.toScene(hiddenTypes: <int>{}, hud: <String, dynamic>{})['rsu'] as Map<String, dynamic>;
      expect(rsu['reg'], isTrue);
    });

    test('no objects and no location: nothing to centre on', () {
      final Objects3DFrame f = Objects3DSceneBuilder().infraFrame(infraId: 900, objects: <dynamic>[], nowMs: now);
      expect(f.anchorX, isNull);
      expect(f.objects, isEmpty);
    });

    test('a new device starts a new session with a new origin', () {
      final Objects3DSceneBuilder b = Objects3DSceneBuilder();
      b.infraFrame(infraId: 900, objects: <dynamic>[obj(1, 1, e0, n0)], nowMs: now);
      final Objects3DFrame f =
          b.infraFrame(infraId: 901, objects: <dynamic>[obj(1, 1, e0 + 500, n0)], nowMs: now);
      expect(f.session, 'infra:901');
      expect(f.anchorX, closeTo(0, 1e-6));
    });

    test('a KIAPI infra without a registered location stands at its estimated site', () {
      final Objects3DInfraSite site = kObjects3DInfraSites[135]!;
      final Objects3DSceneBuilder b = Objects3DSceneBuilder();
      // its objects lie about 60 m south of the sensor, in the junction it watches
      final Objects3DFrame f = b.infraFrame(
        infraId: 135,
        objects: <dynamic>[obj(1, 1, e0 - 10, n0, ts: now), obj(2, 1, e0 + 10, n0, ts: now)],
        nowMs: now,
      );
      expect(f.anchorEstimated, isTrue);
      expect(f.anchorFromRegistry, isFalse);
      expect(f.originE! + f.anchorX!, closeTo(site.easting, 1e-6));
      expect(f.originN! + f.anchorY!, closeTo(site.northing, 1e-6));
      // distances are measured from the sensor
      final double dE = e0 - 10 - site.easting, dN = n0 - site.northing;
      expect(f.objects.first.distanceM, closeTo(math.sqrt(dE * dE + dN * dN), 1e-6));
      final Map<String, dynamic> rsu =
          f.toScene(hiddenTypes: <int>{}, hud: <String, dynamic>{})['rsu'] as Map<String, dynamic>;
      expect(rsu['reg'], isTrue); // the pole is drawn at the site
      expect(rsu['est'], isTrue);
      // the centre of the objects, where the 3D view looks for the junction
      expect(f.originE! + (rsu['cx'] as double), closeTo(e0, 1e-3));
      expect(f.originN! + (rsu['cy'] as double), closeTo(n0, 1e-3));

      // the site stays while the traffic moves; the objects' centre follows only big drifts
      final Objects3DFrame g = b.infraFrame(
          infraId: 135, objects: <dynamic>[obj(1, 1, e0 + 30, n0 + 20, ts: now + 100)], nowMs: now + 100);
      expect(g.anchorX, closeTo(f.anchorX!, 1e-6));
      expect(g.viewX, closeTo(f.viewX!, 1e-6));
    });

    test('an estimated site is shown even before any object arrives', () {
      final Objects3DFrame f = Objects3DSceneBuilder().infraFrame(infraId: 155, objects: <dynamic>[], nowMs: now);
      expect(f.anchorEstimated, isTrue);
      expect(f.originE! + f.anchorX!, closeTo(kObjects3DInfraSites[155]!.easting, 1e-6));
      expect(f.viewX, isNull);
      final Map<String, dynamic> rsu =
          f.toScene(hiddenTypes: <int>{}, hud: <String, dynamic>{})['rsu'] as Map<String, dynamic>;
      expect(rsu.containsKey('cx'), isFalse);
    });

    test('the same id far away from its site (a simulator) is centred on its objects', () {
      final Objects3DFrame f = Objects3DSceneBuilder().infraFrame(
        infraId: 135,
        objects: <dynamic>[obj(1, 1, e0 + 3000, n0 - 2000)],
        nowMs: now,
      );
      expect(f.anchorEstimated, isFalse);
      expect(f.originE! + f.anchorX!, closeTo(e0 + 3000, 1e-6));
      final Map<String, dynamic> rsu =
          f.toScene(hiddenTypes: <int>{}, hud: <String, dynamic>{})['rsu'] as Map<String, dynamic>;
      expect(rsu['reg'], isFalse);
      expect(rsu['est'], isFalse);
    });

    test('a registered location wins over the estimated site', () {
      final Objects3DFrame f = Objects3DSceneBuilder().infraFrame(
        infraId: 133,
        objects: <dynamic>[obj(1, 1, 452030, 3949610)],
        nowMs: now,
        registryLat: 35.8764,
        registryLng: 128.5978,
      );
      expect(f.anchorFromRegistry, isTrue);
      expect(f.anchorEstimated, isFalse);
      final Map<String, dynamic> rsu =
          f.toScene(hiddenTypes: <int>{}, hud: <String, dynamic>{})['rsu'] as Map<String, dynamic>;
      expect(rsu['reg'], isTrue);
      expect(rsu['est'], isFalse);
    });
  });

  group('infra sites', () {
    test('the four KIAPI infra have a site, others none', () {
      expect(kObjects3DInfraSites.keys.toSet(), <int>{132, 133, 135, 155});
      expect(objects3DInfraSiteFor(900), isNull);
    });

    test('a site is kept only while the objects are near it', () {
      final Objects3DInfraSite s = kObjects3DInfraSites[132]!;
      expect(objects3DInfraSiteFor(132), same(s));
      expect(objects3DInfraSiteFor(132, objectsE: s.easting - 60, objectsN: s.northing + 60), same(s));
      expect(objects3DInfraSiteFor(132, objectsE: s.easting + 400, objectsN: s.northing), isNull);
    });
  });

  test('scene JSON carries what objects3d.js reads', () {
    final Objects3DFrame f = Objects3DSceneBuilder().vehicleFrame(
        vehicleId: 60, status: status(), objects: <dynamic>[obj(5, 2, e0 + 12.3456, n0, w: 2500, d: 9000, h: 3000)], nowMs: now);
    final Map<String, dynamic> s = f.toScene(
      hiddenTypes: <int>{7, 3},
      selectedKey: 'o:5',
      hud: <String, dynamic>{'title': 'x'},
      message: null,
    );
    expect(s['session'], 'vehicle:60');
    expect(s['kind'], 'vehicle');
    expect((s['ego'] as Map<String, dynamic>)['speedKph'], 25.2);
    expect(s['rsu'], isNull);
    expect(s['hiddenTypes'], <int>[3, 7]);
    expect(s['selected'], 'o:5');
    final Map<String, dynamic> o = (s['objects'] as List<dynamic>).single as Map<String, dynamic>;
    expect(o['k'], 'o:5');
    expect(o['t'], 2);
    expect(o['fig'], 'truck');
    expect(o['color'], '#E65100');
    expect(o['x'], 12.346);
    expect(o['l'], 9.0);
    expect(o['label'], '트럭 · 12.3 m');
    // the session origin (UTM 52N) lets objects3d.js line the map up with the objects
    expect(s['origin'], <String, dynamic>{'e': 452054.7, 'n': 3950099.97});
  });

  test('the origin stays the first position of the session and is null until known', () {
    final Objects3DSceneBuilder b = Objects3DSceneBuilder();
    final Objects3DFrame none = b.infraFrame(infraId: 900, objects: <dynamic>[], nowMs: now);
    expect(none.toScene(hiddenTypes: <int>{}, hud: <String, dynamic>{})['origin'], isNull);
    final Objects3DFrame f = b.infraFrame(infraId: 901, objects: <dynamic>[obj(1, 1, e0, n0)], nowMs: now);
    expect(f.originE, closeTo(e0, 1e-9));
    expect(f.originN, closeTo(n0, 1e-9));
    final Objects3DFrame g = b.infraFrame(infraId: 901, objects: <dynamic>[obj(1, 1, e0 + 20, n0)], nowMs: now + 100);
    expect(g.originE, closeTo(e0, 1e-9));
    final Objects3DFrame v = b.vehicleFrame(vehicleId: 60, status: status(e: e0 + 7), objects: <dynamic>[], nowMs: now);
    expect(v.originE, closeTo(e0 + 7, 1e-9));
    expect(v.originN, closeTo(n0, 1e-9));
  });
}
