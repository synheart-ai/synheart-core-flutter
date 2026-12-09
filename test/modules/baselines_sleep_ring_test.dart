import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:synheart_core/src/modules/baselines/baselines.dart';

/// The ring and its wake days as [Baselines.exportRecoveryStateJson] saves
/// them.
({List<int> ring, List<int> days}) _exported() {
  final m = jsonDecode(Baselines.exportRecoveryStateJson()) as Map;
  return (
    ring: (m['recent_sleep_score_ring'] as List).cast<int>(),
    days: (m['recent_sleep_score_ring_days'] as List).cast<int>(),
  );
}

void main() {
  setUp(Baselines.reset);
  tearDown(Baselines.reset);

  group('the local 7-night sleep ring', () {
    test('a night attached again replaces its score instead of adding one', () {
      Baselines.debugRecordRingNight(70, 100);
      Baselines.debugRecordRingNight(80, 101);
      // A relaunch re-pulls and attaches both nights again.
      Baselines.debugRecordRingNight(70, 100);
      Baselines.debugRecordRingNight(82, 101);

      final e = _exported();
      expect(e.ring, [70, 82]);
      expect(e.days, [100, 101]);
    });

    test('nights are kept in day order whatever order they arrive in', () {
      // A backfill that delivers the newest night first.
      for (final day in [105, 104, 103, 102, 101, 100, 99, 98, 97]) {
        Baselines.debugRecordRingNight(day - 30, day);
      }

      final e = _exported();
      expect(e.days, [99, 100, 101, 102, 103, 104, 105]);
      expect(e.ring, [69, 70, 71, 72, 73, 74, 75]);
    });

    test('the saved day tags come back after a relaunch', () {
      Baselines.debugRecordRingNight(70, 100);
      Baselines.debugRecordRingNight(80, 101);
      final saved = Baselines.exportRecoveryStateJson();

      Baselines.reset();
      Baselines.loadRecoveryStateJson(saved);
      Baselines.debugRecordRingNight(81, 101);

      final e = _exported();
      expect(e.ring, [70, 81]);
      expect(e.days, [100, 101]);
    });

    test('a ring saved without days is replaced as tagged nights arrive', () {
      // Saved before the ring kept days.
      Baselines.loadRecoveryStateJson(
        jsonEncode({
          'recent_sleep_score_ring': [60, 61, 62, 63, 64, 65, 66],
        }),
      );
      expect(_exported().days, List.filled(7, -1));

      for (var day = 200; day < 207; day++) {
        Baselines.debugRecordRingNight(day - 130, day);
      }

      final e = _exported();
      expect(e.days, [200, 201, 202, 203, 204, 205, 206]);
      expect(e.ring, [70, 71, 72, 73, 74, 75, 76]);
    });

    test('the old upload ledger is ignored and no longer saved', () {
      Baselines.loadRecoveryStateJson(
        jsonEncode({
          'daily_upload_ledger': {
            'sleep_score': {'day': 100, 'score': 80, 'delivered': true},
          },
        }),
      );
      final m = jsonDecode(Baselines.exportRecoveryStateJson()) as Map;
      expect(m.containsKey('daily_upload_ledger'), isFalse);
    });
  });
}
