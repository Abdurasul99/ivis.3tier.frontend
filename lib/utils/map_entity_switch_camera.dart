// Where the dashboard map camera goes: on a 차량/인프라 switch the selected device is zoomed in,
// as if it was clicked in the list; after the map changed size it returns to the selected device;
// on opening it moves to the device with the newest data (the first camera is downtown Daegu,
// where no device is).

enum EntitySwitchCameraAction {
  /// Zoom in on the selected device now.
  focusSelected,

  /// Show all infras now; zoom in on the selected infra once its position is known (with no
  /// infra selected, the next poll selects the newest one).
  fitAllThenFocus,

  /// Keep the camera; zoom in on the selected vehicle once its position is known.
  waitThenFocus,

  /// No vehicle selected: the camera stays where it is.
  keepCamera;

  /// The camera still has to zoom in on the selected device when its position arrives.
  bool get focusWhenKnown => this == fitAllThenFocus || this == waitThenFocus;
}

/// [hasSelection]: a device of the target type is selected; [positionKnown]: its position is
/// known at the moment of the switch.
EntitySwitchCameraAction entitySwitchCameraAction({
  required bool toInfra,
  required bool hasSelection,
  required bool positionKnown,
}) {
  if (hasSelection && positionKnown) return EntitySwitchCameraAction.focusSelected;
  if (toInfra) return EntitySwitchCameraAction.fitAllThenFocus;
  return hasSelection ? EntitySwitchCameraAction.waitThenFocus : EntitySwitchCameraAction.keepCamera;
}

/// Where the camera goes after the map changed size (3D panel, placement, split handle): the
/// selected device of the view on screen, else [cameraTarget]. The camera centre is not used while
/// a vehicle is selected because it already holds the shift for the tracking panel, and moving
/// there again would shift the map once more on every change.
T mapViewportRefreshTarget<T>({
  required bool vehicleView,
  T? selectedVehicle,
  T? selectedInfra,
  required T cameraTarget,
}) {
  final T? selected = vehicleView ? selectedVehicle : selectedInfra;
  return selected ?? cameraTarget;
}

/// Position of the device with the newest data; devices without a position or a time are skipped.
T? newestDevicePosition<T>(Iterable<({T? position, int? tsMs})> devices) {
  T? best;
  int bestTs = -1;
  for (final ({T? position, int? tsMs}) d in devices) {
    final T? position = d.position;
    final int? ts = d.tsMs;
    if (position == null || ts == null || ts <= bestTs) continue;
    best = position;
    bestTs = ts;
  }
  return best;
}
