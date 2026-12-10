import 'dart:convert';

import 'package:get/get.dart';
import 'package:http/http.dart' as http;

import '../controller/user_controller.dart';
import 'base_repository.dart';

/// The HTTP calls of the map (same endpoints and request bodies as infra_vehicle_map.dart).
/// Device numbers are sent as they are: 0 is a real device (spec uint8 0–255).
/// Every call goes through the shared 401 refresh-and-retry helper and has its own timeout.
class MapRepository extends BaseRepository {
  /// [client] is for tests; by default the shared top-level http client is used.
  MapRepository({http.Client? client}) : _client = client;

  final http.Client? _client;

  Map<String, String> _headers() {
    final Map<String, String> headers = <String, String>{
      'Content-Type': 'application/json; charset=utf-8',
    };
    if (Get.isRegistered<UserController>()) {
      final String token = Get.find<UserController>().accessToken ?? '';
      if (token.isNotEmpty) {
        headers['x-access-token'] = token;
      }
    }
    return headers;
  }

  Future<http.Response> _post(String path, Map<String, dynamic> body, Duration timeout) {
    final Uri uri = buildApiUri(path);
    final String encoded = jsonEncode(body);
    final http.Client? client = _client;

    // Headers are rebuilt on each send so the retry carries the refreshed token.
    Future<http.Response> send(bool _) {
      final Future<http.Response> request = client != null
          ? client.post(uri, headers: _headers(), body: encoded)
          : http.post(uri, headers: _headers(), body: encoded);
      return request.timeout(timeout);
    }

    if (!Get.isRegistered<UserController>()) return send(false);
    return sendAuthorized(send);
  }

  Future<http.Response> requestGeocode(double latitude, double longitude) => _post(
        '/api/activity/geocode',
        <String, dynamic>{'latitude': latitude, 'longitude': longitude},
        const Duration(seconds: 5),
      );

  Future<http.Response> requestVehicleObjects(Map<String, dynamic> params) =>
      _post('/api/detectedObjects/byVehicleInfo', params, requestTimeout);

  Future<http.Response> requestVehicleObjectsBatch(List<int> vehicleIds) => _post(
        '/api/detectedObjects/byMultipleVehicles',
        <String, dynamic>{'vehicle_ids': vehicleIds, 'latest_only': true},
        const Duration(seconds: 8),
      );

  Future<http.Response> requestInfraObjects(int infraId) => _post(
        '/api/detectedObjects/byInfraInfo',
        <String, dynamic>{'infra_id': infraId, 'limit': 500, 'offset': 0},
        const Duration(seconds: 5),
      );

  Future<http.Response> requestVehicleStatus(int limit) => _post(
        '/api/vehicle/status',
        <String, dynamic>{'limit': limit, 'offset': 0},
        const Duration(seconds: 3),
      );

  /// Latest status row of one vehicle (3D objects view).
  Future<http.Response> requestVehicleStatusOne(int vehicleId) => _post(
        '/api/vehicle/status',
        <String, dynamic>{'vehicle_id': vehicleId, 'limit': 1, 'offset': 0},
        const Duration(seconds: 3),
      );

  /// Objects of the latest packet of one infra (3D objects view).
  Future<http.Response> requestInfraObjectsLatest(int infraId) => _post(
        '/api/detectedObjects/byInfraInfo',
        <String, dynamic>{'infra_id': infraId, 'latest_only': true, 'limit': 500, 'offset': 0},
        const Duration(seconds: 5),
      );

  /// Days with data of one vehicle (KST dates, operation minutes) — the timeline calendar.
  Future<http.Response> requestVehicleOperationDays({required int vehicleId, int days = 180}) => _post(
        '/api/vehicle/dailyOperationStats',
        <String, dynamic>{'vehicle_id': vehicleId, 'days': days},
        const Duration(seconds: 8),
      );

  /// Recorded packets of one vehicle in [fromMs]..[toMs] (newest [limit] first) — the timeline.
  Future<http.Response> requestVehicleHistoryWindow({
    required int vehicleId,
    required int fromMs,
    required int toMs,
    required int limit,
  }) =>
      _post(
        '/api/vehicle/history',
        <String, dynamic>{'vehicle_id': vehicleId, 'from': fromMs, 'to': toMs, 'limit': limit, 'offset': 0},
        const Duration(seconds: 8),
      );

  /// How many packets one vehicle sent in [fromMs]..[toMs], without the packets — the timeline.
  /// Cursor 0 asks for the rows older than history id 0 (there are none), so the page query ends
  /// at once and the server only counts, on its (vehicle_id, time_stamp) index. A page request
  /// over a long range (LIMIT 1 over an hour) makes the database walk the whole table instead.
  Future<http.Response> requestVehicleHistoryCount({
    required int vehicleId,
    required int fromMs,
    required int toMs,
  }) =>
      _post(
        '/api/vehicle/history',
        <String, dynamic>{
          'vehicle_id': vehicleId,
          'from': fromMs,
          'to': toMs,
          'limit': 1,
          'cursor': 0,
          'direction': 'next',
        },
        const Duration(seconds: 8),
      );

  /// Objects one vehicle saw in [fromMs]..[toMs] (at most 10 s, oldest first) — the timeline.
  /// Timeline of an infra: the KST days of the last [days] with packets (index probes on the server).
  Future<http.Response> requestInfraReplayDays({required int infraId, int days = 120}) => _post(
        '/api/infra/replayDays',
        <String, dynamic>{'infra_id': infraId, 'days': days},
        const Duration(seconds: 8),
      );

  /// Timeline of an infra: the hours of one KST day with packets.
  Future<http.Response> requestInfraReplayHours({required int infraId, required int dayStartMs}) => _post(
        '/api/infra/replayHours',
        <String, dynamic>{'infra_id': infraId, 'day_start_ms': dayStartMs},
        const Duration(seconds: 8),
      );

  /// Timeline of an infra: its objects in at most 10 s (read-only).
  Future<http.Response> requestInfraObjectWindow({
    required int infraId,
    required int fromMs,
    required int toMs,
    required int limit,
  }) =>
      _post(
        '/api/detectedObjects/infraWindow',
        <String, dynamic>{'infra_id': infraId, 'from': fromMs, 'to': toMs, 'limit': limit},
        const Duration(seconds: 8),
      );

  Future<http.Response> requestVehicleObjectWindow({
    required int vehicleId,
    required int fromMs,
    required int toMs,
    required int limit,
  }) =>
      _post(
        '/api/detectedObjects/vehicleWindow',
        <String, dynamic>{'vehicle_id': vehicleId, 'from': fromMs, 'to': toMs, 'limit': limit},
        const Duration(seconds: 8),
      );

  Future<http.Response> requestInfraStatus(int limit) => _post(
        '/api/infra/status',
        <String, dynamic>{'limit': limit, 'offset': 0, 'include_objects': false},
        const Duration(seconds: 5),
      );
}
