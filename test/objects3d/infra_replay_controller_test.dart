// Infra timeline: days and hours from the rollup, objects in windows of at most 10 s, empty hours
// jumped over, a cut window halved, objects shown only near their packet.

import 'package:flutter_test/flutter_test.dart';
import 'package:ivis/view/components/objects3d/infra_replay_controller.dart';
import 'package:ivis/view/components/objects3d/vehicle_replay.dart';
import 'package:ivis/view/components/objects3d/vehicle_replay_controller.dart';

final DateTime day = DateTime(2026, 12, 7);
final int d0 = kstDayStartMs(day);
const int hour = 3600 * 1000;

class FakeInfra implements InfraHistorySource {
  FakeInfra({this.objectsPerPacket = 3, this.hours});

  final int objectsPerPacket;
  final List<int>? hours;
  final List<List<int>> windows = <List<int>>[];
  int cutBelowMs = 0; // windows longer than this come back cut

  @override
  Future<List<VehicleOperationDay>> objectDays(int infraId) async => <VehicleOperationDay>[
        InfraDay(day),
        InfraDay(DateTime(2026, 12, 6)),
      ];

  @override
  Future<List<int>> objectHours(int infraId, int dayStartMs) async =>
      hours ?? List<int>.generate(24, (int h) => (h == 9 || h == 11) ? 1000 : 0);

  @override
  Future<VehicleObjectsWindow> objectsWindow(int infraId, int fromMs, int toMs, int limit) async {
    windows.add(<int>[fromMs, toMs]);
    if (cutBelowMs > 0 && toMs - fromMs + 1 > cutBelowMs) {
      return const VehicleObjectsWindow(rows: <dynamic>[], truncated: true);
    }
    final List<dynamic> rows = <dynamic>[];
    for (int t = fromMs - fromMs % 100 + 100; t <= toMs; t += 100) {
      for (int k = 0; k < objectsPerPacket; k++) {
        rows.add(<String, dynamic>{'time_stamp_ms': t, 'object_id': k, 'object_type': 1, 'position_x': 452034.0 + k, 'position_y': 3949615.0});
      }
    }
    return VehicleObjectsWindow(rows: rows, truncated: false);
  }
}

Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 20));

void main() {
  test('days newest first; a day starts at its first hour with objects', () async {
    final FakeInfra src = FakeInfra();
    final InfraReplayController c =
        InfraReplayController(infraId: 132, source: src, minRequestGap: Duration.zero, clock: () => d0 + 3 * 24 * hour);
    await c.loadDays();
    expect(c.days.first.date, day);
    expect(c.deviceId, 132);
    await c.selectDay(day);
    expect(c.playheadMs, d0 + 9 * hour);
    expect(c.hourCounts[9], 1000);
    expect(c.hourCounts[10], 0);
    await settle();
    expect(src.windows, isNotEmpty);
    for (final List<int> w in src.windows) {
      expect(w[1] - w[0], lessThan(10000));
    }
    c.dispose();
  });

  test('objects at the playhead, none far from a packet', () async {
    final FakeInfra src = FakeInfra();
    final InfraReplayController c =
        InfraReplayController(infraId: 132, source: src, minRequestGap: Duration.zero, clock: () => d0 + 3 * 24 * hour);
    await c.selectDay(day);
    await settle();
    c.play();
    c.advance(const Duration(milliseconds: 1000));
    expect(c.currentObjects, hasLength(3));
    expect(c.currentPacketMs, isNotNull);
    c.dispose();
  });

  test('an hour known to be empty is jumped over', () async {
    final FakeInfra src = FakeInfra();
    final InfraReplayController c =
        InfraReplayController(infraId: 132, source: src, minRequestGap: Duration.zero, clock: () => d0 + 3 * 24 * hour);
    await c.selectDay(day);
    await c.seek(d0 + 10 * hour + 5000); // hour 10 has no objects
    expect(c.playheadMs, d0 + 11 * hour);
    c.dispose();
  });

  test('a cut window is asked again shorter', () async {
    final FakeInfra src = FakeInfra()..cutBelowMs = 1000;
    final InfraReplayController c =
        InfraReplayController(infraId: 132, source: src, minRequestGap: Duration.zero, clock: () => d0 + 3 * 24 * hour);
    await c.selectDay(day);
    for (int i = 0; i < 6; i++) {
      await settle();
      c.advance(Duration.zero);
    }
    final List<int> last = src.windows.last;
    expect(last[1] - last[0] + 1, lessThanOrEqualTo(1000));
    c.dispose();
  });
}
