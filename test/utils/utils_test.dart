// Number, date and time formatting. Every test follows Arrange → Act → Assert.
import 'package:flutter_test/flutter_test.dart';
import 'package:ivis/utils/utils.dart';

void main() {
  group('numberWithComma', () {
    test('adds a comma every three digits', () {
      // Arrange
      const int value = 1234567;
      // Act
      final String text = Utils.numberWithComma(value);
      // Assert
      expect(text, '1,234,567');
    });

    test('a missing number is shown as 0', () {
      // Arrange
      const int? value = null;
      // Act
      final String text = Utils.numberWithComma(value);
      // Assert
      expect(text, '0');
    });
  });

  group('dateFormat', () {
    test('20261223 becomes 2026-12-23', () {
      // Arrange
      const String value = '20261223';
      // Act
      final String text = Utils.dateFormat(value);
      // Assert
      expect(text, '2026-12-23');
    });

    test('text that is not a date does not change', () {
      // Arrange
      const String value = 'not a date';
      // Act
      final String text = Utils.dateFormat(value);
      // Assert
      expect(text, value);
    });
  });

  group('getTimeString', () {
    test('3661 seconds becomes 01:01:01', () {
      // Arrange
      const int seconds = 3661;
      // Act
      final String text = Utils.getTimeString(seconds);
      // Assert
      expect(text, '01:01:01');
    });

    test('a missing time becomes 00:00:00', () {
      // Arrange
      const int? seconds = null;
      // Act
      final String text = Utils.getTimeString(seconds);
      // Assert
      expect(text, '00:00:00');
    });
  });

  group('calcDuration', () {
    test('09:00-18:00 is 8 hours without the lunch hour', () {
      // Arrange
      const String start = '09:00', end = '18:00';
      // Act
      final Duration duration = Utils.calcDuration(start, end);
      // Assert
      expect(duration, const Duration(hours: 8));
    });

    test('calcDurationEx keeps the lunch hour: 9 hours', () {
      // Arrange
      const String start = '09:00', end = '18:00';
      // Act
      final Duration duration = Utils.calcDurationEx(start, end);
      // Assert
      expect(duration, const Duration(hours: 9));
    });
  });

  group('calendar', () {
    test('February 2028 has 29 days', () {
      // Arrange
      const int year = 2028, month = 2;
      // Act
      final int days = Utils.getMaxDayOfMonth(year, month);
      // Assert
      expect(days, 29);
    });

    test('the week of Wednesday 2026-12-23 starts on Monday 2026-12-21', () {
      // Arrange
      final DateTime day = DateTime(2026, 12, 23);
      // Act
      final DateTime monday = Utils.weekStart(day);
      // Assert
      expect(monday, DateTime.utc(2026, 12, 21));
    });

    test('2026-01-01 is in week 1', () {
      // Arrange
      final DateTime day = DateTime(2026, 1, 1);
      // Act
      final int week = Utils.weekOfYear(day);
      // Assert
      expect(week, 1);
    });
  });
}
