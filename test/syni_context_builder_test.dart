import 'package:flutter_test/flutter_test.dart';
import 'package:synheart_core/src/modules/syni/syni_context_builder.dart';

// syni-runtime 0.8.0 (C ABI 2.0) takes `hsi.current` as the HSI payload
// exactly as core-runtime emits it, and refuses the old
// `{focus, capacity, arousal}` snapshot with INVALID_ARGUMENT.
void main() {
  final payload = <String, dynamic>{
    'hsi_version': '1.3',
    'observed_at_utc': '2026-12-01T09:00:00Z',
    'producer': {'name': 'synheart-engine', 'version': 'test'},
    'windows': {
      'w60': {
        'start_utc': '2026-12-01T08:59:00Z',
        'end_utc': '2026-12-01T09:00:00Z',
      },
    },
    'axes': {
      'cognitive': [
        {'name': 'focus', 'score': 0.62, 'confidence': 0.8},
      ],
    },
  };

  SyniContextBuilder builder(Map<String, dynamic>? Function() live) =>
      SyniContextBuilder(
        livePayload: live,
        listSessions: ({range}) async => const [],
        sessionSummary: (_) async => null,
        hsiWindows: (_) async => const [],
      );

  test('current is the HSI payload as the runtime emitted it', () async {
    final ctx = await builder(() => payload).build(message: 'How am I?');
    expect(ctx, isNotNull);
    expect(ctx!['current'], same(payload));
  });

  test('current never takes the old four-field snapshot shape', () async {
    final ctx = await builder(() => payload).build(message: 'How am I?');
    final current = ctx!['current'] as Map<String, dynamic>;
    expect(current['axes'], isA<Map<String, dynamic>>());
    for (final legacy in ['focus', 'capacity', 'arousal', 'recovery']) {
      expect(current.containsKey(legacy), isFalse, reason: legacy);
    }
  });

  test('a payload without axes is left out', () async {
    final ctx = await builder(
      () => {'hsi_version': '1.3', 'axes': <String, dynamic>{}},
    ).build(message: 'How am I?');
    expect(ctx, isNull, reason: 'no current and no history: no context');
  });

  test('no live payload and no history means no context', () async {
    final ctx = await builder(() => null).build(message: 'How am I?');
    expect(ctx, isNull);
  });

  test('a greeting skips the state blocks', () async {
    final ctx = await builder(() => payload).build(message: 'hi');
    expect(ctx, isNull);
  });
}
