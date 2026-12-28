import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;

import '../modules/capabilities/capability_token.dart';
import '../modules/interfaces/auth_provider.dart';
import 'api_endpoints.dart';
import 'host_declarations.dart';
import 'synheart_mode.dart';
import 'synheart_errors.dart';
import '../modules/behavior/foreground_app_reporter.dart';

String _defaultPlatformId() {
  if (kIsWeb) return 'web';
  switch (defaultTargetPlatform) {
    case TargetPlatform.android:
      return 'android';
    case TargetPlatform.iOS:
      return 'ios';
    default:
      return 'flutter';
  }
}

/// Device authentication configuration.
///
/// When provided, the SDK will automatically:
/// 1. Register the device via core-runtime (idempotent)
/// 3. Fetch capability tokens from the server using device-signed requests
/// 4. Use [DeviceAuthProvider] (runtime proof) for cloud/lab ingest signing
///
/// Runtime-only policy: SDK layers must not perform outbound auth API calls directly.
class DeviceAuthConfig {
  /// Base URL for the device auth service.
  final String authBaseUrl;

  /// Base URL for the capability token service.
  /// Defaults to [authBaseUrl] if not set.
  final String? capabilityBaseUrl;

  /// The app's package / bundle id, used to bind device registration to the app.
  /// Optional; leave empty if not applicable.
  final String packageName;

  /// **Development only.** Register the device even when the platform produces
  /// no attestation material (Play Integrity / App Attest unavailable — an
  /// emulator, a de-Googled ROM, a sideloaded debug build).
  ///
  /// With this `false` (the default), such a device skips registration and runs
  /// local-only. With it `true`, the runtime submits the registration with
  /// `attestation.format = "none"` and an empty blob, and the **server** decides.
  ///
  /// This is **not** a security bypass. It only stops the client giving up
  /// early. Acceptance still requires development mode on this app's record in
  /// the Synheart dashboard; with that off, registration is refused server-side.
  /// Never enable it on a production app id — use a separate development app id.
  final bool allowUnattestedDevRegistration;

  const DeviceAuthConfig({
    required this.authBaseUrl,
    this.capabilityBaseUrl,
    this.packageName = '',
    this.allowUnattestedDevRegistration = false,
  });

  String get resolvedCapabilityBaseUrl => capabilityBaseUrl ?? authBaseUrl;
}

/// Storage sub-configuration.
class StorageConfig {
  final bool enabled;
  final int? retentionDays;

  const StorageConfig({this.enabled = true, this.retentionDays});
}

/// Sync sub-configuration.
class SyncConfig {
  final bool enabled;
  final String baseUrl;

  const SyncConfig({
    this.enabled = false,
    this.baseUrl = ApiEndpoints.defaultAuthBaseUrl,
  });
}

/// Privacy sub-configuration.
class PrivacyConfig {
  final bool allowResearch;

  const PrivacyConfig({this.allowResearch = false});
}

/// Configuration for Synheart Core SDK
class SynheartConfig {
  // ── Core fields ────────────────────────────────────────────────────────

  /// Developer-provided app identifier.
  final String appId;

  /// Stable user identity. Developer-provided.
  final String subjectId;

  /// Operational mode (default: personal).
  final SynheartMode mode;

  /// App version string (used in session records).
  final String appVersion;

  /// Human-readable app name (used in lab metadata).
  final String appName;

  /// App category (e.g. "Game", "Health", "Productivity").
  final String category;

  /// Developer name or organization.
  final String developer;

  /// Additional app-level metadata for lab ingestion.
  final Map<String, dynamic> additionalAppMetadata;

  /// Device identifier (auto-generated if not provided).
  final String deviceId;

  /// Platform string (ios | android | desktop).
  final String platform;

  /// Storage configuration.
  final StorageConfig storage;

  /// Sync configuration.
  final SyncConfig sync;

  /// Privacy configuration.
  final PrivacyConfig privacy;

  /// Module-specific configurations
  final WearConfig? wearConfig;
  final PhoneConfig? phoneConfig;
  final BehaviorConfig? behaviorConfig;

  /// Cloud connector configuration
  final CloudConfig? cloudConfig;

  /// Consent service configuration
  final ConsentConfig? consentConfig;

  /// Device authentication configuration.
  /// When set, enables automatic device registration, capability token
  /// fetching, and device-signed request authentication.
  final DeviceAuthConfig? deviceAuthConfig;

  /// Server-signed capability token for feature gating.
  @Deprecated(
    'Bundle-shipped capability tokens were removed from the native runtime as '
    'a security fix; capability gating is fail-closed and driven by a verified '
    'consent JWT. This field is no longer forwarded to the runtime. Use '
    'deviceAuthConfig instead. Will be removed in a future release.',
  )
  final CapabilityToken? capabilityToken;

  /// HMAC secret for verifying the capability token signature.
  @Deprecated(
    'A signing secret must never ship inside an app bundle — it is readable by '
    'anyone who downloads the app. The native runtime no longer accepts one. '
    'Use deviceAuthConfig instead. Will be removed in a future release.',
  )
  final String? capabilitySecret;

  /// When true, allows SDK to run with default capabilities and no signed token (debug only)
  final bool allowUnsignedCapabilities;

  /// When true, the runtime buffers wear and behavior events during the session
  /// and runs a single batch ingest (plus drain) when the session stops, instead of
  /// streaming events and ticking every second. HSI is then only produced after stop.
  final bool batchIngestOnStop;

  /// Optional `tracing` `EnvFilter` for `synheart_core_init_logging` (SDK §1b).
  /// When non-empty, overrides the bridge default filter during SDK initialization.
  final String? runtimeLogEnvFilter;

  /// Host declarations that change engine output — `sensing`, `device_class`,
  /// `mask_profile`, `cfi_structural_components`.
  ///
  /// Defaults to a `const HostDeclarations()`: nothing is sent, and the runtime
  /// reproduces pre-0.16.0 behaviour exactly. Declaring any of them is a
  /// deliberate act with consequences documented on [HostDeclarations] — most
  /// sharply, declaring `device_class` invalidates every persisted SRM
  /// baseline and costs the person a 30-observation re-warm across 3 days.
  final HostDeclarations hostDeclarations;

  /// Opt-in kinematic heads. Empty by default; they also require a body-worn
  /// accelerometer placement before they produce anything.
  final List<ExtraHead> extraHeads;

  /// Publish per-head evidence terms in `meta.synheart.diagnostics`.
  ///
  /// The block carries each head's component breakdown (`cognitive_load` →
  /// `{physio_raw, digital_term, cfi, ip}`, `capacity` → `{ia, delta, a_prev}`,
  /// `mental_fatigue` → `{t, b, p, a, r}`, …), the raw `notes` a head wrote
  /// when it withheld, and the keystroke-timing signals that are *inputs* to
  /// the digital axes rather than axes of their own.
  ///
  /// **Off by default, and it should stay off for a product surface**: the axes
  /// are the contract and this is debug telemetry that roughly doubles the size
  /// of every stored window. Turn it on for a research capture or a validation
  /// build — it is the difference between an export a reviewer can audit and a
  /// list of scores they have to take on trust, because score-plus-confidence
  /// alone cannot distinguish "this head computed and the evidence really was
  /// zero" from "this head never received its evidence".
  final bool emitDiagnostics;

  /// Which backend the engine's heads may use. Null leaves the runtime's
  /// default (deterministic formulas only); see [ModelBackend].
  final ModelBackend? modelBackend;

  /// Use the single-visit baseline profile (`d_min = 1`) without switching the
  /// whole instance into [SynheartMode.research].
  ///
  /// `d_min` is the number of *distinct calendar days* a metric needs before
  /// its personal baseline is promoted from Warming to Ready. The default of 3
  /// makes Ready unreachable in a supervised single-visit protocol however much
  /// clean data it collects, so every snapshot reports Warming and every score
  /// leaning on a personal percentile stays a cold-start reading.
  ///
  /// [SynheartMode.research] already implies this, but it also caps the step to
  /// 60 s **and** auto-opens/finalizes a lab session on session start/stop — a
  /// host that manages its own lab-window lifecycle must not take those, or it
  /// ends up with two competing lifecycles. This flag is the baseline profile
  /// alone.
  ///
  /// Data matured under it is a **within-session reference, not a personal
  /// baseline**, and analysis must report it as such. Off by default.
  final bool researchBaseline;

  /// Enforce consent per channel instead of per category.
  ///
  /// With this on, the runtime accepts a sample only when its own channel is
  /// granted (`phone_context.device_motion` for phone motion,
  /// `behavior.app_context` for app-context events, and so on) and, when cloud
  /// consent is configured, present in the verified consent token. The SDK's
  /// modules ask the runtime the same question before starting a sensor, so a
  /// sub-channel the user turned off stays off even when its category is on.
  ///
  /// Requires a runtime that exports `synheart_core_allows_channel` (C ABI
  /// 2.1). On an older runtime the modules keep today's category checks.
  /// Off by default.
  final bool strictChannelConsent;

  /// Whether raw accelerometer samples are forwarded to the runtime.
  ///
  /// The explicit [BehaviorConfig.emitRawMotionSamples] wins when it is on.
  /// Research capture ([SynheartMode.research] or [researchBaseline]) turns
  /// it on as well: without it the runtime receives no motion at all, every
  /// window reports zero motion energy and an unknown motion state, the
  /// kinematic heads are never exercised, and no stillness criterion can be
  /// applied to a rest phase. Outside research capture the default stays off
  /// for its battery cost.
  bool get resolvedEmitRawMotionSamples =>
      (behaviorConfig?.emitRawMotionSamples ?? false) ||
      mode == SynheartMode.research ||
      researchBaseline;

  /// Inference window length in ms. Null leaves the runtime default (60 000).
  ///
  /// Note `step_ms` is **not** settable through this family — the full
  /// `synheart_core_*` runtime derives it from [mode]. Only the bare
  /// `synheart_core_edge_*` handle takes an explicit `step_ms`.
  final int? windowMs;

  SynheartConfig({
    this.appId = '',
    this.subjectId = '',
    this.mode = SynheartMode.personal,
    this.appVersion = '0.0.0',
    this.appName = '',
    this.category = '',
    this.developer = '',
    this.additionalAppMetadata = const {},
    this.deviceId = '',
    String? platform,
    this.storage = const StorageConfig(),
    this.sync = const SyncConfig(),
    this.privacy = const PrivacyConfig(),
    this.wearConfig,
    this.phoneConfig,
    this.behaviorConfig,
    this.cloudConfig,
    this.consentConfig,
    this.deviceAuthConfig,
    // ignore: deprecated_member_use_from_same_package
    @Deprecated(
      'Not forwarded to the runtime; use deviceAuthConfig. '
      'Will be removed in a future release.',
    )
    this.capabilityToken,
    // ignore: deprecated_member_use_from_same_package
    @Deprecated(
      'A signing secret must never ship in an app bundle; use '
      'deviceAuthConfig. Will be removed in a future release.',
    )
    this.capabilitySecret,
    this.allowUnsignedCapabilities = false,
    this.batchIngestOnStop = false,
    this.runtimeLogEnvFilter,
    this.hostDeclarations = const HostDeclarations(),
    this.extraHeads = const <ExtraHead>[],
    this.emitDiagnostics = false,
    this.modelBackend,
    this.researchBaseline = false,
    this.strictChannelConsent = false,
    this.windowMs,
  }) : platform = platform ?? _defaultPlatformId();

  /// Create default configuration
  factory SynheartConfig.defaults() {
    return SynheartConfig();
  }

  /// Validate config and throw [SynheartError] on violations.
  ///
  /// Called by [Synheart.initialize] before any native work happens, so a
  /// misconfiguration fails fast with an actionable message rather than
  /// surfacing later as an unexplained empty `org_id` on ingest rows or a
  /// device registration bound to the wrong subject.
  void validate() {
    if (mode == SynheartMode.research && !privacy.allowResearch) {
      throw SynheartError.researchNotAllowed;
    }
    if (appId.isEmpty) {
      throw const SynheartError(
        'ERR_NOT_CONFIGURED',
        'SynheartConfig.appId is empty. Set it to your application '
            'identifier — the reverse-DNS bundle/package id is a good default '
            '(e.g. appId: "com.example.my_app"), or the app id issued at '
            'platform.synheart.ai if you have one. It identifies your app on '
            'every session record and ingest row.\n'
            '  await Synheart.initialize(\n'
            '    config: SynheartConfig(appId: ..., subjectId: ...),\n'
            '  );',
      );
    }
    if (subjectId.isEmpty) {
      throw const SynheartError(
        'ERR_NOT_CONFIGURED',
        'SynheartConfig.subjectId is empty. Set it to a stable identifier for '
            'the signed-in or pseudonymous user — it must survive app '
            'restarts, or the runtime treats every launch as a new person and '
            'baselines never mature. Passing `userId:` to initialize() does '
            'NOT populate it; set it on the config.\n'
            '  await Synheart.initialize(\n'
            '    config: SynheartConfig(appId: ..., subjectId: ...),\n'
            '  );',
      );
    }
    if (subjectId.contains('|')) {
      throw SynheartError(
        'ERR_INVALID_MODE',
        'SynheartConfig.subjectId must not contain the "|" character '
            '(got: "$subjectId"). The pipe is the field separator in the '
            'runtime\'s subject-scoped storage keys, so it would corrupt the '
            'key namespace. Strip or replace it before passing the value in.',
      );
    }
  }
}

/// Wear module configuration
class WearConfig {
  /// Enable high-frequency HRV sampling (requires extended capability)
  final bool enableHighFrequencyHrv;

  /// Enable offline caching
  final bool enableCaching;

  /// Sample rate in Hz
  final double sampleRateHz;

  /// Start the platform-health reader (HealthKit / Health Connect) as soon as
  /// biosignals consent is granted. On by default.
  ///
  /// Set it to false when the host pushes heart rate itself
  /// ([Synheart.pushWearHr] — a watch relay, a BLE strap) and uses platform
  /// health only when the user picks it. Granting consent then shows no
  /// HealthKit / Health Connect permission dialog and reads no history; the
  /// reader starts on [Synheart.startWearCollection]. Without this, a host
  /// that re-grants a remembered consent at launch gets the permission dialog
  /// on every launch.
  final bool autoStartPlatformHealth;

  const WearConfig({
    this.enableHighFrequencyHrv = false,
    this.enableCaching = true,
    this.sampleRateHz = 1.0,
    this.autoStartPlatformHealth = true,
  });
}

/// Phone module configuration
class PhoneConfig {
  /// Enable motion tracking
  final bool enableMotion;

  /// Enable screen state tracking
  final bool enableScreenState;

  /// Enable app switching tracking (hashed)
  final bool enableAppTracking;

  /// Motion sensitivity (0.0 - 1.0)
  final double motionSensitivity;

  const PhoneConfig({
    this.enableMotion = true,
    this.enableScreenState = true,
    this.enableAppTracking = false,
    this.motionSensitivity = 0.5,
  });
}

/// Behavior module configuration
class BehaviorConfig {
  /// Enable gesture tracking
  final bool enableGestureTracking;

  /// Enable typing pattern tracking
  final bool enableTypingTracking;

  /// Minimum idle gap to record (in seconds)
  final double minIdleGapSeconds;

  /// Enable on-device motion-state inference in synheart_behavior.
  ///
  /// When enabled, the behavior pipeline uses high-rate motion sensors and
  /// the embedded model to infer `motion_state`.
  final bool enableMotionLite;

  /// Forward raw 50 Hz accelerometer samples from synheart_behavior into the
  /// engine runtime so the Synheart Runtime derives motion features and
  /// the on-device motion classifier classifies posture.
  ///
  /// Independent of [enableMotionLite] — the legacy on-device classifier and
  /// the runtime classifier can run side-by-side during the Phase-3 migration.
  final bool emitRawMotionSamples;

  /// Report which application is in the foreground, so the engine has an app
  /// identity to type each window against.
  ///
  /// On by default, and the default matters: with no identity the runtime's
  /// `current_app` stays `None`, which resolves to the `Unknown` app category,
  /// whose interpretation-mask row is **all zeros**. CFI / Cognitive Load,
  /// Stress `B`, Mental Fatigue `B` and Focus's deviation sub-terms then read
  /// `0` for a person who was working the whole time — a silent failure that
  /// looks like model error.
  ///
  /// The identity reported is [foregroundAppId] when set, else the
  /// `DeviceAuthConfig.packageName`, else [SynheartConfig.appId] when it looks
  /// like a package name. With no usable id the reporter stays idle rather than
  /// asserting a wrong one.
  ///
  /// Only reports while the app is foregrounded. Naming your own app while the
  /// person is in someone else's is worse than silence — it attributes another
  /// app's window to yours. Supply [foregroundAppSource] to report the *real*
  /// foreground app (Android `UsageStatsManager`; iOS has no such API).
  final bool reportForegroundApp;

  /// Explicit application identifier to report, overriding the resolution
  /// order in [reportForegroundApp].
  ///
  /// An Android package name or an iOS bundle id — the key the engine's app
  /// taxonomy is looked up by. An id the taxonomy does not know still counts
  /// as *an* identity (it holds the switch and same-app clocks); it just
  /// resolves to the `Unknown` category.
  final String? foregroundAppId;

  /// A real foreground-app source, replacing the self-reporting default.
  ///
  /// Implement `ForegroundAppSource` over Android's `UsageStatsManager`
  /// (permission `PACKAGE_USAGE_STATS`, granted through Settings) to report
  /// what is actually in front rather than only your own app. iOS exposes no
  /// equivalent, so the self-report is the ceiling there.
  final ForegroundAppSource? foregroundAppSource;

  /// Report to the runtime when input capture is running, which is what lets
  /// a still window count as rest and teach the resting heart rate and HRV.
  ///
  /// On by default: the SDK reports capture running while it tracks behaviour
  /// **and** the app is in the foreground, because its touch and typing
  /// capture is in-app only — reporting it running in the background would
  /// certify windows as input-free while the person types elsewhere. Turn it
  /// off when the host captures input outside the app (a system keyboard,
  /// say) and reports it itself with `Synheart.setInputCapture`.
  final bool reportInputCapture;

  const BehaviorConfig({
    this.enableGestureTracking = true,
    this.enableTypingTracking = true,
    this.minIdleGapSeconds = 1.0,
    this.enableMotionLite = false,
    this.emitRawMotionSamples = false,
    this.reportForegroundApp = true,
    this.foregroundAppId,
    this.foregroundAppSource,
    this.reportInputCapture = true,
  });
}

/// Cloud connector configuration
class CloudConfig {
  /// Base URL for Synheart Platform
  final String baseUrl;

  /// Auth provider for request signing. The runtime signs every ingest
  /// request with the device's hardware-backed ECDSA P-256 key; this
  /// `authProvider` exposes the same surface to host code that needs to
  /// override or stub it (e.g. in tests).
  final AuthProvider? authProvider;

  /// Subject ID (pseudonymous user identifier) - becomes user_id in payload
  final String subjectId;

  /// Subject type (default: "pseudonymous_user")
  final String subjectType;

  /// Instance ID (UUID for this SDK instance)
  final String instanceId;

  /// API key for the `X-API-Key` header.
  @Deprecated(
    'An API key must never ship inside an app bundle — it is readable by '
    'anyone who downloads the app. The native runtime removed bundle-secret '
    'config (cloud.api_key) as a security fix and this value is not forwarded. '
    'Requests are signed with the hardware-backed device identity instead; see '
    'DeviceAuthConfig. Will be removed in a future release.',
  )
  final String? apiKey;

  /// Organization ID (optional) - for metadata.org_id
  final String? orgId;

  /// Origin for data calls when the project's data lives in another region,
  /// e.g. `https://data.example.com`.
  ///
  /// Uploads (HSI, lab sessions, lab metadata) and HSI window reads go here.
  /// Device registration, consent and platform calls stay on the main API
  /// origin (`SyncConfig.baseUrl`): regional hosts do not serve them.
  ///
  /// Leave null for a project whose data lives on the main origin; every call
  /// then goes there, as before. Sent to the runtime as
  /// `enterprise.cloud_url`.
  final String? dataHostUrl;

  /// Max upload queue size (default: 100)
  final int maxQueueSize;

  /// Batch size for uploads
  final int batchSize;

  /// Upload interval (minimum time between uploads)
  final Duration uploadInterval;

  /// Max retry attempts
  final int maxRetries;

  /// Enable offline backlog
  final bool enableBacklog;

  CloudConfig({
    this.authProvider,
    required this.subjectId,
    required this.instanceId,
    // ignore: deprecated_member_use_from_same_package
    @Deprecated(
      'An API key must never ship in an app bundle; requests are '
      'signed with the device identity. Will be removed in a future release.',
    )
    this.apiKey,
    this.orgId,
    this.dataHostUrl,
    this.baseUrl = ApiEndpoints.defaultCloudBaseUrl,
    this.subjectType = 'pseudonymous_user',
    this.maxQueueSize = 100,
    this.batchSize = 10,
    this.uploadInterval = const Duration(minutes: 5),
    this.maxRetries = 3,
    this.enableBacklog = true,
  });
}

/// Consent service configuration
class ConsentConfig {
  /// Base URL for consent service
  final String consentServiceUrl;

  /// App ID for consent service
  final String? appId;

  /// App API key for consent service authentication.
  @Deprecated(
    'An API key must never ship inside an app bundle. The native runtime '
    'removed bundle-secret config (app_api_key) as a security fix and this '
    'value is not forwarded; consent calls are signed with the device '
    'identity. Will be removed in a future release.',
  )
  final String? appApiKey;

  /// Device ID (UUID for this device, auto-generated if not provided)
  final String? deviceId;

  /// Platform identifier ('ios', 'android', 'flutter')
  final String platform;

  /// User ID (optional, for pseudonymous identification)
  final String? userId;

  /// Region code (e.g., 'US', 'EU')
  final String? region;

  ConsentConfig({
    String? consentServiceUrl,
    this.appId,
    // ignore: deprecated_member_use_from_same_package
    @Deprecated(
      'An API key must never ship in an app bundle; consent calls '
      'are signed with the device identity. Will be removed in a future release.',
    )
    this.appApiKey,
    this.deviceId,
    String? platform,
    this.userId,
    this.region,
  }) : platform = platform ?? _defaultPlatformId(),
       consentServiceUrl =
           (consentServiceUrl != null && consentServiceUrl.isNotEmpty)
           ? consentServiceUrl
           : ApiEndpoints.resolvedConsentBaseUrl;

  /// Check if consent service is configured
  bool get isConfigured => appId != null;
}
