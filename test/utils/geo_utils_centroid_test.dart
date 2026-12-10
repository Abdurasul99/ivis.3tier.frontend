// test/utils/geo_utils_centroid_test.dart
// Unit tests for utmCentroidWgs84: the centre of detected-object positions (UTM zone 52N)
// converted to WGS84. The map uses it to place an infra marker next to its own objects
// when the device registry has no coordinates for that infra.

import 'package:flutter_test/flutter_test.dart';
import 'package:ivis/utils/geo_utils.dart';

class _Point {
  final double? x;
  final double? y;

  const _Point(this.x, this.y);
}

Wgs84Coordinate? _centroid(List<_Point> points) =>
    utmCentroidWgs84<_Point>(points, (_Point p) => p.x, (_Point p) => p.y);

void main() {
  group('utmCentroidWgs84', () {
    test('returns the WGS84 point of the mean easting and northing', () {
      // Arrange
      const List<_Point> points = <_Point>[
        _Point(452000.0, 3949600.0),
        _Point(452040.0, 3949660.0),
      ];
      final Wgs84Coordinate expected =
          convertUtmZone52NToWgs84(eastingMeters: 452020.0, northingMeters: 3949630.0);

      // Act
      final Wgs84Coordinate? centre = _centroid(points);

      // Assert
      expect(centre, isNotNull);
      expect(centre!.latitudeDegrees, closeTo(expected.latitudeDegrees, 1e-9));
      expect(centre.longitudeDegrees, closeTo(expected.longitudeDegrees, 1e-9));
    });

    test('objects of KIAPI infra 132 land on the KIAPI site, not in central Daegu', () {
      // Arrange: real positions reported by infra 132 on 2026-12-01
      const List<_Point> points = <_Point>[
        _Point(452031.19, 3949671.72),
        _Point(452028.04, 3949660.46),
      ];

      // Act
      final Wgs84Coordinate? centre = _centroid(points);

      // Assert
      expect(centre, isNotNull);
      expect(centre!.latitudeDegrees, closeTo(35.6897, 0.001));
      expect(centre.longitudeDegrees, closeTo(128.4698, 0.001));
    });

    test('skips missing, lat/lng-like and relative points', () {
      // Arrange
      const List<_Point> points = <_Point>[
        _Point(null, 3949600.0),
        _Point(452000.0, null),
        _Point(35.8764, 128.5978),
        _Point(5.0, -3.0),
        _Point(452031.19, 3949671.72),
      ];
      final Wgs84Coordinate expected =
          convertUtmZone52NToWgs84(eastingMeters: 452031.19, northingMeters: 3949671.72);

      // Act
      final Wgs84Coordinate? centre = _centroid(points);

      // Assert
      expect(centre, isNotNull);
      expect(centre!.latitudeDegrees, closeTo(expected.latitudeDegrees, 1e-9));
      expect(centre.longitudeDegrees, closeTo(expected.longitudeDegrees, 1e-9));
    });

    test('returns null when no point is a valid UTM coordinate', () {
      // Arrange
      const List<_Point> points = <_Point>[_Point(35.8764, 128.5978), _Point(null, null)];

      // Act
      final Wgs84Coordinate? centre = _centroid(points);

      // Assert
      expect(centre, isNull);
    });

    test('returns null for an empty list', () {
      // Act
      final Wgs84Coordinate? centre = _centroid(<_Point>[]);

      // Assert
      expect(centre, isNull);
    });
  });
}
