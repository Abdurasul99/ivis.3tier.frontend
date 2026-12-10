// Names of the spec 260427 codes shown in the 3D view's HUD (gear, turn signal, event).

import 'package:flutter_test/flutter_test.dart';
import 'package:ivis/view/components/objects3d/objects3d_types.dart';

void main() {
  test('gear codes of field 19', () {
    expect(objects3DGearName(null), '-');
    expect(objects3DGearName(2), contains('P'));
    expect(objects3DGearName(3), contains('R'));
    expect(objects3DGearName(4), contains('N'));
    expect(objects3DGearName(5), contains('D'));
    expect(objects3DGearName(9), '9');
  });

  test('turn signal codes of field 20', () {
    expect(objects3DTurnSignalName(null), '-');
    expect(objects3DTurnSignalName(1), anyOf('꺼짐', 'off'));
    expect(objects3DTurnSignalName(2), anyOf('좌측', 'left'));
    expect(objects3DTurnSignalName(3), anyOf('우측', 'right'));
    expect(objects3DTurnSignalName(4), anyOf('비상등', 'hazard'));
    expect(objects3DTurnSignalName(7), '7');
  });

  test('HUD heading is the compass bearing the map panel shows', () {
    // spec yaw: east = 0°, counter-clockwise; compass: north = 0°, clockwise
    expect(objects3DHeadingText(135), anyOf('315° 북서', '315° NW'));
    expect(objects3DHeadingText(90), anyOf('0° 북', '0° N'));
    expect(objects3DHeadingText(0), anyOf('90° 동', '90° E'));
    expect(objects3DHeadingText(-90), anyOf('180° 남', '180° S'));
    expect(objects3DHeadingText(180), anyOf('270° 서', '270° W'));
    expect(objects3DHeadingText(90.4), anyOf('0° 북', '0° N'));
    expect(objects3DHeadingText(90.6), anyOf('359° 북', '359° N'));
    expect(objects3DHeadingText(double.nan), '-');
  });

  test('event codes of field 7 have names, 1..9', () {
    for (int c = 1; c <= 9; c++) {
      expect(objects3DEventName(c), isNotEmpty);
    }
    expect(objects3DEventName(4), anyOf(contains('신호준수'), contains('Signal')));
  });
}
