// Range helpers. Every test follows Arrange → Act → Assert.
import 'package:flutter_test/flutter_test.dart';
import 'package:ivis/utils/clamp.dart';

void main() {
  group('clamp', () {
    test('a value below the range becomes the minimum', () {
      // Arrange
      const int value = -5;
      // Act
      final int result = clampInt(value, 0, 10);
      // Assert
      expect(result, 0);
    });

    test('a value above the range becomes the maximum', () {
      // Arrange
      const double value = 10.5;
      // Act
      final double result = clampDouble(value, 0, 10);
      // Assert
      expect(result, 10);
    });

    test('a value inside the range does not change', () {
      // Arrange
      const int value = 7;
      // Act
      final int result = clampInt(value, 0, 10);
      // Assert
      expect(result, 7);
    });
  });

  group('clampIdx', () {
    test('an index equal to the length becomes 0', () {
      // Arrange
      const int length = 3;
      // Act
      final int result = clampIdx(length, length);
      // Assert
      expect(result, 0);
    });

    test('the last valid index does not change', () {
      // Arrange
      const int length = 3;
      // Act
      final int result = clampIdx(length - 1, length);
      // Assert
      expect(result, 2);
    });

    test('a missing index becomes 0', () {
      // Arrange
      const int? index = null;
      // Act
      final int result = clampIdx(index, 3);
      // Assert
      expect(result, 0);
    });
  });
}
