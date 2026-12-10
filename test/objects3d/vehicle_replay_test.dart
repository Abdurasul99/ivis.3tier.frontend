// Pure helpers of the vehicle timeline (replay of a recorded day).

import 'package:flutter_test/flutter_test.dart';
import 'package:ivis/view/components/objects3d/vehicle_replay.dart';

Map<String, dynamic> row(int ts, double e, double n, {double yaw = 0, double kph = 0, int? gear, int? signal}) =>
    <String, dynamic>{
      'time_stamp_ms': '$ts',
      'pos_x_m': e,
      'pos_y_m': '$n',
      'heading_deg': yaw,
      'velocity_kph': kph,
      'transmission_gear': gear,
      'signal_light': signal,
      'number_of_objects': 3,
    };

void main() {
  group('parseReplayRows', () {
    test('ascending by time, rows without a position or time skipped, same time kept once', () {
      final List<ReplaySample> s = parseReplayRows(<dynamic>[
        row(3000, 30, 300),
        row(1000, 10, 100),
        <String, dynamic>{'time_stamp_ms': 2000},
        row(2000, 20, 200),
        row(2000, 21, 201),
        'not a row',
      ]);
      expect(s.map((ReplaySample x) => x.tsMs).toList(), <int>[1000, 2000, 3000]);
      expect(s[0].e, 10);
      expect(s[0].n, 100);
      expect(s[0].objects, 3);
    });

    test('the status row given to the 3D scene has the keys the live status has', () {
      final ReplaySample s = parseReplayRows(<dynamic>[row(1000, 10, 100, yaw: 45, kph: 30, gear: 4, signal: 1)]).single;
      expect(s.toStatusRow(), <String, dynamic>{
        'time_stamp_ms': 1000,
        'pos_x_m': 10.0,
        'pos_y_m': 100.0,
        'heading_deg': 45.0,
        'velocity_kph': 30.0,
        'transmission_gear': 4,
        'signal_light': 1,
        'pedal_brake': null,
        'pedal_accel': null,
        'velocity_eventflag': null,
      });
    });

    test('pedals and the event code come from the API keys; codes outside 1..9 are no event', () {
      final List<ReplaySample> s = parseReplayRows(<dynamic>[
        <String, dynamic>{...row(1000, 0, 0), 'brake_pct': 76, 'accel_pct': '0', 'kph': 4},
        <String, dynamic>{...row(2000, 0, 0), 'pedal_brake': 5, 'pedal_accel': 12, 'velocity_eventflag': 0},
        <String, dynamic>{...row(3000, 0, 0), 'kph': 61},
      ]);
      expect(s[0].brake, 76);
      expect(s[0].accel, 0);
      expect(s[0].event, 4);
      expect(s[0].toStatusRow()['velocity_eventflag'], 4);
      expect(s[1].brake, 5);
      expect(s[1].accel, 12);
      expect(s[1].event, isNull);
      expect(s[2].event, isNull);
    });
  });

  group('replayEventAt', () {
    final List<ReplaySample> track = parseReplayRows(<dynamic>[
      row(1000, 0, 0),
      <String, dynamic>{...row(2000, 0, 0), 'kph': 4},
      row(3000, 0, 0),
      row(9000, 0, 0),
    ]);

    test('an event is held for kReplayEventHoldMs after its packet, then gone', () {
      expect(replayEventAt(track, 1500), isNull);
      expect(replayEventAt(track, 2000), 4);
      expect(replayEventAt(track, 2000 + kReplayEventHoldMs), 4);
      expect(replayEventAt(track, 2001 + kReplayEventHoldMs), isNull);
      expect(replayEventAt(<ReplaySample>[], 5000), isNull);
    });
  });

  group('replaySampleAt', () {
    final List<ReplaySample> track = parseReplayRows(<dynamic>[
      row(1000, 0, 0, yaw: 350, kph: 10, gear: 3),
      row(2000, 10, 20, yaw: 10, kph: 20, gear: 4),
      row(9000, 50, 50, yaw: 90, kph: 0, gear: 1), // 7 s later: a gap
    ]);

    test('before the first sample: nothing', () {
      expect(replaySampleAt(track, 999), isNull);
    });

    test('between two close samples: position and speed interpolated, heading the short way', () {
      final ReplaySample s = replaySampleAt(track, 1500)!;
      expect(s.tsMs, 1500);
      expect(s.e, closeTo(5, 1e-9));
      expect(s.n, closeTo(10, 1e-9));
      expect(s.kph, closeTo(15, 1e-9));
      expect(s.yawDeg, closeTo(0, 1e-9)); // 350 → 10 passes through 0, not 180
      expect(s.gear, 3);
    });

    test('inside a gap longer than the limit: the vehicle stays at the last sample', () {
      final ReplaySample s = replaySampleAt(track, 5000)!;
      expect(s.e, 10);
      expect(s.n, 20);
      expect(s.tsMs, 5000);
    });

    test('after the last sample: the last sample', () {
      expect(replaySampleAt(track, 20000)!.e, 50);
    });
  });

  group('page size and speeds', () {
    test('rows per request keep a response near 150 KB, between 10 and 200', () {
      expect(replayPageRows(bytes: 116 * 1024, rows: 200), 200); // vehicle 10: 0.6 KB a row
      expect(replayPageRows(bytes: 2423 * 1024, rows: 194), 12); // vehicle 60: 12.5 KB a row
      expect(replayPageRows(bytes: 50 * 1024 * 1024, rows: 10), 10);
      expect(replayPageRows(bytes: 0, rows: 0), 200);
    });

    test('speeds keep window requests at most one a second', () {
      expect(replaySpeedsFor(20000), <int>[1, 2, 5, 10]);
      expect(replaySpeedsFor(2500), <int>[1, 2]);
      expect(replaySpeedsFor(1200), <int>[1]);
      expect(replaySpeedsFor(300), <int>[1]);
    });
  });

  test('a KST date starts at 15:00 UTC of the day before', () {
    expect(kstDayStartMs(DateTime(2026, 10, 29)), DateTime.utc(2026, 10, 29).millisecondsSinceEpoch - 9 * 3600 * 1000);
    expect(kstDayEndMs(DateTime(2026, 10, 29)), kstDayStartMs(DateTime(2026, 10, 30)) - 1);
  });
}
