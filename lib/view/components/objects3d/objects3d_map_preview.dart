// 3D objects from the map: hovering a vehicle or infra marker shows a small live 3D preview to
// the upper right of the marker; clicking the marker (or the preview) opens the 3D side panel
// right of the map, with the object list. The preview is created on the first hover and then
// only hidden and paused (one WebGL view for all markers), so it appears at once from the second
// hover on. While the side panel is open there is no preview: one 3D view on screen at a time.

import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';

import '../../../i18n/app_locale.dart';
import '../../../utils/map_projection.dart';
import '../../../viewmodel/controller/dashboard_controller.dart';
import '../../../viewmodel/repository/map_repository.dart';
import '../vehicle_marker_overlay.dart' show OverlayCameraSnapshot;
import 'objects3d_panel.dart';
import 'objects3d_timeline_bar.dart';
import 'infra_replay_controller.dart';
import 'vehicle_replay_controller.dart';

const double kObjects3DPreviewWidth = 360;
const double kObjects3DPreviewHeight = 220;
const double _kPreviewGap = 18; // between the marker and the preview
const double _kFooterHeight = 24;

/// A device on the map that has a 3D view.
@immutable
class Objects3DPin {
  const Objects3DPin(this.entityType, this.id, this.position);

  final FmsEntityType entityType;
  final int id;
  final LatLng position;

  bool sameDevice(Objects3DPin? other) => other != null && other.entityType == entityType && other.id == id;
}

/// Where the preview goes for a marker at [anchor] in a map of [size]: upper right of the
/// marker, else upper left, lower right, lower left: the first spot that fits in the map and does
/// not cover one of the [others] markers (their hover/click area of [othersHitSize] px), so that
/// a marker next to the hovered one can still be hovered and clicked. When every spot covers a
/// marker, the first spot that fits; when none fits, the spot pushed back inside the map.
Offset objects3DPreviewOrigin(
  Offset anchor,
  Size size, {
  EdgeInsets padding = EdgeInsets.zero,
  List<Offset> others = const <Offset>[],
  double othersHitSize = 34,
}) {
  const double w = kObjects3DPreviewWidth;
  const double h = kObjects3DPreviewHeight + _kFooterHeight;
  final double right = size.width - padding.right - 8;
  final double bottom = size.height - 8;
  final double rightX = anchor.dx + _kPreviewGap;
  final double leftX = anchor.dx - _kPreviewGap - w;
  final double aboveY = anchor.dy - _kPreviewGap - h;
  final double belowY = anchor.dy + _kPreviewGap;
  final List<Offset> spots = <Offset>[
    Offset(rightX, aboveY),
    Offset(leftX, aboveY),
    Offset(rightX, belowY),
    Offset(leftX, belowY),
  ];
  bool fits(Offset o) => o.dx >= 8 && o.dx + w <= right && o.dy >= 8 && o.dy + h <= bottom;
  bool coversMarker(Offset o) {
    final Rect card = Rect.fromLTWH(o.dx, o.dy, w, h);
    return others.any((Offset m) => card.overlaps(Rect.fromCenter(center: m, width: othersHitSize, height: othersHitSize)));
  }

  final List<Offset> fitting = spots.where(fits).toList();
  for (final Offset o in fitting) {
    if (!coversMarker(o)) return o;
  }
  if (fitting.isNotEmpty) return fitting.first;
  // the map is smaller than the preview around the marker: as before, pushed back inside
  double left = rightX + w > right ? leftX : rightX;
  left = left.clamp(8.0, math.max(8.0, right - w));
  double top = aboveY < 8 ? belowY : aboveY;
  top = top.clamp(8.0, math.max(8.0, size.height - h - 8));
  return Offset(left, top);
}

/// Invisible hover and click targets over the markers that Google Maps draws itself (infra,
/// vehicles without live data). Live vehicles are Flutter widgets and report hover directly.
class Objects3DPinLayer extends StatelessWidget {
  const Objects3DPinLayer({
    super.key,
    required this.pins,
    required this.camera,
    required this.onHover,
    required this.onTap,
    this.hitSize = 34,
  });

  final List<Objects3DPin> pins;
  final ValueListenable<OverlayCameraSnapshot> camera;
  final void Function(Objects3DPin? pin) onHover;
  final void Function(Objects3DPin pin) onTap;
  final double hitSize;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<OverlayCameraSnapshot>(
      valueListenable: camera,
      builder: (BuildContext context, OverlayCameraSnapshot cam, _) {
        if (!cam.isValid) return const SizedBox.shrink();
        final List<Widget> targets = <Widget>[];
        for (final Objects3DPin pin in pins) {
          final Offset p = MapProjection.latLngToScreen(
            position: pin.position,
            cameraTarget: cam.target,
            cameraZoom: cam.zoom,
            cameraBearing: cam.bearing,
            containerSize: cam.containerSize,
            padding: cam.padding,
          );
          if (!MapProjection.isInViewport(p, cam.containerSize, margin: 0)) continue;
          targets.add(Positioned(
            key: ValueKey<String>('pin:${pin.entityType.name}:${pin.id}'),
            left: p.dx - hitSize / 2,
            top: p.dy - hitSize / 2,
            width: hitSize,
            height: hitSize,
            child: MouseRegion(
              cursor: SystemMouseCursors.click,
              onEnter: (_) => onHover(pin),
              onExit: (_) => onHover(null),
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => onTap(pin),
                child: const SizedBox.expand(),
              ),
            ),
          ));
        }
        return Stack(clipBehavior: Clip.none, children: targets);
      },
    );
  }
}

/// The small live 3D window next to the hovered marker. [pin] is the last hovered device (kept
/// so that the view is not rebuilt); [visible] false parks it off the map and pauses it.
class Objects3DPreviewLayer extends StatelessWidget {
  const Objects3DPreviewLayer({
    super.key,
    required this.pin,
    required this.visible,
    required this.camera,
    required this.onHoverChanged,
    required this.onOpen,
    this.others = const <LatLng>[],
    this.repository,
    this.registryLoader,
  });

  final Objects3DPin? pin;
  final bool visible;

  /// The other markers on the map: the preview does not cover them, so they stay hoverable.
  final List<LatLng> others;
  final ValueListenable<OverlayCameraSnapshot> camera;
  final void Function(bool inside) onHoverChanged;
  final void Function(Objects3DPin pin) onOpen;

  /// For tests (passed to the panel).
  final MapRepository? repository;
  final Future<List<Map<String, dynamic>>> Function()? registryLoader;

  @override
  Widget build(BuildContext context) {
    final Objects3DPin? p = pin;
    if (p == null) return const SizedBox.shrink();
    return ValueListenableBuilder<OverlayCameraSnapshot>(
      valueListenable: camera,
      builder: (BuildContext context, OverlayCameraSnapshot cam, _) {
        Offset origin = const Offset(-10000, -10000);
        if (visible && cam.isValid) {
          final Offset anchor = MapProjection.latLngToScreen(
            position: p.position,
            cameraTarget: cam.target,
            cameraZoom: cam.zoom,
            cameraBearing: cam.bearing,
            containerSize: cam.containerSize,
            padding: cam.padding,
          );
          Offset toScreen(LatLng position) => MapProjection.latLngToScreen(
                position: position,
                cameraTarget: cam.target,
                cameraZoom: cam.zoom,
                cameraBearing: cam.bearing,
                containerSize: cam.containerSize,
                padding: cam.padding,
              );
          origin = objects3DPreviewOrigin(
            anchor,
            cam.containerSize,
            padding: cam.padding,
            others: others.map(toScreen).toList(),
          );
        }
        return Stack(
          clipBehavior: Clip.none,
          children: <Widget>[
            Positioned(
              left: origin.dx,
              top: origin.dy,
              width: kObjects3DPreviewWidth,
              height: kObjects3DPreviewHeight + _kFooterHeight,
              child: MouseRegion(
                cursor: SystemMouseCursors.click,
                onEnter: (_) => onHoverChanged(true),
                onExit: (_) => onHoverChanged(false),
                child: _PreviewCard(
                  pin: p,
                  active: visible,
                  onOpen: () => onOpen(p),
                  repository: repository,
                  registryLoader: registryLoader,
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _PreviewCard extends StatelessWidget {
  const _PreviewCard({
    required this.pin,
    required this.active,
    required this.onOpen,
    this.repository,
    this.registryLoader,
  });

  final Objects3DPin pin;
  final bool active;
  final VoidCallback onOpen;
  final MapRepository? repository;
  final Future<List<Map<String, dynamic>>> Function()? registryLoader;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.white,
      elevation: 6,
      shadowColor: const Color(0x33000000),
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: <Widget>[
          SizedBox(
            height: kObjects3DPreviewHeight,
            child: Stack(
              fit: StackFit.expand,
              children: <Widget>[
                Objects3DPanel(
                  key: const ValueKey<String>('objects3d-map-preview'),
                  entityType: pin.entityType,
                  initialDeviceId: pin.id,
                  compact: true,
                  active: active,
                  repository: repository,
                  registryLoader: registryLoader,
                ),
                // the preview is not steered: a click anywhere on it opens the window
                Positioned.fill(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: onOpen,
                    child: const SizedBox.expand(),
                  ),
                ),
              ],
            ),
          ),
          SizedBox(
            height: _kFooterHeight,
            child: InkWell(
              onTap: onOpen,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: <Widget>[
                  const Icon(Icons.open_in_full_rounded, size: 12, color: Color(0xFF005CB2)),
                  const SizedBox(width: 6),
                  Text(
                    t('클릭하면 크게 보기'),
                    style: const TextStyle(
                      fontSize: 11,
                      fontFamily: 'pretendard',
                      fontWeight: FontWeight.w600,
                      color: Color(0xFF005CB2),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The 3D panel right of the map: title, close button and the 3D view over the whole area.
/// [deviceId] null = the latest device of [entityType]; the title then names the device the panel
/// picked. Another device is opened by clicking its marker on the map.
class Objects3DSidePanel extends StatefulWidget {
  const Objects3DSidePanel({
    super.key,
    required this.entityType,
    this.deviceId,
    required this.onClose,
    this.repository,
    this.registryLoader,
    this.historySource,
    this.infraHistorySource,
  });

  final FmsEntityType entityType;
  final int? deviceId;
  final VoidCallback onClose;

  /// For tests (passed to the panel).
  final MapRepository? repository;
  final Future<List<Map<String, dynamic>>> Function()? registryLoader;

  /// For tests; by default the read-only history APIs (timeline).
  final VehicleHistorySource Function()? historySource;

  /// For tests; by default the read-only infra timeline APIs.
  final InfraHistorySource Function()? infraHistorySource;

  @override
  State<Objects3DSidePanel> createState() => _Objects3DSidePanelState();
}

class _Objects3DSidePanelState extends State<Objects3DSidePanel> {
  late int? _shownId = widget.deviceId;

  // 기록 (timeline) mode of a vehicle: its recorded day instead of live data
  bool _replayMode = false;
  Objects3DReplay? _replay;

  bool get _isVehicle => widget.entityType == FmsEntityType.vehicle;

  @override
  void didUpdateWidget(Objects3DSidePanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    // a marker click or the type toggle opened another device
    if (oldWidget.deviceId != widget.deviceId || oldWidget.entityType != widget.entityType) {
      _shownId = widget.deviceId;
      if (oldWidget.entityType != widget.entityType) {
        _leaveReplay(); // vehicle <-> infra: back to live data
      } else if (_replayMode) {
        _ensureReplay(); // the timeline of the newly shown device
      }
    }
  }

  @override
  void dispose() {
    _replay?.dispose();
    super.dispose();
  }

  // The timeline controller of the vehicle on screen (a new one when the vehicle changed).
  void _ensureReplay() {
    final int? id = _shownId;
    if (id == null) return;
    final bool vehicle = _isVehicle;
    if (_replay != null && _replay!.deviceId == id && (_replay is VehicleReplayController) == vehicle) return;
    _replay?.dispose();
    _replay = vehicle
        ? VehicleReplayController(
            vehicleId: id,
            source: widget.historySource?.call() ?? MapRepositoryHistorySource(widget.repository),
          )
        : InfraReplayController(
            infraId: id,
            source: widget.infraHistorySource?.call() ?? MapRepositoryInfraHistorySource(widget.repository),
          );
  }

  void _leaveReplay() {
    _replayMode = false;
    _replay?.dispose();
    _replay = null;
  }

  void _setReplayMode(bool on) {
    if (on == _replayMode) return;
    setState(() {
      _replayMode = on;
      if (on) {
        _ensureReplay();
      } else {
        _replay?.pause(); // kept: switching back shows the same moment
      }
    });
  }

  Widget _modeChip(String label, bool selected, VoidCallback? onTap, Key key) {
    return InkWell(
      key: key,
      onTap: onTap,
      borderRadius: BorderRadius.circular(999),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: selected ? const Color(0xFF005CB2) : Colors.white,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: selected ? const Color(0xFF005CB2) : const Color(0xFFD0D7E2)),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontFamily: 'pretendard',
            fontWeight: FontWeight.w600,
            color: selected ? Colors.white : (onTap == null ? const Color(0xFFBDBDBD) : const Color(0xFF52606D)),
          ),
        ),
      ),
    );
  }

  String get _title {
    final int? id = _shownId;
    if (widget.entityType == FmsEntityType.vehicle) {
      return id == null
          ? l10n('차량 · 3D 객체', 'Vehicle · 3D objects')
          : l10n('차량 $id · 3D 객체', 'Vehicle $id · 3D objects');
    }
    return id == null ? l10n('인프라 · 3D 객체', 'Infra · 3D objects') : l10n('인프라 $id · 3D 객체', 'Infra $id · 3D objects');
  }

  void _onDeviceChanged(int id) {
    if (!mounted || id == _shownId) return;
    setState(() => _shownId = id);
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFFF0F4F8),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFE0E0E0)),
      ),
      clipBehavior: Clip.antiAlias,
      padding: const EdgeInsets.fromLTRB(12, 4, 4, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              const Icon(Icons.view_in_ar_rounded, size: 18, color: Color(0xFF005CB2)),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  _title,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 15,
                    fontFamily: 'pretendard',
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF1F2933),
                  ),
                ),
              ),
              ...<Widget>[
                _modeChip(t('실시간'), !_replayMode, () => _setReplayMode(false),
                    const ValueKey<String>('objects3d-mode-live')),
                const SizedBox(width: 4),
                // the timeline needs the device: known once the panel picked or was given one
                _modeChip(t('기록'), _replayMode, _shownId == null ? null : () => _setReplayMode(true),
                    const ValueKey<String>('objects3d-mode-replay')),
                const SizedBox(width: 4),
              ],
              IconButton(
                tooltip: t('닫기'),
                icon: const Icon(Icons.close_rounded, color: Color(0xFF52606D)),
                onPressed: widget.onClose,
              ),
            ],
          ),
          const SizedBox(height: 2),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(right: 8),
              child: Objects3DPanel(
                entityType: widget.entityType,
                initialDeviceId: widget.deviceId,
                repository: widget.repository,
                registryLoader: widget.registryLoader,
                onDeviceChanged: _onDeviceChanged,
                replay: _replayMode ? _replay : null,
              ),
            ),
          ),
          if (_replayMode && _replay != null)
            Padding(
              padding: const EdgeInsets.only(right: 8, top: 8),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: Objects3DTimelineBar(controller: _replay!),
              ),
            ),
        ],
      ),
    );
  }
}
