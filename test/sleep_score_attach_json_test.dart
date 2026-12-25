import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:synheart_core/src/core_runtime/core_runtime_bridge.dart';
import 'package:synheart_core/src/models/sleep_score.dart';

// The runtime counts a sleep result without `wake_calendar_date` but does not
// queue it for upload, so the date has to travel with the result.
void main() {
  final result = SleepScoreResult.fromJsonString('''{
    "score": 78,
    "score_normalized": 0.78,
    "confidence": 0.6,
    "path": "aggregated",
    "mode": "stable",
    "components": {
      "duration": 0.9,
      "quality": null,
      "continuity": null,
      "consistency": null,
      "personalization": null,
      "vendor_score": null,
      "proxy_hr": null
    },
    "adjustments": {"debt_penalty": 0, "hr_adjustment": 0},
    "effective_weights": {
      "duration": 1.0,
      "quality": 0.0,
      "continuity": 0.0,
      "consistency": 0.0,
      "personalization": 0.0
    },
    "reason": null,
    "prior_night_count": 0,
    "pipeline_version": "sleep_score/1.0.0",
    "model_id": "rulepack://sleep_score_v1",
    "constants_hash": "deadbeefcafef00d"
  }''');

  test('carries the wake date when given', () {
    final json =
        jsonDecode(
              CoreRuntimeBridge.sleepScoreAttachJson(
                result,
                wakeCalendarDate: 20797,
              ),
            )
            as Map<String, Object?>;
    expect(json['wake_calendar_date'], 20797);
    expect(json['score'], 78);
    expect(json['path'], 'aggregated');
  });

  test('leaves the wake date out when not given', () {
    final json =
        jsonDecode(CoreRuntimeBridge.sleepScoreAttachJson(result))
            as Map<String, Object?>;
    expect(json.containsKey('wake_calendar_date'), isFalse);
    expect(json['score'], 78);
  });
}
