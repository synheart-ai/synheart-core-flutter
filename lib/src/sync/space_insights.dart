/// Facts about a person's state across the devices of their sync space
/// (`synheart_core_space_insights`, core-runtime 0.49.0 and later).
///
/// The runtime finds the facts from the space timeline and ships no words: the
/// host decides which to show and words them itself, keyed by
/// [SpaceInsightFact.kind] and [SpaceInsightFact.meaning]. Nothing leaves the
/// device and no model is involved.
library;

/// The span an insights query covers.
enum SpaceInsightsSpan {
  day,

  /// Seven days ending on the last day.
  week,

  /// 28 days ending on the last day.
  month,

  /// The latest half-hour on each device, against that device's usual for
  /// this time of day.
  now,

  /// A kind this SDK does not know yet (answers only).
  unknown;

  static SpaceInsightsSpan parse(Object? raw) => switch (raw) {
    'day' => day,
    'week' => week,
    'month' => month,
    'now' => now,
    _ => unknown,
  };
}

/// A change the person tries for some days, judged on one member. The host
/// stores it and passes it with each query; the runtime keeps nothing.
class SpaceInsightExperiment {
  const SpaceInsightExperiment({
    required this.id,
    required this.member,
    required this.start,
    required this.days,
  });

  /// 1 to 64 letters, digits, `-` or `_`; unique in a query.
  final String id;

  /// The member it should move, for example `stress`.
  final String member;

  /// First day (local date; the time of day is ignored).
  final DateTime start;

  /// 3 to 28.
  final int days;

  Map<String, Object> toJson() => {
    'id': id,
    'member': member,
    'start': spaceInsightsDay(start),
    'days': days,
  };
}

/// `YYYY-MM-DD` for the calendar date of [date], as the runtime expects.
String spaceInsightsDay(DateTime date) =>
    '${date.year.toString().padLeft(4, '0')}-'
    '${date.month.toString().padLeft(2, '0')}-'
    '${date.day.toString().padLeft(2, '0')}';

/// Builds the runtime's insights query, refusing what the runtime would
/// refuse so the mistake shows at the call site.
Map<String, Object> spaceInsightsQuery({
  required SpaceInsightsSpan span,
  required int utcOffsetMin,
  DateTime? lastDay,
  List<SpaceInsightExperiment> experiments = const [],
  Map<String, double> weights = const {},
  int? maxFacts,
}) {
  if (span == SpaceInsightsSpan.unknown) {
    throw ArgumentError.value(span, 'span', 'not a span the runtime knows');
  }
  if (utcOffsetMin < -840 || utcOffsetMin > 840) {
    throw RangeError.range(utcOffsetMin, -840, 840, 'utcOffsetMin');
  }
  if (span == SpaceInsightsSpan.now &&
      (lastDay != null || experiments.isNotEmpty)) {
    throw ArgumentError('a "now" query takes no lastDay or experiments');
  }
  if (experiments.length > 16) {
    throw RangeError.range(experiments.length, 0, 16, 'experiments.length');
  }
  if (maxFacts != null && (maxFacts < 1 || maxFacts > 50)) {
    throw RangeError.range(maxFacts, 1, 50, 'maxFacts');
  }
  for (final entry in weights.entries) {
    if (entry.value < 0 || entry.value > 2) {
      throw RangeError.range(entry.value, 0, 2, 'weights[${entry.key}]');
    }
  }
  return {
    'period': span.name,
    'utc_offset_min': utcOffsetMin,
    if (lastDay != null) 'last_day': spaceInsightsDay(lastDay),
    if (experiments.isNotEmpty)
      'experiments': [for (final e in experiments) e.toJson()],
    if (weights.isNotEmpty) 'weights': weights,
    'max_facts': ?maxFacts,
  };
}

/// What the facts cover.
class SpaceInsightsPeriod {
  const SpaceInsightsPeriod({
    required this.span,
    this.from,
    this.to,
    this.day,
    this.days,
    this.countedDays,
    this.complete = true,
  });

  final SpaceInsightsSpan span;

  /// First and last local day (`YYYY-MM-DD`); null for [SpaceInsightsSpan.now].
  final String? from;
  final String? to;

  /// The local day of a [SpaceInsightsSpan.now] answer.
  final String? day;

  final int? days;
  final int? countedDays;

  /// False when the period was cut to the first day with data: say "your
  /// first N days", not "this week".
  final bool complete;

  factory SpaceInsightsPeriod.fromMap(Map<String, dynamic> map) =>
      SpaceInsightsPeriod(
        span: SpaceInsightsSpan.parse(map['kind']),
        from: map['from'] as String?,
        to: map['to'] as String?,
        day: map['day'] as String?,
        days: (map['days'] as num?)?.toInt(),
        countedDays: (map['counted_days'] as num?)?.toInt(),
        complete: map['complete'] != false,
      );
}

/// The local days and device aliases behind a fact.
class SpaceInsightEvidence {
  const SpaceInsightEvidence({this.days = const [], this.devices = const []});

  final List<String> days;

  /// `this` for this device, `d` plus eight hex digits for another.
  final List<String> devices;

  factory SpaceInsightEvidence.fromMap(Object? raw) {
    if (raw is! Map) return const SpaceInsightEvidence();
    List<String> strings(Object? list) => [
      if (list is List)
        for (final v in list)
          if (v is String) v,
    ];
    return SpaceInsightEvidence(
      days: strings(raw['days']),
      devices: strings(raw['devices']),
    );
  }
}

/// One fact. Kinds, bands, directions and meanings are kept as the runtime's
/// strings, so a kind added in a later runtime still arrives.
class SpaceInsightFact {
  const SpaceInsightFact({
    required this.id,
    required this.kind,
    required this.member,
    required this.scope,
    this.band,
    this.z,
    this.direction,
    required this.maturity,
    this.meaning,
    required this.confidence,
    required this.salience,
    required this.evidence,
    this.detail = const {},
  });

  /// Stable for the same kind, member, scope and period: use it to remember
  /// what was shown.
  final String id;

  /// `observed`, `level`, `streak`, `change`, `split`, `pattern`, `record`,
  /// `recovery`, `link`, `experiment`, `coverage` or `now`.
  final String kind;

  /// The HSI member, for example `stress` or `focus_quality`.
  final String member;

  /// `you` for the person, or a device alias.
  final String scope;

  /// `much_higher` … `much_lower` against the usual; null for kinds that do
  /// not compare with the usual.
  final String? band;
  final double? z;

  /// `favourable`, `unfavourable` or `neutral`.
  final String? direction;

  /// `stable` or `beta`.
  final String maturity;

  /// A key such as `stress.higher` for the host's copy, or null.
  final String? meaning;

  final double confidence;

  /// Ranks facts, 0 to 1.
  final double salience;
  final SpaceInsightEvidence evidence;

  /// Kind-specific numbers (see the runtime book, Sync → Insights).
  final Map<String, dynamic> detail;

  /// A `beta` fact should be hedged ("seems").
  bool get isBeta => maturity == 'beta';

  /// A usual resting on fewer than seven days should be hedged too.
  bool get shouldHedge {
    final usualDays = detail['usual_days'];
    return isBeta || (usualDays is num && usualDays < 7);
  }

  factory SpaceInsightFact.fromMap(Map<String, dynamic> map) {
    double number(Object? v) => v is num ? v.toDouble() : 0;
    final detail = map['detail'];
    return SpaceInsightFact(
      id: map['id']?.toString() ?? '',
      kind: map['kind']?.toString() ?? '',
      member: map['member']?.toString() ?? '',
      scope: map['scope']?.toString() ?? 'you',
      band: map['band'] as String?,
      z: (map['z'] as num?)?.toDouble(),
      direction: map['direction'] as String?,
      maturity: map['maturity']?.toString() ?? 'stable',
      meaning: map['meaning'] as String?,
      confidence: number(map['confidence']),
      salience: number(map['salience']),
      evidence: SpaceInsightEvidence.fromMap(map['evidence']),
      detail: detail is Map ? Map<String, dynamic>.from(detail) : const {},
    );
  }
}

/// Result of [Synheart.spaceInsights].
class SpaceInsights {
  const SpaceInsights({
    required this.period,
    required this.countedDays,
    required this.facts,
    this.data = const {},
  });

  /// The envelope's `data` as the runtime returned it, for a consumer that
  /// takes the answer untouched (syni-runtime's `state.period` and
  /// `state.now`).
  final Map<String, dynamic> data;

  final SpaceInsightsPeriod period;

  /// Days of data the runtime found up to the last day (within the four
  /// months it reads).
  final int countedDays;

  /// Highest salience first. Empty means nothing stood out: say so.
  final List<SpaceInsightFact> facts;

  /// Parses the envelope's `data`.
  factory SpaceInsights.fromMap(Map<String, dynamic> data) {
    final period = data['period'];
    return SpaceInsights(
      period: period is Map
          ? SpaceInsightsPeriod.fromMap(Map<String, dynamic>.from(period))
          : const SpaceInsightsPeriod(span: SpaceInsightsSpan.unknown),
      countedDays: (data['counted_days'] as num?)?.toInt() ?? 0,
      facts: [
        for (final raw in (data['facts'] as List?) ?? const [])
          if (raw is Map)
            SpaceInsightFact.fromMap(Map<String, dynamic>.from(raw)),
      ],
      data: data,
    );
  }
}

/// Result of [Synheart.spaceTimelineBackfill].
class SpaceTimelineBackfillResult {
  const SpaceTimelineBackfillResult({
    required this.folded,
    required this.skipped,
  });

  /// Windows added to this device's series.
  final int folded;

  /// Windows already held, past retention, or ending in the future.
  final int skipped;

  factory SpaceTimelineBackfillResult.fromMap(Map<String, dynamic> data) =>
      SpaceTimelineBackfillResult(
        folded: (data['folded'] as num?)?.toInt() ?? 0,
        skipped: (data['skipped'] as num?)?.toInt() ?? 0,
      );
}
