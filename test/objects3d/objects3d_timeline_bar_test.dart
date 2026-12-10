// The timeline bar under the vehicle 3D view: calendar, day strip, play/pause, speeds.

import 'package:calendar_date_picker2/calendar_date_picker2.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ivis/view/components/objects3d/objects3d_timeline_bar.dart';
import 'package:ivis/view/components/objects3d/vehicle_replay.dart';
import 'package:ivis/view/components/objects3d/vehicle_replay_controller.dart';

final DateTime newest = DateTime(2026, 10, 29);
final DateTime older = DateTime(2026, 10, 1);
const int hourMs = 3600 * 1000;

class TwoDays implements VehicleHistorySource {
  TwoDays({this.bytesPerRow = 600});

  final int bytesPerRow;

  List<Map<String, dynamic>> drive(int fromMs, int seconds) => <Map<String, dynamic>>[
        for (int i = 0; i < seconds * 10; i++)
          <String, dynamic>{
            'time_stamp_ms': fromMs + i * 100,
            'pos_x_m': 445000 + i * 1.0,
            'pos_y_m': 3944000.0,
            'heading_deg': 0.0,
            'velocity_kph': 36.0,
          },
      ];

  late final List<Map<String, dynamic>> rows = <Map<String, dynamic>>[
    ...drive(kstDayStartMs(older) + 9 * hourMs, 30),
    ...drive(kstDayStartMs(newest) + 10 * hourMs, 60),
    ...drive(kstDayStartMs(newest) + 13 * hourMs, 60),
  ];

  @override
  Future<List<VehicleOperationDay>> operationDays(int vehicleId) async => <VehicleOperationDay>[
        VehicleOperationDay(date: older, operationMin: 0.5, maxKph: 36, records: 300),
        VehicleOperationDay(date: newest, operationMin: 2, maxKph: 36, records: 1200),
      ];

  @override
  Future<VehicleHistoryWindow> historyWindow(int vehicleId, int fromMs, int toMs, int limit) async {
    final List<Map<String, dynamic>> inRange = rows.where((Map<String, dynamic> r) {
      final int t = r['time_stamp_ms'] as int;
      return t >= fromMs && t <= toMs;
    }).toList();
    final List<Map<String, dynamic>> page = inRange.reversed.take(limit).toList();
    return VehicleHistoryWindow(rows: page, bytes: page.length * bytesPerRow, totalCount: inRange.length);
  }

  @override
  Future<int> historyCount(int vehicleId, int fromMs, int toMs) async => rows.where((Map<String, dynamic> r) {
        final int t = r['time_stamp_ms'] as int;
        return t >= fromMs && t <= toMs;
      }).length;
}

void main() {
  Future<VehicleReplayController> pumpBar(WidgetTester tester, {int bytesPerRow = 600}) async {
    tester.view.physicalSize = const Size(1000, 400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final VehicleReplayController c =
        VehicleReplayController(vehicleId: 10, source: TwoDays(bytesPerRow: bytesPerRow), minRequestGap: Duration.zero);
    addTearDown(c.dispose);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: Align(alignment: Alignment.bottomCenter, child: Objects3DTimelineBar(controller: c))),
    ));
    await tester.runAsync(() async {
      for (int i = 0; i < 20 && (c.day == null || c.loadingDay || c.playheadMs == null); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      await c.idle;
    });
    await tester.pump();
    return c;
  }

  testWidgets('opens on the newest day with data, at its first record', (WidgetTester tester) async {
    final VehicleReplayController c = await pumpBar(tester);
    expect(c.day, newest);
    expect(c.playheadMs, kstDayStartMs(newest) + 10 * hourMs);
    expect(find.textContaining('2026-10-29'), findsOneWidget);
    expect(find.text('10:00:00'), findsOneWidget);
  });

  testWidgets('play / pause', (WidgetTester tester) async {
    final VehicleReplayController c = await pumpBar(tester);
    await tester.tap(find.byKey(const ValueKey<String>('timeline-play')));
    await tester.pump();
    expect(c.playing, isTrue);
    await tester.tap(find.byKey(const ValueKey<String>('timeline-play')));
    await tester.pump();
    expect(c.playing, isFalse);
  });

  testWidgets('speeds: the allowed ones can be chosen; heavy records allow only 1x', (WidgetTester tester) async {
    VehicleReplayController c = await pumpBar(tester);
    await tester.tap(find.byKey(const ValueKey<String>('timeline-speed-5')));
    await tester.pump();
    expect(c.speed, 5);

    await tester.pumpWidget(const SizedBox());
    c = await pumpBar(tester, bytesPerRow: 12800);
    await tester.tap(find.byKey(const ValueKey<String>('timeline-speed-5')));
    await tester.pump();
    expect(c.speed, 1);
  });

  testWidgets('a tap on the day strip moves to that time of the day', (WidgetTester tester) async {
    final VehicleReplayController c = await pumpBar(tester);
    final Finder strip = find.byKey(const ValueKey<String>('timeline-day-strip'));
    final Rect r = tester.getRect(strip);
    await tester.tapAt(Offset(r.left + r.width * (13.01 / 24), r.center.dy));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await c.idle;
    });
    await tester.pump();
    expect(c.playheadMs, greaterThanOrEqualTo(kstDayStartMs(newest) + 13 * hourMs));
    expect(c.playheadMs, lessThan(kstDayStartMs(newest) + 14 * hourMs));
  });

  testWidgets('the calendar lets only days with data be chosen', (WidgetTester tester) async {
    // The test font draws every letter as wide as the font size, so the package's month title
    // ("October 2026") overflows its header in tests only; that one layout error is ignored.
    final void Function(FlutterErrorDetails)? previous = FlutterError.onError;
    FlutterError.onError = (FlutterErrorDetails d) {
      final String text = d.exceptionAsString();
      if (text.contains('RenderFlex overflowed') && d.toString().contains('calendar_date_picker2')) return;
      previous?.call(d);
    };
    addTearDown(() => FlutterError.onError = previous);
    await pumpBar(tester);
    await tester.tap(find.byKey(const ValueKey<String>('timeline-date')));
    await tester.pumpAndSettle();
    final CalendarDatePicker2 cal = tester.widget<CalendarDatePicker2>(find.byType(CalendarDatePicker2));
    final bool Function(DateTime)? selectable = cal.config.selectableDayPredicate;
    expect(selectable, isNotNull);
    expect(selectable!(older), isTrue);
    expect(selectable(newest), isTrue);
    expect(selectable(DateTime(2026, 10, 2)), isFalse);
  });
}
