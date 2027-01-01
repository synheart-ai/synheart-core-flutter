# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.28.2] - 2027-01-01

Documentation only; no code changed.

### Fixed

- The comments on the sleep, recovery, readiness and closed-day strain attaches
  said the score goes on the next frame. Since 0.27.0 each is uploaded as its
  own daily snapshot; read it from the result or `drainDailySnapshots()`.

## [0.28.1] - 2026-12-31

### Fixed

- **iOS: the app keeps receiving its own notification taps.** Collecting
  behavior replaced the app's notification delegate without forwarding, so the
  app and its plugins stopped getting taps. Every callback is now forwarded,
  and the delegate is restored when collection stops.

### Changed

- **Requires `synheart_behavior` 0.5.0.** On iOS it no longer asks for
  notification permission when collection starts. Ask in your app, or call
  `Synheart.openNotificationListenerSettings()`. Notification events are still
  collected.

## [0.28.0] - 2026-12-25

### Added

- `CloudConfig.dataHostUrl`: an optional origin for data calls when a
  project's data lives in another region. Uploads (HSI, lab sessions, lab
  metadata) and HSI window reads go there; device registration, consent and
  platform calls stay on the main API origin. It reaches the runtime as
  `enterprise.cloud_url`, with trailing slashes trimmed. Leave it null for a
  single-region project: the runtime config is then unchanged.

### Changed

- Analysis skips `build/`, `android/` and `ios/`.

## [0.27.3] - 2026-12-22

### Fixed

- `synheart_auth` is now `^0.1.14`. Sharing HSI across a sync space (0.25.0)
  needs its key agreement, but the old `^0.1.12` let an app resolve 0.1.12 or
  0.1.13, where `Synheart.spaceSharingSupported` is quietly `false`.

### Changed

- `syni` is now `>=0.6.0 <0.8.0`, so apps can use syni 0.7 (per-model folders
  and the Syni 1 model spec). No API change here.

## [0.27.2] - 2026-12-11

### Fixed
- Vendor events from the realtime stream are read from inside their envelope.
  The stream wraps each vendor record as `{"data": {…}, "webhook": {…}}`, and
  both the canonical event mapping and sleep scoring read the wrapper itself:
  stored events had no record id, no start or end, and empty metrics, and every
  streamed sleep was dropped as "no scorable sleep data". The record is now
  unwrapped once (`ramenRecord`) before either sees it.
- A streamed night is filed under its own wake date (the record's `end`), not
  the day the event arrived.

### Changed
- `startEventStream` / `startVendorSync` authenticate with the registered
  device key and no longer document `api_key`. Without an `api_key` the
  runtime signs every Subscribe/Replay with the device key; with one it signs
  with the key instead, which needs a `signing_secret`, and the server refuses
  an unsigned key. Passing `api_key` now logs a warning.
- The stream does not start until the device is registered (and not revoked):
  started earlier it has no credential and every reconnect fails. It logs why
  and returns; start it again once registration succeeds.

## [0.27.1] - 2026-12-10

### Fixed
- Sleep scores are uploaded again. The sleep attach now sends the wake day
  (`wake_calendar_date`) with each night; without it the runtime counted the
  night but never queued it, so no sleep score left the device since 0.27.0.
  Recovery and readiness were not affected.

### Added
- `Synheart.attachSleepScore` takes an optional `wakeCalendarDate` (days since
  1970-01-01, local). Pass it when attaching a night yourself; without it the
  night is counted but not uploaded.

## [0.27.0] - 2026-12-08

Requires core-runtime 0.50.0 or later; written against 0.51.0. Install it with
`synheart install runtime --version 0.51.0`.

### Changed — each day's score is uploaded as its own snapshot (**BREAKING**)
- The sleep, recovery and readiness attaches now queue their score for upload
  at once, as a daily snapshot under its local day. No session or emitted frame
  is needed: after a background attach, call
  `Synheart.ingestion.flushIfEligible()` so it leaves before the process ends.
  Each night of a backfill lands under its own day.
- **BREAKING:** emitted frames no longer carry `sleep_score`, `recovery`,
  `readiness` or a closed day's `strain`, so `HSIState.axes.sleep` is null on
  this runtime. Read the scores from the attach or compute result, or from
  `Synheart.drainDailySnapshots()`.
- `Baselines` attaches every night it ingests, including the nights a relaunch
  pulls again: the runtime counts a night once in the 7-night median, replaces
  a queued day's score, and never sends a sent day again. The daily upload
  ledger that held nights back is gone; the `daily_upload_ledger` key in a
  saved `exportRecoveryStateJson` blob is ignored.
- `ReadinessScoreInput.wakeCalendarDate` names the day a Readiness Score is
  for; `Baselines` passes the night's date. Without it the runtime files the
  score under today.
- `attachSleepScore` documents its return codes: `-1` when the SDK is not
  initialized or no pipeline could be built, `-2` for a result the runtime
  does not accept.
- The runtime minimum is 0.50.0 (it was 0.45.0). From 0.50 the upload queue
  and consent token are kept per `app_id`, so an app that moves a person to
  another project, for example one in another region, never sends one
  project's queue with the other's credentials. 0.49 reports the same ABI,
  so the version decides.

### Added
- `Synheart.drainDailySnapshots()` returns every daily snapshot built since
  the last call, oldest first, for hosts that keep daily scores in their own
  history (runtime 0.51.0; `drainDailySnapshotsAvailable` says whether the
  runtime has it). Store them by `meta.ids.hsi_id`: a day attached again keeps
  its id.

### Fixed
- `wake_calendar_date` is now the night's local wake date as days since
  1970-01-01. It was the UTC day plus 11 (an old 2025 anchor offset), so each
  night's sleep, recovery and readiness went to the runtime dated 11 days
  ahead.
- Overnight physiology and strain are keyed by the same local date, so they
  stay matched to their night in every time zone.
- `Baselines`' local 7-night ring keeps one entry per night, in day order,
  whatever order nights arrive in. It saves each entry's day
  (`recent_sleep_score_ring_days`) so a relaunch replaces a night instead of
  counting it twice.
- `Baselines.reset()` (and so a local data wipe) also drops the saved ring.
  The snapshot it emits used to load the wiped nights straight back.

## [0.26.2] - 2026-12-04

### Changed
- Requires **syni 0.6** (`^0.6.0`), which adds pausing and resuming
  the on-device model download.
- Re-exports `SyniInstallPaused` and `SyniDownloadPaused`. A host that
  switches over `SyniInstallState` with syni 0.6 needs a case for
  `SyniInstallPaused`.

## [0.26.1] - 2026-12-03

### Added — typing inputs for the personal baselines
- **`TypingSessionData`** gains `activeTypingSec`, `keysPerActiveMin`,
  `ikiMedianMs` and `holdMedianMs`, sent as `active_typing_sec`,
  `keys_per_active_min`, `iki_median_ms` and `hold_median_ms`. core-runtime
  already reads these from a typing event; without them a mobile host's
  `keyboard.press_per_active_min`, `keyboard.iki_median_ms` and
  `keyboard.hold_median_ms` baselines never receive a window and stay empty.
  Compute them as the engine does from raw keys: active time is the sum of
  inter-key gaps each capped at 2 s; keys per active minute is
  keys × 60 / active seconds; the IKI median is over gaps under 2 s, from 5
  such gaps up; the hold median is over holds of 10 ms to 2 s, from 5 up.
  All optional; unset fields are left out, as before.

## [0.26.0] - 2026-12-02

### Added — insights across a person's devices (core-runtime 0.49.0)
- **`Synheart.spaceInsights(span:, utcOffsetMin:, lastDay:, experiments:, weights:, maxFacts:)`**
  returns a typed `SpaceInsights`: ranked facts about a day, week, month or
  right now, across the devices of the sync space, read from the local
  timeline. Each `SpaceInsightFact` carries the runtime's `kind`, `member`,
  `scope`, `band`, `z`, `direction`, `maturity`, `meaning`, `confidence`,
  `salience`, `evidence` and `detail`; the runtime ships no words, so the
  host words each fact itself. `shouldHedge` is true for a `beta` fact or a
  usual on fewer than seven days. Runs off the UI isolate.
  `SpaceInsights.data` keeps the answer exactly as the runtime returned it,
  for a consumer that takes it untouched, such as syni-runtime's state
  answers.
- **`Synheart.spaceTimelineBackfill(docs:, replace:)`** folds HSI documents
  the host kept into this device's timeline, so comparisons work from the
  first day. At most 1000 documents per call; returns `{folded, skipped}`.
- **`Synheart.spaceInsightsSupported`** says whether the loaded runtime has
  both calls.
- `spaceInsightsQuery(...)` builds the runtime query and throws
  `ArgumentError` / `RangeError` for anything the runtime would refuse
  (a `now` query with a last day or experiments, an offset outside ±840, more
  than 16 experiments, a weight outside 0–2, `maxFacts` outside 1–50).

### Added
- **`Synheart.currentHSIPayload`**: the latest HSI payload exactly as the
  runtime emitted it, decoded once per window and cached, or null before the
  first window.

### Changed
- **Syni gets the full HSI payload as `hsi.current`.** syni-runtime 0.8.0
  refuses the old `{focus, capacity, arousal}` snapshot there.
  `SyniContextBuilder(livePayload:)` and `SyniModule(hsiPayload:)` send
  `currentHSIPayload`; a payload with no axes is left out.
- **`syni` range widened to `>=0.3.2 <0.6.0`**, so an app can use syni 0.5.0
  (state answers, syni-runtime 0.8.0) next to this package.

### Deprecated
- `SyniContextBuilder(liveState:)` and `SyniModule(hsiSnapshot:)` are
  ignored: a parsed `HSIState` can't give back the full payload Syni needs.
  Pass `livePayload` / `hsiPayload` instead.

## [0.25.0] - 2026-11-27

### Added — HSI sharing across a sync space (core-runtime 0.47.0)
- **`Synheart.spaceTimeline(from:, to:, origins:, members:, maxPoints:)`**
  returns a typed `SpaceTimeline`: one series per device in the sync space,
  bucketed by minute, half hour or day (the finest that fits `maxPoints`).
  It reads only the local database, so it is cheap on every chart redraw. A
  bucket with no windows is absent, not zero.
- **`Synheart.setSpaceSharing(bool)`** turns sharing with the other devices
  on or off. The runtime doesn't remember it: call it at every launch once
  sync is set up. It throws `SyncNativeException` with the first unmet
  condition (`CONFIGURATION_MISSING`, `DEVICE_REGISTRATION_REQUIRED`, …).
- **`Synheart.spaceSyncNow()`** runs the exchange now instead of at its next
  minute, for foreground and sync pushes.
- **`Synheart.spaceSharingSupported`** says whether this build can share:
  runtime 0.47.0 or later, and the host's key-agreement function registered.
- The SDK registers `synheart_native_key_agreement` (synheart_auth 0.1.14 and
  later) with `synheart_core_sdk_set_key_agreement_callback` right after the
  crypto callbacks, every time they are set. Without it, or on an older
  runtime, only sharing is unavailable.

### Changed
- Written against core-runtime **0.47.0** (C ABI 4.3). Runtime 0.45.0 and
  later still load; the new calls are optional and report themselves
  unavailable on an older runtime.

## [0.24.1] - 2026-11-18

### Changed
- **`syni` range widened to `>=0.3.2 <0.5.0`.** An app could not use syni
  0.4.x next to this package, since `^0.3.2` stops below 0.4.0. syni 0.4.0
  changed no Dart API; its breaking change is that the iOS podspec reads the
  runtime only from `synheart/vendor/syni-runtime/ios/`. 0.4.1 adds an
  on-disk prompt-prefix cache and per-phase inference stats.

## [0.24.0] - 2026-11-12

### Added
- `WearSample.hrvSdnn`: SDNN from the wear source, in ms.

### Changed
- **`synheart_wear` minimum raised to 0.7.0** (`>=0.7.0 <0.8.0`). Earlier
  versions copy Apple Health's SDNN into the RMSSD field, so `hrvRmssd` would
  still carry SDNN. 0.7.0 also encrypts its session cache with AES-256-GCM and
  no longer returns empty reads right after `initialize()` on Android.

### Fixed
- `WearSample.hrvRmssd` no longer carries SDNN when the source has no RMSSD
  (Apple Health). Read `hrvSdnn` for that value.
- Deprecation messages no longer name 0.12.0 as the removal version.

## [0.23.0] - 2026-11-04

### Changed

- **`synheart_wear` minimum raised to 0.6.2** (`>=0.6.2 <0.7.0`). Since 0.6.1
  it asks Apple Health and Health Connect for read access only; 0.6.0 asked
  for read and write, so an app had to declare `WRITE_*` permissions and
  `NSHealthUpdateUsageDescription` it never used. Apps that do not write health
  data themselves can now drop them. The example no longer declares them.
  0.6.2 reads overnight HRV and HR spread from the samples taken asleep, which
  the Health Connect backfill pushes into the overnight baselines; with 0.6.1
  they were whole-day figures.

### Fixed

- **HSI reaches apps without biosignals consent.** Every completed window was
  dropped before `onHSIUpdate`, `onStateUpdate` and `getSessionHsiWindows()`
  unless biosignals (or research) consent was granted, so an app collecting
  only behavior or phone context never saw its digital axes. A window is now
  delivered when any collection category (biosignals, behavior, phone context)
  or research is granted. With nothing granted, windows are still dropped.
- **Resting HR baseline gets the resting-HR record.** A night's
  `cardiac.resting_hr_bpm` was the mean HR asleep even when HealthKit, Health
  Connect or a vendor reported a resting HR. The two now stay apart:
  `cardiac.overnight_hr_bpm` is the mean HR asleep (the Sleep Score's HR
  term), `cardiac.resting_hr_bpm` the resting-HR record (Recovery and
  Readiness). A source with one overnight figure, such as WHOOP's resting HR,
  still fills both. A daytime resting HR on its own, such as Garmin's, fills
  resting only.
- **Steps are pushed only for days that are over.** A night's push carried
  the wake day's step count while that day was still going, so a partial
  total was stored as the day's figure. `HealthConnectRuntimeSink` now also
  pushes steps for finished days that have no night.
- **Daily values are no longer dropped when no session is running.**
  `srmPushWearableDaily` and `srmRefreshWearableReference` build the
  pipeline first. Health-store pulls and vendor syncs usually run with no
  session open, and the runtime refused every value with `-1`: on iOS a
  whole pull of history reached the baselines as nothing.
- Garmin `hrv.updated` events carry last night's average HRV as `rmssd_ms`.
  They carried the 7-day average when Garmin sent one; that is now
  `weekly_avg_rmssd_ms`.

## [0.22.1] - 2026-10-30

### Changed

- **Install hints now recommend runtime 0.46.0.** It reports each output no
  finer than the granularity your app's HSM Schema declares: a `band` output
  carries the middle of its band (`0.17`, `0.5` or `0.83`) with the band named
  in `meta.synheart.bands`, and a `directive` output is left out of the frame
  and listed in `state_withheld`. It keeps stored windows, session summaries
  and history only as long as the schema's `retention` allows, and when you
  publish a new schema version it brings what is already stored on the device
  in line with it. No binding changes; runtimes from 0.45.0 up still
  initialise.

## [0.22.0] - 2026-10-30

Requires runtime 0.45.0 or newer (C ABI 4.2); older runtimes are refused at
load. Install it with `synheart install runtime --version 0.45.0`. The daily
score inputs changed shape with ABI 4.2 and neither shape parses on the other
runtime, so there is no fallback.

### Migrating

- **`ReadinessScoreInput.baselineDays` is now `baselineMaturity`** (`0..1`):
  the lower of the two confidences in `Synheart.dailyBaselineRefs()`
  (`BaselineRefs.maturity`), or `0` when it returns null.
- **`SleepScoreInput` gains `tonightMidpointH` and `baselines`.** Pass the
  night's local sleep midpoint (null when the source gives no start and end
  time) and `Synheart.dailySleepBaselines()`; without the baselines the score
  stays in its cold-start mode. Only the two newest `priorsNewestFirst` nights
  are read now, for sleep debt.
- **`RecoveryScoreInput.baselines`**: take them from
  `Synheart.dailyBaselineRefs()` rather than building them from
  `wearableReference`.

### Added

- **`SynheartConfig.modelBackend`: choose the engine's model backend.**
  `ModelBackend.kinematicOnnx` lets the learned kinematic model report
  activity, postural and locomotion state while every other head keeps its
  deterministic formula; `ModelBackend.rulepackOnly` is the engine default.
  Null sends nothing and leaves the runtime's default. Needs a runtime with the
  `model_backend` config key and ONNX support.
- `Synheart.dailyBaselineRefs()` and `Synheart.dailySleepBaselines()`: the
  daily scores' personal baselines, read after
  `srmRefreshWearableReference()`. `SleepBaselines`, `DailyRef`,
  `BaselineRefs.fromJson` and `BaselineRefs.maturity`.
- `DailyMetric.overnightHrBpm` (`cardiac.overnight_hr_bpm`, the Sleep Score's
  heart-rate baseline), `DailyMetric.activeMin` (`motion.active_min`, pushed
  once the day is over) and `DailyMetric.restRmssdMs`
  (`cardiac.rest_rmssd_ms`, written by the engine; do not push it).

### Changed

- `Baselines` scores each night against the runtime's baselines: Sleep reads
  `dailySleepBaselines()` with the night's midpoint, Recovery and Readiness read
  `dailyBaselineRefs()`.
- The nightly push adds `sleep.midpoint_h` (only for a night with a start and
  end time) and `cardiac.overnight_hr_bpm`. The one overnight heart-rate
  figure is pushed as both `cardiac.overnight_hr_bpm` and
  `cardiac.resting_hr_bpm`, so Recovery and Readiness keep a resting-HR
  baseline.
- `HealthConnectRuntimeSink` pushes each night's asleep mean HR as
  `cardiac.overnight_hr_bpm` and its `sleep.midpoint_h` from the recorded
  asleep span, and `cardiac.resting_hr_bpm` from Health Connect's resting-HR
  record, the asleep mean standing in without one. It pushed the day's HR
  median as resting HR: a daytime figure. It also pushes `motion.active_min`
  (Health Connect exercise sessions) for each day that is over. Needs
  synheart_wear with `overnightHrBpm` and `fetchActiveMinutes`.
- `HealthConnectBackfillResult.dimensionsPushed` and `daysIngested` count only
  values the runtime accepted. They counted every attempt, so an import with no
  session running reported values it never stored.
- `AppleHealthDailyAggregator` groups asleep stage blocks into the main night
  and pushes its `sleep.midpoint_h` and `cardiac.overnight_hr_bpm` (the mean HR
  inside the asleep blocks). Apple's resting HR still goes only to
  `cardiac.resting_hr_bpm`.

## [0.21.0] - 2026-10-27

Recommends runtime 0.43.0 (C ABI 4.1): `synheart install runtime --version 0.43.0`.
Runtime 0.42.x (C ABI 4.0) still loads; on it `schemaNeedsConsent()` is false and
`hsmSchemaConsent()` null.

### Added

- **`Synheart.schemaNeedsConsent()`: ask again when the app's HSM Schema
  gains an input.** A newer version of the app's published HSM Schema can
  declare an input the person was never asked about. The runtime keeps it off
  until they consent, and now says so: `schemaNeedsConsent()` is true while
  the schema declares channels the person has not consented to and was not
  asked about when they last chose, and `hsmSchemaConsent()` returns them as
  an `HsmSchemaConsent` (`schemaVersion`, `channels`). Show the consent form
  again when it is true. A channel the person declined is not asked about
  again. Needs a runtime with C ABI 4.1; with an older one, or none,
  `schemaNeedsConsent()` is false and `hsmSchemaConsent()` null.

## [0.20.0] - 2026-10-27

Requires runtime 0.42.0 or newer (C ABI 4.0); older runtimes are refused at
load, and runtime 0.42 is refused by every earlier SDK. Install it with
`synheart install runtime --version 0.42.1`. Expect one cold start on the
first launch after upgrading: 0.42 cannot read a baseline snapshot from an
earlier runtime, and refuses an earlier session-state snapshot too (the
engine logs code `7003` and starts the stateful heads cold). Neither is an
error to handle.

### Migrating

- **`Synheart.rollDay()` is removed.** The engine closes each local day itself
  at the first input of the next. Attach Strain before local midnight with
  `attachStrainScore()`, or after it with the new `attachClosedDayStrain()`.
- **Baseline snapshots.** `exportRuntimeSRMSnapshot` / `loadRuntimeSRMSnapshot`
  and `longitudinalSnapshotJson` / `loadLongitudinalSnapshot` are replaced by
  one opaque pair, `exportBaselineSnapshot()` / `loadBaselineSnapshot()`. The
  runtime now seals the baselines to its own data directory and restores them
  at startup, so a host that keeps that directory can drop its snapshot code.
- **`srmPushWearableDaily`** takes `provider`, a `DailyMetric` name and the
  local `date` the value belongs to, and returns the runtime's code (`0`,
  `1004`, `5002`, `-1`). The old dimension names (`hrv_rmssd`, `resting_hr`,
  `sleep_need`, …) are refused; each `DailyMetric` keeps the old unit.
  `confidence` and `fidelity` are gone (`vendorSummary` replaces `fidelity`).
- **`srmTriggerWearableRecompute`** is now `srmRefreshWearableReference({asOf})`:
  it rebuilds the reference from the dates before `asOf` (default today).
- **Backfill callbacks.** `PushDailyCallback` takes `provider`, `metric`,
  `date`, `value` and `vendorSummary`, matching `srmPushWearableDaily`.

### Added

- `DailyMetric`: the twelve daily metric names the runtime accepts.
- `Synheart.setInputCapture()` and `setCallActive()`, level reports that hold
  across sessions; `pushInputsJson()` for the runtime's input envelope;
  `srmSetDayType()`; `forgetBaselines()`; `drainBaselineEventsJson()`,
  `baselineProfileJson()`, `baselineRhythmJson()`,
  `baselineWindowDigestJson()` and `baselineRequirementsJson()`;
  `registerBaselineDirection()` and `beginBaselineRestBlock()`;
  `attachClosedDayStrain()`. All are optional lookups.
- `BehaviorConfig.reportInputCapture` (default on). The SDK reports its in-app
  capture running while it tracks behaviour and the app is in front, so a
  still window can be certified rest and teach the resting heart rate and HRV.
  Turn it off when the host captures input elsewhere and reports it itself.

### Changed

- Every sample push carries its provider and the device's UTC offset at the
  sample's own time, so samples on either side of a daylight-saving change
  land on the right local day. `pushHr` and the accelerometer pushes accept a
  `provider`.
- `device_class` defaults to `"auto"` when the host declares none: an
  undeclared class now files behaviour baselines under `unknown`. Declaring it
  no longer resets other baselines; one snapshot holds every class.
- `input_observable: false` is declared for a host without a behaviour module,
  whose still windows are input-free.
- `Baselines` writes its nightly values under the wake date and refreshes the
  reference once per night.

### Fixed

- The Apple Health backfill filed daily values under the UTC date; it now
  uses the local date, so a night ending after local midnight east of UTC is
  no longer filed a day early.
- Registration that fails with `STORAGE_UNAVAILABLE` (a Keychain / Keystore
  locked at boot) reinstalls the crypto callbacks and re-reads the identity
  before trying again, and registers only if the device is still
  unregistered, so a second `device_id` is never minted over the first.

## [0.19.0] - 2026-10-26

Breaking for two APIs. `Synheart.getSyncStatus()` is removed: use
`Synheart.syncStatus()`. `ReadinessScoreInput` now takes `recoveryScore` and
`sleepScore` (plus optional `alignment`, cold-start flags and `baselineDays`)
in place of the workload, fatigue and history contexts, which are removed.
Both are detailed below. Runtimes from 0.20.0 to 0.41.x are supported; 0.41.0
is recommended.

### Added

- **`Synheart.attachRecoveryScore()` and `Synheart.attachReadinessScore()`:
  daily scores reach the cloud.** Each computes the score, as
  `computeRecoveryScore` / `computeReadinessScore` do, and queues it to ride
  the next emitted HSI window as the `recovery` / `readiness` reading, which
  is how a daily score is uploaded. Until now nothing queued them: the
  compute calls are stateless, and `attachRecoveryScoreToday` only feeds
  personalization. Check `attachRecoveryScoreAvailable` /
  `attachReadinessScoreAvailable`; a runtime built without the physiological
  feature set returns null.
- **`Synheart.syncStatus()`: typed sync status.** Returns a `SyncStatus` with
  the runtime 0.39.0 fields (`syncSpaceId`, `pendingCount`, `lastSuccessMs`,
  `srkReady`, `accountOwned`). Fields an older runtime never sent stay `null`.
  `device_count` is gone from the runtime; read the roster with
  `syncListDevices()`.
- **`Synheart.syncPairingStatus(token)`: pairing status.** The device showing
  a pairing code can now tell when the other device joined. Returns a
  `SyncPairingStatus` (`waiting`, `joined`, `expired` or `unknown`); poll it
  every 2–3 s until the state is terminal or `expiresAt` passes. Returns
  `null` on a runtime without `synheart_core_sync_pairing_status` (before
  0.31.6); check `Synheart.syncPairingStatusAvailable`.

### Changed

- README sync example now compiles (`checkSyncReadiness` takes a required
  `operation`), and the sync API list is complete. Sync carries baseline
  snapshots only; another device's HSI windows and session summaries do not
  arrive.

### Removed

- **`Synheart.getSyncStatus()`**, deprecated since 0.11 and promised for
  removal in 0.12.0. Use `Synheart.syncStatus()`. `SyncStatus` is now the
  richer type above; `SyncStatus(enabled: ...)` still constructs.

### Fixed

- **Readiness computes again (breaking model change).** The SDK's readiness
  models no longer matched the engine: since engine 0.12.0 (runtime 0.20.0,
  this SDK's minimum) readiness takes Recovery, Sleep and overnight HR/HRV
  against baseline, and the old input (recovery, acute workload, fatigue,
  history) failed every compute with `missing field sleep_score`. The models
  now mirror the engine:
  - `ReadinessScoreInput` takes `recoveryScore`, `sleepScore`, an optional
    `OvernightAlignment`, `recoveryColdStart`, `sleepColdStart` and
    `baselineDays`.
  - `ReadinessScoreResult` adds `sleepAnchor`; `ReadinessComponents` is
    `recovery`, `sleep` and the three alignment values; `ReadinessFactor`
    is the engine's list.
  - `ReadinessBand` keeps its names, which are each band's recommendation;
    `wire` is now the engine's (`low`, `reduced`, `normal`, `high`), and an
    unknown band follows the score instead of defaulting to `rest`.
  - Removed `AcuteWorkloadContext`, `FatigueContext`, `HistoryContext` and
    `ReadinessScoreInput.fromRecovery`.
  - `Baselines` builds the input from the night's Sleep Score, its Recovery
    Score and overnight HR/HRV against the wearable reference. A night with
    no Sleep Score gets no readiness. `attachVendorWorkout` still records
    strain but no longer recomputes readiness, which does not use workload.
- **`Baselines` uploads Recovery and Readiness.** The scores it settles after
  each sleep ingest are now queued for upload, not only computed.
- **A relaunch no longer re-sends or double-counts nights already sent.**
  Re-pulling the last month of nights attached each one again: the newest
  night was uploaded a second time and every night was pushed onto the
  engine's 7-night sleep ring again, skewing its median. `Baselines` now keeps
  a ledger of the last night queued per score kind, and whether an emitted
  frame carried it, in `exportRecoveryStateJson()`. A night already sent with
  the same score rebuilds local history but is not attached again; a score
  that no frame carried before the app stopped is queued once more; an older
  night never replaces a newer one in the runtime's single pending slot.
  Hosts that already persist `exportRecoveryStateJson()` need no change.

## [0.18.1] - 2026-10-23

### Changed

- **Install hints now recommend runtime 0.41.0.** It computes only the outputs
  the app declared, instead of computing every output and leaving the
  undeclared ones out of what it reports. Runtimes from 0.20.0 up still
  initialise.

## [0.18.0] - 2026-10-22

### Deprecated

- **`CoreRuntimeBridge.wellnessJson()`.** Current runtimes no longer compute a
  Wellness score, so it returns null. Use `stress` from the HSI stream for a
  live view relative to the person's baseline, and `recovery` or `readiness`
  for the daily one.

### Added

- **Collectors follow the runtime's per-channel decision live.** The wear,
  phone and behavior modules now ask the native runtime
  (`synheart_core_allows_channel`) before collecting a channel, whatever
  `strictChannelConsent` is set to. The runtime refuses a channel the user did
  not consent to, or one the app did not declare as a data input, so the SDK
  no longer collects data that would be dropped on ingest. A phone collector
  whose channel is refused is not started at all, so it raises no permission
  prompt. Without a runtime, or with one older than 0.39.0, nothing changes.

- **`SynheartConfig.strictChannelConsent`: consent enforced per channel.**
  Off by default. With it on, the SDK passes `strict_channel_consent` to the
  native runtime, which then accepts a sample only when its own consent
  channel is granted (`phone_context.device_motion` for phone motion,
  `behavior.app_context` for app-context events, and so on) and, when cloud
  consent is configured, present in the verified consent token. The SDK's
  modules read the same per-channel decision from the runtime
  (`synheart_core_allows_channel`) before starting a sensor, so a channel the
  user turned off stays off even when its category is on, and phone motion is
  checked against `phone_context.device_motion`. Needs a runtime with C ABI
  2.1; on an older runtime the modules keep their category checks.

### Changed

- **Install hints now recommend runtime 0.40.0.** It keeps collection and the
  state it reports to the data inputs and outputs the app declared, and no
  longer computes a Wellness score. Per-channel decisions
  (`synheart_core_allows_channel`, C ABI 2.1) need runtime 0.39.0 or later.
  Runtimes from 0.20.0 up still initialise; older than 0.39.0 they log as older
  than the bindings expect, and `strictChannelConsent` has no effect on them.

## [0.17.2] - 2026-10-15

### Fixed

- **iOS: the runtime's data directories are excluded from iCloud / iTunes
  backup and device migration.** Everything in them is sealed with keys held
  in Keychain items that never leave the device, so a restored copy could
  never be decrypted. It also brought back the runtime's
  `.smk-provisioned-<subject>` markers without their key, and the runtime
  then refused to mint a new storage master key on the new device
  (`ERR_SECURE_STORAGE_UNAVAILABLE`). The default
  `Application Support/synheart-core` directory and every
  `SynheartInstance` data directory are now marked `isExcludedFromBackup`,
  through a new `ai.synheart.core/platform` method channel on the iOS
  plugin. Android needs no change here: the app excludes its data with
  `allowBackup="false"` and `dataExtractionRules`.

## [0.17.1] - 2026-10-15

### Changed

- **Requires `synheart_auth` ^0.1.12** (was ^0.1.7). 0.1.12 recovers an
  Android secure store restored from a backup or device transfer: the
  restored store was sealed by a Keystore key the new install doesn't have,
  so every secure read failed (`AEADBadTagException`) and device
  registration and storage master key setup kept failing until the app's
  data was cleared. It also makes `signRequest` sign with the device key the
  runtime registered. Apps on 0.17.0 could otherwise resolve an older
  `synheart_auth` without either fix.

## [0.17.0] - 2026-10-14

### Changed

- **Research mode forwards raw phone motion by default.**
  `SynheartMode.research` and `researchBaseline` now turn on
  `BehaviorConfig.emitRawMotionSamples`, so the runtime receives measured
  accelerometer samples without the host opting in. An explicit `true` still
  enables it in any mode (`SynheartConfig.resolvedEmitRawMotionSamples`).
- **`PhoneModule`'s collectors no longer emit fabricated data.** Motion, screen
  state, app switches and notifications came from `Random()` timers; with no
  real platform source they now emit nothing.
- **Requires `synheart_behavior` 0.4.1.** Its Android collector samples the
  accelerometer at 50 Hz; 0.4.0 used `SENSOR_DELAY_NORMAL` (~5 Hz), a tenth of
  the rate the motion features are designed for. 0.4.1 also ships an Android
  manifest that merges a notification listener service and the
  `BIND_NOTIFICATION_LISTENER_SERVICE` and `READ_PHONE_STATE` permissions into
  every host; see the `synheart_behavior` 0.4.1 changelog to remove them.

- **Install hints now recommend runtime 0.38.0.** The SDK was verified end to
  end against it on Android and iOS, it records its ABI version (2.0), so
  `synheart doctor` can confirm compatibility after installing it, and it is
  the first release with `synheart_core_last_error_json`. Runtimes from 0.20.0
  up to 0.38.0 still initialise; they log as older than the bindings expect.

- **BREAKING (behavior): `Synheart.initialize` now throws
  `SynheartRuntimeException` (`kind: incompatible`) for an incompatible
  runtime.** An ABI outside 1.0–2.x, or a runtime below 0.20.0 that reports
  no ABI, used to be logged as "core runtime bridge unavailable" while init
  carried on without HSI. Migration: run the command in
  `exception.installCommand` (`synheart install runtime --version <ver>`), or
  catch the exception where you call `initialize`. A missing, wrong-architecture
  or unloadable runtime still does not throw.
- The "native runtime not loaded" warning no longer tells you to run
  `flutter clean`; it prints the specific reason and the install command.

### Added

- **Every runtime failure explains itself.** `Synheart.lastNativeError`
  returns a `SynheartNativeError` for the most recent failed native call:
  `code`, `message`, `retryable`, plus `ownerKind`
  (`NativeErrorOwner`), `recoveryKind` (`NativeErrorRecovery`),
  `recoveryCall`, `reason`, `argument`, `hint`, `op`, `errorId` and `report`.
  It is read in the same isolate as the failing call, including calls the
  bridge runs on a background isolate. Requires a runtime with ABI 2.0
  (`synheart_core_last_error_json`); on older runtimes it stays null.
- **`SynheartNativeException`**, the base of `SyncNativeException`, so one
  `catch` handles every structured runtime failure. `SyncNativeError` is now a
  typedef of `SynheartNativeError`; existing code compiles unchanged.
- **`CoreRuntimeBridge.lastCreateError`** says why the runtime handle could not
  be created (for example `CONFIGURATION_INVALID`).
- `startSession()`'s "native session failed to start" error now names the
  runtime's code, hint, recovery and error id instead of guessing the cause.
- **Runtime ABI 2.x is accepted** alongside 1.x (`RuntimeCompat.maxAbiMajor`):
  ABI 2.0 removed only symbols these bindings never call.

### Removed

- The unused binding for `synheart_core_set_log_callback`, which runtime ABI
  2.0 no longer exports.

### Added (runtime compatibility)

- **`SynheartRuntimeException` and `SynheartRuntimeErrorKind`** (`notInstalled`,
  `wrongArchitecture`, `incompatible`, `loadFailed`), with `message`,
  `runtimeVersion`, `runtimeAbi`, `requiredAbi`, `recommendedVersion`,
  `installCommand` and `cause`.
- **`Synheart.runtimeError`** and a `runtimeError` key in
  `Synheart.runtimeDiagnostics()` give the reason the runtime is unavailable.
- **ABI-based runtime compatibility.** Runtimes 0.33.0 and later report an ABI
  in `build_info`; the SDK requires `RuntimeCompat.requiredAbi` (`1.0`) and
  adds `RuntimeCompatStatus.incompatibleAbi` and `RuntimeCompatResult.abi`.
  Earlier runtimes fall back to the version check.
- **`synheart_runtime.json`** at the package root states the required ABI,
  minimum and tested runtime versions for the synheart CLI.
  It also carries `abi_max_major` (`2`), the highest ABI major the bindings
  accept, so a reader of the manifest does not reject a valid ABI 2.x runtime.
- `CoreRuntimeBridge.lastError` (behind `Synheart.lastNativeError`) describes
  the most recent call: a call that succeeds clears it, and a failure the
  runtime did not describe leaves it null rather than keeping an older error.

## [0.16.1] - 2026-10-07

### Added

- **`SynheartInstance.createAsync` / `CoreRuntimeBridge.createAsync` - create a
  runtime without blocking the host's UI.** Native runtime creation (store open
  and migrations, cloud connector, identity restore) is a blocking call of
  0.5-1.5 s on a mid-range Android phone, and since Flutter 3.29 the Dart
  isolate shares the platform main thread, so `create` froze rendering for that
  long. `createAsync` runs only that call on a background isolate and wires
  the instance (logging, storage and crypto callbacks) on the calling isolate
  exactly as `create` does, falling back to an on-thread create if an isolate
  cannot run. Additive: `create` is unchanged.
- Not for time-critical creation: on some devices background isolates queue
  behind other isolate work rather than run in parallel, so wall-clock time can
  exceed the synchronous call. The personal runtime created by
  `Synheart.initialize` therefore stays synchronous.

### Changed

- **`synheart_wear` minimum raised to 0.5.1** (`>=0.5.1 <0.6.0`). On iOS the
  wear source's 1 s heart-rate stream ran every tick as a HealthKit query per
  metric type over the last 30 days and fed the 30-day mean heart rate in as
  the current one; 0.5.1 bounds real-time reads to the last 2 minutes, at most
  every 10 s. The HR samples this module receives on iOS are now recent ones.

## [0.16.0] - 2026-10-01

### Added

- **`Synheart.ingestStatus()` — why a session has not been delivered.** Surfaces
  the runtime's `synheart_core_ingest_status`: queue depth, consent readiness,
  rows evicted at the cap, rows refused for want of credentials, the timestamp
  of the last successful upload, and the background loop's stall reason.
  Together these separate "still uploading" from "stalled" from "collected and
  then dropped", which a host previously could not tell apart at all. Looked up
  optionally, so an older vendored runtime returns null rather than failing.

### Added

- **`labEnsureMetadataAsync`, so a host can keep the metadata upload off its
  UI isolate.** `labEnsureMetadata` performs the round-trip on the calling
  isolate. It short-circuits when the payload hash is unchanged, so nearly
  every call is free and the blocking one is rare — which is exactly what
  makes it hard to place correctly: a caller cannot tell beforehand whether
  this is the call that uploads, and on a slow link the one that does runs
  long enough for the platform to raise a not-responding dialog. The new form
  runs the same call on a helper isolate and returns the same `meta_id`. The
  synchronous form is unchanged and still correct off the UI isolate.

### Added

- **`WearConfig.autoStartPlatformHealth`, to keep the platform-health reader
  off until it is wanted.** Default `true` (unchanged behaviour). With
  `false`, granting biosignals consent no longer starts the platform-health
  source (HealthKit / Health Connect): no permission dialog and no history
  read until the host calls `Synheart.startWearCollection()`. For hosts that
  push heart rate themselves (`pushWearHr` — a watch relay, a BLE strap) and
  use platform health only when the user picks it. Without it, a host that
  re-grants a remembered consent at launch showed the Health Connect dialog
  on every launch. Behind it: `WearModule(autoStartOnConsent:)` and
  `WearModule.requestCollection()`; `startWearCollection()` now requests
  collection even when the module is already running.

## [0.15.0] - 2026-09-25

### Added — per-instance HSI delivery

- **`SynheartInstance` can now receive every HSI window it completes.**
  `setHsiListener`, `clearHsiListener`, `drainHsi` and `isHsiBuffered` are
  the per-instance equivalent of the static `Synheart.onHSIUpdate`, which
  reaches the personal runtime only. A host reading a second instance's
  output had `tick()`'s return value alone — but `startSession` also starts
  the runtime's own 1 s background tick loop on the same pipeline, and a
  window that loop closes first never comes back from `tick()`. Those
  windows were still emitted (and uploaded), just unreachable from Dart.
  The listener subscribes to the engine's broadcast, so it sees windows from
  both paths; a host that also reads `tick()` deduplicates. Buffered
  delivery on runtime ≥ 0.31.1, push callback on older runtimes. No new
  native calls: the bridge was already per-handle.

### Added — host notification support

- **`Synheart.runtimeBehaviorEventStream`.** Every native behavior event in
  the rich form the personal runtime receives it (notification `action` and
  `source_app`, scroll direction, tap duration), so a host feeding a second
  `SynheartInstance`, which has no collectors, can forward what it needs
  with `pushBehaviorEvent`. A facade-level broadcast: one subscription
  outlives the behavior module being rebuilt.
- **`HostDeclarations.notificationsObservable`** sends
  `notifications_observable` (runtime ≥ 0.32.0). Absent, the runtime
  resolves it to `true` on Android and desktop, so a host without a running
  notification listener must declare `false`. Older runtimes ignore it.

### Fixed — notification follow-ups counted as arrivals

- **A notification's later outcome no longer reaches the runtime as a new
  arrival.** Android's collector reports a notification on arrival
  (`received`) and again with its outcome (`ignored` after 30 s, or
  `opened`); the engine counts every notification event as an arrival, so
  an ignored notification counted twice, inflating the notification rate,
  Interruption Pressure and the lab `notification_count`. Follow-ups
  (`isNotificationFollowUp`) are no longer pushed to the runtime; the public
  `behaviorEventStream` still carries them. Calls need no filter: both
  platforms emit one call event, at its outcome (synheart_behavior ≥ 0.4.1).

### Changed
- **`synheart_session` constraint `^0.2.0` → `^0.3.0`.** Picks up the
  Android watch-relay fix: the relay no longer receives watch messages
  while no session runs. 0.3.0 is a minor bump because it adds
  `SessionMode.typing`; an app with an exhaustive `switch` over
  `SessionMode` must handle the new value.

## [0.14.0] - 2026-09-23

### Added — runtime version gate

- **The SDK now states which runtime its bindings assume and checks it at
  init.** `RuntimeCompat.writtenAgainst` (`0.31.1`) and `RuntimeCompat.minimum`
  (`0.20.0`) are compared against `build_info.core_runtime` when the bridge
  loads; the result is logged and exposed as `Synheart.runtimeCompatibility`.
  Below the minimum, `initialize` refuses with a `StateError` naming the fix
  (`synheart install runtime`); between minimum and written-against it warns
  once. Until now nothing in this package recorded the runtime version the
  hand-written C ABI surface was written for, so every behavioural change in
  the runtime's `SDK-CONTRACT-CHANGES.md` was invisible to a consumer.

### Fixed — hot-restart abort with an active session (runtime ≥ 0.31.1)

- **HSI delivery is now buffered (pull-based) when the runtime supports it.**
  A Flutter hot restart destroys the Dart isolate and its `NativeCallable`s,
  but the native runtime, its tokio workers and the HSI listener survive in
  the process; the next completed window was dispatched through a dangling
  pointer and aborted the app (`Callback invoked after it has been deleted`).
  Continuous background sensing keeps sessions active across the restart, so
  on Android this reproduced on every restart mid-session. On a runtime
  ≥ 0.31.1 the bridge now calls `synheart_core_init_hsi_buffered` instead of
  registering a callback and drains `synheart_core_drain_hsi` on a 1 s pump
  (`CoreRuntimeBridge.hsiDrainInterval`; ring `hsiBufferCapacity`, default
  64 — the oldest frame is evicted when full). `Synheart.tick` / `tickAll`
  drain in the same turn, so a host that ticks itself sees no added latency;
  delivery stays deduplicated by `hsi_id`. Older runtimes fall back to the
  push callback unchanged. `Synheart.isHsiDeliveryBuffered` and
  `Synheart.droppedHsiFrames` expose the mode and the runtime's eviction
  counter. Same pattern as the buffered logging path.
- **Stream callback teardown uses `synheart_core_clear_stream_callback`**
  when exported (≥ 0.31.1) and closes the trampoline immediately; older
  runtimes keep the retire-until-`coreFree` path. The stream callback itself
  is still a pushed function pointer — 0.31.1 adds clear-only, no buffered
  mode — so a hot restart during an active RAMEN stream remains exposed.

### Added — research instance fan-in

- **`SynheartInstance` can now be given an app identity and keystroke
  context.** `pushAppForeground`, `pushContextEvent`, `pushContextEventJson`
  and `supportsRichBehaviorEvents` are the per-instance equivalents of the
  static `Synheart.*` calls, which reach the personal runtime only. A host
  running a second (research) instance had no way to feed either, so every
  research window resolved to the `Unknown` app category — an all-zero
  interpretation-mask row — and carried `context_label: UK` with no evidence
  behind it, starving CFI / Cognitive Load's digital term, Valence's friction
  index and the behaviour-only Stress path on every research row. No new
  native calls: both route through the existing bridge symbols.

### Fixed — data correctness

- **Accelerometer samples were pushed in m/s² into an API that takes g**, so
  every sample reached the engine ~9.81x too large. `synheart_behavior`'s
  `MotionSample` is documented as m/s² with gravity included (Android's raw
  `TYPE_ACCELEROMETER`); the engine's `push_accel` takes **g** and multiplies by
  `9.80665` internally. A phone at rest reported ~9.81 and the engine stored
  ~96 m/s². It cleared the runtime's own ±50 sanity gate because that gate runs
  on the pre-multiply value, so nothing ever complained.

  The SDK now converts at the push boundary. What this was breaking:
  `activity_state` and `locomotion_state` (magnitude and jerk cut-points were
  all off by the same factor), the RulePack still-gate — which never saw
  stillness, so **no personal physiological baseline could accumulate at all**
  — and any host reading `meta.synheart.motion.accel_rms` back out for its own
  rest detection, which could never satisfy a low-motion clause. `postural_state`
  was unaffected (APE is an angle, and angles are scale-invariant).

### Added — the context evidence channel

- **`ContextEventInput`** — typed payloads for `push_context_event`, the channel
  that feeds the person-relative context window and so `context.deviation.*`.
  Those deviations are the only source of Cognitive Load's friction index
  (CFI), and before this the mobile stack pushed nothing onto this channel, so
  `pause_elevation`, `err_elevation` and `scroll_deviation` were structurally
  zero on every window regardless of how much the person interacted.

  It is a **second** channel, not an alternative to `pushBehaviorEvent`: the two
  write to different runtime buffers with different consumers, so one event on
  each per user action is correct and is not a double count.

- **BREAKING: `Synheart.pushContextEvent` now takes a `ContextEventInput`**
  instead of a `Map<String, dynamic>`. Existing call sites fail to compile
  rather than warn; that is deliberate, because the old map form documented
  a shape the runtime **never accepted**, so every such call site is a call
  site that was silently doing nothing. The shape it documented was
  `{ts_ms, app_id, category}`; the runtime instead
  deserializes this channel into an externally-tagged keyboard / pointer /
  shortcut enum with no app-category variant, so every such push was rejected.
  The failure was invisible: a rejected payload returns the same `1` as a
  runtime built without the `app-context` cargo feature. The raw escape hatch
  is now `Synheart.pushContextEventJson(Map)`.

  The wire shape is pinned against the runtime's documented form by
  `test/context_event_input_test.dart`, because getting it wrong is silent.

- The SDK **derives context events from native gestures automatically** —
  scroll to `Mouse`/`Scroll` with its direction, swipe to `Mouse`/`Move` with a
  distance. Native taps are deliberately **not** forwarded: Android's input
  collector reports every keystroke as a `tap`, so forwarding them would
  inflate `N_click` with typing while leaving `N_key` — the denominator of
  `err_rate = N_corr / N_key` — at zero. Keyboard evidence must come from the
  host's text layer via `ContextEventInput.textChange`, which is the only place
  an insertion can be told from a deletion. Send **both** directions.

### Added — foreground app identity

- **`BehaviorEventInput.appForeground(tsMs, app)`** and
  **`Synheart.pushAppForeground(app)`** — the foreground *resolve*, as opposed
  to the `appSwitch` *edge*. This kind had no Dart factory at all, which meant
  app identity could not reach the engine by any route: `app_switch` only fires
  on a transition, and the native collector reports both of its ids as null.

  With no identity the runtime's `current_app` stays `None`, `None` resolves to
  the `Unknown` app category, and `Unknown`'s interpretation-mask row is **all
  zeros** — so CFI / Cognitive Load, Stress `B`, Mental Fatigue `B` and Focus's
  deviation sub-terms all read `0` for a person who was working the whole time.

- **`ForegroundAppReporter`** runs the resolve for the life of a session: once
  at session start, then on a 30 s heartbeat (shorter than the default 60 s HSI
  window, so no window goes without an identity). It is gated on app lifecycle
  by an `AppLifecycleListener` the SDK owns: the heartbeat stops on
  `hidden` / `paused` / `detached` and resumes with an immediate resolve on
  `resumed`, because the default source names *this* app and continuing to
  assert it from the background is worse than silence — the engine would
  attribute another app's window to this one. `inactive` is deliberately not
  a stop: a call banner or the app switcher is not leaving. A headless host
  with no bound `WidgetsBinding` logs once and runs ungated, which is correct
  there since it has no foreground to leave. Repeats are safe — the
  engine treats an unchanged app as a steady-state observation and does not bump
  the switch count, so a heartbeat cannot fabricate fragmentation.

- **`BehaviorConfig.reportForegroundApp`** (default `true`),
  **`foregroundAppId`**, and **`foregroundAppSource`**. The default source
  reports the host's own application id, resolved from `foregroundAppId`, else
  `DeviceAuthConfig.packageName`, else `SynheartConfig.appId` when it looks like
  a package name rather than a Synheart-issued `app_…` id. Implement
  `ForegroundAppSource` over Android's `UsageStatsManager` (permission
  `PACKAGE_USAGE_STATS`) to report what is *actually* in front; iOS exposes no
  equivalent API, so the self-report is the ceiling there.

### Added — the daily loop

- **`Synheart.attachStrainScore()`**, binding
  `synheart_core_attach_strain_score_json`. This symbol had no Dart binding, and
  `rollDay` does not score for you — it validates the index and folds the day
  into the longitudinal baselines, and that fold **clears the values Strain is
  computed from**. So a host that rolled without attaching first got no Strain
  score, ever, while the load itself still reached the baselines: nothing looked
  broken except a score that was always absent. Call it **before** `rollDay`.

### Changed

- `TypingSessionData`'s documentation no longer claims `number_of_backspace` /
  `number_of_delete` feed CFI. They feed `TypingFluency`; CFI's correction
  sub-component reads `context.deviation.err_elevation`, which comes from the
  context channel. The advice to send them was right, the reason was wrong, and
  it would have sent someone hunting in the wrong place.

### Example app

- The `push_context_event` demo sent the payload shape that never parsed. It is
  now two buttons for the two real channels — declare foreground app, push a
  context event — with the counters separated.
- The typing probe now pushes a keyboard context event per change alongside its
  windowed summary, so CFI has a correction rate with a real denominator.
- `_rollDayIfNeeded` attaches the Strain score before rolling.
- A **lateness budget is now declared unconditionally** when the host profile is
  declared. It is not optional for this host: the engine's HSI window is aligned
  to the first signal rather than to a fixed grid, so a host aggregating into
  its own fixed-grid micro-windows has one micro-window straddle every HSI
  boundary — stamped before it, flushed after it, accepted by the ingest gate
  and then read by no window. That is ~1/6 of the typing evidence lost every
  window with no counter to show it. Declaring a budget requires declaring a
  sensing *mode* too, because `parse_sensing` accepts `"auto"` only as a
  top-level string; the mode now defaults to continuous on Android and episodic
  on iOS, matching what the toggle already asserts.

## [0.13.0] - 2026-09-04

### Changed — BREAKING

- Potentially blocking Device Sync APIs now return
  `Future<Map<String, dynamic>?>` and execute their native FFI work on a
  tracked background isolate:
  `syncCreateSpace`, `syncGeneratePairing`, `syncJoinSpace`,
  `syncRecoverSpace`, `syncLeaveSpace`, `syncListDevices`,
  `syncRevokeDevice`, `syncDeleteSpace`, and `syncClearLocalSpace`. Callers
  must `await` these methods. Sync operations are serialized per runtime
  handle so lifecycle mutations, roster reads, and `syncNow` cannot race.
  Fast local status and readiness snapshots remain synchronous.

### Added

- Core v0.24 device identity lifecycle support: `Synheart.reattestDeviceAuth()`
  refreshes attestation without rotating the installed device identity, and
  `Synheart.logoutDeviceAuth()` clears that identity and its sync membership.
  Instance-based hosts can use `reattestDevice()` and `logoutDevice()`.
  The new native operations require Core v0.24 ABI support.
- `Synheart.ensureDeviceAuthRegisteredOrThrow()` preserves typed native
  failures, including account mismatch, so hosts can route recovery correctly.

### Changed

- `Synheart.logout()` now awaits native device logout before wiping local SDK
  data and revoking consent. Hosts must await it before removing their own
  account credentials. Older runtimes retain the legacy local-wipe fallback.
- `reregisterDeviceAuth()` is deprecated in favor of `reattestDeviceAuth()`.
  Registration is for first-time setup; repair preserves the existing identity.

### Fixed

- Coalesce concurrent device-auth initialization and serialize native
  registration, re-attestation, logout, and sync operations per runtime handle.
- Compare restored and configured canonical subjects to avoid treating a
  restored identity as a different account and registering it again.
- Preserve typed native identity errors instead of masking them with the
  unsigned development fallback; surface device-auth worker failures explicitly.
- Keep native handles alive until tracked background FFI calls finish during
  disposal, preventing use-after-free while sync work is in flight.

## [0.12.0] - 2026-08-24

### Added

- Device-signed, non-streaming Syni chat and session APIs under
  `Synheart.syni?.service`: chat, list/get sessions, list messages, and close.
- Typed Syni service responses/errors, sticky session continuity, serialized
  chat turns, and delivery-unknown signaling for safe reconciliation. The
  service requires a native Core runtime that exports the
  `synheart_core_syni_*` ABI (runtime 0.21.0 or newer); older runtimes remain
  usable and report the service as unavailable.

## [0.11.1] - 2026-08-20

### Fixed

- Android `compileSdk` raised from 34 to 36. The package sat below the
  compileSdk of the plugins it ships alongside and below Flutter's own default,
  which made it the odd one out in any consumer's build graph.

  This does **not** change the minimum supported Android version: `minSdk`
  stays at 24. `compileSdk` is what the module is built against, not what it
  requires at runtime.

  **If your build fails with `requires libraries and applications that depend on
  it to compile against version 36 or later`, upgrading this package alone will
  not fix it.** That check runs per consuming module, and the artifacts naming
  it are transitive AndroidX dependencies (`androidx.health.connect`,
  `androidx.browser`, `androidx.core`) pulled in by the sibling plugins. Your
  app module needs the newer compileSdk:

  ```kotlin
  // android/app/build.gradle.kts
  compileSdk = flutter.compileSdkVersion   // 36 on current Flutter
  ```

## [0.11.0] - 2026-08-14

### Changed — BREAKING

- The SDK no longer carries a built-in API host. `ApiEndpoints.defaultBaseUrl`
  was `https://api.synheart.ai`; it now defaults to empty and comes from
  `SYNHEART_BASE_URL`. Publishing a company host inside every copy of the
  package made it the destination for any build that forgot to name one,
  including forks and self-hosted deployments.

  **Action:** set `SYNHEART_BASE_URL` (dart-define, or
  `--dart-define-from-file`) on any build that talks to the cloud. Apps that
  already set it are unaffected.

  With nothing configured, `api_base_url` is now **omitted** from the runtime
  config rather than sent empty, and the native runtime applies its own
  default. `apiBaseUrlConfigured(config)` reports whether an explicit origin was
  supplied.

### Added

- `HSIAxes.focusQuality`, `interruptionPressure`, `interactionMode` and
  `hasDigital`, parsed from `axes.digital[]`. These are derived from interaction
  rather than physiology, so they resolve on hardware with no biosignal source.
  Previously the whole domain was discarded at the parse boundary.
- `SyncNativeError.reason`, `retryAfterMs` and `detail`, with
  `isUnsupported` / `isMisconfigured` / `isPolicyRefusal`. `reason` now appears
  in `toString()`.
- `doc/INTEGRATION.md` — ordered walkthrough from platform prerequisites to
  first upload.

### Fixed

- `startSession()` reported success when the native runtime failed to open a
  session. A null native result fell through to the Dart-only path, minting a
  `core_<millis>` handle — so the host saw a session id and a `collecting`
  state for a session the runtime never opened, with no HSI and no error. It now
  throws a `StateError`; the Dart-only path is reached only when no native
  runtime is present.
- `flushIfEligible` reported "cloudUpload consent not granted" whenever
  `hasConsent` returned false. Once cloud is configured the runtime denies every
  consent type until a consent token is issued, so the message blamed a consent
  screen that was already correct. It now names the real cause.
- `hasConsent` accepts either consent-key spelling; the Dart fallback path only
  understood camelCase.
- The Syni cloud origin resolved through a hard-coded literal instead of
  `ApiEndpoints`, overriding `SYNHEART_BASE_URL` for that one caller.


Hardening release from a full-repo review. No new features.

Released as a MINOR, not a patch: this removes and changes public API, and
`^0.10.1` would have resolved a patch automatically into apps that use it.

**Headline:** the SDK could not initialise at all without cloud credentials.
`initialize()` returned a null native runtime — no HSI, no consent store, no
storage — and then logged "Initialization complete". Local-only operation, a
documented configuration, has never worked in this line until now.

### Fixed

- **Local-only initialization was completely broken.** `_configure` hardcoded
  `ingest: {enabled: true, ...}`, so a host with no `CloudConfig` failed inside
  `synheart_core_new` with `ERR_NOT_CONFIGURED: cloud connector org_id must not
  be empty when HSI ingest is enabled`. The handle came back null and the SDK
  continued as if nothing were wrong. `device_auth.enabled` was hardcoded the
  same way, making the runtime reject crypto-callback registration with a
  misleading ERROR for every local-only host. Both are now gated on being
  configured. Hosts that supply a `CloudConfig` with an `orgId`, or a
  `DeviceAuthConfig`, are unaffected — the gates evaluate to the previous
  values.
- **A dev build with no dart-defines silently talked to production.**
  `SyncConfig.baseUrl` defaults to `ApiEndpoints.defaultAuthBaseUrl`, a const
  alias for the `SYNHEART_AUTH_BASE_URL` define, which is empty unless set. The
  empty value made the runtime fall back to its own hardcoded production URL.
  `api_base_url` is now resolved explicitly through `resolvedAuthBaseUrl`. Same
  endpoint, no longer by accident.
- **Packaging: the published archive was 70 MB and contained the proprietary
  native runtime.** `.pubignore` replaces `.gitignore` for publishing, so the
  `.gitignore` rules covering `ios/SynheartCoreRuntime.xcframework` (a symlink
  the podspec creates into the consumer app — pub follows it) and
  `example/synheart/vendor/` did not apply. The archive carried both framework
  slices plus their dSYM DWARF blobs. Now ~610 KB, with a CI check that fails
  the publish job if native artifacts or an oversized archive reappear.
- **`flushUploads` blocked the UI isolate.** The native call performs its HTTP
  round-trip under `block_on`; it now runs on a background isolate like every
  other network-touching FFI call in the bridge.
- **A failed `initialize()` could never be retried.** The init completer was
  left in place after an error, so every subsequent call received the same
  failed future — a transient cause was permanent short of `dispose()`.
- **HSI reached only the `onHsi` callback, never `onHSIUpdate` /
  `onStateUpdate`,** for hosts pushing through `pushWearHr` /
  `pushVendorHrv`. Both producers now share one consent-gated delivery path.
  (The long-standing claim that the native callback "doesn't fire on iOS" no
  longer holds against runtime 0.19.2 — verified on device — which is why that
  path needs the duplicate suppression below.)
- **Duplicate HSI delivery.** `ingest_batch_json` BOTH broadcasts on the
  runtime's `state_tx` — which drives `setHsiCallback` — and returns the same
  payload to Dart. With both producers wired to one delivery path, every window
  completed by a per-event push arrived twice: double `onHSIUpdate` /
  `onStateUpdate`, double session-buffer entries, double downstream counters.
  Now suppressed by `HsiDeliveryDeduper` on `meta.ids.hsi_id`
  (RFC-IDENTITY-0001), the same key the runtime's own ingest connector dedupes
  on. It keeps a bounded set of recent ids rather than a single last-id slot,
  because the producers do not always interleave as `A, A` — the sync return
  and the async callback can be separated by a background-tick window, giving
  `A, B, A`. A payload without an id is delivered rather than dropped: losing a
  window is worse than repeating one.
- **A session could start with nothing able to collect.** The runtime path of
  `startSession()` performed none of the checks the Dart fallback path did.
  `startSession()` now requires at least one enabled feature whose matching
  consent is granted — both halves of a pair. Consent alone is not enough:
  enabling only `wearConfig` while granting only `behavior` leaves wear
  permitted-but-not-enabled and behavior enabled-but-not-permitted, so nothing
  collects. Cloud upload, vendor sync, research and syni never qualify; they
  govern what happens to data once gathered.
- **Session buffers grew without bound.** `getSessionHsiWindows()` and
  `getSessionWearSamples()` retained every entry for the session's life (24h by
  default) and cleared only on the next `startSession()`. Both are now capped
  ring buffers — see `maxSessionHsiWindows` / `maxSessionWearSamples`.
- **`isSessionRunning` ignored the runtime.** It returned the Dart module flag;
  the runtime's own `is_running` was never read anywhere in the SDK. A session
  ending natively left hosts reporting "collecting" indefinitely. It now
  prefers the runtime, falling back to the Dart flag when the bridge is absent.
- **Configuration errors named a field but not a fix.** `validate()` threw bare
  assertions like "appId must not be empty". The messages now say what to set,
  what a good value looks like, and why — including that passing `userId:` to
  `initialize()` does **not** populate `config.subjectId`, which is the most
  common way to hit the error. Failures are also logged before the throw, since
  hosts commonly catch and render a short toast that discards the detail.
- **One failing module killed the whole session, and orphaned a native one.**
  `ModuleManager.startAll()` awaited `module.start()` unguarded, so the first
  throw ended the loop and every later module was skipped —
  `initializeAll()` and `stopAll()` were already per-module resilient.
  Modules start wear-first, so on an iOS build without the HealthKit
  entitlement *nothing* started rather than everything-but-biosignals.
  Separately, `startSession()` opened the native session before starting
  modules, so a throw escaped leaving a session the host did not know about;
  the next call then got `SessionActive`, returned null, and fell through to
  the Dart-only path with a `core_<ts>` handle for a session the runtime never
  opened. `startAll()` is now resilient and reports `moduleId -> error`, and
  `startSession()` rolls the native session back on failure.
- `runtimeDiagnostics()['lastQuality']` always reported `0.0`; it read a native
  symbol the runtime has never exported outside the edge variant. Removed.

### Added

- **`runtimeDiagnostics()['missingSymbols']`** — optional native symbols the
  loaded runtime does not export. ~20 lookups previously failed silently, so a
  runtime one release behind disabled recovery scores, readiness, breathing,
  backfill, priority resolution, data deletion, research enrolment, sync-space
  management and cloud HSI fetch with nothing in the logs. Each miss now logs
  once, naming the symbol.
- **`runtimeDiagnostics(probeAll: true)`** and `probedSymbols`. Optional
  bindings resolve lazily, so a diagnostics screen reading `missingSymbols`
  before anything used those features reports an empty list and looks healthy
  while having checked nothing. `probeAll` forces a full audit. Note the list
  covers only the guarded bindings: most lab ABI calls are bound eagerly and
  throw on first access when absent — check `isLabAvailable` before using them.
- `HSIState.parseError` / `hasParseError` — a parse failure previously returned
  empty axes, indistinguishable from a window the engine had not populated.
- `buildRuntimeConfigMap` (internal) — one source of truth for the JSON handed
  to `synheart_core_new`, replacing three drifting copies, and unit-testable
  without a native runtime.

### Changed

- **BREAKING (direct `CoreRuntimeBridge` users only):**
  `CoreRuntimeBridge.flushUploads()` returns `Future<Map<String, dynamic>?>`.
  Add `await`. `Synheart.ingestion` callers are unaffected.
- `Synheart.deleteCloudData()` now throws `UnsupportedError`. It never deleted
  anything — it logged twice and returned — so a host could have wired it to a
  "delete my cloud data" control and shipped a promise the SDK did not keep.
  Use `requestDataDeletion()` and `wipeLocalData()`.
- `getSyncStatus()` reflects real engine/config state instead of a hardcoded
  `false`.
- `WearModule(useSynheartWear: false)` now yields no sources instead of a mock.
- Error messages and doc comments no longer cite "native runtime 5.4.0+"; that
  scheme does not match the runtime's actual `0.x` versioning. They name the
  remedy (`synheart install runtime`) instead.

### Deprecated

The native runtime removed bundle-secret configuration as a security fix, and
these were never forwarded to it. All are scheduled for removal in 0.12.0.

- `SynheartConfig.capabilityToken`, `SynheartConfig.capabilitySecret`
- `CloudConfig.apiKey`, `ConsentConfig.appApiKey`
- `Synheart.deleteCloudData()`, `Synheart.getSyncStatus()`
- `Synheart.runtimeBaselineSummary` (duplicate of `runtimeBaselinesJson`)
- `WearModule(useSynheartWear:)`

### Removed

- **`MockWearSourceHandler`.** It synthesised heart rate, HRV, RR intervals and
  sleep stages from `Random()`. Those samples were indistinguishable from real
  ones downstream and fed the runtime's longitudinal baselines, so a host
  passing `useSynheartWear: false` silently corrupted the user's on-device
  reference ranges with invented numbers. `WearModule(sources:)` already
  accepts an injected handler, which is the supported way to supply a fake.
- `HsiWindowArtifact`, `TombstoneArtifact`, `CapabilityTokenFetcher` — no
  producers, consumers, or implementations.
- `ios/Runner/` (host-app scaffolding in a plugin package) and
  `ios/synheart_ffi_symbols.txt` (an ld64 keep-list referenced by nothing and
  68 symbols stale — obsolete since the runtime became a dynamic framework).
- A no-op `loadCapabilityToken('{}', secret)` call that could never load a
  capability.

### Example app

Rebuilt as a lean reference: 6,555 lines across 17 files and three competing
entry points, down to ~1,600 across 8.

- Consent now uses the canonical runtime editable-form flow
  (`consentGetEditableFormTyped` → `consentSubmitFormTyped` →
  `consentEffectiveStateTyped`). The old app drove the legacy Dart-side helpers
  that `SDK_CONSENT_FLOW.md` §7-G lists as superseded.
- No longer reaches into `package:synheart_core/src/`.
- Local-only by default — runs with no credentials.
- Never fabricates biosignals, and distinguishes sources that feed the runtime
  (wear, behavior) from ones that only collect locally (phone context).
- `example.dart`, the snippet pub.dev renders, previously omitted the required
  `appId`/`subjectId` and could not run.

## [0.10.1] - 2026-07-31

### Added
- `Synheart.pushRrBatch(...)` — push a batch of RR intervals anchored to a single
  timestamp, instead of one call per interval.
- Buffered runtime logging (`synheart_core_init_logging_buffered` + log drain) so
  runtime diagnostics survive a crash. Falls back gracefully when the vendored
  runtime does not export the symbols.

## [0.10.0] - 2026-07-29

### Changed
- Reorganized and updated the SDK documentation to match the current public API,
  configuration, native runtime layout, platform requirements, and examples.

## [0.9.0] - 2026-07-21

### Added
- `Synheart.recordStudyConsent(...)` — record a durable study-consent record via the core runtime (new `synheart_core_record_study_consent` FFI). Includes a matching `studyConsentPath` endpoint constant.

## [0.8.2] - 2026-07-07

### Fixed
- Sync the `synheartCoreVersion` constant with the package version; 0.8.1
  inadvertently shipped it as `0.8.0`.

## [0.8.1] - 2026-07-07

### Changed
- Widen the `synheart_wear` constraint to `>=0.4.0 <0.6.0` so the 0.5.x line
  resolves. `synheart_wear` 0.5.0 is additive and backward compatible (adds an
  optional per-request auth-header signer for the cloud providers), so the
  re-exported workout and provider surface is unchanged and no code updates are
  required.

## [0.8.0] - 2026-06-29

### Added
- **`Synheart.rebindSubjectId(subject)`** — rebind the subject when the signed-in
  identity changes: the native runtime atomically re-points consent and the cloud
  connector, then the SDK syncs its subject and re-mints cloud consent if needed —
  without a full dispose/reinit.

### Changed
- The native runtime is now the source of truth for the canonical subject id.
  `Synheart.subjectId` prefers the runtime's value (captured after init) over the
  configured one, and `consentTokenSubjectStale` compares against it.
- Subject FFI degrades softly: on a runtime build that predates the new symbols,
  subject sync/rebind fall back to the configured value instead of failing init.

## [0.7.3] - 2026-06-28

### Changed
- Bump `synheart_auth` to `^0.1.7`. This adds a 30-second timeout to Android
  Play Integrity device attestation (and pulls in the matching native-SDK
  timeouts). A stalled attestation — e.g. an `IntegrityService` bind that never
  resolves on a device without Play Store — now fails fast and falls through to
  the existing unsigned-capabilities path instead of leaving device
  registration hung.

## [0.7.2] - 2026-06-28

### Fixed
- **Cloud consent token is kept scoped to the current subject.** A consent token
  is issued for a specific `subjectId`; reusing one issued for a previous subject
  (e.g. a different signed-in account, or a token minted before the account was
  known) would attribute uploads to the wrong subject. `ensureCloudConsentReady`
  now treats a token whose `user_id` claim differs from the current `subjectId`
  as not-ready and reissues it for the current subject, and on (re)init the SDK
  self-heals by reissuing under the current subject so uploads resume immediately
  rather than waiting for the next consent change. Best-effort and idempotent —
  no behavior change for a stable, matching subject. Adds
  `Synheart.consentTokenSubjectStale()`.

## [0.7.1] - 2026-06-25

### Fixed
- **`syncNow` now runs on a background isolate.** It previously executed the
  blocking native sync (a network round-trip) inline on the calling isolate, so
  a slow or stalled sync froze that isolate until it completed or timed out.
  Routed through the same `Isolate.run` offload the other network-bound calls
  use; the public `Synheart.syncNow()` already returned a `Future`, so this is
  not an API change.

## [0.7.0] - 2026-06-17

### Added
- **`HSIAxes.stress`** — typed accessor for the engine's multimodal stress
  reading (engine v0.10.0; HSI 1.3 `axes.affective[].stress`). Hosts get a named
  field instead of digging through `rawJson`. Resolves to `null` on the legacy
  1.2 path that never carried it. Parity with the Kotlin/Swift bindings.
- **`EdgeIngest`** — canonical phone-side consumer of the Synheart edge wire
  contract (watch → phone).
  Pure Dart (no Flutter import), unit-tests under `dart test` / `flutter test`.
  Parses `hr_sample` / `bio_sample` / `hsi_artifact` / session events and, for
  artifacts, dedupes by `artifact_id`, verifies `payload_hash_sha256` ==
  sha256(`payload_json`), validates the inner `hsi_version` against the supported
  set, and produces the `artifact_ack` body. Public surface:
  - Sealed `EdgeEvent` family (`HrEvent | BioEvent | ArtifactEvent |
    SessionEventWrap`) plus the typed models (`HrSample`, `BioSample`,
    `HsiArtifact`, `Accel`) and the `EdgeOutcome` result family.
  - Reactive `events` broadcast `Stream<EdgeEvent>`, emitting in lock-step with
    the optional `EdgeIngestListener` callbacks (parity with the Kotlin
    `SharedFlow` and Swift `events` publisher).
  - ACK helpers `drainPendingAcks()` / `buildAckBody(...)` / `drainAckBody()`.
  - `dispose()` — Flutter-only lifecycle that closes the broadcast
    `StreamController` (idempotent). The Kotlin/Swift hot streams have no
    equivalent. Hosts using `EdgeIngest.events` must call `dispose()` when done.
  - The Kotlin-only `onUnsupportedHsiVersion` / `onHashMismatch` hooks are folded
    into the `EdgeOutcome` return value (`ArtifactHashMismatch`) and logging, plus
    the optional poison-pill / dead-letter hook
    `EdgeIngestListener.onPoisonPill(artifactId, expected, actual, attempts)`.
  - Delivery hardening (the watch outbox is delete-on-ACK):
    - **Duplicate re-ack** — a duplicate `artifact_id` is not re-surfaced
      (`ArtifactDuplicate`) but is re-queued for ACK, so a lost ACK no longer
      makes the watch resend forever.
    - **Bounded dedupe set** — the seen-artifact set is a bounded LRU
      (`seenLruCapacity`), keeping memory flat over a long-lived process.
    - **Poison-pill dead-letter** — an artifact that fails hash verification
      `poisonPillThreshold` (3) times for the same id is dead-lettered
      (`ArtifactDeadLettered`, the `onPoisonPill` hook, and ack-to-discard) so a
      deterministically-corrupt artifact stops blocking the outbox.

### Notes
- **Requires the Synheart Runtime.** This package is a thin Flutter wrapper; the
  on-device logic lives in the Synheart Runtime native binary, which is installed
  separately via the Synheart CLI (`synheart install runtime`). See the README's
  "Native Runtime Setup".

## [0.6.3] - 2026-06-07

### Added
- `Synheart.requestStudyDataDeletion({bool dryRun})`: request erasure of the data
  the participant contributed to their study for this app — the deletion the
  consent copy promises alongside withdrawal. No identifiers are passed; the
  participant and app come from the device's signed cloud credential. `dryRun`
  returns an inventory preview without deleting; a real request is accepted
  asynchronously and carries a `request_id`. Idempotent.

## [0.6.2] - 2026-06-07

### Added
- Research-study enrolment API: `Synheart.enrolResearchStudy(...)`,
  `Synheart.validateResearchStudyCodes(...)`, and `Synheart.withdrawResearchStudy()`.
  Enrolment rides the device's signed cloud credential — no tokens are handled by
  the app. Withdrawal is idempotent.
- `DeviceAuthConfig.packageName`: the app's package / bundle id, passed through so
  device registration can be bound to the app. Optional (defaults to empty).

## [0.6.1] - 2026-05-24

### Added
- **Consent surface for Syni.** `ConsentForm.syni`, the parameter
  `Synheart.grantConsent(..., syni: bool)`, and `ConsentSnapshot.syni`
  are now exposed end-to-end so hosts can track and persist the user's
  consent for on-device or cloud LLM processing alongside the other
  channels. Backward compatible — `syni` defaults to `false` everywhere
  so existing callers compile unchanged.
- **Canonical channel iteration.** New `ConsentTypeMeta` extension on
  `ConsentType` exposes `wireKey`, `displayName`, `valueOn` (typed
  accessor for `ConsentEffectiveState`), and `valueOnForm` (typed
  accessor for `ConsentForm`). Plus `ConsentEffectiveState.toChannelMap()`
  / `ConsentForm.toChannelMap()` and `ConsentForm.fromChannelMap(...)`.
  Hosts can now iterate `ConsentType.values` rather than hardcoding each
  channel — adding a new channel becomes a single change in the SDK
  enum plus its metadata; consumers pick it up automatically.
- **`Synheart.consentChanges`** — public broadcast stream of
  `ConsentSnapshot`s. Emits on any grant or revoke so hosts that render
  consent in multiple places (e.g. a profile counter alongside a
  consent screen) can stay in sync without polling
  `consentEffectiveStateTyped` or re-dispatching reads.
- **`Synheart.syni.bindPersona(SyniPersona)`** (passthrough to
  `package:syni`'s new `SyniAgent.bindPersona`). Cloud chat needs only
  a persona plus a configured cloud client; hosts that pick
  `SyniExecutionMode.cloudOnly` can call this once instead of running
  `install()` purely to attach a persona. Requires `syni: ^0.3.2`.

### Changed
- `syni` dependency bumped to `^0.3.2` (carries `bindPersona` + the
  fix that lets `cloudOnly` chat run without a local install).
- `ConsentEffectiveState.hasAnyGrant` now includes `syni` — previously
  the flag was tracked through the rest of the state but missing from
  this convenience getter.

### Fixed
- `consentSubmitFormTyped` now propagates the form's `syni` value to
  the runtime via the per-type grant/revoke FFI when the runtime's
  form parser doesn't carry the key directly. Without this a host
  setting `syni` on the typed form would see the other channels update
  but `syni` stay at its previous value.

## [0.6.0] - 2026-05-23

### Added
- `Synheart.configure()` now wires Syni's hybrid router to the cloud — it
  builds the `SyniCloudConfig` and authenticates Syni cloud-chat requests as
  device-attested cloud requests. `Synheart.syni` cloud chat needs no extra
  host-app setup.
- `DeviceAuthProvider.signUrl` — device-attests an absolute URL (no base-URL
  prefixing); `signRequest` now delegates to it.

### Changed
- Bumped the `syni` dependency to `^0.3.0`, whose `SyniCloudConfig`
  replaced the static `authToken` with the request-aware `authHeaders`.
  Consumers building a `SyniCloudConfig` directly need to update to the
  new shape; consumers using `Synheart.configure()` are unaffected.
- The SDK-side default `SyniCloudConfig.authHeaders` closure lazily
  device-attests each request — works whether device auth resolves through
  the Dart `DeviceAuthProvider` or the native runtime.

## [0.5.3] - 2026-05-21

### Fixed
- **iOS: the native runtime can now start on the ONNX-backed tiers.**
  The podspec force-loads ONNX Runtime into the host app binary. The
  runtime framework resolves `OrtGetApiBase` at load time, and
  `onnxruntime-c` ships ONNX as a static archive — nothing in the host
  app references it directly, so the linker dead-stripped the whole
  archive and the runtime crashed on first use. Consumers no longer
  need any per-app linker configuration; depending on `synheart_core`
  is enough. iOS build configuration only — no Dart API change.

## [0.5.2] - 2026-05-20

### Changed
- Bumped the `synheart_behavior` dependency to `^0.4.0`. The behavior
  SDK is now an event producer — a session summary may arrive with no
  `behavioralMetrics`. `BehaviorSessionResults.fromSummary` already
  treats those metrics as optional and defaults each to 0 when absent.

## [0.5.1] - 2026-05-19

### Changed
- Scrubbed internal references from the public package surface — dartdoc
  comments, section header dividers, and barrel-file comments no longer
  cite internal identifiers or internal documentation paths. Comments
  and doc strings only; no code or API changes.

## [0.5.0] - 2026-05-19

### Added
- **Cross-device baseline sync.** `Synheart.syncCreateSpace`,
  `syncJoinSpace`, `syncGeneratePairing`, `syncStatus` — pair two devices
  and replicate baselines in either direction with end-to-end encryption.
- **Offline export / import.** `Synheart.baselineExportOffline(passphrase)`
  produces an encrypted `.srm.synheart` bundle (6-word passphrase, never
  sent to any server). `baselineImportOffline(passphrase, bytes)` returns
  `{imported, skipped, errors}`. Lets users move baselines across
  devices without the cloud.
- **`BaselineLocalHydrator` facade** — `wireLocalHydrator(...)` is the
  new entry point for hydrating baselines into the SDK from
  device-local sources.

### Fixed
- **iOS native runtime loading.** Replaced the relative-path framework
  open with `DynamicLibrary.process()`, which resolves symbols from the
  auto-loaded embedded framework. The previous form silently failed and
  surfaced only as a generic "Native runtime not loaded" warning.
- **Runtime initialization failures are now visible.** When the native
  runtime rejects a configuration on iOS, the host now sees the actual
  reason instead of a silent fallback.

### Changed (breaking)
- **`wireCloud(...)` removed.** Migrate to `wireLocalHydrator(...)`. The
  separate baseline cloud uploader is retired; baselines now ride the
  cross-device sync path.
- **iOS install model.** Podspec moves to a vendored dynamic framework
  installed via the synheart CLI (`synheart install runtime`), rather
  than a static library bundled with the package. Consumer Podfile gets
  a `prepare_command` symlink pointing at the CLI-installed vendor dir.

### Other
- Logging hygiene: consent change events emit one structured line
  instead of an 8-line block; native bridge startup is silent on the
  happy path and warns only on real failures; baseline scoring no
  longer dumps the full engine input JSON.

### Requires
- The matching Synheart native runtime release (v0.10.0).

## [0.4.0] - 2026-05-16

### Added
- `Synheart.syni` — gated Syni client surface with install lifecycle +
  chat + chatStream, delegating to `package:syni`'s `SyniAgent`.
- `SyniContextBuilder` — projects this SDK's HSI (live state + stored
  session history) into the runtime's conditioning contract.
  HSI-version-agnostic; iterates whatever axes the runtime emitted.
- Trivial-message context skip — for greetings / acks, ship only the
  persona prefix instead of full HSI + history (~30–50% prefill
  reduction on short messages).
- `SyniSpecPersona` re-exported from `package:syni` so consumers can
  `SyniSpecPersona.load('focus.coach.v1')` for canonical prompts.
- `Synheart.{closeOrphanSession, sweepOrphanSessions}` — host-side
  orphan cleanup. Sweep on app start closes `state='active'` sessions
  older than 6h that the runtime never finalized (force-kill, OS
  reclaim, sudden reboot).
- `Synheart.configureSyniCloud(...)` — injects cloud client config;
  `Synheart.syni.hasCloud` + per-call `SyniExecutionMode` routes
  between local and cloud.
- Cold-start restore — `SyniAgent.restoreInstallIfReady` checks disk
  before download flow; consumers don't re-prompt for an install when
  the model is already cached.

### Changed
- `syni` dependency switched from `path: ../syni-flutter` to
  `^0.1.0` (now published on pub.dev).
- `SessionSummaryArtifact` parser rewritten to match the runtime's
  actual wire format (nested `header` block, `started_at_ms` /
  `ended_at_ms` keys, nullable per-axis aggregates, structured
  `SessionAggregates` keyed by axis name).
- `SessionRecord` now reads `started_at_ms` from the FFI (was missing —
  surfaced as 1970-01-01 timestamps in downstream digests). `state`
  and `endedAtUtc` exposed for the sweep's filter.

## [0.3.0] - 2026-05-14

### Added
- `Synheart.labReenqueueSession(String sessionJson)` — replay a
  previously-finalized lab session payload through the cloud
  connector. Useful when the initial upload was dropped on a 4xx
  (typically a cloud schema mismatch — the runtime removes those
  rows from the in-memory upload queue). Host reads the
  persisted JSON from app-side storage and passes it back.
- `Synheart.isLabReenqueueAvailable` — feature-detect whether the
  linked runtime binary exports the symbol (engine v0.8.1+).
- `LabReenqueueResult` enum — mirrors the FFI return codes
  (`queued`, `researchNotAllowed`, `cloudNotConfigured`,
  `parseError`, `invalidArgument`, `unsupported`).
- `CoreRuntimeBridge.labReenqueueSession` instance method + companion
  `isLabReenqueueAvailable` getter; new `_LabReenqueueC` / `_LabReenqueueDart`
  typedefs in `ffi_bindings.dart`. Lookup is optional so older
  runtime binaries (pre-v0.8.1) keep loading without errors.
- Customer-facing data deletion API (`requestDataDeletion`,
  `getDataDeletion`, `listDataDeletions`) and `DataDeletion*` models
  for GDPR Article 17.

### Runtime compatibility
- Requires the Synheart native runtime v0.8.1+ for `labReenqueueSession`
  to actually invoke the FFI. Older binaries return
  `LabReenqueueResult.unsupported`.

## [0.2.0] - 2026-05-09

### Added
- HSI 1.3 envelope parsing in `HSIState` and `HSIPayload`. Producers
  emit the closed 5-axis domain set (`physiological`, `kinematic`,
  `digital`, `cognitive`, `affective`) with deterministic UUIDv5
  `hsi_id`. The SDK now parses the new shape and exposes the digital
  readings (`focus_quality`, `interruption_pressure`,
  `interaction_mode`) alongside the existing physiological / cognitive
  / affective fields. The 1.2 wire shape is still accepted as a
  fallback; consumers should not rely on that path long-term.

### Fixed
- `BehaviorModule._convertSynheartEvent` now forwards
  `BehaviorEventType.app_switch` to the runtime instead of dropping it
  via the default-arm. The runtime needs `app_switch` to detect
  notification responses (an app switch shortly after a notification)
  and to anchor session boundaries between foreground events of
  different apps. Without this forward, the digital readings on the
  HSI 1.3 envelope (`axes.digital[]` — `focus_quality`,
  `interruption_pressure`, `interaction_mode`) were silent on iOS and
  Android.

## [0.1.1] - 2026-05-08

### Changed
- Bumped `synheart_auth` dep to `^0.1.2`. Picks up the Maven Central
  `ai.synheart:synheart-auth:0.1.1` upgrade (clock-skew auto-apply,
  register/rotate race fix, HTTP timeouts, audit-log PII redaction).

## [0.1.0] - 2026-05-08

First public open-source release on pub.dev. The SDK is now a thin
FFI shell over the native Synheart Runtime — storage, crypto, sync,
consent, the artifact pipeline, the cloud connector, and SRM live in
the runtime, and this package exposes them through a Dart surface.

The native runtime is installed via the
[Synheart CLI](https://docs.synheart.ai/synheart-cli)
(`synheart install runtime`); see the README.

This release consolidates the OSS-launch refactors plus the
breaking change to `processVendorEvent`.

### Breaking
- `Synheart.processVendorEvent(...)` and
  `WearModule.processVendorEvent(...)` now return
  `Future<CanonicalWearableEvent?>` instead of `Future<void>`. The
  previous void return discarded the canonical event the vendor payload
  was mapped to. Mirrors the Swift and Kotlin counterparts.
- Removed `CloudConfig.tenantId`. Drop the argument — `app_id` is the
  only identifier the SDK sends.
- Removed `CloudConfig.hmacSecret`. Request signing uses the device key;
  `authProvider` is now optional.
- Removed `InvalidTenantError`.
- `ConsentForm` shape is flat (`profile_id`, `biosignals`,
  `phone_context`, `behavior`, `consent_tier`, `allow_cloud`,
  `allow_research`, `allow_vendor_sync`) to mirror the runtime. Hosts
  that previously built `categories[] → channels[]` structures must
  migrate to the flat form.
- Consent type strings are snake_case at the runtime boundary
  (`phone_context` / `cloud_upload` / `vendor_sync`). Flutter still
  accepts camelCase on its public API.
- Removed `ConsentCategory` and `ConsentChannel` types — channel-level
  truth is owned by the runtime.

### Added
- `Synheart.rawRamenEvents` — broadcast `Stream<RamenEvent>` re-exported
  from `synheart_wear`, surfacing every RAMEN event with its
  capability-flavored `deliveryHint`. `app_id` / `user_id` from the
  active `startVendorSync` config are stamped onto each event so
  `RamenEventDispatcher` can drive REST pulls without extra plumbing.
- Offline-first consent FFI surface: `consentConfigureCloud`,
  `consentGetEditableForm`, `consentSubmitForm`, `consentEffectiveState`,
  `consentStatus`, `consentNeedsTokenRefresh`, `consentClearStored`.
  Local choice is persisted immediately; cloud sync is best-effort.
- Typed consent form accessors: `consentGetEditableFormTyped()` and
  `consentSubmitFormTyped({ required ConsentForm form, … })`.
- Consent coverage for `vendorSync` and `research` through
  `hasConsent()` / `getConsentStatusMap()` and the granular grant API.
- Durable `data_dir` for the native runtime via `path_provider`. Fixes
  SRM snapshots and the artifact SQLite landing in
  `std::env::temp_dir()` (cleaned up by the OS), which broke baseline
  persistence across app restarts.

### Changed
- `setStreamCallback` auto-route now skips `delivery_hint == "ping"`
  events. Their inline `payload_json` is empty by design (Garmin / Oura
  / Fitbit only send a notification), so apps must subscribe to
  `rawRamenEvents` and use `RamenEventDispatcher` to fetch the full
  record before re-feeding the canonical pipeline.
- README rewritten to match the actual public API.
- Dependencies on sibling Synheart SDKs are now hosted on pub.dev
  (`synheart_wear ^0.4.0`, `synheart_session ^0.2.0`,
  `synheart_behavior ^0.3.0`, `synheart_auth ^0.1.1`) instead of git
  refs.

[Unreleased]: https://github.com/synheart-ai/synheart-core-flutter/compare/v0.17.0...HEAD
[0.17.0]: https://github.com/synheart-ai/synheart-core-flutter/compare/v0.16.1...v0.17.0
[0.16.1]: https://github.com/synheart-ai/synheart-core-flutter/compare/v0.16.0...v0.16.1
[0.16.0]: https://github.com/synheart-ai/synheart-core-flutter/compare/v0.15.0...v0.16.0
[0.15.0]: https://github.com/synheart-ai/synheart-core-flutter/compare/v0.14.0...v0.15.0
[0.12.0]: https://github.com/synheart-ai/synheart-core-flutter/releases/tag/v0.12.0
[0.11.1]: https://github.com/synheart-ai/synheart-core-flutter/releases/tag/v0.11.1
[0.11.0]: https://github.com/synheart-ai/synheart-core-flutter/releases/tag/v0.11.0
[0.10.1]: https://github.com/synheart-ai/synheart-core-flutter/releases/tag/v0.10.1
[0.10.0]: https://github.com/synheart-ai/synheart-core-flutter/releases/tag/v0.10.0
[0.9.0]: https://github.com/synheart-ai/synheart-core-flutter/releases/tag/v0.9.0
[0.8.2]: https://github.com/synheart-ai/synheart-core-flutter/releases/tag/v0.8.2
[0.8.1]: https://github.com/synheart-ai/synheart-core-flutter/releases/tag/v0.8.1
[0.8.0]: https://github.com/synheart-ai/synheart-core-flutter/releases/tag/v0.8.0
[0.7.3]: https://github.com/synheart-ai/synheart-core-flutter/releases/tag/v0.7.3
[0.7.2]: https://github.com/synheart-ai/synheart-core-flutter/releases/tag/v0.7.2
[0.7.1]: https://github.com/synheart-ai/synheart-core-flutter/releases/tag/v0.7.1
[0.7.0]: https://github.com/synheart-ai/synheart-core-flutter/releases/tag/v0.7.0
[0.6.3]: https://github.com/synheart-ai/synheart-core-flutter/releases/tag/v0.6.3
[0.6.2]: https://github.com/synheart-ai/synheart-core-flutter/releases/tag/v0.6.2
[0.6.1]: https://github.com/synheart-ai/synheart-core-flutter/releases/tag/v0.6.1
[0.6.0]: https://github.com/synheart-ai/synheart-core-flutter/releases/tag/v0.6.0
[0.5.3]: https://github.com/synheart-ai/synheart-core-flutter/releases/tag/v0.5.3
[0.5.2]: https://github.com/synheart-ai/synheart-core-flutter/releases/tag/v0.5.2
[0.5.1]: https://github.com/synheart-ai/synheart-core-flutter/releases/tag/v0.5.1
[0.5.0]: https://github.com/synheart-ai/synheart-core-flutter/releases/tag/v0.5.0
[0.4.0]: https://github.com/synheart-ai/synheart-core-flutter/releases/tag/v0.4.0
[0.3.0]: https://github.com/synheart-ai/synheart-core-flutter/releases/tag/v0.3.0
[0.2.0]: https://github.com/synheart-ai/synheart-core-flutter/releases/tag/v0.2.0
[0.1.1]: https://github.com/synheart-ai/synheart-core-flutter/releases/tag/v0.1.1
[0.1.0]: https://github.com/synheart-ai/synheart-core-flutter/releases/tag/v0.1.0
