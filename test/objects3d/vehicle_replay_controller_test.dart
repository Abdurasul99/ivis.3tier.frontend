// The vehicle timeline controller: days, hour counts, playback and its limits on requests.

import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:ivis/view/components/objects3d/vehicle_replay.dart';
import 'package:ivis/view/components/objects3d/vehicle_replay_controller.dart';

final DateTime day = DateTime(2026, 10, 29);
final int dayStart = kstDayStartMs(day);
const int hourMs = 3600 * 1000;

/// 10 packets a second, driving east at 10 m/s, from [fromMs] for [seconds].
List<Map<String, dynamic>> drive(int fromMs, int seconds) => <Map<String, dynamic>>[
      for (int i = 0; i < seconds * 10; i++)
        <String, dynamic>{
          'time_stamp_ms': fromMs + i * 100,
          'pos_x_m': 1000 + i * 1.0,
          'pos_y_m': 2000.0,
          'heading_deg': 0.0,
          'velocity_kph': 36.0,
          'number_of_objects': 2,
        },
    ];

/// Answers like /api/vehicle/history: the newest [limit] rows of the range and the range count.
class FakeHistory implements VehicleHistorySource {
  FakeHistory(this.rows, {this.bytesPerRow = 600});

  final List<Map<String, dynamic>> rows;
  final int bytesPerRow;
  int calls = 0;
  int _inFlight = 0;
  int maxInFlight = 0;
  final List<List<int>> windowRanges = <List<int>>[];
  final List<List<int>> countRanges = <List<int>>[];

  /// The next this many counts fail (like a timeout).
  int failCounts = 0;

  @override
  Future<int> historyCount(int vehicleId, int fromMs, int toMs) async {
    calls++;
    _inFlight++;
    maxInFlight = math.max(maxInFlight, _inFlight);
    await Future<void>.delayed(Duration.zero);
    _inFlight--;
    countRanges.add(<int>[fromMs, toMs]);
    if (failCounts > 0) {
      failCounts--;
      throw StateError('HTTP 500');
    }
    return rows.where((Map<String, dynamic> r) {
      final int t = r['time_stamp_ms'] as int;
      return t >= fromMs && t <= toMs;
    }).length;
  }

  @override
  Future<List<VehicleOperationDay>> operationDays(int vehicleId) async => <VehicleOperationDay>[
        VehicleOperationDay(date: DateTime(2026, 9, 21), operationMin: 9.5, maxKph: 36, records: 33932),
        VehicleOperationDay(date: day, operationMin: 3, maxKph: 36, records: 1800),
        VehicleOperationDay(date: DateTime(2026, 10, 1), operationMin: 208, maxKph: 108, records: 205052),
      ];

  @override
  Future<VehicleHistoryWindow> historyWindow(int vehicleId, int fromMs, int toMs, int limit) async {
    calls++;
    _inFlight++;
    maxInFlight = math.max(maxInFlight, _inFlight);
    windowRanges.add(<int>[fromMs, toMs]);
    await Future<void>.delayed(Duration.zero);
    final List<Map<String, dynamic>> inRange = rows.where((Map<String, dynamic> r) {
      final int t = r['time_stamp_ms'] as int;
      return t >= fromMs && t <= toMs;
    }).toList();
    final List<Map<String, dynamic>> newest = inRange.reversed.take(limit).toList();
    _inFlight--;
    return VehicleHistoryWindow(rows: newest, bytes: newest.length * bytesPerRow, totalCount: inRange.length);
  }
}

void main() {
  objectsTests();

  late FakeHistory source;
  late VehicleReplayController c;

  // two drives: 10:00:00-10:02:00 and 13:00:00-13:01:00 (KST)
  List<Map<String, dynamic>> dayRows() => <Map<String, dynamic>>[
        ...drive(dayStart + 10 * hourMs, 120),
        ...drive(dayStart + 13 * hourMs, 60),
      ];

  VehicleReplayController make(FakeHistory s) =>
      VehicleReplayController(vehicleId: 10, source: s, minRequestGap: Duration.zero);

  Future<void> playFor(int seconds) async {
    for (int i = 0; i < seconds; i++) {
      c.advance(const Duration(seconds: 1));
      await c.idle;
    }
  }

  setUp(() {
    source = FakeHistory(dayRows());
    c = make(source);
  });

  tearDown(() => c.dispose());

  test('the days with data, newest first', () async {
    await c.loadDays();
    expect(c.days.map((VehicleOperationDay d) => d.date).toList(),
        <DateTime>[day, DateTime(2026, 10, 1), DateTime(2026, 9, 21)]);
    expect(c.hasData(DateTime(2026, 10, 1)), isTrue);
    expect(c.hasData(DateTime(2026, 10, 2)), isFalse);
  });

  test('a day: packets per hour, then the first data of the day', () async {
    await c.selectDay(day);
    expect(c.hourCounts[10], 1200);
    expect(c.hourCounts[13], 600);
    expect(c.hourCounts[0], 0);
    expect(c.playheadMs, dayStart + 10 * hourMs);
    expect(c.current!.e, 1000);
    expect(c.playing, isFalse);
  });

  test('1x: a second of play is a second of data', () async {
    await c.selectDay(day);
    c.play();
    await playFor(1);
    expect(c.playheadMs, dayStart + 10 * hourMs + 1000);
    expect(c.current!.e, closeTo(1010, 1e-6));
  });

  test('5x: five seconds of data a second; the trail follows', () async {
    await c.selectDay(day);
    c.setSpeed(5);
    c.play();
    await playFor(2);
    expect(c.speed, 5);
    expect(c.current!.e, closeTo(1100, 1e-6));
    expect(c.trail.length, greaterThan(2));
    expect(c.trail.last.e, closeTo(1100, 1e-6));
  });

  test('heavy rows (current objects in every row): small pages and only 1x', () async {
    source = FakeHistory(dayRows(), bytesPerRow: 12800);
    c.dispose();
    c = make(source);
    await c.selectDay(day);
    c.play();
    await playFor(3);
    expect(c.speeds, <int>[1]);
    c.setSpeed(10);
    expect(c.speed, 1);
    expect(c.current!.e, closeTo(1030, 1e-6));
  });

  test('never more than one request at a time', () async {
    await c.selectDay(day);
    c.setSpeed(10);
    c.play();
    await playFor(15);
    expect(source.maxInFlight, 1);
  });

  test('a stretch without data is skipped to the next data', () async {
    await c.selectDay(day);
    await c.seek(dayStart + 10 * hourMs + 115 * 1000); // 5 s before the first drive ends
    c.setSpeed(5);
    c.play();
    await playFor(4);
    expect(c.playheadMs, greaterThanOrEqualTo(dayStart + 13 * hourMs));
    expect(c.lastSkippedGapMs, greaterThan(2 * hourMs));
    expect(c.playing, isTrue);
  });

  test("the day's data ends: playback stops at the last sample", () async {
    await c.selectDay(day);
    await c.seek(dayStart + 13 * hourMs + 55 * 1000);
    c.play();
    await playFor(10);
    expect(c.playing, isFalse);
    expect(c.ended, isTrue);
    expect(c.current!.e, closeTo(1599, 1e-6));
  });

  test('seeking into an hour without data lands on the next data', () async {
    await c.selectDay(day);
    await c.seek(dayStart + 11 * hourMs);
    expect(c.playheadMs, dayStart + 13 * hourMs);
  });

  test('long ranges are only counted: packet pages under a minute, counts under an hour', () async {
    await c.selectDay(day);
    await c.seek(dayStart + 10 * hourMs + 115 * 1000);
    c.setSpeed(5);
    c.play();
    await playFor(6);
    expect(c.playheadMs, greaterThanOrEqualTo(dayStart + 13 * hourMs));
    expect(source.windowRanges, isNotEmpty);
    expect(source.countRanges, isNotEmpty);
    for (final List<int> r in source.windowRanges) {
      expect(r[1] - r[0], lessThan(60 * 1000), reason: 'packet page $r');
    }
    for (final List<int> r in source.countRanges) {
      expect(r[1] - r[0], lessThan(hourMs), reason: 'count $r');
    }
  });

  test('the search for the next data skips the hours the strip counted as empty', () async {
    await c.selectDay(day);
    await c.seek(dayStart + 10 * hourMs + 115 * 1000);
    source.countRanges.clear();
    c.setSpeed(5);
    c.play();
    await playFor(6);
    expect(c.playheadMs, greaterThanOrEqualTo(dayStart + 13 * hourMs));
    // hours 11 and 12 had no packets: nothing was asked inside them
    expect(
      source.countRanges.where((List<int> r) => r[0] >= dayStart + 11 * hourMs && r[1] < dayStart + 13 * hourMs),
      isEmpty,
    );
  });

  test('a failed count does not end the day: after the pause the search goes on', () async {
    int now = dayStart + 2 * 24 * hourMs;
    c.dispose();
    c = VehicleReplayController(vehicleId: 10, source: source, minRequestGap: Duration.zero, clock: () => now);
    await c.selectDay(day);
    await c.seek(dayStart + 10 * hourMs + 115 * 1000);
    source.failCounts = 1; // the first count of the search fails
    c.setSpeed(5);
    c.play();
    for (int i = 0; i < 10; i++) {
      now += 1000;
      c.advance(const Duration(seconds: 1));
      await c.idle;
    }
    expect(c.ended, isFalse);
    expect(c.playing, isTrue);
    expect(c.playheadMs, greaterThanOrEqualTo(dayStart + 13 * hourMs));
  });

  test('no hour could be counted: the day still starts at its first data', () async {
    source.failCounts = 24; // every count of the hour strip fails
    await c.selectDay(day);
    expect(c.hourCounts.every((int? n) => n == null), isTrue);
    expect(c.ended, isFalse);
    expect(c.playheadMs, dayStart + 10 * hourMs);
    expect(c.current!.e, 1000);
  });

  test('after dispose nothing is requested and advancing is harmless', () async {
    await c.selectDay(day);
    c.play();
    final int before = source.calls;
    c.dispose();
    c.advance(const Duration(seconds: 30));
    await Future<void>.delayed(Duration.zero);
    expect(source.calls, before);
    c = make(source); // for tearDown
  });
}

/// Also answers like /api/detectedObjects/vehicleWindow: [perPacket] objects for every packet,
/// oldest first, cut at [limit] (truncated); or 404 when [missing].
class FakeHistoryWithObjects extends FakeHistory implements VehicleObjectsSource {
  FakeHistoryWithObjects(super.rows, {this.perPacket = 2, this.missing = false});

  final int perPacket;
  final bool missing;
  int objectCalls = 0;
  final List<List<int>> objectRanges = <List<int>>[];

  @override
  Future<VehicleObjectsWindow> objectsWindow(int vehicleId, int fromMs, int toMs, int limit) async {
    calls++;
    objectCalls++;
    _inFlight++;
    maxInFlight = math.max(maxInFlight, _inFlight);
    await Future<void>.delayed(Duration.zero);
    _inFlight--;
    objectRanges.add(<int>[fromMs, toMs]);
    if (missing) throw const VehicleObjectsUnavailable();
    final List<Map<String, dynamic>> all = <Map<String, dynamic>>[
      for (final Map<String, dynamic> r in rows)
        if ((r['time_stamp_ms'] as int) >= fromMs && (r['time_stamp_ms'] as int) <= toMs)
          for (int k = 1; k <= perPacket; k++)
            <String, dynamic>{
              'time_stamp_ms': r['time_stamp_ms'],
              'object_id': k,
              'object_type': 1,
              'position_x': (r['pos_x_m'] as double) + 20 * k,
              'position_y': r['pos_y_m'],
            },
    ];
    final bool truncated = all.length > limit;
    final List<Map<String, dynamic>> page = truncated ? all.sublist(0, limit) : all;
    return VehicleObjectsWindow(rows: page, truncated: truncated);
  }
}

void objectsTests() {
  final DateTime day2 = DateTime(2026, 10, 29);
  final int start = kstDayStartMs(day2);
  List<Map<String, dynamic>> rows() => <Map<String, dynamic>>[
        ...drive(start + 10 * hourMs, 120),
        ...drive(start + 13 * hourMs, 60),
      ];

  group('past objects', () {
    late FakeHistoryWithObjects source;
    late VehicleReplayController c;

    Future<void> playFor(int seconds) async {
      for (int i = 0; i < seconds; i++) {
        c.advance(const Duration(seconds: 1));
        await c.idle;
      }
    }

    VehicleReplayController make(FakeHistoryWithObjects s) =>
        VehicleReplayController(vehicleId: 10, source: s, minRequestGap: Duration.zero);

    tearDown(() => c.dispose());

    test('the objects of the packet at the playhead come with the day', () async {
      source = FakeHistoryWithObjects(rows());
      c = make(source);
      await c.selectDay(day2);
      final List<dynamic> objs = c.currentObjects;
      expect(objs, hasLength(2));
      expect(objs.every((dynamic o) => o['time_stamp_ms'] == c.playheadMs), isTrue);
      expect(c.objectsUnavailable, isFalse);
    });

    test('playing: the objects of the packet under the playhead', () async {
      source = FakeHistoryWithObjects(rows());
      c = make(source);
      await c.selectDay(day2);
      c.play();
      await playFor(3);
      final List<dynamic> objs = c.currentObjects;
      expect(objs, hasLength(2));
      expect(objs.first['time_stamp_ms'], start + 10 * hourMs + 3000);
      expect(objs.first['position_x'], closeTo(1000 + 30 + 20, 1e-6));
    });

    test('more objects than a page: shorter object windows and slower speeds', () async {
      source = FakeHistoryWithObjects(rows(), perPacket: 20); // 2000 objects in 10 s
      c = make(source);
      await c.selectDay(day2);
      c.play();
      await playFor(2);
      expect(c.speeds, isNot(contains(10)));
      expect(c.speeds, contains(5));
      expect(c.currentObjects, hasLength(20));
    });

    test('no objects API (404): the replay goes on without objects, asked once', () async {
      source = FakeHistoryWithObjects(rows(), missing: true);
      c = make(source);
      await c.selectDay(day2);
      c.play();
      await playFor(5);
      expect(c.objectsUnavailable, isTrue);
      expect(source.objectCalls, 1);
      expect(c.currentObjects, isEmpty);
      expect(c.current!.e, closeTo(1050, 1e-6));
    });

    test('positions and objects: never more than one request at a time', () async {
      source = FakeHistoryWithObjects(rows());
      c = make(source);
      await c.selectDay(day2);
      c.setSpeed(10);
      c.play();
      await playFor(12);
      expect(source.maxInFlight, 1);
    });

    test('after a skipped stretch the objects come from the new place, not from the gap', () async {
      source = FakeHistoryWithObjects(rows());
      c = make(source);
      await c.selectDay(day2);
      await c.seek(start + 10 * hourMs + 115 * 1000);
      c.setSpeed(5);
      c.play();
      await playFor(5);
      expect(c.playheadMs, greaterThanOrEqualTo(start + 13 * hourMs));
      expect(c.currentObjects, isNotEmpty);
      // no object window was asked inside the 3 hours without data
      expect(
        source.objectRanges.where((List<int> r) =>
            r[0] > start + 10 * hourMs + 130 * 1000 && r[1] < start + 13 * hourMs - 1000),
        isEmpty,
      );
    });
  });
}
