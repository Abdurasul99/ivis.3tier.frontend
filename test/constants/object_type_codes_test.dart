// Object type shown for a received code. Every test follows Arrange → Act → Assert.
import 'package:flutter_test/flutter_test.dart';
import 'package:ivis/constants/object_type_codes.dart';

void main() {
  group('objectTypeCode', () {
    test('a large object with code 4 is a trailer', () {
      // Arrange
      const double width = 2800, depth = 12000;
      // Act
      final int code = objectTypeCode(4, widthMm: width, depthMm: depth);
      // Assert
      expect(code, kObjectTypeTrailer);
    });

    test('a small object with code 4 is a pedestrian', () {
      // Arrange
      const double width = 700, depth = 700;
      // Act
      final int code = objectTypeCode(4, widthMm: width, depthMm: depth);
      // Assert
      expect(code, kObjectTypePedestrian);
    });

    test('exactly 1.5 m is not small: code 4 stays a trailer', () {
      // Arrange
      const double side = kOldTablePedestrianMaxMm;
      // Act
      final int code = objectTypeCode(4, widthMm: side, depthMm: side);
      // Assert
      expect(code, kObjectTypeTrailer);
    });

    test('code 4 without a size stays a trailer', () {
      // Arrange
      const int received = 4;
      // Act
      final int code = objectTypeCode(received);
      // Assert
      expect(code, kObjectTypeTrailer);
    });

    test('a missing code is unknown', () {
      // Arrange
      const int? received = null;
      // Act
      final int code = objectTypeCode(received);
      // Assert
      expect(code, kObjectTypeUnknown);
    });
  });
}
