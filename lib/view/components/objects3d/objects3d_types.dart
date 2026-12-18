// Object types of the 3D objects view: name, colour and the figure drawn for each code.
//
// Codes follow spec 261217 (lib/constants/object_type_codes.dart): the Autoware classes
// 0 unknown, 1 car, 2 truck, 3 bus, 4 trailer, 5 two-wheeler, 6 bicycle, 7 pedestrian, the same
// for every device and with the same names and colours as the map and the dashboard. KIAPI's data
// matched them before the spec did (2026-12-04: code 4 = 12 m vehicles, 6 = 0.8 x 2.1 m riders,
// 7 = people on the crosswalks). Codes 8-255 are not defined: a plain box of the object's real
// size named by its number, so nothing is shown under a guessed name.

import 'dart:ui' show Color;

import '../../../constants/object_type_codes.dart';
import '../../../i18n/app_locale.dart';

/// Figure kinds known to web/objects3d/objects3d.js (sent by name).
enum Objects3DFigure { car, truck, bus, trailer, pedestrian, twoWheeler, bicycle, generic }

class Objects3DType {
  const Objects3DType(this.code, this.nameKey, this.rgb, this.figure);

  final int code;

  /// Korean dictionary key of the name; null = named by its number.
  final String? nameKey;

  /// Colour as 0xRRGGBB.
  final int rgb;
  final Objects3DFigure figure;

  String get name => nameKey != null ? t(nameKey!) : l10n('타입 $code', 'Type $code');

  Color get color => Color(0xFF000000 | rgb);

  String get colorHex => '#${rgb.toRadixString(16).padLeft(6, '0').toUpperCase()}';

  /// Size used when the packet carries no size (length, width, height in metres).
  List<double> get defaultSizeM {
    switch (figure) {
      case Objects3DFigure.car:
        return const <double>[4.5, 1.8, 1.5];
      case Objects3DFigure.truck:
        return const <double>[8.0, 2.5, 3.2];
      case Objects3DFigure.bus:
        return const <double>[11.0, 2.5, 3.2];
      case Objects3DFigure.trailer:
        return const <double>[12.5, 2.5, 3.9];
      case Objects3DFigure.pedestrian:
        return const <double>[0.6, 0.6, 1.7];
      case Objects3DFigure.twoWheeler:
        return const <double>[1.9, 0.7, 1.5];
      case Objects3DFigure.bicycle:
        return const <double>[1.75, 0.6, 1.7];
      case Objects3DFigure.generic:
        return const <double>[1.0, 1.0, 1.0];
    }
  }
}

/// The 8 codes of spec 261217 shown in the legend, in code order (colours as on the map).
final List<Objects3DType> objects3DTypes = <Objects3DType>[
  Objects3DType(kObjectTypeUnknown, tKey('미확인'), 0x757575, Objects3DFigure.generic),
  Objects3DType(kObjectTypeCar, tKey('승용차'), 0x1565C0, Objects3DFigure.car),
  Objects3DType(kObjectTypeTruck, tKey('트럭'), 0xE65100, Objects3DFigure.truck),
  Objects3DType(kObjectTypeBus, tKey('버스'), 0x2E7D32, Objects3DFigure.bus),
  Objects3DType(kObjectTypeTrailer, tKey('트레일러'), 0x6D4C41, Objects3DFigure.trailer),
  Objects3DType(kObjectTypeTwoWheeler, tKey('이륜차'), 0xC62828, Objects3DFigure.twoWheeler),
  Objects3DType(kObjectTypeBicycle, tKey('자전거'), 0x6A1B9A, Objects3DFigure.bicycle),
  Objects3DType(kObjectTypePedestrian, tKey('보행자'), 0xE8A000, Objects3DFigure.pedestrian),
];

/// True for the vehicles that send headings as compass bearings (0° = north, clockwise) instead
/// of the yaw the 3D view works with (0° = east, counter-clockwise), which KIAPI and our
/// simulator send. These are ETRI's vehicles, ids 50-99 in spec 260427. Checked on the motion
/// of vehicle 60 (2026-12-11): its own heading fits as a bearing in 213 of 216 samples (as a
/// yaw in 9), its objects' headings in 66 of 98 (as a yaw in 7); drawn as a yaw, its cars,
/// buses and trucks stood turned around or sideways.
bool objects3DHeadingIsBearing(int vehicleId) => vehicleId >= 50 && vehicleId <= 99;

/// Yaw in degrees (0° = east, counter-clockwise) of a heading as the device sent it.
double objects3DYawDeg(double heading, {required bool bearing}) => bearing ? 90 - heading : heading;

/// Type of [code] (already passed through objectTypeCode); codes outside 0-7 get a grey box
/// named by their number.
Objects3DType objects3DTypeFor(int code) {
  if (code >= 0 && code < objects3DTypes.length) {
    return objects3DTypes[code];
  }
  return Objects3DType(code, null, 0x757575, Objects3DFigure.generic);
}

/// Event codes of spec 260427 field 7 (velocity_eventflag), entered by the driver or co-driver.
String objects3DEventName(int code) => switch (code) {
      1 => l10n('Ego 차선변경', 'Ego lane change'),
      2 => l10n('끼어드는 차량', 'Cut-in vehicle'),
      3 => l10n('센서 이상', 'Sensor anomaly'),
      4 => l10n('신호준수 (신호 변경)', 'Signal change obeyed'),
      5 => l10n('신호위반 차량', 'Signal-violating vehicle'),
      6 => l10n('우회전 위험 상황', 'Right-turn hazard'),
      7 => l10n('비신호 교차로', 'Unsignalised junction'),
      8 => l10n('보행자 관련', 'Pedestrian-related'),
      9 => l10n('좁은 도로 통과', 'Narrow passage'),
      _ => l10n('이벤트 $code', 'Event $code'),
    };

/// Gear of spec 260427 field 19.
String objects3DGearName(int? code) => switch (code) {
      null || 0 => '-',
      1 => l10n('수동', 'Manual'),
      2 => l10n('P (주차)', 'P (park)'),
      3 => l10n('R (후진)', 'R (reverse)'),
      4 => l10n('N (중립)', 'N (neutral)'),
      5 => l10n('D (주행)', 'D (drive)'),
      _ => '$code',
    };

/// Turn signal of spec 260427 field 20.
String objects3DTurnSignalName(int? code) => switch (code) {
      null || 0 => '-',
      1 => l10n('꺼짐', 'off'),
      2 => l10n('좌측', 'left'),
      3 => l10n('우측', 'right'),
      4 => l10n('비상등', 'hazard'),
      _ => '$code',
    };

/// Heading of the HUD as the vehicle panel of the map shows it: compass bearing (north = 0°,
/// clockwise) and the nearest of 8 directions, e.g. '315° 북서'. [yawDeg] is the spec yaw
/// (east = 0°, counter-clockwise); [compassBearingFromYaw] in geo_utils converts the same way.
String objects3DHeadingText(double yawDeg) {
  if (!yawDeg.isFinite) return '-';
  double bearing = (90.0 - yawDeg) % 360.0;
  if (bearing < 0) bearing += 360.0;
  final int rounded = bearing.round() % 360;
  final String name = switch (((bearing + 22.5) ~/ 45) % 8) {
    0 => t('북'),
    1 => t('북동'),
    2 => t('동'),
    3 => t('남동'),
    4 => t('남'),
    5 => t('남서'),
    6 => t('서'),
    _ => t('북서'),
  };
  return '$rounded° $name';
}
