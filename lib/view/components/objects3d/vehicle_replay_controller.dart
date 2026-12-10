// Vehicle timeline: plays one recorded KST day of a vehicle. Loads the days with data (the
// calendar), the packets per hour of the chosen day, and the day in small windows ahead of the
// playhead. Light for the server: every request waits for the previous one, the first window is
// small and later ones keep a response near 150 KB (history rows carry the vehicle's current
// objects), speeds are limited so windows are requested at most once a second, and a failed
// request pauses loading for a few seconds. Packets are paged only in windows of at most a
// minute; the hour strip and the search for the next data ask only counts, an hour at most.

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../../../viewmodel/repository/map_repository.dart';
import 'vehicle_replay.dart';

/// One KST day with data of a vehicle (from the pre-aggregated daily table).
class VehicleOperationDay {
  const VehicleOperationDay({required this.date, required this.operationMin, required this.maxKph, required this.records});

  final DateTime date;
  final double operationMin;
  final double maxKph;
  final int records;
}

/// One /api/vehicle/history response: the newest rows of the range, the response size, the count.
class VehicleHistoryWindow {
  const VehicleHistoryWindow({required this.rows, required this.bytes, required this.totalCount});

  final List<dynamic> rows;
  final int bytes;
  final int totalCount;
}

abstract class VehicleHistorySource {
  Future<List<VehicleOperationDay>> operationDays(int vehicleId);

  /// The packets of a short range (the controller keeps it at most a minute long).
  Future<VehicleHistoryWindow> historyWindow(int vehicleId, int fromMs, int toMs, int limit);

  /// Only the number of packets in a range (the hour strip and the search for the next data).
  Future<int> historyCount(int vehicleId, int fromMs, int toMs);
}

/// One /api/detectedObjects/vehicleWindow response: the objects of the range, oldest first;
/// [truncated] when the page limit cut it.
class VehicleObjectsWindow {
  const VehicleObjectsWindow({required this.rows, required this.truncated});

  final List<dynamic> rows;
  final bool truncated;
}

/// The objects API is not on this server (404): the timeline goes on without past objects.
class VehicleObjectsUnavailable implements Exception {
  const VehicleObjectsUnavailable();
}

/// Past objects of a vehicle (a source may offer them besides the positions).
abstract class VehicleObjectsSource {
  Future<VehicleObjectsWindow> objectsWindow(int vehicleId, int fromMs, int toMs, int limit);
}

/// The source on the read-only APIs (positions: vehicle history; objects: vehicleWindow).
class MapRepositoryHistorySource implements VehicleHistorySource, VehicleObjectsSource {
  MapRepositoryHistorySource([MapRepository? repository]) : _repo = repository ?? MapRepository();

  final MapRepository _repo;

  static dynamic _body(http.Response resp) {
    if (resp.statusCode != 200) throw StateError('HTTP ${resp.statusCode}');
    final dynamic decoded = jsonDecode(resp.body);
    if (decoded is Map && decoded.containsKey('body')) return decoded['body'];
    return decoded;
  }

  static double _num(dynamic v) => v is num ? v.toDouble() : double.tryParse('$v') ?? 0;

  @override
  Future<List<VehicleOperationDay>> operationDays(int vehicleId) async {
    final dynamic body = _body(await _repo.requestVehicleOperationDays(vehicleId: vehicleId));
    final List<VehicleOperationDay> out = <VehicleOperationDay>[];
    if (body is! List) return out;
    for (final dynamic r in body) {
      if (r is! Map) continue;
      final DateTime? d = DateTime.tryParse('${r['date_kst']}');
      if (d == null) continue;
      out.add(VehicleOperationDay(
        date: DateTime(d.year, d.month, d.day),
        operationMin: _num(r['operation_time_min']),
        maxKph: _num(r['max_kph']),
        records: _num(r['total_records']).round(),
      ));
    }
    return out;
  }

  @override
  Future<VehicleHistoryWindow> historyWindow(int vehicleId, int fromMs, int toMs, int limit) async {
    final http.Response resp =
        await _repo.requestVehicleHistoryWindow(vehicleId: vehicleId, fromMs: fromMs, toMs: toMs, limit: limit);
    final dynamic body = _body(resp);
    List<dynamic> rows = const <dynamic>[];
    int total = 0;
    if (body is Map) {
      final dynamic items = body['items'];
      if (items is List) rows = items;
      total = _num(body['totalCount']).round();
    } else if (body is List) {
      rows = body;
      total = body.length;
    }
    return VehicleHistoryWindow(rows: rows, bytes: resp.bodyBytes.length, totalCount: math.max(total, rows.length));
  }

  @override
  Future<int> historyCount(int vehicleId, int fromMs, int toMs) async {
    final dynamic body =
        _body(await _repo.requestVehicleHistoryCount(vehicleId: vehicleId, fromMs: fromMs, toMs: toMs));
    if (body is Map && body['totalCount'] != null) return _num(body['totalCount']).round();
    throw StateError('no totalCount in the answer');
  }

  @override
  Future<VehicleObjectsWindow> objectsWindow(int vehicleId, int fromMs, int toMs, int limit) async {
    final http.Response resp =
        await _repo.requestVehicleObjectWindow(vehicleId: vehicleId, fromMs: fromMs, toMs: toMs, limit: limit);
    if (resp.statusCode == 404) throw const VehicleObjectsUnavailable();
    final dynamic body = _body(resp);
    if (body is Map) {
      final dynamic items = body['items'];
      return VehicleObjectsWindow(rows: items is List ? items : const <dynamic>[], truncated: body['truncated'] == true);
    }
    return VehicleObjectsWindow(rows: body is List ? body : const <dynamic>[], truncated: false);
  }
}

/// What the timeline bar and the 3D panel need from a player of one recorded day: the calendar,
/// the hour strip of the chosen day and the playback. [VehicleReplayController] plays a vehicle's
/// day (positions and objects), InfraReplayController an infra's (objects only).
abstract class Objects3DReplay extends ChangeNotifier {
  int get deviceId;
  List<VehicleOperationDay> get days;
  bool get loadingDays;
  bool get daysFailed;
  bool hasData(DateTime d);
  DateTime? get day;

  /// Per hour 0-23 (KST) of [day]: packets (vehicle) or objects (infra); null = not known.
  List<int?> get hourCounts;
  bool get loadingDay;
  int get dayStartMs;
  int get dayEndMs;
  int? get playheadMs;
  bool get playing;
  int get speed;
  List<int> get speeds;
  bool get ended;
  bool get buffering;
  bool get failed;
  int? get lastSkippedGapMs;

  /// The recorded objects at the playhead.
  List<dynamic> get currentObjects;
  Future<void> loadDays();
  Future<void> selectDay(DateTime d);
  Future<void> seek(int tMs);
  void play();
  void pause();
  void setSpeed(int s);
  void advance(Duration elapsed);
}

class VehicleReplayController extends Objects3DReplay {
  VehicleReplayController({
    required this.vehicleId,
    required VehicleHistorySource source,
    this.minRequestGap = const Duration(milliseconds: 300),
    int Function()? clock,
  })  : _source = source,
        _objectsSource = source is VehicleObjectsSource ? source as VehicleObjectsSource : null,
        _now = clock ?? (() => DateTime.now().millisecondsSinceEpoch);

  final int vehicleId;

  @override
  int get deviceId => vehicleId;
  final VehicleHistorySource _source;
  final VehicleObjectsSource? _objectsSource;

  /// Least time between two requests.
  final Duration minRequestGap;
  final int Function() _now;

  static const int _hourMs = 3600 * 1000;
  // two samples further apart than this are a stretch without data: the playhead jumps over it
  static const int _skipGapMs = 10000;
  static const int _failPauseMs = 3000;
  static const int _trailMax = 4000;
  // past objects: one page per request; a packet's objects are shown until the next packet (at
  // most this long); objects far behind the playhead are dropped
  static const int _objectsLimit = 1500;
  static const int _objectsMaxAgeMs = 500;
  static const int _objectsKeepMs = 30000;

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

  /// Packets per hour (0-23, KST) of [day]; null = not loaded (yet / failed).
  @override
  List<int?> hourCounts = List<int?>.filled(24, null);
  @override
  bool loadingDay = false;
  // when the hour counts were loaded: a zero is trusted only for an hour that had ended by then
  int _hourCountsAtMs = 0;
  // packets can arrive late: an hour counts as ended this long after its end
  static const int _lateDataMs = 5 * 60 * 1000;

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

  /// The last request failed (loading pauses for a few seconds, then tries again).
  @override
  bool failed = false;

  /// Length of the last stretch without data the playhead jumped over.
  @override
  int? lastSkippedGapMs;
  ReplaySample? current;

  /// Event code at the playhead (held a few seconds after its packet), null when none.
  int? get currentEvent => playheadMs == null ? null : replayEventAt(_track, playheadMs!);
  final List<ReplaySample> _trail = <ReplaySample>[];
  List<ReplaySample> get trail => List<ReplaySample>.unmodifiable(_trail);

  /// The server has no objects API (404): no past objects this session.
  bool objectsUnavailable = false;

  // past objects by packet time
  final SplayTreeMap<int, List<dynamic>> _objectsByTs = SplayTreeMap<int, List<dynamic>>();
  int _objCoveredToMs = 0; // every object up to here is loaded
  int _objWindowMs = 10000;

  bool get _objectsOn => _objectsSource != null && !objectsUnavailable;

  /// The objects of the packet at the playhead (empty when none is within half a second).
  @override
  List<dynamic> get currentObjects {
    final int? t = playheadMs;
    if (!_objectsOn || t == null) return const <dynamic>[];
    final int? k = _objectsByTs.lastKeyBefore(t + 1);
    if (k == null || t - k > _objectsMaxAgeMs) return const <dynamic>[];
    return _objectsByTs[k]!;
  }

  // ── loaded data ──
  final List<ReplaySample> _track = <ReplaySample>[];
  int _coveredToMs = 0; // every packet up to here is in _track
  int _pageRows = 20; // first window small: its size tells how heavy a row is
  int _windowMs = 2000;
  Future<void>? _fetching;
  Future<void> _requestChain = Future<void>.value();
  int _gen = 0;
  int _lastRequestMs = 0;
  int _pausedUntilMs = 0;
  bool _disposed = false;

  /// Completes when no loading is running (tests).
  Future<void> get idle async {
    while (_fetching != null) {
      await _fetching;
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  // Every request (positions and objects) waits for the one before it and for [minRequestGap].
  Future<T?> _queued<T>(Future<T> Function() call) {
    final Completer<T?> done = Completer<T?>();
    _requestChain = _requestChain.then((_) async {
      if (_disposed) {
        done.complete(null);
        return;
      }
      final int wait = minRequestGap.inMilliseconds - (_now() - _lastRequestMs);
      if (wait > 0) await Future<void>.delayed(Duration(milliseconds: wait));
      if (_disposed) {
        done.complete(null);
        return;
      }
      _lastRequestMs = _now();
      try {
        final T w = await call();
        failed = false;
        done.complete(w);
      } on VehicleObjectsUnavailable {
        // no objects API here: never asked again, the positions go on
        objectsUnavailable = true;
        _objectsByTs.clear();
        _updateSpeeds();
        done.complete(null);
      } catch (_) {
        failed = true;
        _pausedUntilMs = _now() + _failPauseMs;
        done.complete(null);
      }
    });
    return done.future;
  }

  Future<VehicleHistoryWindow?> _request(int fromMs, int toMs, int limit) =>
      _queued<VehicleHistoryWindow>(() => _source.historyWindow(vehicleId, fromMs, toMs, limit));

  // Only counts: a page over a long range is slow for the database (see requestVehicleHistoryCount).
  Future<int?> _count(int fromMs, int toMs) => _queued<int>(() => _source.historyCount(vehicleId, fromMs, toMs));

  @override
  Future<void> loadDays() async {
    loadingDays = true;
    daysFailed = false;
    _notify();
    try {
      final List<VehicleOperationDay> list = await _source.operationDays(vehicleId);
      days = list.where((VehicleOperationDay d) => d.records > 0).toList()
        ..sort((VehicleOperationDay a, VehicleOperationDay b) => b.date.compareTo(a.date));
    } catch (_) {
      daysFailed = true;
    }
    loadingDays = false;
    _notify();
  }

  void _resetBuffer() {
    _track.clear();
    _trail.clear();
    _objectsByTs.clear();
    _objCoveredToMs = 0;
    current = null;
    ended = false;
    buffering = false;
    lastSkippedGapMs = null;
  }

  /// Chooses a KST day: packets per hour, then the playhead at the day's first data (paused).
  @override
  Future<void> selectDay(DateTime d) async {
    final int gen = ++_gen;
    playing = false;
    day = DateTime(d.year, d.month, d.day);
    hourCounts = List<int?>.filled(24, null);
    _hourCountsAtMs = 0;
    _resetBuffer();
    playheadMs = null;
    loadingDay = true;
    _notify();
    for (int h = 0; h < 24; h++) {
      final int from = dayStartMs + h * _hourMs;
      final int? n = await _count(from, from + _hourMs - 1);
      if (gen != _gen || _disposed) return;
      hourCounts[h] = n;
      _notify();
    }
    _hourCountsAtMs = _now();
    loadingDay = false;
    // the first hour with data, or one that could not be counted (the search finds where it starts)
    final int first = hourCounts.indexWhere((int? c) => c == null || c > 0);
    if (first < 0) {
      ended = true;
      _notify();
      return;
    }
    await seek(dayStartMs + first * _hourMs);
  }

  /// Moves the playhead to [tMs] of the day (or the next data after it); keeps playing / paused.
  @override
  Future<void> seek(int tMs) async {
    if (day == null || _disposed) return;
    final int gen = ++_gen;
    final int t = tMs.clamp(dayStartMs, dayEndMs);
    await idleRequests();
    if (gen != _gen || _disposed) return;
    _resetBuffer();
    _coveredToMs = t - 1;
    buffering = true;
    playheadMs = t;
    _notify();
    for (int i = 0; i < 40 && _track.isEmpty && _coveredToMs < dayEndMs; i++) {
      await _fetchNext(gen);
      if (gen != _gen || _disposed) return;
      if (failed) break;
    }
    buffering = false;
    if (_track.isEmpty) {
      playing = false;
      ended = !failed;
      _notify();
      return;
    }
    playheadMs = math.max(t, _track.first.tsMs);
    current = replaySampleAt(_track, playheadMs!);
    _pushTrail(current);
    _notify();
    // the objects around the first moment (a cut page shortens the window: tried again)
    _objCoveredToMs = playheadMs! - 1001;
    for (int i = 0; i < 4 && _objectsOn && _objCoveredToMs < playheadMs!; i++) {
      await _fetchObjects(gen);
      if (gen != _gen || _disposed || failed) return;
    }
    _notify();
    // a few seconds ahead before play starts (the first window is small on purpose)
    for (int i = 0; i < 10 && _track.last.tsMs - playheadMs! < _lookaheadMs && _coveredToMs < dayEndMs; i++) {
      await _fetchNext(gen);
      if (gen != _gen || _disposed || failed) return;
    }
  }

  int get _lookaheadMs => math.max(5000, 4000 * speed);

  /// Waits for loading started before a seek (its result is thrown away).
  Future<void> idleRequests() => _requestChain;

  // One window after _coveredToMs: adds its samples, or finds where the data goes on.
  Future<void> _fetchNext(int gen) async {
    final int from = _coveredToMs + 1;
    if (from > dayEndMs) {
      _coveredToMs = dayEndMs;
      return;
    }
    final int to = math.min(from + _windowMs - 1, dayEndMs);
    final VehicleHistoryWindow? w = await _request(from, to, _pageRows);
    if (w == null || gen != _gen || _disposed) return;
    if (w.rows.isNotEmpty) _pageRows = replayPageRows(bytes: w.bytes, rows: w.rows.length);
    if (w.totalCount > w.rows.length) {
      // more packets than one page: only the newest came back — a shorter window, same start
      _windowMs = math.max(500, _windowMs ~/ 2);
      _updateSpeeds();
      return;
    }
    final List<ReplaySample> samples = parseReplayRows(w.rows);
    if (samples.isEmpty) {
      final int? next = await _findNextData(to + 1, dayEndMs, gen);
      if (gen != _gen || _disposed) return;
      // a failed count is not "no more data": the same search runs again after the pause
      if (failed) return;
      _coveredToMs = next == null ? dayEndMs : next - 1;
      return;
    }
    _track.addAll(samples.where((ReplaySample s) => _track.isEmpty || s.tsMs > _track.last.tsMs));
    _coveredToMs = to;
    if (samples.length >= 2) {
      final double perMs = samples.length / (to - from + 1);
      _windowMs = (0.9 * _pageRows / perMs).round().clamp(500, 60000);
    }
    _updateSpeeds();
  }

  void _updateSpeeds() {
    final List<int> positions = replaySpeedsFor(_windowMs);
    final List<int> objects = _objectsOn ? replaySpeedsFor(_objWindowMs) : positions;
    speeds = positions.where(objects.contains).toList();
    if (!speeds.contains(speed)) speed = speeds.where((int s) => s <= speed).fold(1, math.max);
  }

  static int? _intOf(dynamic v) => v is num ? v.round() : num.tryParse('$v')?.round();

  // One window of past objects after _objCoveredToMs, only where positions are loaded: a stretch
  // without data is jumped over, never asked for.
  Future<void> _fetchObjects(int gen) async {
    final VehicleObjectsSource? src = _objectsSource;
    if (src == null || objectsUnavailable || day == null) return;
    final int i = _firstAfter(_objCoveredToMs);
    if (i >= _track.length) return; // wait for the positions
    int from = _objCoveredToMs + 1;
    if (_track[i].tsMs > from + 1000) from = _track[i].tsMs - 1000;
    if (from > dayEndMs) return;
    final int to = math.min(from + _objWindowMs - 1, dayEndMs);
    final VehicleObjectsWindow? w =
        await _queued<VehicleObjectsWindow>(() => src.objectsWindow(vehicleId, from, to, _objectsLimit));
    if (w == null || gen != _gen || _disposed) return;
    if (w.truncated) {
      // more objects than a page: a shorter window, same start
      _objWindowMs = math.max(1000, _objWindowMs ~/ 2);
      _updateSpeeds();
      return;
    }
    for (final dynamic row in w.rows) {
      if (row is! Map) continue;
      final int? ts = _intOf(row['time_stamp_ms'] ?? row['time_stamp']);
      if (ts == null) continue;
      (_objectsByTs[ts] ??= <dynamic>[]).add(row);
    }
    _objCoveredToMs = to;
    _pruneObjects();
  }

  void _pruneObjects() {
    final int? t = playheadMs;
    if (t == null) return;
    final int? oldest = _objectsByTs.isEmpty ? null : _objectsByTs.firstKey();
    if (oldest == null || oldest >= t - _objectsKeepMs) return;
    _objectsByTs.removeWhere((int k, _) => k < t - _objectsKeepMs);
  }

  bool get _needObjects {
    final int? t = playheadMs;
    if (!_objectsOn || t == null || _objCoveredToMs >= dayEndMs) return false;
    if (_objCoveredToMs - t > _lookaheadMs) return false;
    return _firstAfter(_objCoveredToMs) < _track.length;
  }

  // The start of the first data in fromMs..toMs; null when the range has none or a request failed
  // ([failed] tells which). Asks only packet counts, hour by hour (never a longer range), and
  // skips without a request the hours the hour strip already knows to be empty.
  Future<int?> _findNextData(int fromMs, int toMs, int gen) async {
    int from = fromMs;
    while (from <= toMs) {
      final int hourEnd = math.min(toMs, _hourEndOf(from));
      if (!_knownEmptyHour(from)) {
        final int? n = await _count(from, hourEnd);
        if (n == null || gen != _gen || _disposed) return null;
        if (n > 0) return _narrowToData(from, hourEnd, gen);
      }
      from = hourEnd + 1;
    }
    return null;
  }

  // The start of the data in fromMs..toMs (it has some), by halving the range on packet counts.
  Future<int?> _narrowToData(int fromMs, int toMs, int gen) async {
    int lo = fromMs;
    int hi = toMs;
    while (hi - lo > math.max(_windowMs, 1000)) {
      final int mid = lo + (hi - lo) ~/ 2;
      final int? n = await _count(lo, mid);
      if (n == null || gen != _gen || _disposed) return null;
      if (n > 0) {
        hi = mid;
      } else {
        lo = mid + 1;
      }
    }
    return lo;
  }

  // The last millisecond of the day's hour that holds [tMs].
  int _hourEndOf(int tMs) {
    final int h = ((tMs - dayStartMs) ~/ _hourMs).clamp(0, 23);
    return dayStartMs + (h + 1) * _hourMs - 1;
  }

  // The hour strip counted 0 for the hour of [tMs], and that hour had ended when it was counted.
  bool _knownEmptyHour(int tMs) {
    final int h = (tMs - dayStartMs) ~/ _hourMs;
    if (h < 0 || h > 23 || hourCounts[h] != 0) return false;
    return dayStartMs + (h + 1) * _hourMs + _lateDataMs <= _hourCountsAtMs;
  }

  void _pushTrail(ReplaySample? s) {
    if (s == null) return;
    if (_trail.isNotEmpty && replayDistance(_trail.last, s) < 1.0) return;
    _trail.add(s);
    if (_trail.length > _trailMax) _trail.removeRange(0, _trail.length - _trailMax);
  }

  @override
  void play() {
    if (_disposed || playheadMs == null) return;
    if (ended) return;
    playing = true;
    _notify();
    _maybeFetch();
  }

  @override
  void pause() {
    if (!playing) return;
    playing = false;
    _notify();
  }

  @override
  void setSpeed(int s) {
    final int allowed = speeds.where((int x) => x <= s).fold(1, math.max);
    if (allowed == speed) return;
    speed = allowed;
    _notify();
  }

  /// Moves the playhead by [elapsed] × speed (called about ten times a second while shown).
  @override
  void advance(Duration elapsed) {
    if (_disposed || !playing || playheadMs == null || day == null) return;
    int target = playheadMs! + (elapsed.inMicroseconds * speed / 1000).round();
    if (_track.isEmpty) {
      buffering = true;
      _maybeFetch();
      _notify();
      return;
    }
    final int lastTs = _track.last.tsMs;
    if (target > lastTs) {
      if (_coveredToMs >= dayEndMs && _fetching == null) {
        playheadMs = lastTs;
        current = replaySampleAt(_track, lastTs);
        _pushTrail(current);
        playing = false;
        ended = true;
        buffering = false;
        _notify();
        return;
      }
      target = lastTs; // waits at the last loaded packet for the next window
      buffering = true;
    } else {
      buffering = false;
    }
    // a stretch without data inside the loaded packets: jump to where the data goes on
    final int i = _firstAfter(playheadMs!);
    if (i > 0 && i < _track.length) {
      final ReplaySample prev = _track[i - 1];
      final ReplaySample next = _track[i];
      if (next.tsMs - prev.tsMs > _skipGapMs && target > prev.tsMs + kReplayMaxGapMs) {
        lastSkippedGapMs = next.tsMs - prev.tsMs;
        target = next.tsMs;
        buffering = false;
      }
    }
    playheadMs = target;
    current = replaySampleAt(_track, target);
    _pushTrail(current);
    // the playhead jumped past the loaded objects: load from here on
    if (_objectsOn && _objCoveredToMs < target - _objWindowMs - 1000) _objCoveredToMs = target - 1001;
    _pruneObjects();
    _maybeFetch();
    _notify();
  }

  // Index of the first loaded packet after [tMs] (track length when none).
  int _firstAfter(int tMs) {
    int lo = 0;
    int hi = _track.length;
    while (lo < hi) {
      final int mid = (lo + hi) >> 1;
      if (_track[mid].tsMs <= tMs) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  // Loads the next window (positions first, then objects) when the loaded data ends soon; one
  // loading at a time.
  void _maybeFetch() {
    if (_disposed || _fetching != null || day == null || playheadMs == null) return;
    if (_now() < _pausedUntilMs) return;
    final int gen = _gen;
    final int lastTs = _track.isEmpty ? playheadMs! : _track.last.tsMs;
    if (_coveredToMs < dayEndMs && lastTs - playheadMs! <= _lookaheadMs) {
      _fetching = _fetchNext(gen).whenComplete(_fetchDone);
    } else if (_needObjects) {
      _fetching = _fetchObjects(gen).whenComplete(_fetchDone);
    }
  }

  void _fetchDone() {
    _fetching = null;
    _notify();
  }

  @override
  void dispose() {
    _disposed = true;
    _gen++;
    playing = false;
    super.dispose();
  }
}
