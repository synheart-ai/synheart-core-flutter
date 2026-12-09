import 'package:flutter_test/flutter_test.dart';
import 'package:synheart_core/src/modules/baselines/baselines.dart';

void main() {
  group('Baselines.localEpochDay', () {
    test('is the local date as days since 1970-01-01', () {
      expect(Baselines.localEpochDay(DateTime(1970, 1, 1, 12)), 0);
      expect(Baselines.localEpochDay(DateTime(2026, 12, 7, 12)), 20794);
    });

    test('every local time of one day maps to that day', () {
      final day = Baselines.localEpochDay(DateTime(2026, 12, 7, 12));
      expect(Baselines.localEpochDay(DateTime(2026, 12, 7)), day);
      expect(Baselines.localEpochDay(DateTime(2026, 12, 7, 0, 30)), day);
      expect(Baselines.localEpochDay(DateTime(2026, 12, 7, 23, 59)), day);
      expect(Baselines.localEpochDay(DateTime(2026, 12, 8)), day + 1);
    });

    test('a UTC instant is read on the local calendar', () {
      final local = DateTime(2026, 12, 7, 7);
      expect(Baselines.localEpochDay(local.toUtc()), 20794);
    });

    test('round-trips to the same calendar date at midnight UTC', () {
      final day = Baselines.localEpochDay(DateTime(2026, 3, 29, 9));
      final date = DateTime.fromMillisecondsSinceEpoch(
        day * 86400000,
        isUtc: true,
      );
      expect([date.year, date.month, date.day], [2026, 3, 29]);
    });
  });
}
