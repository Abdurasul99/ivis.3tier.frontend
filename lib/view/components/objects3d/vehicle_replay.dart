// Vehicle timeline: the recorded positions of a vehicle (from /api/vehicle/history) as samples,
// interpolated for a smooth replay, and the limits that keep the replay light for the server:
// responses near 150 KB (every history row also carries the vehicle's current objects) and at
// most one window request a second.

import 'dart:math' as math;

/// Target size of one history response.
const int kReplayTargetBytes = 150 * 1024;
const int kReplayMinRows = 10;
const int kReplayMaxRows = 200;

/// Playback speeds offered (the allowed ones depend on the window a request covers).
const List<int> kReplaySpeeds = <int>[1, 2, 5, 10];

/// Two samples further apart than this are not joined: the vehicle waits at the first one.
const int kReplayMaxGapMs = 3000;

/// An event code (spec 260427 field 7, entered by the driver) lasts one or two packets; it stays on
/// screen this long after its packet.
const int kReplayEventHoldMs = 6000;

/// Field 7 of spec 260427 (velocity_eventflag; the API calls it `kph`): 1..9 are events, 0 none.
int? replayEventCode(dynamic v) {
  final int? c = _int(v);
  return (c != null && c >= 1 && c <= 9) ? c : null;
}

const int _kstOffsetMs = 9 * 3600 * 1000;

/// One recorded packet of the vehicle (UTM 52N metres, spec heading: east = 0°, counter-clockwise).
class ReplaySample {
  const ReplaySample({
    required this.tsMs,
    required this.e,
    required this.n,
    required this.yawDeg,
    required this.kph,
    this.gear,
    this.signal,
    this.brake,
    this.accel,
    this.event,
    this.objects = 0,
  });

  final int tsMs;
  final double e;
  final double n;
  final double yawDeg;
  final double kph;
  final int? gear;
  final int? signal;

  /// Brake / accelerator pedal, % (spec fields 23, 24).
  final int? brake;
  final int? accel;

  /// Event code 1..9 of this packet (spec field 7), null when none.
  final int? event;

  /// number_of_objects of the record (the objects themselves are not in the history API).
  final int objects;

  ReplaySample at(int tsMs) => ReplaySample(
      tsMs: tsMs,
      e: e,
      n: n,
      yawDeg: yawDeg,
      kph: kph,
      gear: gear,
      signal: signal,
      brake: brake,
      accel: accel,
      event: event,
      objects: objects);

  /// The row the 3D scene builder reads for a vehicle (same keys as the live status).
  Map<String, dynamic> toStatusRow() => <String, dynamic>{
        'time_stamp_ms': tsMs,
        'pos_x_m': e,
        'pos_y_m': n,
        'heading_deg': yawDeg,
        'velocity_kph': kph,
        'transmission_gear': gear,
        'signal_light': signal,
        'pedal_brake': brake,
        'pedal_accel': accel,
        'velocity_eventflag': event,
      };
}

double? _num(dynamic v) {
  if (v == null) return null;
  if (v is num) return v.toDouble();
  return double.tryParse(v.toString());
}

int? _int(dynamic v) => _num(v)?.round();

/// History rows → samples in time order. Rows without a time or a position are skipped; of rows
/// with the same time the first is kept.
List<ReplaySample> parseReplayRows(Iterable<dynamic> rows) {
  final Map<int, ReplaySample> byTs = <int, ReplaySample>{};
  for (final dynamic r in rows) {
    if (r is! Map) continue;
    final int? ts = _int(r['time_stamp_ms'] ?? r['time_stamp']);
    final double? e = _num(r['pos_x_m'] ?? r['position_x']);
    final double? n = _num(r['pos_y_m'] ?? r['position_y']);
    if (ts == null || e == null || n == null || byTs.containsKey(ts)) continue;
    final double? mps = _num(r['mps'] ?? r['velocity_mps']);
    byTs[ts] = ReplaySample(
      tsMs: ts,
      e: e,
      n: n,
      yawDeg: _num(r['heading_deg'] ?? r['orientation_heading']) ?? 0,
      kph: _num(r['velocity_kph']) ?? (mps == null ? 0 : mps * 3.6),
      gear: _int(r['transmission_gear']),
      signal: _int(r['signal_light']),
      brake: _int(r['brake_pct'] ?? r['pedal_brake']),
      accel: _int(r['accel_pct'] ?? r['pedal_accel']),
      event: replayEventCode(r['velocity_eventflag'] ?? r['kph']),
      objects: _int(r['number_of_objects']) ?? 0,
    );
  }
  final List<ReplaySample> out = byTs.values.toList()
    ..sort((ReplaySample a, ReplaySample b) => a.tsMs.compareTo(b.tsMs));
  return out;
}

/// The vehicle at [tMs] in [track] (time order): null before the first sample; between two samples
/// at most [kReplayMaxGapMs] apart the position, heading (the short way) and speed are
/// interpolated; inside a longer gap and after the last sample it stays at the earlier sample.
ReplaySample? replaySampleAt(List<ReplaySample> track, int tMs) {
  if (track.isEmpty || tMs < track.first.tsMs) return null;
  int lo = 0;
  int hi = track.length - 1;
  if (tMs >= track[hi].tsMs) return track[hi].at(tMs);
  while (hi - lo > 1) {
    final int mid = (lo + hi) >> 1;
    if (track[mid].tsMs <= tMs) {
      lo = mid;
    } else {
      hi = mid;
    }
  }
  final ReplaySample a = track[lo];
  final ReplaySample b = track[hi];
  final int span = b.tsMs - a.tsMs;
  if (span <= 0 || span > kReplayMaxGapMs) return a.at(tMs);
  final double f = (tMs - a.tsMs) / span;
  double dYaw = (b.yawDeg - a.yawDeg) % 360; // 0..360
  if (dYaw > 180) dYaw -= 360; // the short way round
  final double yaw = ((a.yawDeg + dYaw * f) % 360 + 360) % 360;
  return ReplaySample(
    tsMs: tMs,
    e: a.e + (b.e - a.e) * f,
    n: a.n + (b.n - a.n) * f,
    yawDeg: yaw,
    kph: a.kph + (b.kph - a.kph) * f,
    gear: a.gear,
    signal: a.signal,
    brake: a.brake,
    accel: a.accel,
    event: a.event,
    objects: a.objects,
  );
}

/// The event code shown at [tMs]: the latest packet event at most [holdMs] before it, or null.
int? replayEventAt(List<ReplaySample> track, int tMs, {int holdMs = kReplayEventHoldMs}) {
  int lo = 0;
  int hi = track.length;
  while (lo < hi) {
    final int mid = (lo + hi) >> 1;
    if (track[mid].tsMs <= tMs) {
      lo = mid + 1;
    } else {
      hi = mid;
    }
  }
  for (int i = lo - 1; i >= 0 && track[i].tsMs >= tMs - holdMs; i--) {
    if (track[i].event != null) return track[i].event;
  }
  return null;
}

/// Rows for the next request so that a response stays near [kReplayTargetBytes], from the size of
/// the last response ([bytes] for [rows] rows).
int replayPageRows({required int bytes, required int rows}) {
  if (rows <= 0 || bytes <= 0) return kReplayMaxRows;
  final double perRow = bytes / rows;
  return (kReplayTargetBytes / perRow).floor().clamp(kReplayMinRows, kReplayMaxRows);
}

/// Speeds at which windows of [windowMs] of data are requested at most once a second (1x always).
List<int> replaySpeedsFor(int windowMs) {
  final List<int> out = kReplaySpeeds.where((int s) => s == 1 || s * 1000 <= windowMs).toList();
  return out;
}

/// First millisecond of a KST calendar day (only y/m/d of [kstDate] are used).
int kstDayStartMs(DateTime kstDate) =>
    DateTime.utc(kstDate.year, kstDate.month, kstDate.day).millisecondsSinceEpoch - _kstOffsetMs;

/// Last millisecond of a KST calendar day.
int kstDayEndMs(DateTime kstDate) => kstDayStartMs(kstDate) + 24 * 3600 * 1000 - 1;

/// The KST wall-clock time of [ms] (as a UTC DateTime, for formatting only).
DateTime kstWallClock(int ms) => DateTime.fromMillisecondsSinceEpoch(ms + _kstOffsetMs, isUtc: true);

/// Distance in metres between two samples (trail thinning).
double replayDistance(ReplaySample a, ReplaySample b) => math.sqrt(math.pow(a.e - b.e, 2) + math.pow(a.n - b.n, 2));
