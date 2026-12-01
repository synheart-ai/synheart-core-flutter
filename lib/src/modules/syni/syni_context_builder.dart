import '../../artifacts/session_summary.dart';
import '../../core/logger.dart';
import '../../models/hsi_state.dart';
import '../../models/metric_event.dart' show SessionRange;
import '../../synheart.dart';

/// Builds the `HsiContext` JSON payload that conditions Syni inference.
///
/// This is the SDK's half of the Syni HSI contract: it gathers live HSI plus
/// stored session history into the shape the runtime's `HsiContext` expects
/// (see syni-runtime `core/rust/src/prompt.rs`): `current` is the latest HSI
/// payload exactly as core-runtime emitted it, and `history` is the
/// `StateHistory` digest. syni-runtime 0.8.0 (C ABI 2.0) refuses the old
/// `{focus, capacity, arousal}` snapshot in `current`.
///
/// Layering: the SDK *gathers* state; the runtime's `PromptBuilder` *renders*
/// it into conditioning text. Keep the JSON keys here in sync with the Rust
/// structs.
///
/// **Axis-agnostic.** The builder privileges no axis — it projects whatever
/// HSI axes / session means exist, generically. Which axis matters is the
/// active persona's concern, not the SDK's.
///
/// Every section degrades gracefully — if a data source is empty the
/// corresponding key is omitted, and the runtime renders nothing for it. A
/// fresh app with no sessions and no live HSI yields `null` (no context).
class SyniContextBuilder {
  SyniContextBuilder({
    Map<String, dynamic>? Function()? livePayload,
    @Deprecated(
      'Ignored: Syni needs the full HSI payload, which a parsed HSIState '
      'cannot give back. Pass livePayload instead.',
    )
    HSIState? Function()? liveState,
    Future<List<SessionRecord>> Function({SessionRange? range})? listSessions,
    Future<Map<String, dynamic>?> Function(String sessionId)? sessionSummary,
    Future<List<Map<String, dynamic>>> Function(String sessionId)? hsiWindows,
  }) : _livePayload = livePayload ?? (() => Synheart.currentHSIPayload),
       _listSessions = listSessions ?? Synheart.listSessions,
       _sessionSummary = sessionSummary ?? Synheart.getSessionSummary,
       _hsiWindows = hsiWindows ?? ((id) => Synheart.getHSIWindows(id));

  final Map<String, dynamic>? Function() _livePayload;
  final Future<List<SessionRecord>> Function({SessionRange? range})
  _listSessions;
  final Future<Map<String, dynamic>?> Function(String sessionId)
  _sessionSummary;
  final Future<List<Map<String, dynamic>>> Function(String sessionId)
  _hsiWindows;

  /// HSI 1.3 channel names we project, with their `(axis, channel)` location
  /// in the payload — see `hsi/schema/hsi-1.3.schema.json`.
  /// Names match the runtime contract's `axis_means` keys.
  static const _channels = <String, ({String axis, String name})>{
    'focus': (axis: 'cognitive', name: 'focus'),
    'capacity': (axis: 'cognitive', name: 'capacity'),
    'arousal': (axis: 'affective', name: 'arousal'),
    'recovery': (axis: 'physiological', name: 'recovery'),
  };

  /// How many recent sessions to digest into the history block.
  ///
  /// Trade-off: more = richer reasoning, but ~30 tokens of prompt prefill
  /// per session, on every turn. With ~3-5 tok/sec prefill on phone CPU,
  /// each session costs ~6-10s of "Syni is thinking…" latency. 4 is the
  /// sweet spot for V1 — enough trend signal, bounded prefill.
  static const _historyDepth = 4;

  /// Build the `HsiContext` JSON. Returns `null` when there is genuinely
  /// nothing to contribute (no live HSI, no stored sessions).
  ///
  /// When [message] is supplied and looks like a trivial utterance — a
  /// short greeting or one-word reply that doesn't ask about the user's
  /// state — the heavy `current` + `history` blocks are skipped. The
  /// persona's authored `system_prompt` plus a tiny `surface` payload is
  /// enough conditioning, and the saved prefill cost is significant on
  /// CPU on-device runtimes (~30-50% off for "hi"-class messages).
  Future<Map<String, dynamic>?> build({
    String surface = 'coach',
    String message = '',
  }) async {
    if (_isTrivialMessage(message)) {
      SynheartLogger.log(
        '[syni] context builder: trivial message — skipping HSI + history '
        '(saved ~hundreds of tokens of prefill)',
      );
      // Return null so the runtime ships only the persona + safety prefix.
      // Surface alone isn't worth a roundtrip.
      return null;
    }

    final ctx = <String, dynamic>{'surface': surface};

    final current = _currentPayload(_livePayload());
    if (current != null) ctx['current'] = current;

    final history = await _buildHistory();
    if (history != null) ctx['history'] = history;

    // `surface` alone isn't worth shipping — only return context if we have
    // real state to condition on.
    if (!ctx.containsKey('current') && !ctx.containsKey('history')) {
      SynheartLogger.log(
        '[syni] context builder: no live HSI, no session history — '
        'sending empty context',
      );
      return null;
    }
    final sessions =
        ((ctx['history'] as Map?)?['recent_sessions'] as List?) ?? const [];
    final withAxes = sessions
        .whereType<Map>()
        .where((m) => m['axis_means'] != null)
        .length;
    SynheartLogger.log(
      '[syni] context builder: current=${ctx.containsKey('current')} '
      'history_sessions=${sessions.length} with_axes=$withAxes',
    );
    final labPresent =
        (Synheart.labExportJson != null && Synheart.labExportJson!.isNotEmpty);
    SynheartLogger.log('[syni] lab_export_present=$labPresent');
    return ctx;
  }

  /// True when [message] is a short greeting / acknowledgement that
  /// doesn't reference the user's state. Used by [build] to skip the
  /// heavy HSI + history blocks for "hi"-class messages.
  ///
  /// Conservative on purpose: anything that mentions a state-related
  /// keyword (focus, recent session, etc.) is not trivial, even if
  /// short. Avoids the failure mode of the persona answering "how was
  /// my last session?" without the digest data it needs to summarize.
  static bool _isTrivialMessage(String message) {
    final m = message.trim().toLowerCase();
    if (m.isEmpty) return true;
    if (m.length > 24) return false;
    // Bare greetings / acknowledgements.
    const greetings = {
      'hi',
      'hello',
      'hey',
      'yo',
      'sup',
      'howdy',
      'hola',
      'thanks',
      'thank you',
      'thx',
      'ty',
      'ok',
      'okay',
      'cool',
      'nice',
      'great',
      'sounds good',
      'got it',
      'bye',
      'goodbye',
      'gn',
      'gm',
      'good morning',
      'good night',
    };
    if (greetings.contains(m)) return true;
    // State-related keywords keep the rich context — even in a short message.
    const stateKeywords = [
      'focus',
      'capacity',
      'arousal',
      'recovery',
      'sleep',
      'stress',
      'state',
      'session',
      'last',
      'recent',
      'today',
      'week',
      'summary',
      'how am i',
      'how was',
      'how is',
      'how are',
    ];
    for (final kw in stateKeywords) {
      if (m.contains(kw)) return false;
    }
    // Short messages with no state hook — treat as trivial.
    return true;
  }

  // ---------------------------------------------------------------------------
  // Current snapshot
  // ---------------------------------------------------------------------------

  /// The latest HSI payload as `current`, or null when there is none or it
  /// carries no axes. Sent as core-runtime emitted it: the runtime describes
  /// every confident reading in it, and syni-runtime 0.8.0 refuses anything
  /// else in this field.
  static Map<String, dynamic>? _currentPayload(Map<String, dynamic>? payload) {
    if (payload == null) return null;
    final axes = payload['axes'];
    if (axes is! Map || axes.isEmpty) return null;
    return payload;
  }

  // ---------------------------------------------------------------------------
  // Historical digest
  // ---------------------------------------------------------------------------

  /// Build the `StateHistory` block from stored sessions. Returns `null` when
  /// there are no usable session digests.
  ///
  /// Ships raw per-session digests (time + duration + per-axis means). The
  /// runtime / model does any time-of-day or trend reasoning — the SDK does
  /// not pre-compute axis-specific "peaks" or "trends".
  Future<Map<String, dynamic>?> _buildHistory() async {
    final List<SessionRecord> sessions;
    try {
      sessions = await _listSessions();
    } catch (_) {
      return null;
    }
    if (sessions.isEmpty) return null;

    // Newest first, capped.
    final recent = [...sessions]
      ..sort((a, b) => b.startUtc.compareTo(a.startUtc));

    final recentSessions = <Map<String, dynamic>>[];
    for (final s in recent.take(_historyDepth)) {
      recentSessions.add(await _digestSession(s));
    }
    if (recentSessions.isEmpty) return null;
    return {'recent_sessions': recentSessions};
  }

  /// Digest one session into a `{started_at_utc, duration_min?, axis_means?}`
  /// shape. Falls back to stored HSI windows when a session summary is
  /// unavailable; degrades to a timestamp-only digest on parse failure.
  Future<Map<String, dynamic>> _digestSession(SessionRecord s) async {
    final startedAt = DateTime.fromMillisecondsSinceEpoch(
      s.startUtc,
      isUtc: true,
    );
    final digest = <String, dynamic>{
      'started_at_utc': startedAt.toIso8601String(),
    };

    try {
      final raw = await _sessionSummary(s.sessionId);
      if (raw != null) {
        final summary = SessionSummaryArtifact.fromJson(raw);

        final durMs = summary.session.endMs - summary.session.startMs;
        if (durMs > 0) {
          digest['duration_min'] = (durMs / 60000).round();
        }

        // Skip `sleep` (daily, not per-session), null axes (no readings),
        // and axes whose mean is 0 (would mislead the model).
        final agg = summary.aggregates;
        final means = <String, double>{};
        for (final axis in agg.keys) {
          if (axis == 'sleep') continue;
          final a = agg[axis];
          if (a == null || a.mean == 0) continue;
          means[axis] = a.mean;
        }
        if (means.isNotEmpty) {
          digest['axis_means'] = means;
        }
        SynheartLogger.log(
          '[syni] session ${s.sessionId}: summary path '
          '(axes=${means.length}/${agg.keys.length}, '
          'dur=${digest['duration_min'] ?? 0}min)',
        );
        return digest;
      }

      // Fallback when the summary isn't persisted: aggregate axes from the
      // per-window HSI payloads instead.
      final windows = await _hsiWindows(s.sessionId);
      if (windows.isEmpty) {
        SynheartLogger.log(
          '[syni] session ${s.sessionId}: no summary, no HSI windows',
        );
        return digest;
      }

      final means = _aggregateAxesFromWindows(windows);
      if (means.isNotEmpty) digest['axis_means'] = means;
      // HSI windows are 60s each by convention — count ≈ minutes.
      digest['duration_min'] = windows.length;
      SynheartLogger.log(
        '[syni] session ${s.sessionId}: aggregated ${windows.length} HSI '
        'windows → ${means.length} axes (no summary path)',
      );
    } catch (e) {
      SynheartLogger.log('[syni] session ${s.sessionId}: digest failed: $e');
    }

    return digest;
  }

  /// Mean per-channel score across the HSI frames buffered inside HSI
  /// windows. Each frame is weighted equally.
  static Map<String, double> _aggregateAxesFromWindows(
    List<Map<String, dynamic>> windows,
  ) {
    final sums = <String, double>{};
    final counts = <String, int>{};
    for (final w in windows) {
      for (final frame in _findFrames(w)) {
        final axes = _findAxes(frame);
        if (axes == null) continue;
        for (final entry in _channels.entries) {
          final outName = entry.key;
          final loc = entry.value;
          final readings = axes[loc.axis];
          if (readings is! List) continue;
          for (final r in readings) {
            if (r is! Map) continue;
            if (r['name'] != loc.name) continue;
            final score = (r['score'] as num?)?.toDouble();
            if (score == null) break;
            sums[outName] = (sums[outName] ?? 0.0) + score;
            counts[outName] = (counts[outName] ?? 0) + 1;
            break;
          }
        }
      }
    }
    final out = <String, double>{};
    sums.forEach((k, v) => out[k] = v / counts[k]!);
    return out;
  }

  /// Extract HSI frame payloads from one window envelope. Normalizes the
  /// several envelope shapes the runtime can emit into a flat frame list.
  static List<Map<String, dynamic>> _findFrames(Map<String, dynamic> w) {
    final win = w['window'];
    if (win is Map) {
      final hsi = win['hsi'];
      if (hsi is List) {
        return hsi.whereType<Map<String, dynamic>>().toList();
      }
      if (hsi is Map<String, dynamic>) return [hsi];
    }
    if (w['axes'] is Map) return [w];
    final hsi = w['hsi'];
    if (hsi is List) return hsi.whereType<Map<String, dynamic>>().toList();
    if (hsi is Map<String, dynamic>) return [hsi];
    return const [];
  }

  /// Locate the `axes` map inside a single HSI frame.
  static Map? _findAxes(Map<String, dynamic> frame) {
    if (frame['axes'] is Map) return frame['axes'] as Map;
    final hsi = frame['hsi'];
    if (hsi is Map && hsi['axes'] is Map) return hsi['axes'] as Map;
    if (hsi is Map) return hsi;
    return null;
  }
}
