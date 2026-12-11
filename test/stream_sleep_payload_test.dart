import 'package:flutter_test/flutter_test.dart';
import 'package:synheart_core/src/modules/baselines/baselines.dart';
import 'package:synheart_core/src/modules/wear/ramen_record.dart';
import 'package:synheart_core/src/modules/wear/wearable_event_processor.dart';

// A sleep event from the realtime stream carries the vendor record inside an
// envelope. Baselines reads the bare record, so the envelope has to come off
// before scoring, and the night belongs to the record's wake date.
void main() {
  final record = <String, dynamic>{
    'id': '00000000-0000-4000-8000-000000000001',
    'start': '2026-10-01T02:20:09.9Z',
    'end': '2026-10-01T09:51:08.28Z',
    'timezone_offset': '-05:00',
    'nap': false,
    'score_state': 'SCORED',
    'score': {
      'sleep_performance_percentage': 83,
      'sleep_efficiency_percentage': 96.8,
      'stage_summary': {
        'total_in_bed_time_milli': 27058380,
        'total_awake_time_milli': 1578010,
        'total_light_sleep_time_milli': 11613740,
        'total_slow_wave_sleep_time_milli': 7834270,
        'total_rem_sleep_time_milli': 6032360,
        'disturbance_count': 8,
      },
    },
  };
  final arrived = DateTime.utc(2026, 12, 11, 10, 54);

  test('unwraps the stream envelope to the bare record', () {
    final out = Baselines.streamSleepPayload(
      provider: 'whoop',
      payload: {
        'data': record,
        'webhook': {'id': 'webhook-1', 'type': 'sleep.updated'},
      },
      now: arrived,
    );

    final whoop = out['whoop_data'] as Map<String, dynamic>;
    expect(whoop['id'], record['id']);
    expect(whoop.containsKey('webhook'), isFalse);
    expect((whoop['score'] as Map)['stage_summary'], isA<Map>());
  });

  test('dates the night by the record end, not the arrival time', () {
    final out = Baselines.streamSleepPayload(
      provider: 'whoop',
      payload: {'data': record},
      now: arrived,
    );

    expect(out['timestamp'], '2026-10-01T09:51:08.280Z');
  });

  test('passes a bare record through unchanged', () {
    final out = Baselines.streamSleepPayload(
      provider: 'whoop',
      payload: record,
      now: arrived,
    );

    expect((out['whoop_data'] as Map)['id'], record['id']);
    expect(out['timestamp'], '2026-10-01T09:51:08.280Z');
  });

  test('falls back to the arrival time when the record has no end', () {
    final out = Baselines.streamSleepPayload(
      provider: 'garmin',
      payload: {
        'data': {'id': 'g-1'},
      },
      now: arrived,
    );

    expect(out.containsKey('garmin_data'), isTrue);
    expect(out['timestamp'], arrived.toIso8601String());
  });

  group('ramenRecord', () {
    test('takes the record out of the stream envelope', () {
      final out = ramenRecord({
        'data': record,
        'webhook': {'id': 'webhook-1'},
      });
      expect(out['id'], record['id']);
      expect(out.containsKey('webhook'), isFalse);
    });

    test('leaves a bare record alone, even one with a data field', () {
      final bare = {
        'id': 'r-1',
        'data': {'x': 1},
        'end': record['end'],
      };
      expect(ramenRecord(bare), same(bare));
    });
  });

  test('the unwrapped record maps to a canonical sleep event', () async {
    final processor = WearableEventProcessor(
      subjectId: 'sub_test',
      deviceInstallId: 'device-test',
    );
    final event = await processor.processRamenEvent(
      provider: 'whoop',
      eventType: 'sleep.updated',
      payload: ramenRecord({
        'data': record,
        'webhook': {'id': 'w'},
      }),
      eventId: 'evt-1',
      seq: 11,
    );

    expect(event, isNotNull);
    expect(event!.providerRecordId, record['id']);
    expect(event.effectiveStart, DateTime.parse('2026-10-01T02:20:09.9Z'));
    expect(event.effectiveEnd, DateTime.parse('2026-10-01T09:51:08.28Z'));
    expect(event.payload['performance_pct'], 83);
    expect(event.payload['efficiency_pct'], 96.8);
  });
}
