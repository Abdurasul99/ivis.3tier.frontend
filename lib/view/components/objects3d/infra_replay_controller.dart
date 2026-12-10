// Infra timeline: plays one recorded KST day of an infra (KIAPI roadside sensor). An infra does not
// move, so only its objects are loaded. Light for the server: the days and the hour strip are index
// probes (which days / hours have packets), the objects come in windows of at most 10 s ahead of the
// playhead; every request waits for the previous one, at most one starts per minRequestGap, a
// window that comes back cut is halved, and a failed request pauses loading for a few seconds.
// An hour known to hold no objects is jumped over.

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:math' as math;

import 'package:http/http.dart' as http;

import '../../../viewmodel/repository/map_repository.dart';
import 'vehicle_replay.dart';
import 'vehicle_replay_controller.dart';

/// A day of an infra's timeline: only that it has packets (an infra has no driving minutes).
class InfraDay extends VehicleOperationDay {
  const InfraDay(DateTime date) : super(date: date, operationMin: 0, maxKph: 0, records: 0);
}

abstract class InfraHistorySource {
  /// Days with packets, newest first.
  Future<List<VehicleOperationDay>> objectDays(int infraId);

  /// Per hour 0-23 of the KST day starting at [dayStartMs]: 1 when it has packets, else 0.
  Future<List<int>> objectHours(int infraId, int dayStartMs);

  /// The objects of [fromMs]..[toMs] (at most 10 s), oldest first.
  Future<VehicleObjectsWindow> objectsWindow(int infraId, int fromMs, int toMs, int limit);
}

/// The source on the read-only APIs (replayDays / replayHours, infraWindow for objects).
class MapRepositoryInfraHistorySource implements InfraHistorySource {
  MapRepositoryInfraHistorySource([MapRepository? repository]) : _repo = repository ?? MapRepository();

  final MapRepository _repo;

  static dynamic _body(http.Response resp) {
    if (resp.statusCode != 200) throw StateError('HTTP ${resp.statusCode}');
    final dynamic decoded = jsonDecode(resp.body);
    if (decoded is Map && decoded.containsKey('body')) return decoded['body'];
    return decoded;
  }

  static int _int(dynamic v) => v is num ? v.round() : (num.tryParse('$v') ?? 0).round();

  @override
  Future<List<VehicleOperationDay>> objectDays(int infraId) async {
    final dynamic body = _body(await _repo.requestInfraReplayDays(infraId: infraId));
    final List<VehicleOperationDay> out = <VehicleOperationDay>[];
    if (body is! List) return out;
    for (final dynamic r in body) {
      if (r is! Map) continue;
      final DateTime? d = DateTime.tryParse('${r['date_kst']}');
      if (d == null) continue;
      out.add(InfraDay(DateTime(d.year, d.month, d.day)));
    }
    out.sort((VehicleOperationDay a, VehicleOperationDay b) => b.date.compareTo(a.date));
    return out;
  }

  @override
  Future<List<int>> objectHours(int infraId, int dayStartMs) async {
    final dynamic body = _body(await _repo.requestInfraReplayHours(infraId: infraId, dayStartMs: dayStartMs));
    final List<int> out = List<int>.filled(24, 0);
    if (body is! List) return out;
    for (final dynamic r in body) {
      if (r is! Map) continue;
      final int h = (_int(r['hour_start_ms']) - dayStartMs) ~/ (3600 * 1000);
      if (h >= 0 && h < 24) out[h] = 1;
    }
    return out;
  }

  @override
  Future<VehicleObjectsWindow> objectsWindow(int infraId, int fromMs, int toMs, int limit) async {
    final http.Response resp =
        await _repo.requestInfraObjectWindow(infraId: infraId, fromMs: fromMs, toMs: toMs, limit: limit);
    if (resp.statusCode == 404) throw const VehicleObjectsUnavailable();
    final dynamic body = _body(resp);
    if (body is Map) {
      final dynamic items = body['items'];
      return VehicleObjectsWindow(rows: items is List ? items : const <dynamic>[], truncated: body['truncated'] == true);
    }
    return VehicleObjectsWindow(rows: body is List ? body : const <dynamic>[], truncated: false);
  }
}

class InfraReplayController extends Objects3DReplay {
  InfraReplayController({
    required this.infraId,
    required InfraHistorySource source,
    this.minRequestGap = const Duration(milliseconds: 300),
    int Function()? clock,
  })  : _source = source,
        _now = clock ?? (() => DateTime.now().millisecondsSinceEpoch);

  final int infraId;
  final InfraHistorySource _source;
  final Duration minRequestGap;
  final int Function() _now;

  @override
  int get deviceId => infraId;

  static const int _hourMs = 3600 * 1000;
  static const int _maxWindowMs = 10000; // the server's limit for one window
  static const int _limit = 1500;
  static const int _failPauseMs = 3000;
  // a packet's objects are shown until the next packet (at most this long)
  static const int _objectsMaxAgeMs = 500;
  static const int _objectsKeepMs = 30000;
  // objects can arrive late: an hour counts as ended this long after its end
  static const int _lateDataMs = 5 * 60 * 1000;

  // ── calendar ──
  @override
  List<VehicleOperationDay> days = <VehicleOperationDay>[];
  @override
  bool loadingDays = false;
  @override
  bool daysFailed = false;

  @override
  bool hasData(DateTime d) =>
      days.any((VehicleOperationDay x) => x.date.year == d.year && x.date.month == d.month && x.date.day == d.day);

  // ── the chosen day ──
  @override
  DateTime? day;
  @override
  List<int?> hourCounts = List<int?>.filled(24, null);
  @override
  bool loadingDay = false;
  int _hourCountsAtMs = 0;

  @override
  int get dayStartMs => kstDayStartMs(day!);
  @override
  int get dayEndMs => kstDayEndMs(day!);

  // ── playback ──
  @override
  int? playheadMs;
  @override
  bool playing = false;
  @override
  int speed = 1;
  @override
  List<int> speeds = List<int>.of(kReplaySpeeds);
  @override
  bool ended = false;
  @override
  bool buffering = false;
  @override
  bool failed = false;
  @override
  int? lastSkippedGapMs;

  /// The server has no infra window API (404): no objects this session.
  bool objectsUnavailable = false;

  final SplayTreeMap<int, List<dynamic>> _byTs = SplayTreeMap<int, List<dynamic>>();
  int _coveredToMs = 0; // every object up to here is loaded
  int _windowMs = 2000; // first window small: its size tells how busy the junction is
  Future<void>? _fetching;
  Future<void> _requestChain = Future<void>.value();
  int _gen = 0;
  int _lastRequestMs = 0;
  int _failedAtMs = 0;
  bool _disposed = false;

  /// The objects of the packet at the playhead (empty when none is within half a second).
  @override
  List<dynamic> get currentObjects {
    final int? t = playheadMs;
    if (t == null) return const <dynamic>[];
    final int? k = _byTs.lastKeyBefore(t + 1);
    if (k == null || t - k > _objectsMaxAgeMs) return const <dynamic>[];
    return _byTs[k]!;
  }

  /// Time of the packet shown at the playhead, or null.
  int? get currentPacketMs {
    final int? t = playheadMs;
    if (t == null) return null;
    final int? k = _byTs.lastKeyBefore(t + 1);
    return (k == null || t - k > _objectsMaxAgeMs) ? null : k;
  }

  // the end of the day, or now for today (nothing can be loaded past now)
  int get _endMs => math.min(dayEndMs, _now() - 2000);

  // one request at a time, at most one start per minRequestGap
  Future<T?> _queued<T>(Future<T> Function() run) {
    final Completer<T?> done = Completer<T?>();
    _requestChain = _requestChain.then((_) async {
      final int wait = _lastRequestMs + minRequestGap.inMilliseconds - _now();
      if (wait > 0) await Future<void>.delayed(Duration(milliseconds: wait));
      _lastRequestMs = _now();
      try {
        done.complete(await run());
      } on VehicleObjectsUnavailable {
        objectsUnavailable = true;
        done.complete(null);
      } catch (_) {
        failed = true;
        _failedAtMs = _now();
        done.complete(null);
      }
    });
    return done.future;
  }

  @override
  Future<void> loadDays() async {
    loadingDays = true;
    daysFailed = false;
    _notify();
    try {
      days = await _source.objectDays(infraId);
    } catch (_) {
      daysFailed = true;
    }
    loadingDays = false;
    _notify();
  }

  @override
  Future<void> selectDay(DateTime d) async {
    final int gen = ++_gen;
    day = DateTime(d.year, d.month, d.day);
    playing = false;
    ended = false;
    failed = false;
    lastSkippedGapMs = null;
    _byTs.clear();
    playheadMs = null;
    hourCounts = List<int?>.filled(24, null);
    loadingDay = true;
    _notify();
    try {
      final List<int> h = await _source.objectHours(infraId, dayStartMs);
      if (gen != _gen || _disposed) return;
      hourCounts = h.map<int?>((int c) => c).toList();
      _hourCountsAtMs = _now();
    } catch (_) {
      if (gen != _gen || _disposed) return;
      // unknown hours: nothing is skipped
    }
    loadingDay = false;
    int start = dayStartMs;
    for (int i = 0; i < 24; i++) {
      final int? c = hourCounts[i];
      if (c == null || c > 0) {
        start = dayStartMs + i * _hourMs;
        break;
      }
    }
    playheadMs = start;
    _coveredToMs = start - 1;
    _windowMs = 2000;
    _updateSpeeds();
    _notify();
    _maybeFetch();
  }

  bool _knownEmptyHour(int tMs) {
    final int h = (tMs - dayStartMs) ~/ _hourMs;
    if (h < 0 || h > 23) return false;
    final int? c = hourCounts[h];
    final int hourEnd = dayStartMs + (h + 1) * _hourMs;
    return c == 0 && _hourCountsAtMs - hourEnd >= _lateDataMs;
  }

  // the first time at or after tMs that is not in a known empty hour (null: none that day)
  int? _nextDataTime(int tMs) {
    int t = tMs;
    while (t <= dayEndMs && _knownEmptyHour(t)) {
      t = dayStartMs + ((t - dayStartMs) ~/ _hourMs + 1) * _hourMs;
    }
    return t <= dayEndMs ? t : null;
  }

  @override
  Future<void> seek(int tMs) async {
    if (day == null) return;
    _gen++;
    final int t = tMs.clamp(dayStartMs, dayEndMs);
    final int? next = _nextDataTime(t);
    playheadMs = next ?? t;
    ended = next == null;
    buffering = false;
    _byTs.clear();
    _coveredToMs = playheadMs! - 1;
    _notify();
    _maybeFetch();
  }

  @override
  void play() {
    if (playheadMs == null || ended) return;
    playing = true;
    _notify();
    _maybeFetch();
  }

  @override
  void pause() {
    playing = false;
    _notify();
  }

  @override
  void setSpeed(int s) {
    if (!speeds.contains(s)) return;
    speed = s;
    _notify();
    _maybeFetch();
  }

  void _updateSpeeds() {
    speeds = replaySpeedsFor(_windowMs);
    if (!speeds.contains(speed)) speed = speeds.where((int s) => s <= speed).fold(1, math.max);
  }

  @override
  void advance(Duration elapsed) {
    if (_disposed || day == null) return;
    if (failed && _now() - _failedAtMs >= _failPauseMs) failed = false;
    _maybeFetch();
    final int? t = playheadMs;
    if (!playing || t == null) return;
    int next = t + elapsed.inMilliseconds * speed;
    if (_knownEmptyHour(next)) {
      final int? data = _nextDataTime(next);
      if (data == null) {
        _finish();
        return;
      }
      lastSkippedGapMs = data - t;
      next = data;
      _byTs.clear();
      _coveredToMs = data - 1;
    }
    if (next >= _endMs) {
      if (_coveredToMs >= _endMs) {
        playheadMs = _endMs;
        _finish();
        return;
      }
    }
    // never ahead of the loaded objects: wait for them
    buffering = next > _coveredToMs;
    playheadMs = math.min(next, math.max(t, _coveredToMs));
    _prune();
    _notify();
    _maybeFetch();
  }

  void _finish() {
    playing = false;
    ended = true;
    buffering = false;
    _notify();
  }

  void _prune() {
    final int? t = playheadMs;
    if (t == null) return;
    while (_byTs.isNotEmpty && _byTs.firstKey()! < t - _objectsKeepMs) {
      _byTs.remove(_byTs.firstKey());
    }
  }

  int get _lookaheadMs => math.max(5000, 4000 * speed);

  void _maybeFetch() {
    if (_disposed || day == null || playheadMs == null || _fetching != null || objectsUnavailable) return;
    if (failed && _now() - _failedAtMs < _failPauseMs) return;
    if (_coveredToMs >= _endMs || _coveredToMs >= playheadMs! + _lookaheadMs) return;
    final int gen = _gen;
    _fetching = _fetchNext(gen).whenComplete(() {
      _fetching = null;
      if (!_disposed) {
        _notify();
        _maybeFetch();
      }
    });
  }

  Future<void> _fetchNext(int gen) async {
    int from = _coveredToMs + 1;
    final int? data = _nextDataTime(from);
    if (data == null) {
      _coveredToMs = dayEndMs;
      return;
    }
    from = data;
    final int to = math.min(from + _windowMs - 1, _endMs);
    if (to < from) return;
    final VehicleObjectsWindow? w =
        await _queued<VehicleObjectsWindow>(() => _source.objectsWindow(infraId, from, to, _limit));
    if (w == null || gen != _gen || _disposed) return;
    if (w.truncated) {
      // more objects than a page: a shorter window, same start
      _windowMs = math.max(500, _windowMs ~/ 2);
      _updateSpeeds();
      return;
    }
    for (final dynamic row in w.rows) {
      if (row is! Map) continue;
      final dynamic v = row['time_stamp_ms'] ?? row['time_stamp'];
      final int? ts = v is num ? v.round() : num.tryParse('$v')?.round();
      if (ts == null) continue;
      (_byTs[ts] ??= <dynamic>[]).add(row);
    }
    _coveredToMs = to;
    // next window: about 80 % of a page at this junction's object rate, at most 10 s
    final int span = to - from + 1;
    if (w.rows.isNotEmpty) {
      final double perMs = w.rows.length / span;
      _windowMs = (0.8 * _limit / perMs).round().clamp(500, _maxWindowMs);
    } else {
      _windowMs = _maxWindowMs;
    }
    _updateSpeeds();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
