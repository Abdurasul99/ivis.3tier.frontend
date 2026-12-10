// Vehicle state the 3D view gets: pedals, the event code held by packet time, object speed / name.

import 'package:flutter_test/flutter_test.dart';
import 'package:ivis/view/components/objects3d/objects3d_scene.dart';
import 'package:ivis/view/components/objects3d/vehicle_replay.dart' show kReplayEventHoldMs;

const double e0 = 452054.70;
const double n0 = 3950099.97;
const int t0 = 1796186930410;

Map<String, dynamic> status(int ts, {Object? event}) => <String, dynamic>{
      'pos_x_m': e0,
      'pos_y_m': n0,
      'heading_deg': 61,
      'velocity_kph': 0,
      'transmission_gear': 2,
      'signal_light': 3,
      'brake_pct': 76,
      'accel_pct': 0,
      'time_stamp_ms': ts,
      if (event != null) 'kph': event,
    };

void main() {
  test('pedals are read and the event code is held for kReplayEventHoldMs of packet time', () {
    final Objects3DSceneBuilder b = Objects3DSceneBuilder();
    Objects3DFrame f = b.vehicleFrame(vehicleId: 10, status: status(t0, event: 4), objects: const <dynamic>[], nowMs: t0);
    expect(f.ego!.brakePct, 76);
    expect(f.ego!.accelPct, 0);
    expect(f.ego!.event, 4);
    f = b.vehicleFrame(vehicleId: 10, status: status(t0 + kReplayEventHoldMs), objects: const <dynamic>[], nowMs: t0);
    expect(f.ego!.event, 4);
    f = b.vehicleFrame(vehicleId: 10, status: status(t0 + kReplayEventHoldMs + 1), objects: const <dynamic>[], nowMs: t0);
    expect(f.ego!.event, isNull);
    // not an event (0, or outside the spec range)
    f = b.vehicleFrame(vehicleId: 10, status: status(t0 + 20000, event: 0), objects: const <dynamic>[], nowMs: t0);
    expect(f.ego!.event, isNull);
    f = b.vehicleFrame(vehicleId: 10, status: status(t0 + 30000, event: 61), objects: const <dynamic>[], nowMs: t0);
    expect(f.ego!.event, isNull);
  });

  test('the scene JSON carries the vehicle state and each object speed and type name', () {
    final Objects3DFrame f = Objects3DSceneBuilder().vehicleFrame(
      vehicleId: 10,
      status: status(t0, event: 8),
      objects: <dynamic>[
        <String, dynamic>{
          'object_id': 1, 'object_type': 1, 'position_x': e0 + 5, 'position_y': n0 + 8, 'orientation_heading': 61,
          'width': 1800, 'depth': 4500, 'height': 1500, 'linear_velocity_x': 5, 'linear_velocity_y': 0,
        },
      ],
      nowMs: t0,
    );
    final Map<String, dynamic> scene = f.toScene(hiddenTypes: const <int>{}, hud: const <String, dynamic>{});
    final Map<String, dynamic> ego = scene['ego'] as Map<String, dynamic>;
    expect(ego['gear'], 2);
    expect(ego['signal'], 3);
    expect(ego['brake'], 76);
    expect(ego['event'], 8);
    expect(ego['eventText'], isNotEmpty);
    final Map<String, dynamic> o = (scene['objects'] as List<dynamic>).single as Map<String, dynamic>;
    expect(o['v'], closeTo(18, 0.01));
    expect(o['name'], isNotEmpty);
  });

  test('one object id for two objects far apart: each keeps its key whatever the order', () {
    final Objects3DSceneBuilder b = Objects3DSceneBuilder();
    Map<String, dynamic> o(double e) => <String, dynamic>{
          'object_id': 21184, 'object_type': 1, 'position_x': e, 'position_y': n0, 'orientation_heading': 0,
          'width': 1800, 'depth': 4500, 'height': 1500,
        };
    Map<String, double> keysOf(List<dynamic> rows) {
      final Objects3DFrame f = b.infraFrame(infraId: 133, objects: rows, nowMs: t0);
      return <String, double>{for (final Objects3DObject x in f.objects) x.key: x.x};
    }
    final Map<String, double> a = keysOf(<dynamic>[o(e0), o(e0 + 55)]);
    // the same two objects (moved 1 m), sent in the other order
    final Map<String, double> b2 = keysOf(<dynamic>[o(e0 + 56), o(e0 + 1)]);
    expect(a.keys.toSet(), b2.keys.toSet());
    for (final String k in a.keys) {
      expect((b2[k]! - a[k]!).abs(), lessThan(2), reason: 'key $k jumped');
    }
  });
}
