// Builds the frames of the 3D objects view from the map APIs' rows (pure Dart, no Flutter UI).
//
// Positions arrive in UTM zone 52N metres (the API already applied the Conversion Rule), so a
// local frame is a plain subtraction: x = east, y = north in metres from a session origin
// (the first position seen for the device). Headings are spec yaw (east = 0°, counter-
// clockwise) and are sent to the scene in radians. Object sizes carry millimetres (no
// Conversion Rule; KIAPI cars arrive as about 1762 × 4073 × 1299).

import 'dart:math' as math;

import '../../../utils/geo_utils.dart' as geo;
import 'objects3d_infra_sites.dart';
import 'objects3d_types.dart';
import 'vehicle_replay.dart';

/// A frame counts as live while its packet time changed within this window.
const int kObjects3DLiveWindowMs = 5000;

/// An infra without a registered or estimated location is centred on its objects; that centre
/// (also kept for the junction the infra watches) moves only when the objects' centre drifts
/// farther than this from it.
const double kObjects3DReanchorM = 80.0;

/// Live data: the vehicle status and its objects come from two calls that the backend caches
/// for 1 s each, so they can belong to packets up to about a second apart. Up to this gap the
/// own vehicle is moved along its heading to the objects' packet time (at 50 km/h one second
/// is 14 m: the vehicle stood that far off its objects, found 2026-12-09).
const int kObjects3DAlignMaxMs = 1500;

class Objects3DObject {
  const Objects3DObject({
    required this.key,
    required this.type,
    required this.objectId,
    required this.x,
    required this.y,
    required this.yawRad,
    required this.lengthM,
    required this.widthM,
    required this.heightM,
    required this.speedKph,
    required this.distanceM,
  });

  /// Stable key for the scene (tracking number of the object).
  final String key;
  final Objects3DType type;
  final int? objectId;
  final double x;
  final double y;
  final double yawRad;
  final double lengthM;
  final double widthM;
  final double heightM;
  final double speedKph;

  /// Distance on the ground from the vehicle or the infra centre.
  final double distanceM;

  String get label => '${type.name} · ${distanceM.toStringAsFixed(1)} m';
}

class Objects3DEgo {
  const Objects3DEgo({
    required this.x,
    required this.y,
    required this.yawRad,
    required this.headingYawDeg,
    required this.speedKph,
    this.gear,
    this.signal,
    this.brakePct,
    this.accelPct,
    this.event,
  });

  final double x;
  final double y;
  final double yawRad;

  /// Spec heading as sent (yaw, degrees).
  final double headingYawDeg;
  final double speedKph;
  final int? gear;
  final int? signal;

  /// Pedals, % (spec 260427 fields 23, 24).
  final int? brakePct;
  final int? accelPct;

  /// Event code 1..9 entered by the driver (spec field 7), held a few seconds; null when none.
  final int? event;
}

class Objects3DFrame {
  const Objects3DFrame({
    required this.session,
    required this.kind,
    required this.deviceId,
    required this.objects,
    required this.live,
    this.ego,
    this.anchorX,
    this.anchorY,
    this.anchorFromRegistry = false,
    this.anchorEstimated = false,
    this.viewX,
    this.viewY,
    this.packetTsMs,
    this.frameTsMs,
    this.originE,
    this.originN,
  });

  /// 'vehicle:60' / 'infra:135': a new session resets the scene and its camera.
  final String session;

  /// 'vehicle' or 'infra'.
  final String kind;
  final int deviceId;

  /// Sorted by distance, nearest first.
  final List<Objects3DObject> objects;
  final bool live;
  final Objects3DEgo? ego;

  /// Infra centre in the local frame (null for a vehicle or when unknown).
  final double? anchorX;
  final double? anchorY;
  final bool anchorFromRegistry;

  /// The infra stands at its estimated site (objects3d_infra_sites.dart), not registered.
  final bool anchorEstimated;

  /// Centre of the infra's objects in the local frame, kept still like the anchor: the 3D view
  /// looks for the junction the infra watches around it.
  final double? viewX;
  final double? viewY;

  /// Time of the device's packet (vehicle: its status; infra: its objects) — live state and
  /// "last data".
  final int? packetTsMs;

  /// Packet time the drawn scene stands for (vehicle: its objects' packet when the vehicle was
  /// moved to it). The 3D view times the motion with it and skips a packet it already has.
  final int? frameTsMs;

  /// UTM 52N of the local (0, 0) of this session (null until known). objects3d.js uses it to
  /// line the map tiles up with the objects.
  final double? originE;
  final double? originN;

  bool get isVehicle => kind == 'vehicle';

  Map<int, int> get typeCounts {
    final Map<int, int> counts = <int, int>{};
    for (final Objects3DObject o in objects) {
      counts[o.type.code] = (counts[o.type.code] ?? 0) + 1;
    }
    return counts;
  }

  /// JSON-ready map for web/objects3d/objects3d.js. [stream] is 'live' (polled, a packet may
  /// come twice or late) or 'replay' (the timeline; the time may jump back on a seek).
  Map<String, dynamic> toScene({
    required Set<int> hiddenTypes,
    required Map<String, dynamic> hud,
    String? selectedKey,
    String? rsuLabel,
    String? message,
    List<List<double>>? trail,
    String? stream,
  }) {
    double r(double v) => (v * 1000).roundToDouble() / 1000;
    return <String, dynamic>{
      'session': session,
      'kind': kind,
      'ts': frameTsMs ?? packetTsMs,
      if (stream != null) 'stream': stream,
      'origin': (originE == null || originN == null) ? null : <String, dynamic>{'e': r(originE!), 'n': r(originN!)},
      'ego': ego == null
          ? null
          : <String, dynamic>{
              'x': r(ego!.x),
              'y': r(ego!.y),
              'yaw': r(ego!.yawRad),
              'speedKph': r(ego!.speedKph),
              // vehicle state for the lamps on the model and the situation panel of the 3D view
              'gear': ego!.gear,
              'signal': ego!.signal,
              'brake': ego!.brakePct,
              'event': ego!.event,
              'eventText': ego!.event == null ? null : objects3DEventName(ego!.event!),
            },
      'rsu': (anchorX == null || anchorY == null)
          ? null
          : <String, dynamic>{
              'x': r(anchorX!),
              'y': r(anchorY!),
              'label': rsuLabel ?? '',
              // reg: the pole stands at a known place (registered or estimated); est: estimated
              'reg': anchorFromRegistry || anchorEstimated,
              'est': anchorEstimated,
              if (viewX != null && viewY != null) 'cx': r(viewX!),
              if (viewX != null && viewY != null) 'cy': r(viewY!),
            },
      'objects': objects
          .map((Objects3DObject o) => <String, dynamic>{
                'k': o.key,
                't': o.type.code,
                'x': r(o.x),
                'y': r(o.y),
                'yaw': r(o.yawRad),
                'l': r(o.lengthM),
                'w': r(o.widthM),
                'h': r(o.heightM),
                'fig': o.type.figure.name,
                'color': o.type.colorHex,
                'dist': r(o.distanceM),
                'label': o.label,
                'name': o.type.name,
                'v': r(o.speedKph),
              })
          .toList(),
      'hiddenTypes': hiddenTypes.toList()..sort(),
      'selected': selectedKey,
      'hud': hud,
      'message': message,
      // the path of a replayed vehicle (scene metres); left out = the 3D view keeps its line
      if (trail != null) 'trail': trail,
    };
  }
}

/// Keeps the session origin, the infra centre and the live state between polls.
class Objects3DSceneBuilder {
  String? _session;
  double _originE = 0;
  double _originN = 0;
  bool _hasOrigin = false;
  double? _anchorE;
  double? _anchorN;
  bool _anchorFromRegistry = false;
  bool _anchorEstimated = false;
  double? _viewE;
  double? _viewN;
  int? _lastTs;
  int _lastTsChangeMs = -1;
  int? _eventCode;
  int _eventTs = 0;
  // positions of the previous packet's objects by key (see _keys)
  Map<String, List<double>> _prevPos = <String, List<double>>{};

  void reset() {
    _prevPos = <String, List<double>>{};
    _eventCode = null;
    _eventTs = 0;
    _session = null;
    _hasOrigin = false;
    _anchorE = null;
    _anchorN = null;
    _anchorFromRegistry = false;
    _anchorEstimated = false;
    _viewE = null;
    _viewN = null;
    _lastTs = null;
    _lastTsChangeMs = -1;
  }

  void _enter(String session) {
    if (_session != session) {
      reset();
      _session = session;
    }
  }

  void _setOrigin(double e, double n) {
    if (_hasOrigin) return;
    _originE = e;
    _originN = n;
    _hasOrigin = true;
  }

  /// Live while the packet time keeps changing (robust to a device clock that is off).
  /// The first sample counts as live only when its time is close to [nowMs].
  bool _live(int? ts, int nowMs) {
    if (ts == null) return false;
    if (_lastTs != ts) {
      final bool first = _lastTs == null;
      _lastTs = ts;
      if (!first || (nowMs - ts).abs() < kObjects3DLiveWindowMs) {
        _lastTsChangeMs = nowMs;
      }
    }
    return _lastTsChangeMs >= 0 && nowMs - _lastTsChangeMs < kObjects3DLiveWindowMs;
  }

  /// Frame around vehicle [vehicleId]. [status] is its row of /api/vehicle/status (null when
  /// the vehicle sent nothing yet), [objects] its rows of /api/detectedObjects.
  Objects3DFrame vehicleFrame({
    required int vehicleId,
    required Map<String, dynamic>? status,
    required List<dynamic> objects,
    required int nowMs,
  }) {
    _enter('vehicle:$vehicleId');
    final double? e = _num(status?['pos_x_m'] ?? status?['position_x']);
    final double? n = _num(status?['pos_y_m'] ?? status?['position_y']);
    if (status == null || e == null || n == null || !geo.isValidUtmCoordinate(e, n)) {
      return Objects3DFrame(
          session: _session!, kind: 'vehicle', deviceId: vehicleId, objects: const <Objects3DObject>[], live: false);
    }
    _setOrigin(e, n);
    // ETRI's vehicles send compass bearings; the view works with yaw (objects3DHeadingIsBearing)
    final bool bearing = objects3DHeadingIsBearing(vehicleId);
    final double yawDeg =
        objects3DYawDeg(_num(status['heading_deg'] ?? status['orientation_heading']) ?? 0, bearing: bearing);
    final double? mps = _num(status['mps'] ?? status['velocity_mps']);
    final double speedKph = _num(status['velocity_kph']) ?? (mps == null ? 0 : mps * 3.6);
    final int? ts = _int(status['time_stamp_ms'] ?? status['time_stamp']);
    // an event code lasts one or two packets: kept for kReplayEventHoldMs of packet time
    final int? event = replayEventCode(status['velocity_eventflag'] ?? status['kph']);
    if (event != null && ts != null) {
      _eventCode = event;
      _eventTs = ts;
    }
    final bool eventHeld = _eventCode != null && ts != null && ts - _eventTs >= 0 && ts - _eventTs <= kReplayEventHoldMs;
    // The objects of one packet share its time; the newest row stands for them.
    int? objTs;
    for (final dynamic row in objects) {
      if (row is! Map) continue;
      final int? rowTs = _int(row['time_stamp_ms'] ?? row['time_stamp']);
      if (rowTs != null && (objTs == null || rowTs > objTs)) objTs = rowTs;
    }
    // the vehicle where it was at the objects' packet time (dead reckoning along its heading)
    double egoE = e;
    double egoN = n;
    int? frameTs = ts;
    if (objTs != null) {
      if (ts == null || (objTs - ts).abs() <= kObjects3DAlignMaxMs) {
        if (ts != null && objTs != ts) {
          final double dt = (objTs - ts) / 1000;
          final double mps = speedKph / 3.6;
          final double yawRad = yawDeg * math.pi / 180;
          egoE = e + math.cos(yawRad) * mps * dt;
          egoN = n + math.sin(yawRad) * mps * dt;
        }
        frameTs = objTs;
      } else {
        frameTs = math.max(ts, objTs);
      }
    }
    final Objects3DEgo ego = Objects3DEgo(
      x: egoE - _originE,
      y: egoN - _originN,
      yawRad: yawDeg * math.pi / 180,
      headingYawDeg: yawDeg,
      speedKph: speedKph,
      gear: _int(status['transmission_gear']),
      signal: _int(status['signal_light']),
      brakePct: _int(status['pedal_brake'] ?? status['brake_pct']),
      accelPct: _int(status['pedal_accel'] ?? status['accel_pct']),
      event: eventHeld ? _eventCode : null,
    );
    return Objects3DFrame(
      session: _session!,
      kind: 'vehicle',
      deviceId: vehicleId,
      ego: ego,
      objects: _objects(objects,
          centerE: egoE,
          centerN: egoN,
          kiapiClasses: kKiapiVehicleIds.contains(vehicleId),
          bearingHeadings: bearing),
      live: _live(ts, nowMs),
      packetTsMs: ts,
      frameTsMs: frameTs,
      originE: _originE,
      originN: _originN,
    );
  }

  /// Frame around infra [infraId] from the objects of its latest packet. The infra stands at
  /// its registered location when there is one, else at its estimated site (KIAPI infra, see
  /// objects3d_infra_sites.dart), otherwise at the centre of its objects.
  Objects3DFrame infraFrame({
    required int infraId,
    required List<dynamic> objects,
    required int nowMs,
    double? registryLat,
    double? registryLng,
  }) {
    _enter('infra:$infraId');
    final List<double>? centre = _centre(objects);
    if (centre != null && (_viewE == null || _dist(centre[0], centre[1], _viewE!, _viewN!) > kObjects3DReanchorM)) {
      _viewE = centre[0];
      _viewN = centre[1];
    }
    if (registryLat != null && registryLng != null && geo.isValidLatLng(registryLat, registryLng)) {
      final geo.Utm52NCoordinate utm =
          geo.convertWgs84ToUtmZone52N(latitudeDegrees: registryLat, longitudeDegrees: registryLng);
      _anchorE = utm.eastingMeters;
      _anchorN = utm.northingMeters;
      _anchorFromRegistry = true;
      _anchorEstimated = false;
    } else if (!_anchorFromRegistry) {
      final Objects3DInfraSite? site = objects3DInfraSiteFor(infraId, objectsE: centre?[0], objectsN: centre?[1]);
      if (site != null) {
        _anchorE = site.easting;
        _anchorN = site.northing;
        _anchorEstimated = true;
      } else if (centre != null &&
          (_anchorE == null || _anchorEstimated || _dist(centre[0], centre[1], _anchorE!, _anchorN!) > kObjects3DReanchorM)) {
        _anchorE = centre[0];
        _anchorN = centre[1];
        _anchorEstimated = false;
      }
    }
    if (_anchorE == null || _anchorN == null) {
      return Objects3DFrame(
          session: _session!, kind: 'infra', deviceId: infraId, objects: const <Objects3DObject>[], live: false);
    }
    _setOrigin(_anchorE!, _anchorN!);
    int? ts;
    for (final dynamic row in objects) {
      if (row is! Map) continue;
      final int? rowTs = _int(row['time_stamp_ms'] ?? row['time_stamp']);
      if (rowTs != null && (ts == null || rowTs > ts)) ts = rowTs;
    }
    return Objects3DFrame(
      session: _session!,
      kind: 'infra',
      deviceId: infraId,
      objects: _objects(objects, centerE: _anchorE!, centerN: _anchorN!, kiapiClasses: kKiapiInfraIds.contains(infraId)),
      live: _live(ts, nowMs),
      anchorX: _anchorE! - _originE,
      anchorY: _anchorN! - _originN,
      anchorFromRegistry: _anchorFromRegistry,
      anchorEstimated: _anchorEstimated,
      viewX: _viewE == null ? null : _viewE! - _originE,
      viewY: _viewN == null ? null : _viewN! - _originN,
      packetTsMs: ts,
      frameTsMs: ts,
      originE: _originE,
      originN: _originN,
    );
  }

  // Keys of the objects of one packet. object_id is the tracking number (0 is a real one). Some
  // senders give one number to two objects far apart in the same packet (infra 133, 2026-12-08:
  // one id for two vehicles 50-80 m apart, in either order); the repeats get suffixes, matched to
  // the previous packet's keys by nearest position so that neither object jumps between the two.
  List<String> _keys(List<int?> ids, List<double> es, List<double> ns) {
    final List<String> keys = List<String>.filled(ids.length, '');
    final Map<String, List<int>> byBase = <String, List<int>>{};
    for (int i = 0; i < ids.length; i++) {
      (byBase[ids[i] != null ? 'o:${ids[i]}' : 'i:$i'] ??= <int>[]).add(i);
    }
    for (final MapEntry<String, List<int>> g in byBase.entries) {
      final String base = g.key;
      final List<int> rows = g.value;
      if (rows.length == 1) {
        keys[rows.first] = base;
        continue;
      }
      final List<String> names = <String>[for (int k = 0; k < rows.length; k++) k == 0 ? base : '$base#$k'];
      final List<List<double>> pairs = <List<double>>[];
      for (int r = 0; r < rows.length; r++) {
        for (int k = 0; k < names.length; k++) {
          final List<double>? p = _prevPos[names[k]];
          if (p == null) continue;
          final double d = math.sqrt(math.pow(es[rows[r]] - p[0], 2) + math.pow(ns[rows[r]] - p[1], 2));
          pairs.add(<double>[d, r.toDouble(), k.toDouble()]);
        }
      }
      pairs.sort((List<double> a, List<double> b) => a[0].compareTo(b[0]));
      final Set<int> rowDone = <int>{};
      final Set<int> nameDone = <int>{};
      for (final List<double> pr in pairs) {
        final int r = pr[1].toInt();
        final int k = pr[2].toInt();
        if (rowDone.contains(r) || nameDone.contains(k)) continue;
        keys[rows[r]] = names[k];
        rowDone.add(r);
        nameDone.add(k);
      }
      int k = 0;
      for (int r = 0; r < rows.length; r++) {
        if (rowDone.contains(r)) continue;
        while (nameDone.contains(k)) {
          k++;
        }
        keys[rows[r]] = names[k];
        nameDone.add(k);
      }
    }
    return keys;
  }

  /// [kiapiClasses]: the sender is a KIAPI device, its codes are Autoware classes and are turned
  /// into spec codes (objects3DSpecCodeOfKiapi). [bearingHeadings]: the sender's headings are
  /// compass bearings (objects3DHeadingIsBearing).
  List<Objects3DObject> _objects(List<dynamic> rows,
      {required double centerE,
      required double centerN,
      bool kiapiClasses = false,
      bool bearingHeadings = false}) {
    final List<Objects3DObject> out = <Objects3DObject>[];
    final List<Map<dynamic, dynamic>> valid = <Map<dynamic, dynamic>>[];
    final List<int?> ids = <int?>[];
    final List<double> es = <double>[];
    final List<double> ns = <double>[];
    for (int i = 0; i < rows.length; i++) {
      final dynamic row = rows[i];
      if (row is! Map) continue;
      final double? e = _num(row['position_x'] ?? row['positionX']);
      final double? n = _num(row['position_y'] ?? row['positionY']);
      if (e == null || n == null || !geo.isValidUtmCoordinate(e, n)) continue;
      valid.add(row);
      ids.add(_int(row['object_id'] ?? row['objectId']));
      es.add(e);
      ns.add(n);
    }
    final List<String> keys = _keys(ids, es, ns);
    final Map<String, List<double>> seen = <String, List<double>>{};
    for (int i = 0; i < valid.length; i++) {
      final Map<dynamic, dynamic> row = valid[i];
      final double e = es[i];
      final double n = ns[i];
      final int code = _int(row['object_type'] ?? row['objectType']) ?? 0;
      final Objects3DType type = objects3DTypeFor(kiapiClasses ? objects3DSpecCodeOfKiapi(code) : code);
      final List<double> def = type.defaultSizeM;
      final double vx = _num(row['linear_velocity_x'] ?? row['linear_vel_x']) ?? 0;
      final double vy = _num(row['linear_velocity_y'] ?? row['linear_vel_y']) ?? 0;
      final int? objectId = ids[i];
      seen[keys[i]] = <double>[e, n];
      out.add(Objects3DObject(
        key: keys[i],
        type: type,
        objectId: objectId,
        x: e - _originE,
        y: n - _originN,
        yawRad: objects3DYawDeg(_num(row['orientation_heading'] ?? row['orientationHeading']) ?? 0,
                bearing: bearingHeadings) *
            math.pi /
            180,
        lengthM: _sizeM(row['depth'] ?? row['size_depth'], def[0]),
        widthM: _sizeM(row['width'] ?? row['size_width'], def[1]),
        heightM: _sizeM(row['height'] ?? row['size_height'], def[2]),
        speedKph: math.sqrt(vx * vx + vy * vy) * 3.6,
        distanceM: math.sqrt(math.pow(e - centerE, 2) + math.pow(n - centerN, 2)),
      ));
    }
    _prevPos = seen;
    out.sort((Objects3DObject a, Objects3DObject b) => a.distanceM.compareTo(b.distanceM));
    return out;
  }

  static double _dist(double e0, double n0, double e1, double n1) =>
      math.sqrt((e0 - e1) * (e0 - e1) + (n0 - n1) * (n0 - n1));

  static List<double>? _centre(List<dynamic> rows) {
    double se = 0, sn = 0;
    int count = 0;
    for (final dynamic row in rows) {
      if (row is! Map) continue;
      final double? e = _num(row['position_x'] ?? row['positionX']);
      final double? n = _num(row['position_y'] ?? row['positionY']);
      if (e == null || n == null || !geo.isValidUtmCoordinate(e, n)) continue;
      se += e;
      sn += n;
      count++;
    }
    return count == 0 ? null : <double>[se / count, sn / count];
  }

  /// Millimetres → metres, kept between 0.3 m and 25 m; a missing or zero size uses [fallback].
  static double _sizeM(dynamic raw, double fallback) {
    final double? mm = _num(raw);
    if (mm == null || mm <= 0) return fallback;
    return (mm / 1000).clamp(0.3, 25.0).toDouble();
  }

  static double? _num(dynamic v) {
    if (v == null) return null;
    if (v is num) return v.isFinite ? v.toDouble() : null;
    final double? d = double.tryParse(v.toString());
    return (d != null && d.isFinite) ? d : null;
  }

  static int? _int(dynamic v) {
    final double? d = _num(v);
    return d?.round();
  }
}
