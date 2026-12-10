// Live data: the vehicle status and its objects come from two API calls, each cached for 1 s by
// the backend, so they can belong to different packets. The own vehicle is moved along its
// heading to the objects' packet time, and the frame carries that time for the 3D view.

import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:ivis/view/components/objects3d/objects3d_panel.dart' show kObjects3DLivePollInterval;
import 'package:ivis/view/components/objects3d/objects3d_scene.dart';

const double e0 = 452054.70;
const double n0 = 3950099.97;
const int t0 = 1796186930000;

Map<String, dynamic> status(int ts, {double headingDeg = 0, double kph = 36, double e = e0, double n = n0}) =>
    <String, dynamic>{
      'pos_x_m': e,
      'pos_y_m': n,
      'heading_deg': headingDeg,
      'velocity_kph': kph,
      'time_stamp_ms': ts,
    };

Map<String, dynamic> object(int ts, {double de = 20, double dn = 0, int id = 1}) => <String, dynamic>{
      'object_id': id,
      'object_type': 1,
      'position_x': e0 + de,
      'position_y': n0 + dn,
      'orientation_heading': 0,
      'width': 1800,
      'depth': 4500,
      'height': 1500,
      'time_stamp_ms': ts,
    };

void main() {
  test('the own vehicle is moved to the objects packet time (newer objects: ahead)', () {
    // 36 km/h = 10 m/s east; objects 500 ms newer than the status -> 5 m further east
    final Objects3DFrame f = Objects3DSceneBuilder().vehicleFrame(
      vehicleId: 11,
      status: status(t0),
      objects: <dynamic>[object(t0 + 500)],
      nowMs: t0 + 600,
    );
    expect(f.ego!.x, closeTo(5.0, 1e-6));
    expect(f.ego!.y, closeTo(0.0, 1e-6));
    expect(f.frameTsMs, t0 + 500);
    // the status time still says when the vehicle last sent (live / "last data")
    expect(f.packetTsMs, t0);
    // distances are measured from where the vehicle was at the objects' time
    expect(f.objects.single.distanceM, closeTo(15.0, 1e-6));
  });

  test('older objects move the vehicle back along its heading (north = 90 deg)', () {
    final Objects3DFrame f = Objects3DSceneBuilder().vehicleFrame(
      vehicleId: 11,
      status: status(t0, headingDeg: 90, kph: 72),
      objects: <dynamic>[object(t0 - 1000)],
      nowMs: t0,
    );
    expect(f.ego!.x, closeTo(0.0, 1e-6));
    expect(f.ego!.y, closeTo(-20.0, 1e-6));
    expect(f.frameTsMs, t0 - 1000);
  });

  test('a heading of 45 deg moves the vehicle on both axes', () {
    final Objects3DFrame f = Objects3DSceneBuilder().vehicleFrame(
      vehicleId: 11,
      status: status(t0, headingDeg: 45, kph: 36),
      objects: <dynamic>[object(t0 + 1000)],
      nowMs: t0,
    );
    expect(f.ego!.x, closeTo(10 * math.cos(math.pi / 4), 1e-6));
    expect(f.ego!.y, closeTo(10 * math.sin(math.pi / 4), 1e-6));
  });

  test('times more than 1.5 s apart are not bridged; the frame time is the newer one', () {
    final Objects3DFrame f = Objects3DSceneBuilder().vehicleFrame(
      vehicleId: 11,
      status: status(t0),
      objects: <dynamic>[object(t0 + 1600)],
      nowMs: t0,
    );
    expect(f.ego!.x, closeTo(0.0, 1e-6));
    expect(f.frameTsMs, t0 + 1600);
  });

  test('no objects: the vehicle stays where its status says, frame time = status time', () {
    final Objects3DFrame f = Objects3DSceneBuilder().vehicleFrame(
      vehicleId: 11,
      status: status(t0),
      objects: const <dynamic>[],
      nowMs: t0,
    );
    expect(f.ego!.x, closeTo(0.0, 1e-6));
    expect(f.frameTsMs, t0);
  });

  test('same packet or a standing vehicle: no move', () {
    final Objects3DSceneBuilder b = Objects3DSceneBuilder();
    Objects3DFrame f = b.vehicleFrame(vehicleId: 11, status: status(t0), objects: <dynamic>[object(t0)], nowMs: t0);
    expect(f.ego!.x, closeTo(0.0, 1e-6));
    f = b.vehicleFrame(vehicleId: 11, status: status(t0 + 100, kph: 0), objects: <dynamic>[object(t0 + 900)], nowMs: t0);
    expect(f.ego!.x, closeTo(0.0, 1e-6));
    expect(f.frameTsMs, t0 + 900);
  });

  test('the scene JSON carries the frame time and the stream kind', () {
    final Objects3DFrame f = Objects3DSceneBuilder().vehicleFrame(
      vehicleId: 11,
      status: status(t0),
      objects: <dynamic>[object(t0 + 200)],
      nowMs: t0,
    );
    final Map<String, dynamic> live = f.toScene(hiddenTypes: const <int>{}, hud: const <String, dynamic>{}, stream: 'live');
    expect(live['ts'], t0 + 200);
    expect(live['stream'], 'live');
    final Map<String, dynamic> plain = f.toScene(hiddenTypes: const <int>{}, hud: const <String, dynamic>{});
    expect(plain.containsKey('stream'), isFalse);
  });

  test('an infra frame carries the time of its objects packet', () {
    final Objects3DFrame f = Objects3DSceneBuilder().infraFrame(
      infraId: 135,
      objects: <dynamic>[object(t0), object(t0, id: 2, de: 30)],
      nowMs: t0,
    );
    expect(f.frameTsMs, t0);
    expect(f.toScene(hiddenTypes: const <int>{}, hud: const <String, dynamic>{})['ts'], t0);
  });

  test('live polling is slower than the backend 1 s response cache (a fresh packet every poll)', () {
    expect(kObjects3DLivePollInterval.inMilliseconds, greaterThan(1100));
    expect(kObjects3DLivePollInterval.inMilliseconds, lessThanOrEqualTo(1250));
  });
}
