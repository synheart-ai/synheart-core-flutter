import 'package:flutter_test/flutter_test.dart';
import 'package:synheart_core/synheart_core.dart';

void main() {
  group('spaceInsightsQuery', () {
    test('a week query carries the runtime field names', () {
      final query = spaceInsightsQuery(
        span: SpaceInsightsSpan.week,
        utcOffsetMin: 180,
        lastDay: DateTime(2026, 11, 27, 23, 10),
        experiments: [
          SpaceInsightExperiment(
            id: 'hard-stop',
            member: 'stress',
            start: DateTime(2026, 11, 21),
            days: 7,
          ),
        ],
        weights: const {'interruption_pressure': 0.5},
        maxFacts: 12,
      );
      expect(query, {
        'period': 'week',
        'utc_offset_min': 180,
        'last_day': '2026-11-27',
        'experiments': [
          {
            'id': 'hard-stop',
            'member': 'stress',
            'start': '2026-11-21',
            'days': 7,
          },
        ],
        'weights': {'interruption_pressure': 0.5},
        'max_facts': 12,
      });
    });

    test('leaves out what was not given', () {
      expect(
        spaceInsightsQuery(span: SpaceInsightsSpan.now, utcOffsetMin: -300),
        {'period': 'now', 'utc_offset_min': -300},
      );
    });

    test('refuses what the runtime would refuse', () {
      expect(
        () => spaceInsightsQuery(
          span: SpaceInsightsSpan.now,
          utcOffsetMin: 0,
          lastDay: DateTime(2026, 11, 27),
        ),
        throwsArgumentError,
      );
      expect(
        () =>
            spaceInsightsQuery(span: SpaceInsightsSpan.day, utcOffsetMin: 900),
        throwsRangeError,
      );
      expect(
        () => spaceInsightsQuery(
          span: SpaceInsightsSpan.week,
          utcOffsetMin: 0,
          maxFacts: 51,
        ),
        throwsRangeError,
      );
      expect(
        () => spaceInsightsQuery(
          span: SpaceInsightsSpan.week,
          utcOffsetMin: 0,
          weights: const {'stress': 2.5},
        ),
        throwsRangeError,
      );
      expect(
        () => spaceInsightsQuery(
          span: SpaceInsightsSpan.unknown,
          utcOffsetMin: 0,
        ),
        throwsArgumentError,
      );
    });
  });

  group('SpaceInsights.fromMap', () {
    test('parses the book example of a week answer', () {
      final insights = SpaceInsights.fromMap({
        'period': {
          'kind': 'week',
          'from': '2026-11-24',
          'to': '2026-11-27',
          'days': 4,
          'counted_days': 4,
          'complete': false,
        },
        'counted_days': 4,
        'facts': [
          {
            'id': 'w2026-11-27:streak:stress:you',
            'kind': 'streak',
            'member': 'stress',
            'scope': 'you',
            'band': 'higher',
            'z': 1.8,
            'direction': 'unfavourable',
            'maturity': 'beta',
            'meaning': 'stress.higher',
            'confidence': 0.81,
            'salience': 0.29,
            'evidence': {
              'days': ['2026-11-25', '2026-11-26', '2026-11-27'],
              'devices': ['d3f1a9c0'],
            },
            'detail': {'days': 3},
          },
        ],
      });
      expect(insights.period.span, SpaceInsightsSpan.week);
      expect(insights.period.complete, isFalse);
      expect(insights.period.from, '2026-11-24');
      expect(insights.countedDays, 4);
      final fact = insights.facts.single;
      expect(fact.kind, 'streak');
      expect(fact.band, 'higher');
      expect(fact.z, 1.8);
      expect(fact.meaning, 'stress.higher');
      expect(fact.isBeta, isTrue);
      expect(fact.shouldHedge, isTrue);
      expect(fact.evidence.days, hasLength(3));
      expect(fact.evidence.devices, ['d3f1a9c0']);
      expect(fact.detail['days'], 3);
    });

    test('a now fact with no usual yet keeps band and z null', () {
      final insights = SpaceInsights.fromMap({
        'period': {'kind': 'now', 'day': '2026-11-30'},
        'counted_days': 2,
        'facts': [
          {
            'id': 'now:focus_quality:this',
            'kind': 'now',
            'member': 'focus_quality',
            'scope': 'this',
            'band': null,
            'z': null,
            'direction': null,
            'maturity': 'stable',
            'meaning': null,
            'confidence': 0.7,
            'salience': 0.1,
            'evidence': {
              'days': ['2026-11-30'],
              'devices': ['this'],
            },
            'detail': {
              'age_min': 0,
              'mean': 0.4,
              'usual': null,
              'usual_days': 2,
              'this_device': true,
            },
          },
        ],
      });
      expect(insights.period.span, SpaceInsightsSpan.now);
      expect(insights.period.day, '2026-11-30');
      final fact = insights.facts.single;
      expect(fact.band, isNull);
      expect(fact.z, isNull);
      expect(fact.isBeta, isFalse);
      expect(fact.shouldHedge, isTrue, reason: 'usual on fewer than 7 days');
    });

    test('an empty space has no facts and no counted days', () {
      final insights = SpaceInsights.fromMap({
        'period': {'kind': 'week', 'days': 0, 'complete': false},
        'counted_days': 0,
        'facts': <Object>[],
      });
      expect(insights.facts, isEmpty);
      expect(insights.countedDays, 0);
    });

    test('an unknown kind still arrives', () {
      final insights = SpaceInsights.fromMap({
        'period': {'kind': 'quarter'},
        'facts': [
          {'id': 'x', 'kind': 'trend', 'member': 'focus'},
        ],
      });
      expect(insights.period.span, SpaceInsightsSpan.unknown);
      expect(insights.facts.single.kind, 'trend');
    });

    test('keeps the answer as the runtime gave it', () {
      final raw = {
        'period': {'kind': 'day', 'days': 1, 'complete': true},
        'counted_days': 1,
        'facts': <Object>[],
        'extra': {'kept': true},
      };
      expect(SpaceInsights.fromMap(raw).data, raw);
    });
  });

  test('SpaceTimelineBackfillResult.fromMap', () {
    final result = SpaceTimelineBackfillResult.fromMap({
      'folded': 6840,
      'skipped': 12,
    });
    expect(result.folded, 6840);
    expect(result.skipped, 12);
  });
}
