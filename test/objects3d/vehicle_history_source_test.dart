// MapRepositoryHistorySource: the timeline's read-only requests and how their answers are read.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:ivis/view/components/objects3d/vehicle_replay_controller.dart';
import 'package:ivis/viewmodel/repository/map_repository.dart';

void main() {
  late List<http.Request> requests;

  setUp(() {
    Get.testMode = true;
    requests = <http.Request>[];
  });

  tearDown(() => Get.reset());

  MapRepositoryHistorySource source(http.Response Function(http.Request) answer) =>
      MapRepositoryHistorySource(MapRepository(client: MockClient((http.Request r) async {
        requests.add(r);
        return answer(r);
      })));

  test('objects window: path, body, rows and the cut flag', () async {
    final MapRepositoryHistorySource s = source((_) => http.Response(
        jsonEncode(<String, dynamic>{
          'code': '0000',
          'body': <String, dynamic>{
            'items': <dynamic>[
              <String, dynamic>{'time_stamp_ms': '1000', 'object_id': 1},
            ],
            'truncated': true,
          },
        }),
        200));

    final VehicleObjectsWindow w = await s.objectsWindow(0, 1000, 11000, 1500);

    expect(requests.single.url.path, '/api/detectedObjects/vehicleWindow');
    expect(jsonDecode(requests.single.body),
        <String, dynamic>{'vehicle_id': 0, 'from': 1000, 'to': 11000, 'limit': 1500});
    expect(w.rows, hasLength(1));
    expect(w.truncated, isTrue);
  });

  test('no objects API on the server (404): VehicleObjectsUnavailable', () async {
    final MapRepositoryHistorySource s = source((_) => http.Response('Cannot POST', 404));
    await expectLater(s.objectsWindow(10, 1, 2, 3), throwsA(isA<VehicleObjectsUnavailable>()));
  });

  test('another error stays an error (the controller pauses and tries again)', () async {
    final MapRepositoryHistorySource s = source((_) => http.Response('{}', 500));
    await expectLater(s.objectsWindow(10, 1, 2, 3), throwsA(isNot(isA<VehicleObjectsUnavailable>())));
  });

  test('count only: history with cursor 0 (no page is read), the answer is its totalCount', () async {
    final MapRepositoryHistorySource s = source((_) => http.Response(
        jsonEncode(<String, dynamic>{
          'code': '0000',
          'body': <String, dynamic>{'items': <dynamic>[], 'totalCount': 16793, 'nextCursor': null, 'prevCursor': null},
        }),
        200));

    final int n = await s.historyCount(10, 1000, 3600999);

    expect(requests.single.url.path, '/api/vehicle/history');
    expect(jsonDecode(requests.single.body), <String, dynamic>{
      'vehicle_id': 10,
      'from': 1000,
      'to': 3600999,
      'limit': 1,
      'cursor': 0,
      'direction': 'next',
    });
    expect(n, 16793);
  });

  test('count only: an answer without totalCount or an HTTP error is an error, never 0', () async {
    final MapRepositoryHistorySource noCount = source((_) => http.Response(
        jsonEncode(<String, dynamic>{'code': '0000', 'body': <String, dynamic>{'items': <dynamic>[]}}), 200));
    await expectLater(noCount.historyCount(10, 1, 2), throwsA(anything));
    final MapRepositoryHistorySource failing = source((_) => http.Response('{}', 500));
    await expectLater(failing.historyCount(10, 1, 2), throwsA(anything));
  });
}
