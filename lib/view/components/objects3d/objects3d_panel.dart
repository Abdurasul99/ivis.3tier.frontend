// 3D objects of one vehicle (camera behind the car) or one infra (free camera around the pole).
// Opened from the map: hovering a marker shows the compact preview, clicking it opens the 3D side
// panel right of the map. Both show only the 3D view (the HUD inside it names the device, speed or
// object count and the live state); another device is chosen by clicking its marker on the map.
//
// Data: the same read-only APIs as the map, polled about once a second (vehicle status + its
// latest objects, or the infra's latest objects; see kObjects3DLivePollInterval). The browser does not subscribe to the
// MQTT broker: on dev it is KIAPI's only ingest path and slow subscribers stall it.

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';

import '../../../i18n/app_locale.dart';
import '../../../viewmodel/controller/dashboard_controller.dart';
import '../../../viewmodel/repository/device_registry_repository.dart';
import '../../../viewmodel/repository/map_repository.dart';
import 'objects3d_scene.dart';
import 'objects3d_types.dart';
import 'objects3d_view.dart';
import 'vehicle_replay.dart';
import 'infra_replay_controller.dart';
import 'vehicle_replay_controller.dart';

const Color _border = Color(0xFFE0E0E0);

/// Live polling interval. The backend keeps each response for 1 s (cacheMiddleware), so a poll
/// exactly every second got the previous answer every other time: new data only every 2 s and
/// objects that moved for a second and then stood still (found 2026-12-09). A little over the
/// cache lifetime, every poll gets a fresh packet.
const Duration kObjects3DLivePollInterval = Duration(milliseconds: 1150);

class _Device {
  const _Device(this.id, this.tsMs);

  final int id;
  final int? tsMs;
}

class Objects3DPanel extends StatefulWidget {
  const Objects3DPanel({
    super.key,
    required this.entityType,
    this.repository,
    this.registryLoader,
    this.pollInterval = kObjects3DLivePollInterval,
    this.initialDeviceId,
    this.compact = false,
    this.active = true,
    this.onDeviceChanged,
    this.replay,
  });

  final FmsEntityType entityType;

  /// Timeline mode (vehicle): the recorded day of this controller is shown instead of live data;
  /// no live polling while set.
  final Objects3DReplay? replay;

  /// The device on screen, whenever the panel picks it (no [initialDeviceId]: the device that sent
  /// data most recently). The side panel titles itself with it.
  final ValueChanged<int>? onDeviceChanged;

  /// The device shown (the map marker that was hovered or clicked). It stays selected even when it
  /// sent nothing recently.
  final int? initialDeviceId;

  /// The small preview on the map: the 3D view only, for [initialDeviceId]; no device list.
  final bool compact;

  /// False while the preview is hidden: no polling and no frames.
  final bool active;

  /// For tests; by default a new [MapRepository].
  final MapRepository? repository;

  /// For tests; by default [DeviceRegistryRepository.requestList].
  final Future<List<Map<String, dynamic>>> Function()? registryLoader;
  final Duration pollInterval;

  @override
  State<Objects3DPanel> createState() => Objects3DPanelState();
}

class Objects3DPanelState extends State<Objects3DPanel> {
  static const int _deviceListEveryMs = 10000;
  static const int _registryEveryMs = 30000;

  late final MapRepository _repo = widget.repository ?? MapRepository();
  final Objects3DSceneBuilder _builder = Objects3DSceneBuilder();
  final Objects3DViewController _view = Objects3DViewController();

  Timer? _timer;
  bool _inFlight = false;
  bool _disposed = false;
  bool _loadFailed = false;
  List<_Device> _devices = <_Device>[];
  int _devicesFetchedMs = 0;
  int? _selectedId;
  Objects3DFrame? _frame;
  List<Map<String, dynamic>> _registry = <Map<String, dynamic>>[];
  int _registryFetchedMs = 0;
  // The device last given to onDeviceChanged (the parent already knows the initial one).
  int? _reportedId;

  // timeline mode: the playhead moves ten times a second; the trail is sent only when it changed
  Timer? _replayTimer;
  final Stopwatch _replayClock = Stopwatch();
  int _sentTrailLen = -1;
  double? _sentTrailE;
  double? _sentTrailN;

  bool get _isVehicle => widget.entityType == FmsEntityType.vehicle;

  /// The last scene sent to the 3D view (JSON), for tests.
  @visibleForTesting
  String? get lastSceneJson => _view.lastFrame;

  @override
  void initState() {
    super.initState();
    _selectedId = widget.initialDeviceId;
    _reportedId = widget.initialDeviceId;
    if (widget.replay != null) {
      _enterReplay();
    } else if (widget.active) {
      _start();
    }
  }

  @override
  void didUpdateWidget(Objects3DPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.entityType != widget.entityType || oldWidget.initialDeviceId != widget.initialDeviceId) {
      _devices = <_Device>[];
      _devicesFetchedMs = 0;
      _selectedId = widget.initialDeviceId;
      _reportedId = widget.initialDeviceId;
      _frame = null;
      _builder.reset();
      _pushScene();
      if (widget.active) unawaited(_tick());
    }
    if (!identical(oldWidget.replay, widget.replay)) {
      oldWidget.replay?.removeListener(_onReplay);
      _stopReplayTimer();
      if (widget.replay != null) {
        _enterReplay();
      } else {
        // back to live data
        _builder.reset();
        _frame = null;
        _pushScene();
        if (widget.active) _start();
      }
      return;
    }
    if (oldWidget.active != widget.active) {
      if (widget.replay != null) {
        widget.active ? _startReplayTimer() : _stopReplayTimer();
      } else if (widget.active) {
        _start();
      } else {
        _timer?.cancel();
        _timer = null;
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    widget.replay?.removeListener(_onReplay);
    _stopReplayTimer();
    super.dispose();
  }

  // -- timeline (replay) --
  void _enterReplay() {
    _timer?.cancel(); // no live polling while the recorded day is shown
    _timer = null;
    _builder.reset();
    _frame = null;
    widget.replay!.addListener(_onReplay);
    // an infra's registered location (live polling, which loads it, is off in the timeline)
    if (widget.replay is InfraReplayController) unawaited(_loadRegistry(DateTime.now().millisecondsSinceEpoch).then((_) => _onReplay()));
    _startReplayTimer();
    _pushReplayScene();
  }

  void _startReplayTimer() {
    if (!widget.active || _replayTimer != null) return;
    _replayClock
      ..reset()
      ..start();
    _replayTimer = Timer.periodic(const Duration(milliseconds: 100), (_) {
      final Duration elapsed = _replayClock.elapsed;
      _replayClock.reset();
      widget.replay?.advance(elapsed);
    });
  }

  void _stopReplayTimer() {
    _replayTimer?.cancel();
    _replayTimer = null;
    _replayClock.stop();
  }

  void _onReplay() {
    if (!_disposed && mounted) _pushReplayScene();
  }

  String? _replayMessage(Objects3DReplay r) {
    if (r is VehicleReplayController ? r.current != null : r.playheadMs != null) return null;
    if (r.loadingDay || r.buffering) return t('기록을 불러오는 중…');
    if (r.failed) return t('기록을 불러오지 못했습니다. 잠시 후 다시 시도합니다.');
    if (r.day == null) return t('날짜를 선택하세요');
    return t('이 날에는 기록이 없습니다');
  }

  /// Vehicle state lines of the HUD, decoded as spec 260427 defines the codes.
  List<String> _stateLines(Objects3DEgo? ego) {
    final String gear = objects3DGearName(ego?.gear);
    final String signal = objects3DTurnSignalName(ego?.signal);
    final String brake = ego?.brakePct == null ? '-' : '${ego!.brakePct}%';
    final String accel = ego?.accelPct == null ? '-' : '${ego!.accelPct}%';
    return <String>[
      l10n('기어 $gear · 방향지시등 $signal', 'Gear $gear · Turn signal $signal'),
      l10n('브레이크 $brake · 가속 $accel', 'Brake $brake · Accelerator $accel'),
      if (ego?.event case final int event)
        l10n('이벤트 $event · ${objects3DEventName(event)}', 'Event $event · ${objects3DEventName(event)}'),
    ];
  }

  Map<String, dynamic> _replayHud(VehicleReplayController r, Objects3DFrame f, int id) {
    final ReplaySample? s = r.current;
    final Objects3DEgo? ego = f.ego;
    final String heading = ego == null ? '-' : objects3DHeadingText(ego.headingYawDeg);
    final String when = s == null ? '' : DateFormat('MM-dd HH:mm:ss').format(kstWallClock(s.tsMs));
    final String speed = '${r.speed}×';
    // drawn objects of the moment; without the objects API only their recorded number
    final bool drawn = !r.objectsUnavailable;
    final int objects = drawn ? f.objects.length : (s?.objects ?? 0);
    return <String, dynamic>{
      'title': l10n('차량 $id', 'Vehicle $id'),
      'big': ego == null ? '-' : ego.speedKph.toStringAsFixed(0),
      'unit': 'km/h',
      'lines': <String>[
        drawn
            ? l10n('방향 $heading · 객체 $objects', 'Heading $heading · $objects objects')
            : l10n('방향 $heading · 기록 객체 $objects', 'Heading $heading · $objects objects recorded'),
        ..._stateLines(ego),
      ],
      'status': r.buffering
          ? l10n('기록 재생 $speed · $when · 불러오는 중', 'Replay $speed · $when · loading')
          : l10n('기록 재생 $speed · $when', 'Replay $speed · $when'),
      'live': false,
      'cameras': <Map<String, String>>[
        <String, String>{'id': 'chase', 'label': t('뒤에서')},
        <String, String>{'id': 'all', 'label': t('전체 보기')},
        <String, String>{'id': 'top', 'label': t('위에서')},
        <String, String>{'id': 'orbit', 'label': t('자유 시점')},
      ],
    };
  }

  /// "승용차 8 · 트럭 2 · 보행자 1": the objects on screen by type, most first.
  String _typeCounts(Objects3DFrame f) {
    final Map<int, int> n = <int, int>{};
    final Map<int, String> names = <int, String>{};
    for (final Objects3DObject o in f.objects) {
      n[o.type.code] = (n[o.type.code] ?? 0) + 1;
      names[o.type.code] = o.type.name;
    }
    final List<int> codes = n.keys.toList()..sort((int a, int b) => n[b]!.compareTo(n[a]!));
    return codes.map((int c) => '${names[c]} ${n[c]}').join(' · ');
  }

  // Infra timeline: the recorded objects at the playhead, around the infra as in live view.
  void _pushInfraReplayScene(InfraReplayController r) {
    final int id = _selectedId ?? r.infraId;
    final Map<String, dynamic>? reg = _registryEntry(id);
    final Objects3DFrame frame = _builder.infraFrame(
      infraId: id,
      objects: r.currentObjects,
      nowMs: DateTime.now().millisecondsSinceEpoch,
      registryLat: double.tryParse(reg?['location_lat']?.toString() ?? ''),
      registryLng: double.tryParse(reg?['location_lng']?.toString() ?? ''),
    );
    final int? shown = r.currentPacketMs ?? r.playheadMs;
    final String when = shown == null ? '' : DateFormat('MM-dd HH:mm:ss').format(kstWallClock(shown));
    final String speed = '${r.speed}×';
    final String counts = _typeCounts(frame);
    final Map<String, dynamic> hud = <String, dynamic>{
      'title': l10n('인프라 $id', 'Infra $id'),
      'big': '${frame.objects.length}',
      'unit': t('객체'),
      'lines': <String>[
        if (counts.isNotEmpty) counts,
        if (frame.anchorX != null && !frame.anchorFromRegistry)
          frame.anchorEstimated ? t('추정 위치 기준') : t('위치 미등록'),
      ],
      'status': r.buffering
          ? l10n('기록 재생 $speed · $when · 불러오는 중', 'Replay $speed · $when · loading')
          : l10n('기록 재생 $speed · $when', 'Replay $speed · $when'),
      'live': false,
      'cameras': <Map<String, String>>[
        <String, String>{'id': 'all', 'label': t('전체 보기')},
        <String, String>{'id': 'orbit', 'label': t('자유 시점')},
        <String, String>{'id': 'top', 'label': t('위에서')},
      ],
    };
    _view.push(jsonEncode(
        frame.toScene(hiddenTypes: const <int>{}, hud: hud, message: _replayMessage(r), stream: 'replay')));
  }

  void _pushReplayScene() {
    final Objects3DReplay any = widget.replay!;
    if (any is InfraReplayController) {
      _pushInfraReplayScene(any);
      return;
    }
    final VehicleReplayController r = any as VehicleReplayController;
    final int id = _selectedId ?? r.vehicleId;
    final ReplaySample? s = r.current;
    final Objects3DFrame frame = s == null
        ? Objects3DFrame(
            session: 'vehicle:$id', kind: 'vehicle', deviceId: id, objects: const <Objects3DObject>[], live: false)
        : _builder.vehicleFrame(
            vehicleId: id,
            // the event code held a few seconds after its packet
            status: s.toStatusRow()..['velocity_eventflag'] = r.currentEvent,
            // the recorded objects of the packet at the playhead (empty without the objects API)
            objects: r.currentObjects,
            nowMs: DateTime.now().millisecondsSinceEpoch,
          );
    List<List<double>>? trail;
    final double? oe = frame.originE;
    final double? on = frame.originN;
    final List<ReplaySample> pts = r.trail;
    if (oe != null && on != null && (pts.length != _sentTrailLen || oe != _sentTrailE || on != _sentTrailN)) {
      double r1(double v) => (v * 10).roundToDouble() / 10;
      trail = <List<double>>[
        for (int i = math.max(0, pts.length - 2000); i < pts.length; i++)
          <double>[r1(pts[i].e - oe), r1(pts[i].n - on)],
      ];
      _sentTrailLen = pts.length;
      _sentTrailE = oe;
      _sentTrailN = on;
    }
    final Map<String, dynamic> scene = frame.toScene(
      hiddenTypes: const <int>{},
      hud: _replayHud(r, frame, id),
      message: _replayMessage(r),
      trail: trail,
      stream: 'replay',
    );
    _view.push(jsonEncode(scene));
  }

  void _start() {
    if (_timer != null) return;
    unawaited(_tick());
    _timer = Timer.periodic(widget.pollInterval, (_) => unawaited(_tick()));
  }

  // ── polling ───────────────────────────────────────────────────────────────
  Future<void> _tick() async {
    if (_inFlight || _disposed || !widget.active || widget.replay != null) return;
    _inFlight = true;
    final FmsEntityType kind = widget.entityType;
    int? polledId;
    try {
      final int now = DateTime.now().millisecondsSinceEpoch;
      // the preview shows its one device: no device list (one request less per second)
      if (!widget.compact && (_devices.isEmpty || now - _devicesFetchedMs > _deviceListEveryMs)) {
        await _loadDevices(now);
      }
      if (_selectedId == null && _devices.isNotEmpty) {
        _selectedId = _devices.first.id; // the device that sent data most recently
      }
      final int? id = _selectedId;
      polledId = id;
      if (id == null) {
        _frame = null;
      } else if (kind == FmsEntityType.vehicle) {
        final List<dynamic> status = _items(await _repo.requestVehicleStatusOne(id));
        final http.Response objResp = await _repo.requestVehicleObjectsBatch(<int>[id]);
        final dynamic grouped = _body(objResp);
        final dynamic objects = grouped is Map ? grouped['$id'] : null;
        Map<String, dynamic>? row;
        for (final dynamic s in status) {
          if (s is Map<String, dynamic> && _int(s['vehicle_id']) == id) row = s;
        }
        _frame = _builder.vehicleFrame(
          vehicleId: id,
          status: row,
          objects: objects is List ? objects : const <dynamic>[],
          nowMs: DateTime.now().millisecondsSinceEpoch,
        );
      } else {
        await _loadRegistry(now);
        final List<dynamic> objects = _items(await _repo.requestInfraObjectsLatest(id));
        final Map<String, dynamic>? reg = _registryEntry(id);
        _frame = _builder.infraFrame(
          infraId: id,
          objects: objects,
          nowMs: DateTime.now().millisecondsSinceEpoch,
          registryLat: double.tryParse(reg?['location_lat']?.toString() ?? ''),
          registryLng: double.tryParse(reg?['location_lng']?.toString() ?? ''),
        );
      }
      _loadFailed = false;
    } catch (_) {
      _loadFailed = true;
    } finally {
      _inFlight = false;
    }
    // a device switched while this poll was running: its result belongs to the old one
    if (_disposed || kind != widget.entityType || polledId != _selectedId || widget.replay != null) return;
    if (mounted) setState(() {});
    _pushScene();
    _reportDevice();
  }

  // Called from a poll, never during build: the parent may setState.
  void _reportDevice() {
    final int? id = _selectedId;
    if (id == null || id == _reportedId || _disposed) return;
    _reportedId = id;
    widget.onDeviceChanged?.call(id);
  }

  Future<void> _loadDevices(int now) async {
    final http.Response resp = _isVehicle ? await _repo.requestVehicleStatus(100) : await _repo.requestInfraStatus(100);
    final String idKey = _isVehicle ? 'vehicle_id' : 'infra_id';
    final Map<int, int?> latest = <int, int?>{};
    for (final dynamic row in _items(resp)) {
      if (row is! Map) continue;
      final int? id = _int(row[idKey]);
      if (id == null) continue;
      final int? ts = _int(row['time_stamp_ms'] ?? row['time_stamp']);
      final int? known = latest[id];
      if (!latest.containsKey(id) || (ts != null && (known == null || ts > known))) latest[id] = ts;
    }
    final List<_Device> devices = latest.entries.map((MapEntry<int, int?> e) => _Device(e.key, e.value)).toList()
      ..sort((_Device a, _Device b) => (b.tsMs ?? 0).compareTo(a.tsMs ?? 0));
    // the device of the clicked marker stays in the list even when it sent nothing recently
    final int? initial = widget.initialDeviceId;
    if (initial != null && !devices.any((_Device d) => d.id == initial)) devices.add(_Device(initial, null));
    _devices = devices;
    _devicesFetchedMs = now;
    if (_selectedId != null && !devices.any((_Device d) => d.id == _selectedId)) {
      _selectedId = null;
    }
  }

  Future<void> _loadRegistry(int now) async {
    if (now - _registryFetchedMs < _registryEveryMs) return;
    _registryFetchedMs = now;
    try {
      final List<Map<String, dynamic>> all =
          await (widget.registryLoader ?? () => DeviceRegistryRepository().requestList())();
      _registry = all.where((Map<String, dynamic> d) => d['device_type'] == 'infra').toList();
    } catch (_) {
      // no registry: the infra is centred on its objects
    }
  }

  Map<String, dynamic>? _registryEntry(int infraId) {
    for (final Map<String, dynamic> d in _registry) {
      if (_int(d['device_id']) == infraId) return d;
    }
    return null;
  }

  static dynamic _body(http.Response resp) {
    if (resp.statusCode != 200) throw StateError('HTTP ${resp.statusCode}');
    final dynamic decoded = jsonDecode(resp.body);
    if (decoded is Map && decoded.containsKey('body')) return decoded['body'];
    return decoded;
  }

  static List<dynamic> _items(http.Response resp) {
    final dynamic body = _body(resp);
    if (body is List) return body;
    if (body is Map) {
      final dynamic items = body['items'] ?? body['data'] ?? body['list'];
      if (items is List) return items;
    }
    return const <dynamic>[];
  }

  static int? _int(dynamic v) {
    if (v == null) return null;
    if (v is num) return v.round();
    return num.tryParse(v.toString())?.round();
  }

  // ── scene ─────────────────────────────────────────────────────────────────
  String _timeText(int? ms) =>
      ms == null ? '-' : DateFormat('MM-dd HH:mm:ss').format(DateTime.fromMillisecondsSinceEpoch(ms));

  String _statusText(Objects3DFrame? f) {
    if (f == null || f.packetTsMs == null) return t('수신된 데이터가 없습니다');
    if (f.live) return t('실시간');
    final String time = _timeText(f.packetTsMs);
    return l10n('마지막 수신 $time', 'Last data $time');
  }

  String? _message() {
    if (_loadFailed) return t('데이터를 불러오지 못했습니다. 잠시 후 다시 시도합니다.');
    if (_selectedId == null) return t('표시할 장치가 없습니다');
    final Objects3DFrame? f = _frame;
    if (f == null || (f.isVehicle && f.ego == null) || (!f.isVehicle && f.anchorX == null)) {
      return t('수신된 데이터가 없습니다');
    }
    if (f.objects.isEmpty) return t('주변에 검출된 객체가 없습니다');
    return null;
  }

  Map<String, dynamic> _hud() {
    final Objects3DFrame? f = _frame;
    final int? id = _selectedId;
    final List<Map<String, String>> cameras = widget.compact
        ? const <Map<String, String>>[]
        : _isVehicle
            ? <Map<String, String>>[
                <String, String>{'id': 'chase', 'label': t('뒤에서')},
                <String, String>{'id': 'all', 'label': t('전체 보기')},
                <String, String>{'id': 'top', 'label': t('위에서')},
                <String, String>{'id': 'orbit', 'label': t('자유 시점')},
              ]
            : <Map<String, String>>[
                <String, String>{'id': 'all', 'label': t('전체 보기')},
                <String, String>{'id': 'orbit', 'label': t('자유 시점')},
                <String, String>{'id': 'top', 'label': t('위에서')},
              ];
    if (_isVehicle) {
      final Objects3DEgo? ego = f?.ego;
      final String heading = ego == null ? '-' : objects3DHeadingText(ego.headingYawDeg);
      return <String, dynamic>{
        'title': id == null ? '' : l10n('차량 $id', 'Vehicle $id'),
        'big': ego == null ? '-' : ego.speedKph.toStringAsFixed(0),
        'unit': 'km/h',
        'lines': <String>[
          l10n('방향 $heading · 객체 ${f?.objects.length ?? 0}', 'Heading $heading · ${f?.objects.length ?? 0} objects'),
          ..._stateLines(ego),
        ],
        'status': _statusText(f),
        'live': f?.live ?? false,
        'cameras': cameras,
      };
    }
    return <String, dynamic>{
      'title': id == null ? '' : l10n('인프라 $id', 'Infra $id'),
      'big': '${f?.objects.length ?? 0}',
      'unit': t('객체'),
      'lines': <String>[
        if (f != null && f.objects.isNotEmpty) _typeCounts(f),
        if (f != null && f.anchorX != null)
          f.anchorFromRegistry
              ? t('등록된 위치 기준')
              : (f.anchorEstimated ? t('추정 위치 기준') : t('위치 미등록')),
      ],
      'status': _statusText(f),
      'live': f?.live ?? false,
      'cameras': cameras,
    };
  }

  void _pushScene() {
    final int? id = _selectedId;
    final Objects3DFrame frame = _frame ??
        Objects3DFrame(
          session: '${_isVehicle ? 'vehicle' : 'infra'}:${id ?? '-'}',
          kind: _isVehicle ? 'vehicle' : 'infra',
          deviceId: id ?? -1,
          objects: const <Objects3DObject>[],
          live: false,
        );
    // a replay trail is cleared once when live data comes back
    final bool clearTrail = _sentTrailLen != -1;
    _sentTrailLen = -1;
    final Map<String, dynamic> scene = frame.toScene(
      hiddenTypes: const <int>{},
      rsuLabel: id == null ? null : l10n('인프라 $id', 'Infra $id'),
      hud: _hud(),
      message: _message(),
      trail: clearTrail ? const <List<double>>[] : null,
      stream: 'live',
    );
    _view.push(jsonEncode(scene));
  }

  // ── UI ────────────────────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    if (widget.compact) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: Objects3DView(
          controller: _view,
          compact: true,
          active: widget.active,
          noWebglText: t('이 브라우저에서는 3D 화면을 표시할 수 없습니다 (WebGL 미지원).'),
          loadingText: t('3D 화면을 불러오는 중…'),
          failedText: t('3D 화면을 불러오지 못했습니다. 페이지를 새로고침(F5)해 주세요.'),
          progressMapText: t('지도'),
          progressModelsText: t('모델'),
        ),
      );
    }
    return SizedBox.expand(
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: _border),
        ),
        clipBehavior: Clip.antiAlias,
        child: Objects3DView(
          controller: _view,
          noWebglText: t('이 브라우저에서는 3D 화면을 표시할 수 없습니다 (WebGL 미지원).'),
          loadingText: t('3D 화면을 불러오는 중…'),
          failedText: t('3D 화면을 불러오지 못했습니다. 페이지를 새로고침(F5)해 주세요.'),
          progressMapText: t('지도'),
          progressModelsText: t('모델'),
        ),
      ),
    );
  }
}
