// Where the dashboard map camera goes when 차량/인프라 is switched.

import 'package:flutter_test/flutter_test.dart';
import 'package:ivis/utils/map_entity_switch_camera.dart';

void main() {
  group('to 인프라', () {
    test('selected infra with a known position: zoom in on it now', () {
      expect(
        entitySwitchCameraAction(toInfra: true, hasSelection: true, positionKnown: true),
        EntitySwitchCameraAction.focusSelected,
      );
    });

    test('no infra selected yet: all infras now, then the one the poll selects', () {
      final EntitySwitchCameraAction a =
          entitySwitchCameraAction(toInfra: true, hasSelection: false, positionKnown: false);
      expect(a, EntitySwitchCameraAction.fitAllThenFocus);
      expect(a.focusWhenKnown, isTrue);
    });

    test('selected infra whose position is not known yet: all infras, then zoom in on it', () {
      expect(
        entitySwitchCameraAction(toInfra: true, hasSelection: true, positionKnown: false),
        EntitySwitchCameraAction.fitAllThenFocus,
      );
    });
  });

  group('to 차량', () {
    test('selected vehicle with a known position: zoom in on it now', () {
      final EntitySwitchCameraAction a =
          entitySwitchCameraAction(toInfra: false, hasSelection: true, positionKnown: true);
      expect(a, EntitySwitchCameraAction.focusSelected);
      expect(a.focusWhenKnown, isFalse);
    });

    test('selected vehicle without a position yet: zoom in once it is known', () {
      final EntitySwitchCameraAction a =
          entitySwitchCameraAction(toInfra: false, hasSelection: true, positionKnown: false);
      expect(a, EntitySwitchCameraAction.waitThenFocus);
      expect(a.focusWhenKnown, isTrue);
    });

    test('no vehicle selected: the camera stays (no jump to downtown Daegu)', () {
      final EntitySwitchCameraAction a =
          entitySwitchCameraAction(toInfra: false, hasSelection: false, positionKnown: false);
      expect(a, EntitySwitchCameraAction.keepCamera);
      expect(a.focusWhenKnown, isFalse);
    });
  });

  group('after the map changed size', () {
    const String camera = 'camera centre';

    test('vehicle view with a selected vehicle: back on the vehicle, not on the camera centre', () {
      expect(
        mapViewportRefreshTarget<String>(
            vehicleView: true, selectedVehicle: 'vehicle 10', selectedInfra: 'infra 135', cameraTarget: camera),
        'vehicle 10',
      );
    });

    test('infra view with a selected infra: back on the infra', () {
      expect(
        mapViewportRefreshTarget<String>(
            vehicleView: false, selectedVehicle: 'vehicle 10', selectedInfra: 'infra 135', cameraTarget: camera),
        'infra 135',
      );
    });

    test('nothing selected (or no position): the camera centre stays', () {
      expect(mapViewportRefreshTarget<String>(vehicleView: true, cameraTarget: camera), camera);
      expect(mapViewportRefreshTarget<String>(vehicleView: false, selectedVehicle: 'v', cameraTarget: camera), camera);
    });
  });

  group('start view', () {
    test('the device with the newest data', () {
      expect(
        newestDevicePosition<String>(<({String? position, int? tsMs})>[
          (position: 'vehicle 10', tsMs: 100),
          (position: 'vehicle 60', tsMs: 300),
          (position: 'vehicle 11', tsMs: 200),
        ]),
        'vehicle 60',
      );
    });

    test('devices without a position or a time are skipped; none left = null', () {
      expect(
        newestDevicePosition<String>(<({String? position, int? tsMs})>[
          (position: null, tsMs: 900),
          (position: 'vehicle 10', tsMs: null),
          (position: 'vehicle 11', tsMs: 5),
        ]),
        'vehicle 11',
      );
      expect(newestDevicePosition<String>(<({String? position, int? tsMs})>[(position: null, tsMs: 1)]), isNull);
    });
  });
}
