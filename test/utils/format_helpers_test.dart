// Dashboard and activity format helpers. Every test follows Arrange → Act → Assert.
import 'package:flutter_test/flutter_test.dart';
import 'package:ivis/viewmodel/controller/helper/activity_format_helper.dart';
import 'package:ivis/viewmodel/controller/helper/dashboard_format_helper.dart';

void main() {
  group('deviceIdOrNull', () {
    test('device number 0 is valid', () {
      // Arrange
      const String received = '0';
      // Act
      final int? id = DashboardFormatHelper.deviceIdOrNull(received);
      // Assert
      expect(id, 0);
    });

    test('256 is outside 0-255 and gives null', () {
      // Arrange
      const int received = 256;
      // Act
      final int? id = DashboardFormatHelper.deviceIdOrNull(received);
      // Assert
      expect(id, isNull);
    });

    test('a missing number gives null, not 0', () {
      // Arrange
      const Object? received = null;
      // Act
      final int? id = DashboardFormatHelper.deviceIdOrNull(received);
      // Assert
      expect(id, isNull);
    });
  });

  group('formatDateTimeString', () {
    test('removes T, fractions and Z from an ISO time', () {
      // Arrange
      const String received = '2026-03-17T12:34:56.123456Z';
      // Act
      final String text = DashboardFormatHelper.formatDateTimeString(received);
      // Assert
      expect(text, '2026-03-17 12:34:56');
    });
  });

  group('cleanString', () {
    test('"-" and "null" become an empty string', () {
      // Arrange
      const List<String> received = <String>['-', 'null', ' NULL '];
      // Act
      final Set<String> texts = received.map(ActivityFormatHelper.cleanString).toSet();
      // Assert
      expect(texts, <String>{''});
    });
  });

  group('kstDayWindow', () {
    test('a Korean day starts at 15:00 UTC of the day before and lasts 24 hours', () {
      // Arrange
      final DateTime day = DateTime(2026, 12, 23);
      // Act
      final ({int fromMs, int toMs}) window = ActivityFormatHelper.kstDayWindow(day);
      // Assert
      expect(window.fromMs, DateTime.utc(2026, 12, 22, 15).millisecondsSinceEpoch);
      expect(window.toMs - window.fromMs, const Duration(days: 1).inMilliseconds - 1);
    });
  });

  group('registryEntry', () {
    test('a vehicle and an infra with the same number are different devices', () {
      // Arrange
      final List<Map<String, dynamic>> rows = <Map<String, dynamic>>[
        <String, dynamic>{'device_type': 'vehicle', 'device_id': 1, 'name': 'car'},
        <String, dynamic>{'device_type': 'infra', 'device_id': '1', 'name': 'rsu'},
      ];
      // Act
      final Map<String, dynamic>? row = ActivityFormatHelper.registryEntry(rows, 'infra', 1);
      // Assert
      expect(row?['name'], 'rsu');
    });
  });
}
