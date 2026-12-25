/// Safe Dart wrapper over `synheart_core_runtime` C ABI.
///
/// Replaces the internal storage, crypto, sync, consent, artifact pipeline,
/// and cloud connector logic.
/// Platform-specific code (Keychain, HealthKit, sensors) stays in Flutter plugins.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:isolate';

import 'package:ffi/ffi.dart';

import 'package:flutter/foundation.dart';

import '../config/synheart_errors.dart';
import '../core/logger.dart';
import '../core/serial_operation_queue.dart';

import '../models/sleep_score.dart';
import 'ffi_bindings.dart';
import 'platform_native_sdk_storage_callbacks.dart';
import 'sdk_ffi.dart';

/// Forwarder installed before `synheart_core_init_logging` (top-level for FFI).
void Function(String line)? synheartRuntimeLogForwarder;

/// Set by [CoreRuntimeBridge.initRuntimeLogging] so the top-level trampoline
/// can release CStrings that the native layer leaks across the async hop.
void Function(Pointer<Utf8> ptr)? _synheartRuntimeLogFree;

/// Decode an FFI-owned C string and free it via [freeFn]. Tolerates malformed
/// UTF-8 so a bad byte never kills the listener isolate. Returns null only if
/// `ptr` is null.
String? _readFfiStringAndFree(
  Pointer<Utf8> ptr,
  void Function(Pointer<Utf8>) freeFn,
) {
  if (ptr == nullptr) return null;
  try {
    return ptr.toDartString();
  } on FormatException {
    final raw = ptr.cast<Uint8>();
    var len = 0;
    while (raw[len] != 0) {
      len++;
    }
    return utf8.decode(raw.asTypedList(len), allowMalformed: true);
  } finally {
    freeFn(ptr);
  }
}

enum _SyncFfiOperation {
  registerDevice,
  reattestDevice,
  logoutDevice,
  syncNow,
  createSpace,
  generatePairing,
  pairingStatus,
  joinSpace,
  recoverSpace,
  leaveSpace,
  listDevices,
  revokeDevice,
  deleteSpace,
  clearLocalSpace,
  spaceSetSharing,
  spaceInsights,
  spaceTimelineBackfill,
}

const _syncFfiWorkerFailureKey = '_synheart_sync_ffi_worker_failure';

/// Sendable entrypoint for one sync operation.
///
/// Passing a closure created inside [CoreRuntimeBridge] to [Isolate.run]
/// over-captures `this` on the Dart VM. That pulls the bridge's
/// [DynamicLibrary] into the isolate message and fails before the worker can
/// start. A bound tear-off of this value object carries only primitives and
/// the enum, so the native library is resolved inside the worker instead.
final class _SyncFfiInvocation {
  const _SyncFfiInvocation({
    required this.handleAddr,
    required this.operation,
    required this.firstArg,
    required this.secondArg,
  });

  final int handleAddr;
  final _SyncFfiOperation operation;
  final String firstArg;
  final String secondArg;

  Map<String, dynamic>? call() => _executeSyncFfiOperation(
    handleAddr: handleAddr,
    operation: operation,
    firstArg: firstArg,
    secondArg: secondArg,
  );
}

/// Execute one sync ABI call entirely inside the worker isolate.
///
/// Only sendable values cross the isolate boundary: a handle address, an enum,
/// and strings. Keeping the bridge and its FFI wrapper out of the callback
/// avoids accidental closure over-capture of native-backed Dart objects.
Map<String, dynamic>? _executeSyncFfiOperation({
  required int handleAddr,
  required _SyncFfiOperation operation,
  String firstArg = '',
  String secondArg = '',
}) {
  final ffi = SynheartCoreFFI.load();
  if (ffi == null) {
    SynheartLogger.log(
      '[Synheart Sync FFI] Worker could not load the native runtime for '
      '${operation.name}.',
      name: 'synheart.sync.ffi',
    );
    return <String, dynamic>{_syncFfiWorkerFailureKey: 'runtime_load_failed'};
  }
  final handle = Pointer<Void>.fromAddress(handleAddr);
  try {
    final output = switch (operation) {
      _SyncFfiOperation.registerDevice => _withWorkerCString(
        firstArg,
        (clientId) => ffi.sdkFfi.registerDevice == null
            ? nullptr.cast<Utf8>()
            : ffi.sdkFfi.registerDevice!(handle, clientId.cast()),
      ),
      _SyncFfiOperation.reattestDevice =>
        ffi.sdkFfi.reattestDevice?.call(handle) ?? nullptr.cast<Utf8>(),
      _SyncFfiOperation.logoutDevice =>
        ffi.sdkFfi.logout?.call(handle) ?? nullptr.cast<Utf8>(),
      _SyncFfiOperation.syncNow => ffi.syncNow(handle),
      _SyncFfiOperation.createSpace => _withWorkerCString(
        firstArg,
        (name) => ffi.syncCreateSpace(handle, name.cast()),
      ),
      _SyncFfiOperation.generatePairing => ffi.syncGeneratePairing(handle),
      _SyncFfiOperation.pairingStatus => _withWorkerCString(
        firstArg,
        (token) =>
            ffi.syncPairingStatus?.call(handle, token.cast()) ??
            nullptr.cast<Utf8>(),
      ),
      _SyncFfiOperation.joinSpace => _withWorkerCString(
        firstArg,
        (token) => _withWorkerCString(
          secondArg,
          (name) => ffi.syncJoinSpace(handle, token.cast(), name.cast()),
        ),
      ),
      _SyncFfiOperation.recoverSpace => _withWorkerCString(
        firstArg,
        (key) => _withWorkerCString(
          secondArg,
          (spaceId) => ffi.syncRecoverSpace(handle, key.cast(), spaceId.cast()),
        ),
      ),
      _SyncFfiOperation.leaveSpace => ffi.syncLeaveSpace(handle),
      _SyncFfiOperation.listDevices => ffi.syncListDevices(handle),
      _SyncFfiOperation.revokeDevice => _withWorkerCString(
        firstArg,
        (deviceId) => ffi.syncRevokeDevice(handle, deviceId.cast()),
      ),
      _SyncFfiOperation.deleteSpace => ffi.syncDeleteSpace(handle),
      _SyncFfiOperation.clearLocalSpace => ffi.syncClearLocalSpace(handle),
      _SyncFfiOperation.spaceSetSharing =>
        ffi.spaceSetSharing?.call(handle, firstArg == '1' ? 1 : 0) ??
            nullptr.cast<Utf8>(),
      _SyncFfiOperation.spaceInsights => _withWorkerCString(
        firstArg,
        (query) =>
            ffi.spaceInsights?.call(handle, query.cast()) ??
            nullptr.cast<Utf8>(),
      ),
      _SyncFfiOperation.spaceTimelineBackfill => _withWorkerCString(
        firstArg,
        (request) =>
            ffi.spaceTimelineBackfill?.call(handle, request.cast()) ??
            nullptr.cast<Utf8>(),
      ),
    };
    if (output == nullptr) {
      SynheartLogger.log(
        '[Synheart Sync FFI] Native call returned a null pointer for '
        '${operation.name}.',
        name: 'synheart.sync.ffi',
      );
      return <String, dynamic>{_syncFfiWorkerFailureKey: 'native_null_pointer'};
    }
    final json = _readFfiStringAndFree(output, ffi.coreFreeString);
    if (json == null) return null;
    return jsonDecode(json) as Map<String, dynamic>;
  } catch (error, stackTrace) {
    SynheartLogger.log(
      '[Synheart Sync FFI] Worker call failed for ${operation.name}.',
      name: 'synheart.sync.ffi',
      error: error,
      stackTrace: stackTrace,
    );
    return <String, dynamic>{
      _syncFfiWorkerFailureKey: 'exception',
      'error_type': error.runtimeType.toString(),
      'error_message': error.toString(),
    };
  }
}

Pointer<Utf8> _withWorkerCString(
  String value,
  Pointer<Utf8> Function(Pointer<Utf8> value) call,
) {
  final pointer = value.toNativeUtf8();
  try {
    return call(pointer);
  } finally {
    malloc.free(pointer);
  }
}

/// Unwrap the native sync response envelope.
///
/// The native sync FFI returns a consistent shape so a failure reason is never
/// lost to a bare null:
///   * success  → `{"ok": true, "data": {...}}`  → returns the `data` map
///   * failure  → `{"ok": false, "error": {...}}` → throws [SyncNativeException]
///
/// Tolerant of two legacy inputs so a lagging vendored native lib still works:
///   * `null` (old failure sentinel) → returns `null`
///   * a map with no `ok` key (old bare payload) → returned unchanged
///
/// Kept top-level (not a method) so it can be unit-tested without a live handle.
Map<String, dynamic>? unwrapSyncEnvelope(Map<String, dynamic>? raw) {
  if (raw == null) return null;
  if (!raw.containsKey('ok')) {
    // Legacy bare payload from an older native build — pass through.
    return raw;
  }
  if (raw['ok'] == true) {
    final data = raw['data'];
    // Success payloads are always objects; tolerate a missing/!map `data`.
    return data is Map<String, dynamic> ? data : <String, dynamic>{};
  }
  final error = raw['error'];
  throw SyncNativeException(
    error is Map<String, dynamic>
        ? SyncNativeError.fromMap(error)
        : SyncNativeError.unknown(),
  );
}

/// Read and free the runtime's structured last error for the calling OS
/// thread, or null when the last call succeeded or the runtime predates
/// `synheart_core_last_error_json` (ABI 2.0).
///
/// Call it in the same synchronous step as the failing call, on the same
/// isolate: inside an `Isolate.run` body for worker calls. Never throws.
SynheartNativeError? readNativeLastError(SynheartCoreFFI ffi) {
  final read = ffi.coreLastErrorJson;
  if (read == null) return null;
  try {
    final json = _readFfiStringAndFree(read(), ffi.coreFreeString);
    if (json == null) return null;
    final decoded = jsonDecode(json);
    return decoded is Map<String, dynamic>
        ? SynheartNativeError.fromMap(decoded)
        : SynheartNativeError.unknown();
  } catch (_) {
    return SynheartNativeError.unknown();
  }
}

/// [readNativeLastError] as a plain map, for returning out of an
/// `Isolate.run` body (only sendable values cross the boundary).
Map<String, dynamic>? readNativeLastErrorMap(SynheartCoreFFI ffi) {
  final read = ffi.coreLastErrorJson;
  if (read == null) return null;
  try {
    final json = _readFfiStringAndFree(read(), ffi.coreFreeString);
    if (json == null) return null;
    final decoded = jsonDecode(json);
    return decoded is Map<String, dynamic> ? decoded : null;
  } catch (_) {
    return null;
  }
}

void _synheartRuntimeLogTrampoline(Pointer<Utf8> line, Pointer<Void> userData) {
  final free = _synheartRuntimeLogFree;
  if (free == null) return;
  final text = _readFfiStringAndFree(line, free);
  if (text == null) return;
  final custom = synheartRuntimeLogForwarder;
  if (custom != null) {
    custom(text);
    return;
  }
  if (kDebugMode) {
    debugPrint('[synheart] $text');
  }
}

/// Bridge to the core runtime via FFI.
///
/// Usage:
/// ```dart
/// final bridge = CoreRuntimeBridge.create({
/// 'app_id': 'com.example',
/// 'subject_id': 'sub_abc123',
/// 'mode': 'personal',
/// });
/// final session = bridge?.startSession();
/// bridge?.pushHr(DateTime.now().millisecondsSinceEpoch, 72.0);
/// bridge?.stopSession();
/// bridge?.dispose();
/// ```
class CoreRuntimeBridge {
  CoreRuntimeBridge._(
    this._ffi,
    this._handle, {
    required this.deviceAuthTemporarilyDisabledForSubjectCompat,
  });

  final SynheartCoreFFI _ffi;
  final Pointer<Void> _handle;
  final bool deviceAuthTemporarilyDisabledForSubjectCompat;
  bool _disposed = false;
  Pointer<SynheartSdkCryptoCallbacks>? _sdkCryptoTable;

  /// In-flight `Isolate.run` FFI calls. Each captures a raw native handle
  /// ADDRESS and runs on a background isolate, so [dispose] must wait for them
  /// before `coreFree` frees the handle — otherwise the background isolate
  /// dereferences a freed pointer (use-after-free). Reachable now that the
  /// subject re-key tears Core down on auth changes.
  final Set<Future<Object?>> _inflightFfi = <Future<Object?>>{};

  /// The native runtime owns mutable device identity and sync-space state.
  /// Keep both families ordered so registration/reattest/logout cannot overlap
  /// a roster, transfer, or lifecycle mutation on the same handle.
  final SerialOperationQueue _syncOperationQueue = SerialOperationQueue();

  /// Trampolines retired by [clearHsiCallback] / [clearStreamCallback] but not
  /// yet closed.
  ///
  /// Closing a `NativeCallable` at clear time is a use-after-free. The runtime's
  /// `synheart_core_clear_hsi_callback` only calls `JoinHandle::abort()` on the
  /// tokio listener task; `abort()` requests cancellation and returns without
  /// joining, so a worker can still be inside the dispatch path when the FFI
  /// call returns. Closing the trampoline at that point produces
  ///
  ///     runtime_entry.cc: error: Callback invoked after it has been deleted.
  ///     Fatal signal 6 (SIGABRT) in tid NNN (tokio-rt-worker)
  ///
  /// with `synheart_core_set_hsi_callback::{closure}` as the innermost frame
  /// (observed on Android arm64, runtime v0.19.2, after a session ends and the
  /// subject re-key re-configures Core).
  ///
  /// So we hand the registration back to the runtime immediately but keep the
  /// trampoline alive, and only close it in [dispose] once `coreFree` has
  /// dropped the handle — and with it the embedded tokio runtime and its
  /// workers. After that nothing can reach the pointer.
  ///
  /// The cost is a handful of live trampolines per handle (one per
  /// re-configure, which is rare), all released on dispose. That is a trivial
  /// amount of memory next to a hard crash.
  final List<NativeCallable<Void Function(Pointer<Utf8>, Pointer<Void>)>>
  _retiredCallables =
      <NativeCallable<Void Function(Pointer<Utf8>, Pointer<Void>)>>[];

  /// Runs [body] on a background isolate — a native FFI call that
  /// dereferences the handle by address — and registers the in-flight future
  /// so [dispose] can await it before `coreFree` frees the handle. EVERY
  /// handle-dereferencing `Isolate.run` in this bridge MUST go through here,
  /// or a teardown that races an in-flight call frees the handle out from
  /// under the isolate (use-after-free across the FFI boundary).
  Future<T> _runFfi<T>(FutureOr<T> Function() body) {
    final f = Isolate.run(body);
    _inflightFfi.add(f);
    f.whenComplete(() => _inflightFfi.remove(f));
    return f;
  }

  /// Default `env_filter` when [initRuntimeLogging] is called with a null/empty filter.
  // static String defaultRuntimeLogEnvFilter = 'info,synheart_core_runtime=debug';
  static String defaultRuntimeLogEnvFilter = 'info';

  static bool _loggingInstalled = false;
  static NativeCallable<Void Function(Pointer<Utf8>, Pointer<Void>)>?
  _logCallable;
  static SynheartCoreFFI? _logFfi;

  /// True once logging installed via the crash-safe **buffered (pull-based)**
  /// path. When true, [_drainTimer] is pumping lines and no `NativeCallable`
  /// is registered — nothing can dangle across a Dart hot restart.
  static bool _bufferedMode = false;

  /// Periodic drain pump for buffered mode. Cancelled by
  /// [shutdownRuntimeLogging].
  static Timer? _drainTimer;

  /// How often buffered mode polls the runtime's ring buffer. ~4 Hz adds at
  /// most ~250 ms latency to diagnostic lines — an acceptable trade for
  /// removing the hot-restart crash class.
  static Duration bufferedDrainInterval = const Duration(milliseconds: 250);

  /// Initialize Runtime `tracing` once per process (call before [create] if you
  /// need a custom filter or sink). See the book: `book/src/abi/logging.md`.
  ///
  /// Prefers **buffered (pull-based) mode**: the runtime formats lines into an
  /// internal ring buffer and this bridge polls them on a [Timer.periodic], so
  /// no function pointer crosses FFI. This is the fix for the Flutter
  /// hot-restart crash (`Callback invoked after it has been deleted`) — the
  /// dying isolate can't invalidate a pointer the runtime never held.
  ///
  /// Falls back to the legacy push-callback path automatically when the
  /// running runtime is too old to export the buffered symbols, so a lagging
  /// vendored native lib still logs (it just keeps the old crash exposure on
  /// hot restart until the lib is updated).
  ///
  /// [onLine] receives each decoded line in either mode. Returns `0` on
  /// success, `1` if already initialized, negative on failure.
  static int initRuntimeLogging({
    SynheartCoreFFI? ffi,
    String? envFilter,
    void Function(String line)? onLine,
    bool preferBuffered = true,
  }) {
    if (_loggingInstalled) return 1;

    final lib = ffi ?? SynheartCoreFFI.load();
    if (lib == null) return -2;

    if (preferBuffered) {
      final rc = _initRuntimeLoggingBuffered(lib, envFilter, onLine);
      // null => buffered symbols unavailable on this runtime; fall through.
      if (rc != null) return rc;
      if (kDebugMode) {
        debugPrint(
          '[synheart] buffered logging unavailable on this runtime; '
          'falling back to callback mode (hot-restart crash exposure remains)',
        );
      }
    }
    return _initRuntimeLoggingCallback(lib, envFilter, onLine);
  }

  /// Buffered-mode init. Returns the runtime status code, or `null` when the
  /// runtime doesn't export the buffered symbols (caller should fall back).
  static int? _initRuntimeLoggingBuffered(
    SynheartCoreFFI lib,
    String? envFilter,
    void Function(String line)? onLine,
  ) {
    // Accessing these `late final` lookups throws if the symbol is absent
    // (older vendored .so). Probe them before committing to buffered mode.
    final int Function(Pointer<Utf8>) initBuffered;
    final Pointer<Utf8> Function() drain;
    try {
      initBuffered = lib.initLoggingBuffered;
      drain = lib.drainLogs;
    } catch (_) {
      return null; // symbols missing → signal fallback
    }

    final chosen = envFilter ?? defaultRuntimeLogEnvFilter;
    final filterArg = chosen.isEmpty ? nullptr : chosen.toNativeUtf8();
    try {
      final rc = initBuffered(filterArg);
      if (rc == 0 || rc == 1) {
        synheartRuntimeLogForwarder = onLine;
        _logFfi = lib;
        _bufferedMode = true;
        _loggingInstalled = true;
        _startDrainPump(lib, drain);
      }
      return rc;
    } catch (_) {
      return -3;
    } finally {
      if (filterArg != nullptr) {
        malloc.free(filterArg);
      }
    }
  }

  /// Legacy push-callback init (pre-buffered runtimes, or `preferBuffered:
  /// false`). Registers a [NativeCallable.listener] — the host MUST call
  /// [shutdownRuntimeLogging] before the isolate is destroyed.
  static int _initRuntimeLoggingCallback(
    SynheartCoreFFI lib,
    String? envFilter,
    void Function(String line)? onLine,
  ) {
    final chosen = envFilter ?? defaultRuntimeLogEnvFilter;
    final filterArg = chosen.isEmpty ? nullptr : chosen.toNativeUtf8();
    try {
      synheartRuntimeLogForwarder = onLine;
      _synheartRuntimeLogFree = lib.coreFreeString;
      _logCallable ??=
          NativeCallable<Void Function(Pointer<Utf8>, Pointer<Void>)>.listener(
            _synheartRuntimeLogTrampoline,
          );
      _logFfi = lib;
      final rc = lib.initLogging(
        filterArg,
        _logCallable!.nativeFunction,
        nullptr,
      );
      if (rc == 0 || rc == 1) {
        _loggingInstalled = true;
      }
      return rc;
    } catch (_) {
      return -3;
    } finally {
      if (filterArg != nullptr) {
        malloc.free(filterArg);
      }
    }
  }

  /// Start (or restart) the buffered-mode drain pump: poll the runtime ring,
  /// split the `\n`-joined blob, and forward each line.
  static void _startDrainPump(
    SynheartCoreFFI lib,
    Pointer<Utf8> Function() drain,
  ) {
    _drainTimer?.cancel();
    _drainTimer = Timer.periodic(bufferedDrainInterval, (_) {
      _drainOnce(lib, drain);
    });
  }

  /// Drain and forward all lines currently pending in the runtime ring.
  static void _drainOnce(SynheartCoreFFI lib, Pointer<Utf8> Function() drain) {
    Pointer<Utf8> ptr;
    try {
      ptr = drain();
    } catch (_) {
      return;
    }
    if (ptr == nullptr) return; // empty buffer — the normal idle case
    final blob = _readFfiStringAndFree(ptr, lib.coreFreeString);
    if (blob == null || blob.isEmpty) return;
    final custom = synheartRuntimeLogForwarder;
    for (final line in blob.split('\n')) {
      if (custom != null) {
        custom(line);
      } else if (kDebugMode) {
        debugPrint('[synheart] $line');
      }
    }
  }

  /// Tear down runtime log forwarding installed by [initRuntimeLogging].
  ///
  /// **Buffered mode (default):** cancels the drain pump after one final
  /// flush. Not required for correctness on hot restart — buffered mode is
  /// crash-safe because no `NativeCallable` is registered — but calling it on
  /// [AppLifecycleState.detached] stops the timer promptly on a clean exit.
  ///
  /// **Callback (legacy) mode:** REQUIRED before the Dart isolate that
  /// registered the [NativeCallable] is destroyed, so the runtime joins its
  /// worker before the trampoline is freed.
  ///
  /// Wire-up for Flutter apps:
  /// ```dart
  /// class _MyAppState extends State<MyApp> with WidgetsBindingObserver {
  /// @override
  /// void didChangeAppLifecycleState(AppLifecycleState state) {
  /// if (state == AppLifecycleState.detached) {
  /// CoreRuntimeBridge.shutdownRuntimeLogging();
  /// }
  /// }
  /// }
  /// ```
  ///
  /// Idempotent: safe to call when logging was never initialised, or
  /// twice in a row. Returns `0` = OK, `1` = was-not-initialised,
  /// `<0` = failure.
  static int shutdownRuntimeLogging() {
    final ffi = _logFfi;

    // Buffered mode: flush once more, then stop polling. There is no worker
    // thread or trampoline to join — cancelling the timer fully detaches us.
    if (_bufferedMode) {
      if (ffi != null) {
        try {
          _drainOnce(ffi, ffi.drainLogs);
        } catch (_) {
          /* best-effort final flush */
        }
      }
      _drainTimer?.cancel();
      _drainTimer = null;
      _bufferedMode = false;
      synheartRuntimeLogForwarder = null;
      _loggingInstalled = false;
      _logFfi = null;
      return 0;
    }

    var rc = 1;
    if (ffi != null) {
      try {
        rc = ffi.shutdownLogging();
      } catch (_) {
        rc = -3;
      }
    }

    // Close the Dart-side callable AFTER the runtime has stopped
    // forwarding events. The runtime's shutdown_logging joins the
    // worker thread, so by this point no thread can be in the middle
    // of calling _logCallable.nativeFunction.
    final callable = _logCallable;
    if (callable != null) {
      try {
        callable.close();
      } catch (_) {
        /* ignore */
      }
      _logCallable = null;
    }
    synheartRuntimeLogForwarder = null;
    _synheartRuntimeLogFree = null;
    _loggingInstalled = false;
    _logFfi = null;
    return rc;
  }

  /// Lines the runtime dropped due to ring overflow (buffered mode) or
  /// channel backpressure — a growing value means the drain pump or callback
  /// is falling behind. Returns `0` when logging isn't initialised or the
  /// runtime is too old to report it.
  static int runtimeDroppedLogLines() {
    final ffi = _logFfi;
    if (ffi == null) return 0;
    try {
      return ffi.droppedLogLines();
    } catch (_) {
      return 0;
    }
  }

  /// Why the most recent [create] or [createAsync] returned null: the
  /// runtime's structured error (`CONFIGURATION_INVALID`, `INVALID_ARGUMENT`,
  /// …), or null when it succeeded, the library did not load, or the runtime
  /// predates ABI 2.0.
  static SynheartNativeError? lastCreateError;

  /// Create a bridge from a config map. Returns null if the native
  /// library is unavailable or config is invalid.
  static CoreRuntimeBridge? create(Map<String, dynamic> config) {
    final ffi = SynheartCoreFFI.load();
    if (ffi == null) return null;
    final prepared = _prepareCoreConfig(config);
    return _wrapNewHandle(
      ffi,
      _coreNewAt(jsonEncode(prepared.config)),
      prepared,
    );
  }

  /// [create], with the native `synheart_core_new` call on a background
  /// isolate.
  ///
  /// Creating the runtime (store open + migrations, cloud connector, identity
  /// restore) is a blocking call of 0.5-1.5 s on a mid-range Android phone,
  /// and since Flutter 3.29 the Dart isolate shares the platform main thread -
  /// so the synchronous [create] froze rendering for that long. Only the
  /// handle creation moves off-thread: the returned bridge is wired (logging,
  /// and the caller's storage/crypto callbacks) on the calling isolate exactly
  /// as [create] does. Falls back to an on-thread create if the isolate cannot
  /// run.
  ///
  /// Not for time-critical creation: background isolates can queue behind
  /// other isolate work on some devices (measured on a Galaxy A23), so this can
  /// take much longer in wall-clock time than the synchronous call.
  static Future<CoreRuntimeBridge?> createAsync(
    Map<String, dynamic> config,
  ) async {
    final ffi = SynheartCoreFFI.load();
    if (ffi == null) return null;
    final prepared = _prepareCoreConfig(config);
    final json = jsonEncode(prepared.config);
    _CoreNewResult result;
    try {
      result = await Isolate.run(() => _coreNewAt(json));
    } catch (e) {
      SynheartLogger.log(
        '[Synheart FFI] background coreNew unavailable ($e); creating on the '
        'calling isolate',
        name: 'synheart.ffi',
      );
      result = _coreNewAt(json);
    }
    return _wrapNewHandle(ffi, result, prepared);
  }

  /// Config normalisation shared by [create] and [createAsync].
  static ({Map<String, dynamic> config, bool deviceAuthForcedOff})
  _prepareCoreConfig(Map<String, dynamic> config) {
    final runtimeConfig = Map<String, dynamic>.from(config);

    // Optional compatibility guard (off by default) for runtimes where
    // device-auth subject derivation is not yet aligned with engine validation.
    final forceDisableDeviceAuth =
        runtimeConfig['_compat_force_disable_device_auth'] == true;
    runtimeConfig.remove('_compat_force_disable_device_auth');

    final deviceAuth = runtimeConfig['device_auth'];
    var deviceAuthForcedOff = false;
    if (forceDisableDeviceAuth && deviceAuth is Map) {
      runtimeConfig['device_auth'] = <String, dynamic>{
        ...deviceAuth.map((k, v) => MapEntry(k.toString(), v)),
        'enabled': false,
      };
      runtimeConfig.remove('client_id');
      deviceAuthForcedOff = true;
    }

    // Compatibility shim for non-canonical subject IDs — applied ONLY when
    // device-auth is off. With device-auth ON the Rust runtime derives the
    // canonical subject from `client_id` at init (RFC-0008); prepending `sub_`
    // here would fight that derivation and pass a subject the runtime then
    // overrides, so we leave `subject_id` untouched and let the host read the
    // canonical value back via [runtimeSubjectId] after create().
    final effectiveDeviceAuth = runtimeConfig['device_auth'];
    final deviceAuthEnabled =
        effectiveDeviceAuth is Map && effectiveDeviceAuth['enabled'] == true;
    final rawSubjectId = runtimeConfig['subject_id'];
    if (!deviceAuthEnabled &&
        rawSubjectId is String &&
        rawSubjectId.isNotEmpty &&
        !rawSubjectId.startsWith('sub_')) {
      runtimeConfig['subject_id'] = 'sub_$rawSubjectId';
    }
    return (config: runtimeConfig, deviceAuthForcedOff: deviceAuthForcedOff);
  }

  /// Turns a `synheart_core_new` result into a bridge, or logs why it failed.
  static CoreRuntimeBridge? _wrapNewHandle(
    SynheartCoreFFI ffi,
    _CoreNewResult result,
    ({Map<String, dynamic> config, bool deviceAuthForcedOff}) prepared,
  ) {
    lastCreateError = result.address == 0 && result.errorMap != null
        ? SynheartNativeError.fromMap(result.errorMap!)
        : null;
    if (result.address == 0) {
      final reason = result.error;
      if (reason != null) {
        SynheartLogger.log(
          '[Synheart FFI] coreNew failed: $reason',
          name: 'synheart.ffi',
        );
      } else {
        // Older runtime build without the last-error symbol — fall back
        // to listing which Dart-side fields look empty so the operator
        // still has something to grep on. Avoids logging values
        // (some are sensitive).
        final emptyFields = <String>[];
        prepared.config.forEach((k, v) {
          if (v == null) {
            emptyFields.add('$k=null');
          } else if (v is String && v.isEmpty) {
            emptyFields.add('$k=""');
          }
        });
        SynheartLogger.log(
          '[Synheart FFI] coreNew returned nullptr (no last-error symbol). '
          'keys=${prepared.config.keys.toList()} empty=$emptyFields',
          name: 'synheart.ffi',
        );
      }
      return null;
    }
    // §1b: logging after core creation — avoids crash from async
    // NativeCallable.listener trampoline during synchronous coreNew.
    initRuntimeLogging(ffi: ffi);
    return CoreRuntimeBridge._(
      ffi,
      Pointer<Void>.fromAddress(result.address),
      deviceAuthTemporarilyDisabledForSubjectCompat:
          prepared.deviceAuthForcedOff,
    );
  }

  /// Whether the native library was loaded and the handle is valid.
  bool get isAvailable => !_disposed;

  /// True when this native build exports the full `synheart_core_sdk_*` device-auth ABI.
  bool get sdkDeviceAuthAvailable => !_disposed && _ffi.sdkFfi.isAvailable;

  /// Whether this runtime supports the v0.24 identity-preserving refresh verb.
  bool get sdkDeviceReattestAvailable =>
      !_disposed && _ffi.sdkFfi.reattestDevice != null;

  /// Whether this runtime supports the v0.24 destructive identity logout verb.
  bool get sdkDeviceLogoutAvailable => !_disposed && _ffi.sdkFfi.logout != null;

  /// Register host crypto callbacks (§2). Must be called before [sdkRegisterDevice] / proof APIs.
  ///
  /// [table] must point at a caller-owned [SynheartSdkCryptoCallbacks] populated with
  /// process-resolved native function pointers — the bridge takes ownership and frees
  /// it on [dispose] or on the next successful call.
  ///
  /// Returns `0` on success. On failure, frees the provided table.
  int setSdkCryptoCallbacks(Pointer<SynheartSdkCryptoCallbacks> table) {
    if (_disposed) return -1;
    if (!_ffi.sdkFfi.isAvailable) return -2;
    if (_sdkCryptoTable != null) {
      calloc.free(_sdkCryptoTable!);
      _sdkCryptoTable = null;
    }
    final rc = _ffi.sdkFfi.setCryptoCallbacksInvoke(_handle, table);
    if (rc != 0) {
      _noteFailure();
      calloc.free(table);
      return rc;
    }
    _sdkCryptoTable = table;
    return 0;
  }

  /// Register the host's P-256 key-agreement function for space sharing
  /// (`synheart_core_sdk_set_key_agreement_callback`, C ABI 4.3). Must follow
  /// [setSdkCryptoCallbacks], and be repeated each time those are set.
  ///
  /// Returns `0` on success, `-2` when the runtime predates the call, `-1`
  /// when the bridge is disposed, else the runtime's code.
  int setKeyAgreementCallback(
    Pointer<NativeFunction<SynheartKeyAgreementNative>> agree,
  ) {
    if (_disposed) return -1;
    final setter = _ffi.sdkFfi.setKeyAgreementCallback;
    if (setter == null) return -2;
    final rc = setter(_handle, agree);
    if (rc != 0) _noteFailure();
    return rc;
  }

  /// Attach host-provided secure-storage callbacks so the native core can
  /// persist state (consent tokens, device records, …) across app restarts.
  ///
  /// Resolves `synheart_native_secure_store` / `…_load` / `…_delete` from the
  /// process (iOS) or from `libsynheart_native_crypto.so` (Android) and hands
  /// the function pointers to `synheart_core_set_storage_callbacks`.
  ///
  /// Returns:
  /// - `0` on success,
  /// - `-1` if the runtime is disposed,
  /// - `-2` if `synheart_core_set_storage_callbacks` isn't exported by this
  /// core build,
  /// - `-3` if the native symbols are missing (no storage backend available),
  /// - any other non-zero value the core's FFI returned.
  int setStorageCallbacks() {
    if (_disposed) return -1;
    final setter = _ffi.sdkFfi.setStorageCallbacks;
    if (setter == null) return -2;
    final triple = PlatformNativeSdkStorageCallbacks.tryResolveTriple();
    if (triple == null) return -3;
    final rc = setter(_handle, triple.store, triple.load, triple.delete);
    return _checked(rc, failed: rc != 0);
  }

  /// §3 — device registration (attestation). [clientId] is the app user id for this session.
  /// Runs on a background isolate so the blocking FFI call doesn't ANR the UI thread.
  Future<Map<String, dynamic>?> sdkRegisterDevice(String clientId) {
    if (_ffi.sdkFfi.registerDevice == null) return Future.value(null);
    return _runBackgroundSyncEnvelope(
      _SyncFfiOperation.registerDevice,
      firstArg: clientId,
      throwOnWorkerFailure: true,
    );
  }

  /// Refresh the current device's attestation without changing its device ID.
  /// Runs off the UI isolate because the native v0.24 call is blocking.
  Future<Map<String, dynamic>?> sdkReattestDevice() {
    if (_ffi.sdkFfi.reattestDevice == null) return Future.value(null);
    return _runBackgroundSyncEnvelope(
      _SyncFfiOperation.reattestDevice,
      throwOnWorkerFailure: true,
    );
  }

  /// End the installed device identity and clear its native sync membership.
  /// The runtime defines logout as idempotent, but still returns an envelope so
  /// the allocation can be released consistently. The call is blocking in C.
  Future<Map<String, dynamic>?> sdkLogout() {
    if (_ffi.sdkFfi.logout == null) return Future.value(null);
    return _runBackgroundSyncEnvelope(
      _SyncFfiOperation.logoutDevice,
      throwOnWorkerFailure: true,
    );
  }

  /// §3 / §5 — JSON snapshot from `synheart_core_sdk_device_auth_status`.
  Map<String, dynamic>? sdkDeviceAuthStatus() {
    if (_disposed || _ffi.sdkFfi.deviceAuthStatus == null) return null;
    final out = _readOrNote(_ffi.sdkFfi.deviceAuthStatus!(_handle));
    if (out == null) return null;
    try {
      return jsonDecode(out) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  /// §4 — compact JWS value for `X-Synheart-Proof` (non-ingest APIs). Use uppercase [method].
  String? buildProofHeader(String method, String absoluteUrl) {
    if (_disposed || _ffi.sdkFfi.buildProofHeader == null) return null;
    final m = method.toNativeUtf8();
    final u = absoluteUrl.toNativeUtf8();
    try {
      return _readOrNote(
        _ffi.sdkFfi.buildProofHeader!(_handle, m.cast(), u.cast()),
      );
    } finally {
      malloc.free(m);
      malloc.free(u);
    }
  }

  /// Release the native handle. Must be called when done.
  ///
  /// Marks disposed FIRST (every Isolate.run FFI method early-returns on
  /// `_disposed`, and the check + `_runFfi` spawn happen with no `await`
  /// between them, so no new background call can start once this runs), then
  /// defers the
  /// actual `coreFree` until any IN-FLIGHT background-isolate calls finish —
  /// otherwise `coreFree` would free the handle while a background isolate is
  /// still dereferencing it (use-after-free).
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    clearStreamCallback();
    clearHsiCallback();
    final pending = _inflightFfi.toList();
    Future<void> freeWhenIdle() async {
      if (pending.isNotEmpty) {
        try {
          await Future.wait<Object?>(pending);
        } catch (_) {
          // A failed in-flight call still completed (no longer touching the
          // handle) — proceed to free.
        }
      }
      _ffi.coreFree(_handle);

      // Only now is it safe to free the trampolines. `coreFree` drops the
      // handle, which drops the embedded tokio runtime and joins its workers,
      // so no task can be part-way through a callback dispatch any more. Doing
      // this before `coreFree` is what crashed — see [_retiredCallables].
      for (final callable in _retiredCallables) {
        callable.close();
      }
      _retiredCallables.clear();

      if (_sdkCryptoTable != null) {
        calloc.free(_sdkCryptoTable!);
        _sdkCryptoTable = null;
      }
    }

    unawaited(freeWhenIdle());
  }

  // ── Session lifecycle ────────────────────────────────────────────────

  /// Start a session. Returns session JSON or null on error.
  Map<String, dynamic>? startSession() {
    return _callJson(() => _ffi.startSession(_handle));
  }

  /// Stop the current session. On failure, [lastError] describes it.
  bool stopSession() {
    final rc = _ffi.stopSession(_handle);
    return _checked(rc == 0, failed: rc != 0);
  }

  /// Get the current session as a map, or null.
  Map<String, dynamic>? currentSession() {
    return _callJson(() => _ffi.currentSession(_handle));
  }

  /// Whether a session is running.
  ///
  /// Guarded on [_disposed]: `Synheart.isSessionRunning` reads this from UI
  /// code, so a read racing teardown would otherwise dereference a freed
  /// handle across the FFI boundary.
  bool get isRunning => _disposed ? false : _ffi.isRunning(_handle) != 0;

  // ── Subject identity ─────────────────────────────────────────────────

  /// The runtime's canonical subject id (RFC-0008), or null when unavailable.
  /// Read this back after init to pick up a subject the runtime derived itself
  /// (e.g. from `client_id` when device-auth is on), so Dart-side state can be
  /// reconciled with the native source of truth.
  String? runtimeSubjectId() {
    if (_disposed) return null;
    try {
      return _readOrNote(_ffi.getSubjectId(_handle));
    } catch (_) {
      // Runtime build predates the symbol — degrade softly so subject sync
      // never breaks init; callers fall back to the configured subject.
      return null;
    }
  }

  /// Atomically rebind the runtime subject id, re-pointing consent
  /// (`cached_subject_id` + token slot) and the cloud connector (`user_id` +
  /// subject-scoped queue) without a full dispose/reinit. Returns `1` when a
  /// consent re-mint is required for the new subject, `0` when a valid token is
  /// already loaded, and `-1` on error (disposed handle or empty subject).
  int rebindSubjectId(String subjectId, {bool invalidateToken = true}) {
    if (_disposed) return -1;
    final s = subjectId.toNativeUtf8();
    try {
      final rc = _ffi.rebindSubjectId(
        _handle,
        s.cast(),
        invalidateToken ? 1 : 0,
      );
      return _checked(rc, failed: rc < 0);
    } catch (_) {
      // Runtime build predates the symbol — degrade softly.
      return -1;
    } finally {
      malloc.free(s);
    }
  }

  /// Create the engine pipeline without starting a background tick task.
  /// Used by the ingest buffer which handles ticking via ingestBatch.
  void ensurePipeline() => _ffi.ensurePipeline(_handle);

  // ── Sensor push ──────────────────────────────────────────────────────

  /// Push an RR interval with provider attribution.
  ///
  /// `provider` is forwarded to the engine for Tier-1 routing (only
  /// `'ble_hrm'` qualifies for the breathing detector's Tier-1 series
  /// today). The C-string is allocated and freed inside this call —
  /// the FFI layer copies it on the runtime side, no need to retain.
  void pushRr(int tsMs, double rrMs, {String provider = 'default_sensor'}) {
    final cstr = provider.toNativeUtf8();
    try {
      _ffi.pushRr(_handle, tsMs, rrMs, cstr, utcOffsetMinAt(tsMs));
    } finally {
      malloc.free(cstr);
    }
  }

  /// The device's offset from UTC, in minutes, in force at [tsMs] (epoch ms).
  ///
  /// Every sample push carries it (C ABI 4.0): the personal baselines file a
  /// sample under the local day this offset gives. It is taken at the
  /// sample's own time, not now, so samples on either side of a daylight-saving
  /// change land on the right local day. Clamped to the runtime's ±840, which
  /// every real zone satisfies; the runtime drops a sample beyond it.
  static int utcOffsetMinAt(int tsMs) {
    final m = DateTime.fromMillisecondsSinceEpoch(
      tsMs,
    ).timeZoneOffset.inMinutes;
    return m < -840 ? -840 : (m > 840 ? 840 : m);
  }

  /// Run [body] with [provider] as a native string, freed afterwards. A null
  /// provider passes NULL, which the runtime reads as `"default_sensor"`.
  static T _withProvider<T>(String? provider, T Function(Pointer<Utf8>) body) {
    if (provider == null) return body(nullptr);
    final cstr = provider.toNativeUtf8();
    try {
      return body(cstr);
    } finally {
      malloc.free(cstr);
    }
  }

  /// Push a batch of RR intervals that arrived together in one sensor
  /// notification (e.g. a BLE Heart Rate Measurement packet carrying several
  /// RR values under one arrival timestamp).
  ///
  /// [anchorTsMs] is that shared arrival timestamp; the runtime reconstructs a
  /// distinct per-beat timestamp for each interval (newest beat at the anchor,
  /// earlier beats back-dated) so no beat is lost. [order] states how [rrMs] is
  /// ordered: `0` = oldest-first (BLE HRM default), `1` = newest-first. Empty
  /// [rrMs] is a no-op. The array and provider C-string are allocated and freed
  /// inside this call; the runtime copies what it needs.
  void pushRrBatch(
    int anchorTsMs,
    List<double> rrMs, {
    int order = 0,
    String provider = 'default_sensor',
  }) {
    if (rrMs.isEmpty) return;
    final rrPtr = malloc<Double>(rrMs.length);
    final cstr = provider.toNativeUtf8();
    try {
      for (var i = 0; i < rrMs.length; i++) {
        rrPtr[i] = rrMs[i];
      }
      _ffi.pushRrBatch(
        _handle,
        anchorTsMs,
        rrPtr,
        rrMs.length,
        order,
        cstr,
        utcOffsetMinAt(anchorTsMs),
      );
    } finally {
      malloc.free(rrPtr);
      malloc.free(cstr);
    }
  }

  void pushHr(int tsMs, double bpm, {String? provider}) => _withProvider(
    provider,
    (p) => _ffi.pushHr(_handle, tsMs, bpm, p, utcOffsetMinAt(tsMs)),
  );

  // ── Breathing compliance ────────────────────────────────────────────
  // Tier-1 RR pushed via [pushRr] is auto-forwarded to the breathing
  // detector. These setters configure target/window/profile; [breathing
  // EvaluateJson] reads back the current verdict as JSON.

  void breathingSetTargetBpm(double bpm) =>
      _ffi.breathingSetTargetBpm(_handle, bpm);
  void breathingSetWindowSecs(int secs) =>
      _ffi.breathingSetWindowSecs(_handle, secs);
  void breathingSetPopulation(int profile) =>
      _ffi.breathingSetPopulation(_handle, profile);
  Map<String, dynamic>? breathingEvaluateJson() =>
      _callJson(() => _ffi.breathingEvaluate(_handle));
  void breathingReset() => _ffi.breathingReset(_handle);

  /// Advance the pipeline clock. Returns HSI JSON if a window completed.
  String? tick(int nowMs) => _readAndFree(_ffi.tick(_handle, nowMs));

  /// Push vendor-reported HRV metrics (Tier 2).
  /// Pass -1.0 for unavailable fields.
  void pushVendorHrv(
    int tsMs, {
    double rmssd = -1.0,
    double sdnn = -1.0,
    double stress = -1.0,
    double recovery = -1.0,
  }) => _ffi.pushVendorHrv(_handle, tsMs, rmssd, sdnn, stress, recovery);

  /// Push vendor vitals (SpO2, respiration) to lab windows.
  void pushVendorVitals(
    int tsMs, {
    double spo2 = -1.0,
    double respiration = -1.0,
  }) => _ffi.pushVendorVitals(_handle, tsMs, spo2, respiration);

  /// The runtime takes acceleration in g; the public API takes m/s².
  static const double _standardGravity = 9.80665;

  void pushAccel(int tsMs, double x, double y, double z, {String? provider}) =>
      _withProvider(
        provider,
        (p) => _ffi.pushAccel(
          _handle,
          tsMs,
          x / _standardGravity,
          y / _standardGravity,
          z / _standardGravity,
          p,
          utcOffsetMinAt(tsMs),
        ),
      );
  void pushWristAccel(
    int tsMs,
    double x,
    double y,
    double z, {
    String? provider,
  }) => _withProvider(
    provider,
    (p) => _ffi.pushWristAccel(
      _handle,
      tsMs,
      x / _standardGravity,
      y / _standardGravity,
      z / _standardGravity,
      p,
      utcOffsetMinAt(tsMs),
    ),
  );
  void pushWornAccel(
    int tsMs,
    double x,
    double y,
    double z,
    int placement, {
    String? provider,
  }) => _withProvider(
    provider,
    (p) => _ffi.pushWornAccel(
      _handle,
      tsMs,
      x / _standardGravity,
      y / _standardGravity,
      z / _standardGravity,
      placement,
      p,
      utcOffsetMinAt(tsMs),
    ),
  );
  void pushBehavior(int tsMs, int eventType, double value) =>
      _ffi.pushBehavior(_handle, tsMs, eventType, value);

  // ── Mobile host surface ─────────────────────────────────────────────
  //
  // Each of these degrades to a no-op when the vendored runtime predates the
  // symbol (see the optional lookups in `ffi_bindings.dart`). The return
  // values distinguish the two cases where it matters: `pushBehaviorEventJson`
  // and `srmRefreshWearableReference` return `null` for "not available in this
  // runtime" and an int status otherwise, so a caller can tell an unavailable
  // ABI from a rejected call.

  /// Whether the loaded runtime can take rich behavior events at all.
  ///
  /// Probe this once and pick a path, rather than inferring it from a `null`
  /// return after the fact. A host that aggregates keystrokes into windowed
  /// `Typing` summaries needs to know *before* it starts buffering whether the
  /// summary will land: discovering it ten seconds later leaves a window's
  /// worth of keystrokes with no path to the engine, and re-sending them
  /// through the legacy call would double-count everything already summarized.
  bool get supportsRichBehaviorEvents => _ffi.pushBehaviorEvent != null;

  /// Which of the mobile-host ABI calls the *loaded* runtime actually exports.
  ///
  /// The vendored `.so` / xcframework a host ships is a pinned artifact, not
  /// this source tree, so a binding being present here says nothing about
  /// whether the call does anything on the device in front of you. Every entry
  /// below degrades to a no-op (or a `null` return) when false.
  ///
  /// Keys are the Dart-facing names, not the C symbols, so a host can drive a
  /// capability table off this map without hard-coding `synheart_core_…`
  /// strings. Reading it resolves each optional lookup, so it doubles as the
  /// audit `runtimeDiagnostics(probeAll: true)` performs.
  Map<String, bool> get mobileHostAbiSupport => <String, bool>{
    'pushBehaviorEvent': _ffi.pushBehaviorEvent != null,
    'pushContextEvent': _ffi.pushContextEvent != null,
    'pushSpeed': _ffi.pushSpeed != null,
    'setAccelPlacement': _ffi.setAccelPlacement != null,
    'declareRestWindow': _ffi.declareRestWindow != null,
    'tickAll': _ffi.tickAll != null,
    'flushPending': _ffi.flushPending != null,
    'exportSessionState': _ffi.exportSessionState != null,
    'loadSessionState': _ffi.loadSessionState != null,
    'configId': _ffi.configId != null,
    'lastHsv': _ffi.lastHsv != null,
    'attachStrainScoreJson': _ffi.attachStrainScoreJson != null,
    'attachClosedDayStrainJson': _ffi.attachClosedDayStrainJson != null,
    'setInputCapture': _ffi.setInputCapture != null,
    'setCallActive': _ffi.setCallActive != null,
    'pushInputsJson': _ffi.pushInputsJson != null,
    'srmRefreshWearableReference': _ffi.srmRefreshWearableReference != null,
    'srmSetDayType': _ffi.srmSetDayType != null,
    'exportBaselineSnapshot': _ffi.exportBaselineSnapshot != null,
    'loadBaselineSnapshot': _ffi.loadBaselineSnapshot != null,
    'dailyBaselineRefsJson': _ffi.dailyBaselineRefsJson != null,
    'dailySleepBaselinesJson': _ffi.dailySleepBaselinesJson != null,
    'attachRecoveryScoreJson': _ffi.attachRecoveryScoreJson != null,
    'attachReadinessScoreJson': _ffi.attachReadinessScoreJson != null,
  };

  /// Push one rich behavior event as JSON. Returns the runtime's status
  /// (`0` = accepted), or `null` when the runtime does not export the symbol.
  ///
  /// Prefer the typed `BehaviorEventInput` wrapper on the facade — the `kind`
  /// string is a closed set and an unrecognised one is dropped silently.
  int? pushBehaviorEventJson(String eventJson) {
    final fn = _ffi.pushBehaviorEvent;
    if (fn == null) return null;
    return _withCString(eventJson, (p) {
      final rc = fn(_handle, p);
      return _checked(rc, failed: rc != 0);
    });
  }

  /// Push a foreground-app context event as JSON. Returns `0` on acceptance,
  /// or `null` when the symbol is absent.
  ///
  /// Two separate things must be true for this to do anything: the runtime
  /// must be recent enough to export the symbol **and** must have been built
  /// with the `app-context` cargo feature. Without the feature the symbol is
  /// compiled as an inert stub that always returns `1`, so a non-zero result
  /// here is far more likely to mean "this build has no context layer" than
  /// "your JSON was wrong".
  ///
  /// Send the app *category*, never a context label: the engine derives the
  /// 12-class `ContextLabel` itself, and two-letter app codes collide with
  /// live label codes (`BR` is `BreakRecovery`, not "browsing/reading").
  int? pushContextEventJson(String eventJson) {
    final fn = _ffi.pushContextEvent;
    if (fn == null) return null;
    return _withCString(eventJson, (p) {
      final rc = fn(_handle, p);
      return _checked(rc, failed: rc != 0);
    });
  }

  /// Push a GPS-derived ground speed sample in **m/s**.
  ///
  /// The high-confidence input for `locomotion_state`; without it that axis
  /// runs permanently on its low-confidence accel-only fallback. Speed is the
  /// one wholly ungated channel — drained by window range and reduced to a
  /// median — so out-of-order GPS is never dropped.
  void pushSpeed(int tsMs, double speedMps) =>
      _ffi.pushSpeed?.call(_handle, tsMs, speedMps);

  /// Declare where the accelerometer sits. See `AccelPlacement`.
  void setAccelPlacement(int placementCode) =>
      _ffi.setAccelPlacement?.call(_handle, placementCode);

  /// Declare that the window containing [tsMs] is a rest window.
  ///
  /// Without this Focus is never zeroed on a break and Capacity never takes
  /// the recovery path, so break windows score as engaged.
  ///
  /// Three semantics bite in this order:
  ///
  /// * [tsMs] is epoch ms on the same clock as every `push_*`, and the
  ///   declaration lands on the window whose bounds **contain** it — not on
  ///   whichever window emerges next. Those differ whenever a lateness budget
  ///   is deferring emission.
  /// * It is **one-shot** by design. A sticky flag a host forgot to clear
  ///   would pin Focus at exactly `0.0`, stop Capacity depleting and freeze
  ///   Mental Fatigue's engaged clock for the rest of the session, silently.
  ///   Call it once per rest *window*, not once when a break begins.
  /// * A declaration whose window has already been emitted is discarded, not
  ///   carried forward.
  void declareRestWindow(int tsMs) =>
      _ffi.declareRestWindow?.call(_handle, tsMs);

  /// Drain **every** completed window, oldest first, as a JSON array.
  ///
  /// Prefer this to [tick] after any gap: `tick` polls one window and
  /// `tick_all` drains them all, so a 40 s background gap does not silently
  /// skip the windows it spanned.
  ///
  /// Returns `null` when the runtime does not export the symbol — callers
  /// should fall back to [tick] in that case rather than assuming no windows.
  String? tickAll(int nowMs) {
    final fn = _ffi.tickAll;
    if (fn == null) return null;
    return _readAndFree(fn(_handle, nowMs));
  }

  /// Emit every window still held by the lateness budget, as a JSON array in
  /// the same shape [tickAll] returns.
  ///
  /// Call on backgrounding and at session end, or up to one budget's worth of
  /// windows is stranded forever. Safe to call routinely — with nothing
  /// pending it returns `[]`.
  String? flushPending(int nowMs) {
    final fn = _ffi.flushPending;
    if (fn == null) return null;
    return _readAndFree(fn(_handle, nowMs));
  }

  /// Score today's accumulated Strain and queue it onto the next HSI frame.
  ///
  /// Returns the score JSON, `null` when the symbol is absent, and also `null`
  /// when the day has no scorable component yet — nothing was accumulated, so
  /// there is nothing to attach. That second case is normal, not an error.
  ///
  /// The engine closes each local day itself at the first input of the next
  /// (C ABI 4.0), so this must run before the person's local midnight, from a
  /// running session. After midnight use [attachClosedDayStrainJson], which
  /// scores the day that just closed.
  ///
  /// Takes no input: the engine accumulated Strain's inputs itself over the
  /// day (heart-rate load, workout events), and asking the host to supply them
  /// would invite a second, disagreeing copy of numbers the engine already
  /// holds.
  String? attachStrainScoreJson() {
    final fn = _ffi.attachStrainScoreJson;
    if (fn == null) return null;
    return _readOrNote(fn(_handle));
  }

  /// Score the local day the engine closed last and queue it onto the next
  /// frame: `{local_date, start_ms, end_ms, strain}`. Call once a day after
  /// local midnight, once that day's vendor dailies (steps, active minutes)
  /// are pushed. Null before any day has closed, when the closed day has
  /// nothing to score, or when the call is absent.
  String? attachClosedDayStrainJson() {
    final fn = _ffi.attachClosedDayStrainJson;
    if (fn == null) return null;
    return _readOrNote(fn(_handle));
  }

  String? exportSessionState() {
    final fn = _ffi.exportSessionState;
    if (fn == null) return null;
    return _readOrNote(fn(_handle));
  }

  /// Restore a previously exported session state.
  ///
  /// **Must run before the first tick.** Window 1 writes each head's state
  /// slot, so a later restore is overwritten by a cold window — and by then
  /// the context baseline has already counted one window against the wrong
  /// history. Returns `0` on success, `null` when the symbol is absent.
  int? loadSessionState(String json) {
    final fn = _ffi.loadSessionState;
    if (fn == null) return null;
    return _withCString(json, (p) {
      final rc = fn(_handle, p);
      return _checked(rc, failed: rc != 0);
    });
  }

  /// The comparability key for anything you cache.
  ///
  /// Changes whenever anything value-affecting changes, including the
  /// `sensing` and `mask_profile` declarations. Persist it beside any cached
  /// score: a score computed under a different `config_id` is not comparable
  /// to a new one. Opaque — compare for equality, never parse.
  String? configId() {
    final fn = _ffi.configId;
    if (fn == null) return null;
    return _readOrNote(fn(_handle));
  }

  /// The most recent human-state vector as JSON, or `null` before the first
  /// window has closed (a normal early-session state, not an error).
  ///
  /// Episodic suppression is applied at the source, so on an episodic host
  /// neither this nor the HSI frame shows `capacity` or `mental_fatigue`.
  String? lastHsv() {
    final fn = _ffi.lastHsv;
    if (fn == null) return null;
    return _readAndFree(fn(_handle));
  }

  // ── Personalization task / workout APIs ─────────────────────────────
  // Discriminants match the engine FFI contract — see
  // synheart-engine personalization API.

  /// Set the active task type. `0=Unknown, 1=Focus, 2=Recovery,
  /// 3=Movement, 4=Conversation`. Prefer the typed [TaskType] enum on
  /// `SynheartCore` over calling this with raw integers.
  void setTaskType(int taskKind) => _ffi.setTaskType(_handle, taskKind);

  /// Push a workout/exercise event with optional vendor scalars.
  /// Workout-kind discriminants: `0=Unknown, 1=Cardio, 2=Strength,
  /// 3=Hiit, 4=LowIntensity, 5=Sport`. Pass `-1.0` for missing vendor
  /// scalars.
  void pushWorkoutEvent(
    int startMs,
    int endMs, {
    int workoutKind = 0,
    double vendorStrain = -1.0,
    double vendorRecovery = -1.0,
  }) => _ffi.pushWorkoutEvent(
    _handle,
    startMs,
    endMs,
    workoutKind,
    vendorStrain,
    vendorRecovery,
  );

  /// Currently active task type discriminant.
  int currentTaskType() => _ffi.currentTaskType(_handle);

  /// Currently active workout kind discriminant.
  int currentWorkoutKind() => _ffi.currentWorkoutKind(_handle);

  /// Set the active focus-kind sub-classification. No effect outside
  /// an active `Focus` task. See [FocusKind] for discriminants.
  void setFocusKind(int focusKind) => _ffi.setFocusKind(_handle, focusKind);

  /// Currently active focus kind discriminant.
  int currentFocusKind() => _ffi.currentFocusKind(_handle);

  /// Last `PersonalizationContext` as JSON. Returns `null` before the
  /// first window has completed. Schema mirrors the Synheart Runtime's
  /// `PersonalizationContext` JSON-serialized form.
  String? personalizationContextJson() =>
      _readOrNote(_ffi.personalizationContextJson(_handle));

  /// Write one local date's value of a daily [metric] into the personal
  /// baselines, from [provider] (`"apple_health"`, `"whoop"`, …).
  ///
  /// [metric] is one of the runtime's names: `sleep.duration_s`,
  /// `sleep.midpoint_h`, `cardiac.overnight_rmssd_ms`,
  /// `cardiac.overnight_sdnn_ms`, `cardiac.resting_hr_bpm`,
  /// `vendor.recovery_frac`, `sleep.deep_min`, `sleep.rem_min`,
  /// `vendor.strain_frac`, `motion.steps_count`, `cardiac.hrr_load_au`,
  /// `cardiac.overnight_hr_sd_bpm` (the unit is in the name). The date is the
  /// calendar date in the person's time zone; a night belongs to the date the
  /// person woke on. [vendorSummary] is true for a provider's daily summary,
  /// false for a value computed from raw samples. Writing a date again
  /// replaces it.
  ///
  /// Returns `0`; `1004` for an unknown metric or a date that does not exist;
  /// `5002` for a value outside the metric's plausible bounds or a stream the
  /// person has not permitted (not stored); `-1` with no running pipeline.
  int srmPushWearableDaily({
    required String provider,
    required String metric,
    required int year,
    required int month,
    required int day,
    required double value,
    bool vendorSummary = true,
  }) {
    final rc = _withProvider(
      provider,
      (pp) => _withCString(
        metric,
        (mp) => _ffi.srmPushWearableDaily(
          _handle,
          pp,
          mp,
          year,
          month,
          day,
          value,
          vendorSummary ? 1 : 0,
        ),
      ),
    );
    return _checked(rc, failed: rc != 0);
  }

  /// Rebuild the wearable reference from the daily values of the local dates
  /// **before** [year]-[month]-[day], so a day never sits in its own baseline.
  /// Call once a day after the day's values are pushed, with the date after
  /// the last complete one. Returns `0`, `1004` (no such date), `1002` (the
  /// engine was busy), `-1` (no pipeline), or `null` when the runtime does not
  /// export the call.
  int? srmRefreshWearableReference(int year, int month, int day) {
    final fn = _ffi.srmRefreshWearableReference;
    if (fn == null) return null;
    final rc = fn(_handle, year, month, day);
    return _checked(rc, failed: rc != 0);
  }

  /// Declare what kind of day [year]-[month]-[day] is, so the personal
  /// baselines key behaviour by day type: `0` workday, `1` free day, `2`
  /// leave, `3` sick, `4` travel, `5` on-call. Sick, leave and travel days
  /// teach a separate side reference. Returns `0`, `1004`, `-1`, or `null`
  /// when the runtime does not export the call.
  int? srmSetDayType(int year, int month, int day, int dayType) {
    final fn = _ffi.srmSetDayType;
    if (fn == null) return null;
    final rc = fn(_handle, year, month, day, dayType);
    return _checked(rc, failed: rc != 0);
  }

  /// Which windows taught the personal baselines on [year]-[month]-[day], as
  /// a JSON array of `{device, windows, digest}`. Null without a pipeline,
  /// for a date that does not exist, or when the call is absent.
  String? baselineWindowDigestJson(int year, int month, int day) {
    final fn = _ffi.baselineWindowDigestJson;
    if (fn == null) return null;
    return _readOrNote(fn(_handle, year, month, day));
  }

  void pushSleepStages(String json) {
    _withCString(json, (p) => _ffi.pushSleepStages(_handle, p));
  }

  /// Batch ingest. Returns HSI JSON if a window completed.
  String? ingestBatch(String batchJson, int nowMs) {
    return _withCString(batchJson, (p) {
      return _readAndFree(_ffi.ingestBatch(_handle, p, nowMs));
    });
  }

  // ── Batch nightly sleep score ──────────────────────────────────────
  //
  // All methods here marshal UTF-8 and free the returned native strings.
  // See the Synheart Runtime sleep-score integration spec for
  // input/output JSON shapes.

  /// Compute a nightly sleep score (stateless).
  ///
  /// [inputJson] must match `synheart_sleep_score::SleepScoreInput`.
  /// Returns the serialized `SleepScoreResult` or `null` on parse error.
  String? sleepScoreComputeJson(String inputJson) {
    return _withCString(inputJson, (p) {
      return _readOrNote(_ffi.sleepScoreComputeJson(_handle, p));
    });
  }

  /// Same as [sleepScoreComputeJson] but with a caller-supplied
  /// correlation ID attached to tracing events.
  String? sleepScoreComputeJsonTraced(String inputJson, String correlationId) {
    return _withCString(inputJson, (p) {
      return _withCString(correlationId, (cid) {
        return _readOrNote(_ffi.sleepScoreComputeJsonTraced(_handle, p, cid));
      });
    });
  }

  /// Compute a daily Recovery Score (stateless).
  ///
  /// [inputJson] must match `synheart_recovery_score::RecoveryScoreInput`.
  /// Returns the serialized `RecoveryScoreResult` JSON, the literal
  /// string `"null"` when the input had no overnight HR/HRV (sleep-only
  /// recovery is forbidden by design), or `null` on parse failure.
  String? recoveryScoreComputeJson(String inputJson) {
    return _withCString(inputJson, (p) {
      return _readOrNote(_ffi.recoveryScoreComputeJson(_handle, p));
    });
  }

  /// Same as [recoveryScoreComputeJson] but with a caller-supplied
  /// correlation ID attached to tracing events.
  String? recoveryScoreComputeJsonTraced(
    String inputJson,
    String correlationId,
  ) {
    return _withCString(inputJson, (p) {
      return _withCString(correlationId, (cid) {
        return _readOrNote(
          _ffi.recoveryScoreComputeJsonTraced(_handle, p, cid),
        );
      });
    });
  }

  /// Compute a daily Readiness Score.
  ///
  /// [inputJson] must match `synheart_readiness_score::ReadinessScoreInput`.
  /// Returns the serialized `ReadinessScoreResult` JSON, or `null` on
  /// parse failure / runtime not ready.
  String? readinessScoreComputeJson(String inputJson) {
    return _withCString(inputJson, (p) {
      return _readOrNote(_ffi.readinessScoreComputeJson(_handle, p));
    });
  }

  /// Same as [readinessScoreComputeJson] but with a caller-supplied
  /// correlation ID attached to tracing events.
  String? readinessScoreComputeJsonTraced(
    String inputJson,
    String correlationId,
  ) {
    return _withCString(inputJson, (p) {
      return _withCString(correlationId, (cid) {
        return _readOrNote(
          _ffi.readinessScoreComputeJsonTraced(_handle, p, cid),
        );
      });
    });
  }

  /// Whether the runtime can queue a Recovery Score onto the next HSI.
  bool get attachRecoveryScoreJsonAvailable =>
      _ffi.attachRecoveryScoreJson != null;

  /// Whether the runtime can queue a Readiness Score onto the next HSI.
  bool get attachReadinessScoreJsonAvailable =>
      _ffi.attachReadinessScoreJson != null;

  /// Compute a daily Recovery Score from [inputJson] and queue it to ride the
  /// next emitted HSI as the `recovery` reading, which is how it reaches the
  /// cloud. Returns the `RecoveryScoreResult` JSON, the same value
  /// [recoveryScoreComputeJson] returns.
  ///
  /// Null when the runtime lacks the symbol (check
  /// [attachRecoveryScoreJsonAvailable]), when the input does not parse, or
  /// when the night has no overnight HR/HRV and the score abstains. An
  /// abstention leaves no native error behind; a parse failure does.
  ///
  /// Distinct from [attachRecoveryScoreToday], which only feeds
  /// personalization. A host that wants both calls both.
  String? attachRecoveryScoreJson(String inputJson) {
    final fn = _ffi.attachRecoveryScoreJson;
    if (fn == null) return null;
    return _withCString(inputJson, (p) => _readOrNote(fn(_handle, p)));
  }

  /// Compute a daily Readiness Score from [inputJson] and queue it to ride
  /// the next emitted HSI as the `readiness` reading. Returns the
  /// `ReadinessScoreResult` JSON, or null when the runtime lacks the symbol
  /// (check [attachReadinessScoreJsonAvailable]) or the input does not parse.
  String? attachReadinessScoreJson(String inputJson) {
    final fn = _ffi.attachReadinessScoreJson;
    if (fn == null) return null;
    return _withCString(inputJson, (p) => _readOrNote(fn(_handle, p)));
  }

  /// Queue a batch `SleepScoreResult` JSON to ride the next HSI and
  /// feed the Path-B rolling median. Returns `0` on success.
  int attachSleepScoreJson(String resultJson) {
    return _withCString(resultJson, (p) {
          final rc = _ffi.attachSleepScoreJson(_handle, p);
          return _checked(rc, failed: rc != 0);
        }) ??
        -1;
  }

  /// Attach today's daily Recovery Score (`0.=100`).
  /// Sticky across windows until cleared or
  /// replaced. Returns `0` on success.
  int attachRecoveryScoreToday(int score) {
    final clamped = score < 0 ? 0 : (score > 255 ? 255 : score);
    final rc = _ffi.attachRecoveryScoreToday(_handle, clamped);
    return _checked(rc, failed: rc != 0);
  }

  /// Drop today's Recovery Score so personalization Stage 2 reverts to
  /// the per-component composite. Returns `0` on success.
  int clearRecoveryScoreToday() {
    final rc = _ffi.clearRecoveryScoreToday(_handle);
    return _checked(rc, failed: rc != 0);
  }

  /// Get the last **live-head** `SleepScore` JSON
  /// (`rulepack://sleep_autonomic_v1`). Null if no window has completed.
  String? lastSleepScoreJson() => _readOrNote(_ffi.lastSleepScoreJson(_handle));

  /// Get the current wearable reference, including Path-B
  /// `recent_sleep_score_median`. Null if no reference is set.
  String? wearableReferenceJson() =>
      _readOrNote(_ffi.wearableReferenceJson(_handle));

  // ── Typed sleep-score bridge API ───────────────────────────────────

  /// Typed form of [sleepScoreComputeJson]. Returns `null` if the engine
  /// rejected the input or the JSON couldn't be parsed.
  SleepScoreResult? computeSleepScore(SleepScoreInput input) {
    final json = sleepScoreComputeJson(input.toJsonString());
    if (json == null) return null;
    try {
      return SleepScoreResult.fromJsonString(json);
    } catch (_) {
      return null;
    }
  }

  /// Typed form of [sleepScoreComputeJsonTraced].
  SleepScoreResult? computeSleepScoreTraced(
    SleepScoreInput input,
    String correlationId,
  ) {
    final json = sleepScoreComputeJsonTraced(
      input.toJsonString(),
      correlationId,
    );
    if (json == null) return null;
    try {
      return SleepScoreResult.fromJsonString(json);
    } catch (_) {
      return null;
    }
  }

  /// Typed form of [attachSleepScoreJson] — serializes the result
  /// internally. [wakeCalendarDate] is the night's local wake date in days
  /// since 1970-01-01; the runtime queues the night for upload under it and
  /// does not queue a night without one. Returns 0 on success.
  int attachSleepScore(SleepScoreResult result, {int? wakeCalendarDate}) =>
      attachSleepScoreJson(
        sleepScoreAttachJson(result, wakeCalendarDate: wakeCalendarDate),
      );

  /// The JSON [attachSleepScore] sends: the runtime's `SleepScoreResult`
  /// wire format, plus `wake_calendar_date` when given.
  @visibleForTesting
  static String sleepScoreAttachJson(
    SleepScoreResult result, {
    int? wakeCalendarDate,
  }) => jsonEncode({
    'score': result.score,
    'score_normalized': result.scoreNormalized,
    'confidence': result.confidence,
    'path': result.path.wire,
    'mode': result.mode.wire,
    'components': {
      'duration': result.components.duration,
      'quality': result.components.quality,
      'continuity': result.components.continuity,
      'consistency': result.components.consistency,
      'personalization': result.components.personalization,
      'vendor_score': result.components.vendorScore,
      'proxy_hr': result.components.proxyHr,
    },
    'adjustments': {
      'debt_penalty': result.adjustments.debtPenalty,
      'hr_adjustment': result.adjustments.hrAdjustment,
    },
    'effective_weights': {
      'duration': result.effectiveWeights.duration,
      'quality': result.effectiveWeights.quality,
      'continuity': result.effectiveWeights.continuity,
      'consistency': result.effectiveWeights.consistency,
      'personalization': result.effectiveWeights.personalization,
    },
    'reason': result.reason?.wire,
    'prior_night_count': result.priorNightCount,
    'pipeline_version': result.pipelineVersion,
    'model_id': result.modelId,
    'constants_hash': result.constantsHash,
    'wake_calendar_date': ?wakeCalendarDate,
  });

  /// Typed form of [lastSleepScoreJson] — returns the live-head
  /// SleepScore as raw JSON (path/mode/components/tier/baseline).
  /// The live-head and batch shapes differ; use [computeSleepScore]
  /// for the batch form.
  String? lastSleepScoreRawJson() => lastSleepScoreJson();

  /// Typed form of [wearableReferenceJson] — returns just the Path-B
  /// fields callers usually need (`status`, `recent_sleep_score_median`).
  /// For the full reference, parse the raw JSON yourself.
  WearableReferenceView? wearableReference() {
    final json = wearableReferenceJson();
    if (json == null) return null;
    try {
      return WearableReferenceView.fromJsonString(json);
    } catch (_) {
      return null;
    }
  }

  // ── Consent ──────────────────────────────────────────────────────────

  Future<bool> grantConsent(String type) => _consentMutate(type, grant: true);

  Future<bool> revokeConsent(String type) => _consentMutate(type, grant: false);

  /// Grant or revoke a single consent type. The FFI persists the change and
  /// re-issues/syncs the consent token, which blocks on network I/O — calling
  /// it on the UI isolate froze the main thread and ANR'd (observed stack:
  /// main tid=1 Native … synheart_core_revoke_consent). Run it on a background
  /// isolate, mirroring [sdkRegisterDevice] / [consentSubmitForm]. Callers that
  /// mutate several channels must await these SEQUENTIALLY (not concurrently)
  /// so two mutations never race on the shared native handle.
  Future<bool> _consentMutate(String type, {required bool grant}) async {
    if (_disposed) return false;
    final handleAddr = _handle.address;
    final (ok, err) = await _runFfi<(bool, Map<String, dynamic>?)>(() {
      final ffi = SynheartCoreFFI.load();
      if (ffi == null) return (false, null);
      final handle = Pointer<Void>.fromAddress(handleAddr);
      final p = type.toNativeUtf8();
      try {
        final rc = grant
            ? ffi.grantConsent(handle, p.cast())
            : ffi.revokeConsent(handle, p.cast());
        return (rc == 0, rc == 0 ? null : readNativeLastErrorMap(ffi));
      } catch (_) {
        return (false, null);
      } finally {
        malloc.free(p);
      }
    });
    _noteWorkerError(err);
    return ok;
  }

  bool hasConsent(String type) {
    return _withCString(type, (p) => _ffi.hasConsent(_handle, p) != 0);
  }

  /// The runtime's decision for one consent channel (`biosignals.vitals`,
  /// `phone_context.device_motion`, ...): what an ingest push on it gets right
  /// now. Null when the loaded runtime predates the call.
  bool? allowsChannel(String channel) {
    final fn = _ffi.allowsChannel;
    if (fn == null) return null;
    return _withCString(channel, (p) => fn(_handle, p) != 0);
  }

  Map<String, dynamic>? currentConsent() {
    return _callJson(() => _ffi.currentConsent(_handle));
  }

  /// What the app's HSM Schema needs from the person; null on a runtime that
  /// does not export it.
  Map<String, dynamic>? hsmSchemaConsent() {
    final fn = _ffi.hsmSchemaConsent;
    if (fn == null) return null;
    return _callJson(() => fn(_handle));
  }

  bool consentConfigureCloud(String baseUrl, String appId) {
    final pBase = baseUrl.toNativeUtf8();
    final pApp = appId.toNativeUtf8();
    try {
      final rc = _ffi.consentConfigureCloud(_handle, pBase.cast(), pApp.cast());
      return _checked(rc == 0, failed: rc != 0);
    } finally {
      malloc.free(pBase);
      malloc.free(pApp);
    }
  }

  Map<String, dynamic>? consentGetEditableForm() {
    return _callJson(() => _ffi.consentGetEditableForm(_handle));
  }

  Future<Map<String, dynamic>?> consentSubmitForm({
    required String deviceId,
    required String platform,
    String? userId,
    required Map<String, dynamic> formJson,
  }) async {
    if (_disposed) return null;
    final handleAddr = _handle.address;
    final payload = jsonEncode(formJson);
    final (
      result,
      err,
    ) = await _runFfi<(Map<String, dynamic>?, Map<String, dynamic>?)>(() {
      final ffi = SynheartCoreFFI.load();
      if (ffi == null) return (null, null);
      final handle = Pointer<Void>.fromAddress(handleAddr);
      final pDevice = deviceId.toNativeUtf8();
      final pPlatform = platform.toNativeUtf8();
      final pUser = userId != null ? userId.toNativeUtf8() : nullptr;
      final pForm = payload.toNativeUtf8();
      try {
        final ptr = ffi.consentSubmitForm(
          handle,
          pDevice.cast(),
          pPlatform.cast(),
          pUser.cast(),
          pForm.cast(),
        );
        if (ptr == nullptr) return (null, readNativeLastErrorMap(ffi));
        final raw = ptr.toDartString();
        ffi.coreFreeString(ptr);
        return (jsonDecode(raw) as Map<String, dynamic>, null);
      } catch (_) {
        return (null, null);
      } finally {
        malloc.free(pDevice);
        malloc.free(pPlatform);
        if (pUser != nullptr) malloc.free(pUser);
        malloc.free(pForm);
      }
    });
    _noteWorkerError(err);
    return result;
  }

  /// Persist a durable study-consent record via the consent service. [payload]
  /// carries the record body (`consent_document_version`, optional `study_id` /
  /// `consent_document_hash` / `affirmations` / `signature`, `signed_at`, …).
  /// Returns the created record's `{id, created_at}` on success, or null when
  /// the native runtime (or this symbol) is unavailable.
  Future<Map<String, dynamic>?> recordStudyConsent(
    Map<String, dynamic> payload,
  ) async {
    if (_disposed) return null;
    final handleAddr = _handle.address;
    final encoded = jsonEncode(payload);
    final (
      result,
      err,
    ) = await _runFfi<(Map<String, dynamic>?, Map<String, dynamic>?)>(() {
      final ffi = SynheartCoreFFI.load();
      if (ffi == null) return (null, null);
      final recordFn = ffi.recordStudyConsent;
      // Older native libs lack this symbol; degrade gracefully.
      if (recordFn == null) return (null, null);
      final handle = Pointer<Void>.fromAddress(handleAddr);
      final pPayload = encoded.toNativeUtf8();
      try {
        final ptr = recordFn(handle, pPayload.cast());
        if (ptr == nullptr) return (null, readNativeLastErrorMap(ffi));
        final raw = ptr.toDartString();
        ffi.coreFreeString(ptr);
        return (jsonDecode(raw) as Map<String, dynamic>, null);
      } catch (_) {
        return (null, null);
      } finally {
        malloc.free(pPayload);
      }
    });
    _noteWorkerError(err);
    return result;
  }

  /// Redeem a research-study access + study code, or (when [validateOnly])
  /// preview the pair without redeeming. Returns the runtime's JSON response.
  Future<Map<String, dynamic>?> enrolResearchStudy({
    required String accessCode,
    required String studyCode,
    bool validateOnly = false,
  }) async {
    if (_disposed) return null;
    final handleAddr = _handle.address;
    final (
      result,
      err,
    ) = await _runFfi<(Map<String, dynamic>?, Map<String, dynamic>?)>(() {
      final ffi = SynheartCoreFFI.load();
      if (ffi == null) return (null, null);
      final handle = Pointer<Void>.fromAddress(handleAddr);
      final pAccess = accessCode.toNativeUtf8();
      final pStudy = studyCode.toNativeUtf8();
      try {
        final ptr = validateOnly
            ? ffi.validateStudyCodes(handle, pAccess.cast(), pStudy.cast())
            : ffi.enrolStudy(handle, pAccess.cast(), pStudy.cast());
        if (ptr == nullptr) return (null, readNativeLastErrorMap(ffi));
        final raw = ptr.toDartString();
        ffi.coreFreeString(ptr);
        return (jsonDecode(raw) as Map<String, dynamic>, null);
      } catch (_) {
        return (null, null);
      } finally {
        malloc.free(pAccess);
        malloc.free(pStudy);
      }
    });
    _noteWorkerError(err);
    return result;
  }

  /// Withdraw from the device's active research study for this app. No codes
  /// needed — participant + app come from the device's signed cloud credential.
  /// Returns the service response (`{"withdrawn": bool, ...}`) or null.
  Future<Map<String, dynamic>?> withdrawResearchStudy() async {
    if (_disposed) return null;
    final handleAddr = _handle.address;
    final (
      result,
      err,
    ) = await _runFfi<(Map<String, dynamic>?, Map<String, dynamic>?)>(() {
      final ffi = SynheartCoreFFI.load();
      if (ffi == null) return (null, null);
      final handle = Pointer<Void>.fromAddress(handleAddr);
      final ptr = ffi.withdrawStudy(handle);
      if (ptr == nullptr) return (null, readNativeLastErrorMap(ffi));
      try {
        final raw = ptr.toDartString();
        ffi.coreFreeString(ptr);
        return (jsonDecode(raw) as Map<String, dynamic>, null);
      } catch (_) {
        return (null, null);
      }
    });
    _noteWorkerError(err);
    return result;
  }

  /// Read the device's CURRENT active research-study enrolment for this app —
  /// the authoritative attribution state (same lookup the consent mint uses).
  /// Returns `{enrolled: bool, study: {...}, enrolment: {...}}`. Hosts should
  /// use this to correct a stale local "enrolled" flag.
  Future<Map<String, dynamic>?> researchStudyStatus() async {
    if (_disposed) return null;
    final handleAddr = _handle.address;
    final (
      result,
      err,
    ) = await _runFfi<(Map<String, dynamic>?, Map<String, dynamic>?)>(() {
      final ffi = SynheartCoreFFI.load();
      if (ffi == null) return (null, null);
      final handle = Pointer<Void>.fromAddress(handleAddr);
      final ptr = ffi.researchStudyStatus(handle);
      if (ptr == nullptr) return (null, readNativeLastErrorMap(ffi));
      try {
        final raw = ptr.toDartString();
        ffi.coreFreeString(ptr);
        return (jsonDecode(raw) as Map<String, dynamic>, null);
      } catch (_) {
        return (null, null);
      }
    });
    _noteWorkerError(err);
    return result;
  }

  /// Request erasure of the data the participant contributed to their study.
  /// [dryRun] returns an inventory preview without deleting; a real request is
  /// accepted asynchronously and carries a `request_id`.
  Future<Map<String, dynamic>?> requestStudyDataDeletion({
    bool dryRun = false,
  }) async {
    if (_disposed) return null;
    final handleAddr = _handle.address;
    final (
      result,
      err,
    ) = await _runFfi<(Map<String, dynamic>?, Map<String, dynamic>?)>(() {
      final ffi = SynheartCoreFFI.load();
      if (ffi == null) return (null, null);
      final handle = Pointer<Void>.fromAddress(handleAddr);
      final ptr = ffi.requestStudyDataDeletion(handle, dryRun);
      if (ptr == nullptr) return (null, readNativeLastErrorMap(ffi));
      try {
        final raw = ptr.toDartString();
        ffi.coreFreeString(ptr);
        return (jsonDecode(raw) as Map<String, dynamic>, null);
      } catch (_) {
        return (null, null);
      }
    });
    _noteWorkerError(err);
    return result;
  }

  bool consentClearStored() {
    final rc = _ffi.consentClearStored(_handle);
    return _checked(rc == 0, failed: rc != 0);
  }

  Map<String, dynamic>? consentStatus() {
    return _callJson(() => _ffi.consentStatus(_handle));
  }

  Map<String, dynamic>? consentEffectiveState() {
    return _callJson(() => _ffi.consentEffectiveState(_handle));
  }

  bool consentNeedsTokenRefresh() =>
      _ffi.consentNeedsTokenRefresh(_handle) != 0;

  // ── Capabilities ─────────────────────────────────────────────────────

  bool loadCapabilityToken(String tokenJson, String secret) {
    final tj = tokenJson.toNativeUtf8();
    final s = secret.toNativeUtf8();
    try {
      final rc = _ffi.loadCapabilityToken(_handle, tj.cast(), s.cast());
      return _checked(rc == 0, failed: rc != 0);
    } finally {
      malloc.free(tj);
      malloc.free(s);
    }
  }

  // ── Queries ──────────────────────────────────────────────────────────

  List<dynamic>? listSessions() {
    final json = _readOrNote(_ffi.listSessions(_handle));
    if (json == null) return null;
    return jsonDecode(json) as List<dynamic>;
  }

  String? getSessionSummary(String sessionId) {
    return _withCString(sessionId, (p) {
      return _readOrNote(_ffi.getSessionSummary(_handle, p));
    });
  }

  List<dynamic>? getHsiWindows(
    String sessionId, {
    int startMs = 0,
    int endMs = 0,
    int limit = 0,
  }) {
    return _withCString(sessionId, (p) {
      final json = _readOrNote(
        _ffi.getHsiWindows(_handle, p, startMs, endMs, limit),
      );
      if (json == null) return null;
      return jsonDecode(json) as List<dynamic>;
    });
  }

  Map<String, dynamic>? getStorageUsage() {
    return _callJson(() => _ffi.getStorageUsage(_handle));
  }

  // ── Syni service (device-signed cloud chat + sessions) ────────────────

  /// Whether the linked runtime exports the complete Syni service ABI.
  /// Runtime 0.21.0 introduced this surface; older runtimes remain usable for
  /// every other Core feature and report Syni service as unsupported.
  bool get isSyniServiceAvailable =>
      !_disposed &&
      _ffi.syniChat != null &&
      _ffi.syniListSessions != null &&
      _ffi.syniGetSession != null &&
      _ffi.syniGetSessionMessages != null &&
      _ffi.syniCloseSession != null;

  Future<Map<String, dynamic>> syniChatJson(String requestJson) =>
      _runSyniJson(_SyniFfiOperation.chat, value: requestJson);

  Future<Map<String, dynamic>> syniListSessionsJson({int limit = 0}) =>
      _runSyniJson(_SyniFfiOperation.listSessions, limit: limit);

  Future<Map<String, dynamic>> syniGetSessionJson(String sessionId) =>
      _runSyniJson(_SyniFfiOperation.getSession, value: sessionId);

  Future<Map<String, dynamic>> syniGetSessionMessagesJson(
    String sessionId, {
    int limit = 0,
  }) => _runSyniJson(
    _SyniFfiOperation.getSessionMessages,
    value: sessionId,
    limit: limit,
  );

  Future<Map<String, dynamic>> syniCloseSessionJson(String sessionId) =>
      _runSyniJson(_SyniFfiOperation.closeSession, value: sessionId);

  /// Runs one blocking Syni HTTP call off the UI isolate. The raw handle is
  /// tracked through [_runFfi], so [dispose] cannot free it while a request is
  /// in flight. Native request and response strings are released on every
  /// path, including malformed JSON and server errors.
  Future<Map<String, dynamic>> _runSyniJson(
    _SyniFfiOperation operation, {
    String? value,
    int limit = 0,
  }) async {
    if (_disposed) {
      return Future.value(const {
        'error': 'ERR_UNAVAILABLE: Synheart Core runtime is disposed',
      });
    }
    if (!isSyniServiceAvailable) {
      return Future.value(const {
        'error':
            'ERR_UNSUPPORTED: linked Synheart Core runtime does not expose '
            'the Syni service API (requires runtime 0.21.0+)',
      });
    }

    final handleAddress = _handle.address;
    final (
      result,
      err,
    ) = await _runFfi<(Map<String, dynamic>, Map<String, dynamic>?)>(() {
      final ffi = SynheartCoreFFI.load();
      if (ffi == null) {
        return (
          const <String, dynamic>{
            'error': 'ERR_UNAVAILABLE: Synheart Core runtime is unavailable',
          },
          null,
        );
      }
      Map<String, dynamic>? nativeError;
      final handle = Pointer<Void>.fromAddress(handleAddress);
      Pointer<Utf8> output = nullptr;
      Pointer<Utf8>? input;
      Map<String, dynamic> body() {
        switch (operation) {
          case _SyniFfiOperation.chat:
            final call = ffi.syniChat;
            if (call == null) return _syniUnsupportedEnvelope;
            final inPtr = (value ?? '').toNativeUtf8();
            input = inPtr;
            output = call(handle, inPtr);
            break;
          case _SyniFfiOperation.listSessions:
            final call = ffi.syniListSessions;
            if (call == null) return _syniUnsupportedEnvelope;
            output = call(handle, limit);
            break;
          case _SyniFfiOperation.getSession:
            final call = ffi.syniGetSession;
            if (call == null) return _syniUnsupportedEnvelope;
            final inPtr = (value ?? '').toNativeUtf8();
            input = inPtr;
            output = call(handle, inPtr);
            break;
          case _SyniFfiOperation.getSessionMessages:
            final call = ffi.syniGetSessionMessages;
            if (call == null) return _syniUnsupportedEnvelope;
            final inPtr = (value ?? '').toNativeUtf8();
            input = inPtr;
            output = call(handle, inPtr, limit);
            break;
          case _SyniFfiOperation.closeSession:
            final call = ffi.syniCloseSession;
            if (call == null) return _syniUnsupportedEnvelope;
            final inPtr = (value ?? '').toNativeUtf8();
            input = inPtr;
            output = call(handle, inPtr);
            break;
        }

        if (output == nullptr) {
          nativeError = readNativeLastErrorMap(ffi);
          return const <String, dynamic>{
            'error': 'ERR_NETWORK: Syni service returned an empty response',
          };
        }
        final raw = output.toDartString();
        final decoded = jsonDecode(raw);
        if (decoded is Map) return Map<String, dynamic>.from(decoded);
        return <String, dynamic>{
          'error': 'ERR_NETWORK: Syni service returned non-object JSON',
        };
      }

      try {
        final result = body();
        return (result, nativeError);
      } catch (error) {
        return (
          <String, dynamic>{
            'error': 'ERR_NETWORK: Syni service call failed: $error',
          },
          null,
        );
      } finally {
        final inputPtr = input;
        if (inputPtr != null) malloc.free(inputPtr);
        if (output != nullptr) ffi.coreFreeString(output);
      }
    });
    _noteWorkerError(err);
    return result;
  }

  // ── Metrics ──────────────────────────────────────────────────────────

  bool recordMetric(Map<String, dynamic> event) {
    final json = jsonEncode(event);
    return _withCString(json, (p) {
      final rc = _ffi.recordMetric(_handle, p);
      return _checked(rc == 0, failed: rc != 0);
    });
  }

  // ── Deletion ─────────────────────────────────────────────────────────

  bool deleteSession(String sessionId) {
    return _withCString(sessionId, (p) {
      final rc = _ffi.deleteSession(_handle, p);
      return _checked(rc == 0, failed: rc != 0);
    });
  }

  /// Mark a stranded `state='active'` session as closed. Returns true on
  /// success (or when the session was already closed). Used by startup
  /// orphan-session sweeps.
  bool closeOrphanSession(String sessionId) {
    return _withCString(sessionId, (p) {
      final rc = _ffi.closeOrphanSession(_handle, p);
      return _checked(rc == 0, failed: rc != 0);
    });
  }

  bool wipeLocalData() {
    final rc = _ffi.wipeLocalData(_handle);
    return _checked(rc == 0, failed: rc != 0);
  }

  int setRetentionDays(int days) {
    final rc = _ffi.setRetentionDays(_handle, days);
    return _checked(rc, failed: rc < 0);
  }

  // ── Sync ─────────────────────────────────────────────────────────────

  void setSyncEnabled(bool enabled) =>
      _ffi.setSyncEnabled(_handle, enabled ? 1 : 0);

  /// Run one envelope-returning sync FFI call away from the UI isolate.
  ///
  /// The raw envelope is decoded in the worker isolate, then unwrapped here so
  /// [SyncNativeException] retains its concrete type. All calls share
  /// [_syncOperationQueue] because the native sync engine is stateful and a
  /// roster read must not race a sync or space mutation on the same handle.
  Future<Map<String, dynamic>?> _runBackgroundSyncEnvelope(
    _SyncFfiOperation operation, {
    String firstArg = '',
    String secondArg = '',
    bool throwOnWorkerFailure = false,
  }) {
    return _syncOperationQueue.run(() async {
      if (_disposed) return null;
      final handleAddr = _handle.address;
      final invocation = _SyncFfiInvocation(
        handleAddr: handleAddr,
        operation: operation,
        firstArg: firstArg,
        secondArg: secondArg,
      );
      final Map<String, dynamic>? raw;
      try {
        raw = await _runFfi(invocation.call);
      } catch (error, stackTrace) {
        SynheartLogger.log(
          '[Synheart Sync FFI] Could not start/receive worker for '
          '${operation.name}.',
          name: 'synheart.sync.ffi',
          error: error,
          stackTrace: stackTrace,
        );
        rethrow;
      }
      final workerFailure = raw?[_syncFfiWorkerFailureKey];
      if (workerFailure != null) {
        SynheartLogger.log(
          '[Synheart Sync FFI] ${operation.name} failed in worker: '
          '$workerFailure; type=${raw?['error_type']}; '
          'message=${raw?['error_message']}',
          name: 'synheart.sync.ffi',
        );
        if (throwOnWorkerFailure) {
          throw SyncNativeException(
            SyncNativeError(
              code: 'SDK_FFI_WORKER_FAILURE',
              message: 'The native Device Sync worker could not run.',
              reason: 'misconfigured',
              detail: <String, dynamic>{
                'operation': operation.name,
                'worker_failure': workerFailure,
                if (raw?['error_type'] != null)
                  'error_type': raw?['error_type'],
                if (raw?['error_message'] != null)
                  'error_message': raw?['error_message'],
              },
            ),
          );
        }
        return null;
      }
      try {
        return unwrapSyncEnvelope(raw);
      } on SynheartNativeException catch (e) {
        _lastError = e.error;
        rethrow;
      }
    });
  }

  // ── Ambient capture ─────────────────────────────────────────────────

  /// Toggle the runtime's out-of-session HSI emission gate. When off
  /// (the default), the runtime forwards HSI windows only while a
  /// session is active; when on, it forwards every window. Hosts use
  /// this to drop the FFI fan-out cost on the background-capture
  /// path when the participant has revoked or paused ambient consent.
  void setAmbientCapture(bool enabled) =>
      _ffi.setAmbientCapture(_handle, enabled ? 1 : 0);

  /// Read the runtime's ambient-capture gate. `true` when the gate
  /// is on. Useful for diagnostics — Mirror's own
  /// `AmbientCaptureService` is the source of truth for the
  /// app-side flag.
  bool getAmbientCapture() => _ffi.getAmbientCapture(_handle) != 0;

  /// Run a sync cycle (push + pull). This performs a blocking network
  /// round-trip in the native runtime, so it runs on a background isolate
  /// (`_runFfi`) rather than `_callJson` — calling it inline on the UI isolate
  /// froze the main thread until the request completed/timed out (a
  /// user-triggered ANR on the manual-sync path, and a stall on the periodic
  /// path). Returns null when the bridge is disposed or the engine isn't wired.
  Future<Map<String, dynamic>?> syncNow() =>
      _runBackgroundSyncEnvelope(_SyncFfiOperation.syncNow);

  /// Create a new sync-space on the cloud and become its first
  /// device. Returns `{sync_space_id, recovery_key}` — the recovery
  /// key is the SRK fragment the user must store; without it a lost
  /// device cannot rejoin. Returns null when the engine isn't wired.
  Future<Map<String, dynamic>?> syncCreateSpace({String? deviceName}) {
    return _runBackgroundSyncEnvelope(
      _SyncFfiOperation.createSpace,
      firstArg: deviceName ?? '',
    );
  }

  /// Generate a short-lived pairing token on the current sync-space.
  /// Returns `{token, expires_in}` — show the token to the user so a
  /// second device can call [syncJoinSpace] with it.
  Future<Map<String, dynamic>?> syncGeneratePairing() =>
      _runBackgroundSyncEnvelope(_SyncFfiOperation.generatePairing);

  /// Join an existing sync-space using a pairing token from
  /// [syncGeneratePairing]. Returns `{sync_space_id, status}` on
  /// success. The new device becomes the second member of the space
  /// and the next [syncNow] will pull every artifact the originator
  /// has pushed.
  Future<Map<String, dynamic>?> syncJoinSpace({
    required String pairingToken,
    String? deviceName,
  }) {
    return _runBackgroundSyncEnvelope(
      _SyncFfiOperation.joinSpace,
      firstArg: pairingToken,
      secondArg: deviceName ?? '',
    );
  }

  /// Whether the loaded runtime exports `synheart_core_sync_pairing_status`.
  bool get syncPairingStatusAvailable => _ffi.syncPairingStatus != null;

  /// The server's verdict on a pairing token this device minted with
  /// [syncGeneratePairing]: `{status, sync_space_id, joined_device,
  /// joined_at, expires_at}`, where `status` is `waiting`, `joined`,
  /// `expired` or `unknown`. Network call; runs on the sync worker. Null when
  /// the runtime predates the call.
  Future<Map<String, dynamic>?> syncPairingStatus(String token) {
    if (!syncPairingStatusAvailable) return Future.value(null);
    return _runBackgroundSyncEnvelope(
      _SyncFfiOperation.pairingStatus,
      firstArg: token,
    );
  }

  /// Whether the loaded runtime has space sharing and the space timeline
  /// (core-runtime 0.47.0, C ABI 4.3).
  bool get spaceSharingAvailable =>
      _ffi.spaceTimeline != null &&
      _ffi.spaceSetSharing != null &&
      _ffi.spaceSyncNow != null;

  /// Per-device HSI buckets for charts (`synheart_core_space_timeline`).
  /// [queryJson] is `{from_ms, to_ms, origins?, members?, max_points?}`.
  /// Local only, cheap enough for every redraw. Returns the envelope's `data`
  /// (`{tier, bucket_ms, point, series}`), null when the runtime predates the
  /// call; throws [SyncNativeException] on a runtime failure.
  Map<String, dynamic>? spaceTimeline(String queryJson) {
    final fn = _ffi.spaceTimeline;
    if (fn == null || _disposed) return null;
    return _callSyncEnvelope(
      () => _withCString(queryJson, (q) => fn(_handle, q)),
    );
  }

  /// Whether the loaded runtime has space insights and the timeline backfill
  /// (core-runtime 0.49.0).
  bool get spaceInsightsAvailable =>
      _ffi.spaceInsights != null && _ffi.spaceTimelineBackfill != null;

  /// Ranked facts about a period across the space's devices
  /// (`synheart_core_space_insights`). [queryJson] is the runtime's insights
  /// query. Runs on the sync worker: the call holds the runtime lock for tens
  /// of milliseconds or more. Returns the envelope's `data`
  /// (`{period, counted_days, facts}`), null when the runtime predates the
  /// call; throws [SyncNativeException] (`INVALID_ARGUMENT`,
  /// `STORAGE_UNAVAILABLE`).
  Future<Map<String, dynamic>?> spaceInsights(String queryJson) {
    if (_ffi.spaceInsights == null) return Future.value(null);
    return _runBackgroundSyncEnvelope(
      _SyncFfiOperation.spaceInsights,
      firstArg: queryJson,
    );
  }

  /// Folds HSI documents the host kept into this device's timeline
  /// (`synheart_core_space_timeline_backfill`). [requestJson] is
  /// `{docs, replace?}`, at most 1000 documents. Runs on the sync worker.
  /// Returns `{folded, skipped}`, null when the runtime predates the call;
  /// throws [SyncNativeException].
  Future<Map<String, dynamic>?> spaceTimelineBackfill(String requestJson) {
    if (_ffi.spaceTimelineBackfill == null) return Future.value(null);
    return _runBackgroundSyncEnvelope(
      _SyncFfiOperation.spaceTimelineBackfill,
      firstArg: requestJson,
    );
  }

  /// Turns HSI sharing with the other devices in the sync space on or off
  /// (`synheart_core_space_set_sharing`). Not remembered across launches.
  /// Runs on the sync worker. Returns `{sharing: bool}`, null when the runtime
  /// predates the call; throws [SyncNativeException] with the first unmet
  /// condition (`CONFIGURATION_MISSING`, `DEVICE_REGISTRATION_REQUIRED`, …).
  Future<Map<String, dynamic>?> spaceSetSharing(bool enabled) {
    if (_ffi.spaceSetSharing == null) return Future.value(null);
    return _runBackgroundSyncEnvelope(
      _SyncFfiOperation.spaceSetSharing,
      firstArg: enabled ? '1' : '0',
    );
  }

  /// Runs sharing now rather than at its next minute
  /// (`synheart_core_space_sync_now`); returns at once. Null when the runtime
  /// predates the call; throws [SyncNativeException] (`CONFIGURATION_MISSING`
  /// while sharing is off).
  Map<String, dynamic>? spaceSyncNow() {
    final fn = _ffi.spaceSyncNow;
    if (fn == null || _disposed) return null;
    return _callSyncEnvelope(() => fn(_handle));
  }

  /// Local sync-engine state, no network: `{enabled, sync_space_id,
  /// pending_count, last_success_ms, srk_ready, account_owned}` on runtime
  /// 0.39.0 and later (older runtimes sent `{enabled, sync_space_id,
  /// device_count}`, with `device_count` always 0). The device roster lives on
  /// the server: read it with [syncListDevices] for a "paired with N devices"
  /// line.
  Map<String, dynamic>? syncStatus() {
    return _callSyncEnvelope(() => _ffi.syncStatus(_handle));
  }

  /// Unified native sync-readiness snapshot: individual prerequisite booleans
  /// (`configured`, `storage_present`, `device_registered`, `engine_ready`,
  /// `active_space`, `srk_ready`, …) plus one primary `state` — the first
  /// unmet gate in priority order (`CONFIGURATION_MISSING`,
  /// `STORAGE_UNAVAILABLE`, `DEVICE_REVOKED`, `DEVICE_REGISTRATION_REQUIRED`,
  /// `ENGINE_NOT_INITIALIZED`, `NO_ACTIVE_SPACE`, `SRK_UNAVAILABLE`, `READY`).
  /// Use `state` for UI/logs instead of inferring readiness from separate
  /// checks. Cloud-upload consent is intentionally excluded — the host owns
  /// that gate. Null when the runtime bridge isn't wired.
  Map<String, dynamic>? syncReadiness() {
    return _callSyncEnvelope(() => _ffi.syncReadiness(_handle));
  }

  /// Recover access to a sync-space on a fresh device using the
  /// recovery key (SRK fragment) issued at creation plus the target
  /// space id. Returns `{sync_space_id, owner_user_id, status}` on
  /// success. Returns null when the engine isn't wired.
  Future<Map<String, dynamic>?> syncRecoverSpace({
    required String recoveryKey,
    required String spaceId,
  }) {
    return _runBackgroundSyncEnvelope(
      _SyncFfiOperation.recoverSpace,
      firstArg: recoveryKey,
      secondArg: spaceId,
    );
  }

  /// Leave the current sync-space for this device only. Returns
  /// `{ok: true}` on success. Returns null when the engine isn't wired.
  Future<Map<String, dynamic>?> syncLeaveSpace() =>
      _runBackgroundSyncEnvelope(_SyncFfiOperation.leaveSpace);

  /// List the devices paired into the current sync-space. Returns
  /// `{devices: [{device_id, device_name, is_primary, trusted_at,
  /// last_seen_at, revoked}, …]}`. Returns null when the engine
  /// isn't wired.
  Future<Map<String, dynamic>?> syncListDevices() =>
      _runBackgroundSyncEnvelope(_SyncFfiOperation.listDevices);

  /// Revoke a specific device from the current sync-space by its
  /// `device_id`. Returns `{ok: true}` on success. Returns null when
  /// the engine isn't wired.
  Future<Map<String, dynamic>?> syncRevokeDevice({required String deviceId}) {
    return _runBackgroundSyncEnvelope(
      _SyncFfiOperation.revokeDevice,
      firstArg: deviceId,
    );
  }

  /// Delete the current sync-space entirely (all devices, cloud
  /// state). Returns `{ok: true}` on success. Returns null when the
  /// engine isn't wired.
  Future<Map<String, dynamic>?> syncDeleteSpace() =>
      _runBackgroundSyncEnvelope(_SyncFfiOperation.deleteSpace);

  /// Clear only LOCAL sync-space state — the "start over on this device"
  /// path. Does NOT touch the server (this device stays a member remotely);
  /// use [syncLeaveSpace] to also remove it server-side. Returns `{ok: true}`
  /// on success, null when the engine isn't wired.
  Future<Map<String, dynamic>?> syncClearLocalSpace() =>
      _runBackgroundSyncEnvelope(_SyncFfiOperation.clearLocalSpace);

  // ── Vendor Events ────────────────────────────────────────────────────

  /// Ingest a canonical vendor event (JSON map from CanonicalWearableEvent.toMap()).
  bool ingestVendorEvent(String eventJson) {
    return _withCString(eventJson, (p) {
      final rc = _ffi.ingestVendorEvent(_handle, p);
      return _checked(rc == 0, failed: rc != 0);
    });
  }

  /// Query stored vendor events. Returns parsed JSON list, or null on error.
  List<dynamic>? queryVendorEvents({
    String? provider,
    String? type,
    int? startMs,
    int? endMs,
    int limit = 100,
  }) {
    final query = jsonEncode({
      if (provider != null) 'provider': provider,
      if (type != null) 'type': type,
      if (startMs != null) 'start_ms': startMs,
      if (endMs != null) 'end_ms': endMs,
      'limit': limit,
    });
    return _withCString(query, (p) {
      final json = _readOrNote(_ffi.queryVendorEvents(_handle, p));
      if (json == null) return null;
      final list = jsonDecode(json) as List<dynamic>;
      // The runtime persists `payload` as a JSON string (see
      // CanonicalWearableEvent.toMap). Decode it back into a Map so callers
      // receive a fully-decoded event — matches the documented contract on
      // [Synheart.queryVendorEvents].
      for (final item in list) {
        if (item is Map<String, dynamic>) {
          final raw = item['payload'];
          if (raw is String && raw.isNotEmpty) {
            try {
              item['payload'] = jsonDecode(raw);
            } catch (_) {
              // Leave as-is; consumers can still inspect the string.
            }
          }
        }
      }
      return list;
    });
  }

  /// Get the latest vendor event for a provider + type. Returns JSON map or null.
  Map<String, dynamic>? getLatestVendorEvent(String provider, String type) {
    final pProv = provider.toNativeUtf8();
    final pType = type.toNativeUtf8();
    try {
      final json = _readOrNote(
        _ffi.getLatestVendorEvent(_handle, pProv.cast(), pType.cast()),
      );
      if (json == null) return null;
      final map = jsonDecode(json) as Map<String, dynamic>;
      // Decode the nested `payload` JSON string for the documented contract.
      final raw = map['payload'];
      if (raw is String && raw.isNotEmpty) {
        try {
          map['payload'] = jsonDecode(raw);
        } catch (_) {
          // Leave as-is.
        }
      }
      return map;
    } finally {
      malloc.free(pProv);
      malloc.free(pType);
    }
  }

  /// Delete all vendor events for a provider. Returns deleted count, or -1 on error.
  int deleteVendorEventsForProvider(String provider) {
    return _withCString(provider, (p) {
      final rc = _ffi.deleteVendorEventsForProvider(_handle, p);
      return _checked(rc, failed: rc < 0);
    });
  }

  // ── SRM / Baselines ──────────────────────────────────────────────────

  String? baselinesJson() => _readOrNote(_ffi.baselinesJson(_handle));

  /// Every personal baseline (per-window references, daily values, consent
  /// lineage, the sleep-score ring) as one opaque base64 snapshot. Store it as
  /// private health data and never parse it. The runtime also seals it to its
  /// own data directory, so a host that keeps that directory needs neither
  /// this nor [loadBaselineSnapshot]. Null before any pipeline has run, or
  /// when the runtime does not export the call.
  String? exportBaselineSnapshot() {
    final fn = _ffi.exportBaselineSnapshot;
    if (fn == null) return null;
    return _readOrNote(fn(_handle));
  }

  /// Restore a snapshot from [exportBaselineSnapshot]. Needs a running
  /// pipeline. False when there is none, the text is not base64, or the
  /// engine refused it (damaged, from a newer build, or another subject's);
  /// the baselines are then left as they were.
  bool loadBaselineSnapshot(String snapshotB64) {
    final fn = _ffi.loadBaselineSnapshot;
    if (fn == null) return false;
    return _withCString(snapshotB64, (p) {
      final rc = fn(_handle, p);
      return _checked(rc == 0, failed: rc != 0);
    });
  }

  /// Report whether keyboard and pointer/touch capture is running, from
  /// [tsMs] on — including when the OS revokes its permission or the person
  /// pauses capture. Without these reports a host that captures input never
  /// certifies a window as rest, so resting HR and HRV never learn. A level:
  /// it holds across session stop and start. True when accepted.
  bool setInputCapture({required bool running, required int tsMs}) {
    final fn = _ffi.setInputCapture;
    if (fn == null) return false;
    final rc = fn(_handle, running ? 1 : 0, tsMs);
    return _checked(rc == 0, failed: rc != 0);
  }

  /// Report whether a call is on, from [tsMs] on, as the OS microphone or
  /// camera indicator shows it. A level, like [setInputCapture]. True when
  /// accepted.
  bool setCallActive({required bool active, required int tsMs}) {
    final fn = _ffi.setCallActive;
    if (fn == null) return false;
    final rc = fn(_handle, active ? 1 : 0, tsMs);
    return _checked(rc == 0, failed: rc != 0);
  }

  /// Push a batch of typed inputs (the runtime's input envelope) as a JSON
  /// array. Returns the batch's account as a map: `accepted`, `regressions`,
  /// `late`, `invalid`, `not_stored`, `malformed`, `not_permitted`. Null with
  /// no pipeline, input that is not a JSON array, or when the call is absent.
  Map<String, dynamic>? pushInputsJson(String inputsJson) {
    final fn = _ffi.pushInputsJson;
    if (fn == null) return null;
    return _withCString(inputsJson, (p) => _callJson(() => fn(_handle, p)));
  }

  /// Whether this host feeds the personal baselines what they need, judged
  /// at [nowMs], as JSON. Act on every requirement whose `status` is `unmet`.
  String? baselineRequirementsJson(int nowMs) {
    final fn = _ffi.baselineRequirementsJson;
    if (fn == null) return null;
    return _readOrNote(fn(_handle, nowMs));
  }

  /// Personal-baseline events since the last call, oldest first (JSON
  /// array). Device-only: they name the person's context cells.
  String? srmDrainEventsJson() {
    final fn = _ffi.srmDrainEventsJson;
    if (fn == null) return null;
    return _readOrNote(fn(_handle));
  }

  /// Forget part of the personal baselines at the person's request.
  /// [scopeJson] is e.g. `{"scope":"everything"}`. Returns `0`, `1` (bad
  /// scope), `1002` (busy), `-1` (no pipeline), or `null` when absent.
  /// Snapshots the host exported earlier are the host's to delete.
  int? srmForgetBaselines(String scopeJson) {
    final fn = _ffi.srmForgetBaselines;
    if (fn == null) return null;
    return _withCString(scopeJson, (p) {
      final rc = fn(_handle, p);
      return _checked(rc, failed: rc != 0);
    });
  }

  /// Register an episode direction ([directionJson] as the runtime defines
  /// it). Returns the direction's key as JSON, or null when refused.
  String? srmRegisterDirection(String directionJson) {
    final fn = _ffi.srmRegisterDirection;
    if (fn == null) return null;
    return _withCString(directionJson, (p) => _readOrNote(fn(_handle, p)));
  }

  /// Start a new rest block at [tsMs] (a protocol's rest phase). Returns `0`,
  /// `1002`, `-1`, or `null` when absent.
  int? baselineBeginRestBlock(int tsMs) {
    final fn = _ffi.baselineBeginRestBlock;
    if (fn == null) return null;
    final rc = fn(_handle, tsMs);
    return _checked(rc, failed: rc != 0);
  }

  /// The Recovery Score's `baselines` object as JSON
  /// (`hrv_rmssd_ms`, `hrv_confidence`, `resting_hr_bpm`, `rhr_confidence`),
  /// or null until overnight RMSSD and resting HR both have a reference, or
  /// when the runtime predates C ABI 4.2.
  String? dailyBaselineRefsJson() {
    final fn = _ffi.dailyBaselineRefsJson;
    if (fn == null) return null;
    return _readOrNote(fn(_handle));
  }

  /// The Sleep Score's `baselines` object as JSON (`midpoint_h`,
  /// `overnight_hr_bpm`, `deep_min`, `rem_min`, each `{value, confidence}` or
  /// null), or null without a pipeline or before C ABI 4.2.
  String? dailySleepBaselinesJson() {
    final fn = _ffi.dailySleepBaselinesJson;
    if (fn == null) return null;
    return _readOrNote(fn(_handle));
  }

  /// What the personal baselines know, as JSON. Device-only.
  String? baselineProfileJson() {
    final fn = _ffi.baselineProfileJson;
    if (fn == null) return null;
    return _readOrNote(fn(_handle));
  }

  /// The person's rhythm of active use as JSON, or the literal `null` before
  /// any active minute. Device-only.
  String? baselineRhythmJson() {
    final fn = _ffi.baselineRhythmJson;
    if (fn == null) return null;
    return _readOrNote(fn(_handle));
  }

  Map<String, dynamic>? srmOverallStatus() {
    return _callJson(() => _ffi.srmOverallStatus(_handle));
  }

  // ── Cloud ────────────────────────────────────────────────────────────

  void enqueueHsi(String hsiJson, int timestampMs) {
    _withCString(hsiJson, (p) => _ffi.enqueueHsi(_handle, p, timestampMs));
  }

  int get uploadQueueLength => _ffi.uploadQueueLength(_handle);

  /// Wall-clock timestamp (Unix ms) of the most recent successful
  /// ingest upload. Returns null when nothing has uploaded yet in
  /// this process. Hosts use this to render a "Synced / Syncing /
  /// Pending" pill instead of exposing raw queue counts.
  int? get lastIngestSuccessAtMs {
    final ms = _ffi.lastIngestSuccessAtMs(_handle);
    return ms == 0 ? null : ms;
  }

  /// Flush the outbound ingest queue to the cloud.
  ///
  /// Runs on a background isolate: the native `flush_uploads` performs its HTTP
  /// round-trip synchronously, so calling it on the UI isolate blocks the main
  /// thread for the length of the request — unbounded on a slow or dead
  /// network.
  ///
  /// Returns null when the bridge is disposed, the symbol is unavailable, or
  /// the native call failed.
  Future<Map<String, dynamic>?> flushUploads() async {
    if (_disposed) return null;
    final handleAddr = _handle.address;
    final (
      result,
      err,
    ) = await _runFfi<(Map<String, dynamic>?, Map<String, dynamic>?)>(() {
      final ffi = SynheartCoreFFI.load();
      if (ffi == null) return (null, null);
      final handle = Pointer<Void>.fromAddress(handleAddr);
      try {
        final ptr = ffi.flushUploads(handle);
        if (ptr == nullptr) return (null, readNativeLastErrorMap(ffi));
        final raw = ptr.toDartString();
        ffi.coreFreeString(ptr);
        final decoded = jsonDecode(raw);
        return (decoded is Map<String, dynamic> ? decoded : null, null);
      } catch (_) {
        return (null, null);
      }
    });
    _noteWorkerError(err);
    return result;
  }

  /// Whether the runtime can hand over its daily snapshots (runtime 0.51.0).
  bool get drainDailySnapshotsAvailable => _ffi.drainDailySnapshots != null;

  /// Every daily snapshot the runtime built since the last call, oldest
  /// first: the HSI documents the upload queue receives for each attached
  /// sleep, recovery, readiness and closed-day strain score. Empty when there
  /// is none, the bridge is disposed or the runtime predates the call. A null
  /// return from the runtime means "none", not a failure.
  List<Map<String, dynamic>> drainDailySnapshots() {
    final fn = _ffi.drainDailySnapshots;
    if (_disposed || fn == null) return const [];
    final json = _readAndFree(fn(_handle));
    if (json == null) return const [];
    final decoded = jsonDecode(json);
    if (decoded is! List) return const [];
    return [
      for (final doc in decoded)
        if (doc is Map<String, dynamic>) doc,
    ];
  }

  /// Cloud ingest health: queue depth, consent readiness, evicted and refused
  /// totals, last successful upload, and the background loop's stall reason.
  /// Null when the vendored runtime predates the symbol.
  Map<String, dynamic>? ingestStatus() {
    final fn = _ffi.ingestStatus;
    if (fn == null) return null;
    return _callJson(() => fn(_handle));
  }

  Map<String, dynamic>? uploadMetadata() {
    return _callJson(() => _ffi.uploadMetadata(_handle));
  }

  // ── HSI history (on-device mirror of uploaded payloads) ─────────────
  //
  // Populated by the ingest connector on HTTP 200, archiving each
  // HSI chunk to the local history mirror. Retention is age-based
  // (default 30 days). Returns empty / 0 when the runtime has no cloud
  // connector configured.

  /// List archived HSI payloads in upload order (oldest first).
  ///
  /// - [since]: filter rows uploaded at or after this instant.
  /// - [limit]: cap the returned count; `null` or `0` means unbounded.
  List<Map<String, dynamic>> hsiHistoryList({DateTime? since, int? limit}) {
    if (_disposed) return const [];
    final sinceMs = since?.millisecondsSinceEpoch ?? 0;
    final lim = (limit ?? 0).clamp(0, 1 << 31);
    final ptr = _ffi.hsiHistoryList(_handle, sinceMs, lim);
    final raw = _readOrNote(ptr);
    if (raw == null) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        return decoded.whereType<Map<String, dynamic>>().toList(
          growable: false,
        );
      }
    } catch (_) {}
    return const [];
  }

  /// Fetch archived HSI windows from the cloud archive for `[fromMs, toMs]`
  /// (epoch ms). Each map is a full HSI window payload exactly as archived (any
  /// HSI version) — the host parses it with the same path it uses for local
  /// windows. Returns empty on error, when no cloud connector is configured, or
  /// when the native symbol is absent (older vendored lib).
  ///
  /// The FFI call performs blocking network I/O, so it runs on a background
  /// isolate (mirroring [sdkRegisterDevice]); on the UI isolate it would block
  /// the main thread for the length of the request.
  Future<List<Map<String, dynamic>>> fetchCloudHsiWindows({
    required int fromMs,
    required int toMs,
  }) async {
    if (_disposed) return const [];
    final handleAddr = _handle.address;
    // Guard the symbol lookup + call: a vendored lib that predates this FFI
    // export throws ArgumentError on first `fetchCloudHsi` access. Treat a
    // missing symbol (or any FFI/parse failure) as "no cloud data".
    final (
      windows,
      err,
    ) = await _runFfi<(List<Map<String, dynamic>>, Map<String, dynamic>?)>(() {
      final ffi = SynheartCoreFFI.load();
      if (ffi == null) return (const <Map<String, dynamic>>[], null);
      final handle = Pointer<Void>.fromAddress(handleAddr);
      try {
        final ptr = ffi.fetchCloudHsi(handle, fromMs, toMs);
        if (ptr == nullptr) {
          return (const <Map<String, dynamic>>[], readNativeLastErrorMap(ffi));
        }
        final raw = ptr.toDartString();
        ffi.coreFreeString(ptr);
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          return (
            decoded.whereType<Map<String, dynamic>>().toList(growable: false),
            null,
          );
        }
      } catch (_) {}
      return (const <Map<String, dynamic>>[], null);
    });
    _noteWorkerError(err);
    return windows;
  }

  /// Number of archived HSI payloads on-device. Returns `0` on error.
  int hsiHistoryCount() {
    if (_disposed) return 0;
    final n = _ffi.hsiHistoryCount(_handle);
    return _checked(n < 0 ? 0 : n, failed: n < 0);
  }

  /// Wipe on-device HSI history. Intended for user-initiated
  /// "delete my data" flows. Returns true on success.
  bool hsiHistoryClear() {
    if (_disposed) return false;
    final rc = _ffi.hsiHistoryClear(_handle);
    return _checked(rc == 0, failed: rc != 0);
  }

  // ── Wellness Score ───────────────────────────────────────────────────

  /// Always null on current runtimes, which no longer compute a Wellness
  /// score. Read `stress` from the HSI stream for a live view relative to the
  /// person's baseline, and `recovery` or `readiness` for the daily one.
  @Deprecated(
    'The runtime no longer computes a Wellness score; this returns null. '
    'Use stress for the live view and recovery or readiness for the daily one.',
  )
  String? wellnessJson() => _readOrNote(_ffi.wellnessJson(_handle));

  String? lastFeatures() => _readAndFree(_ffi.lastFeatures(_handle));

  // ── Diagnostics ──────────────────────────────────────────────────────

  String? diagnostics() => _readOrNote(_ffi.diagnostics(_handle));
  int get lastErrorCode => _ffi.lastErrorCode(_handle);
  bool get isRuntimeAvailable => _ffi.isRuntimeAvailable(_handle) != 0;
  bool get isNetworkReachable => _ffi.isNetworkReachable(_handle) != 0;

  // ── Account ──────────────────────────────────────────────────────────

  bool requestAccountDeletion() {
    final rc = _ffi.requestAccountDeletion(_handle);
    return _checked(rc == 0, failed: rc != 0);
  }

  bool cancelAccountDeletion() {
    final rc = _ffi.cancelAccountDeletion(_handle);
    return _checked(rc == 0, failed: rc != 0);
  }

  // ── Customer-facing data deletion (GDPR Article 17) ─────────────────

  /// Request cloud-side deletion of every byte the platform holds for the
  /// currently-bound subject (the value derived from your `client_id` at
  /// register time). Returns the persisted request row as parsed JSON, or
  /// `{"error": "..."}` if the call failed.
  ///
  /// `reason` and `contact` are optional — both land in the audit row
  /// metadata so operators can correlate later. `dryRun=true` exercises the
  /// auth + persistence path without running the actual purge.
  ///
  /// Runs on a background isolate; the underlying HTTPS call can block.
  Future<Map<String, dynamic>?> requestDataDeletion({
    String? reason,
    String? contact,
    bool dryRun = false,
  }) async {
    if (_disposed) return null;
    final handleAddr = _handle.address;
    final (
      result,
      err,
    ) = await _runFfi<(Map<String, dynamic>?, Map<String, dynamic>?)>(() {
      final ffi = SynheartCoreFFI.load();
      if (ffi == null) return (null, null);
      final handle = Pointer<Void>.fromAddress(handleAddr);
      final reasonPtr = (reason == null || reason.isEmpty)
          ? nullptr
          : reason.toNativeUtf8();
      final contactPtr = (contact == null || contact.isEmpty)
          ? nullptr
          : contact.toNativeUtf8();
      try {
        final resPtr = ffi.requestDataDeletion(
          handle,
          reasonPtr.cast(),
          contactPtr.cast(),
          dryRun,
        );
        if (resPtr == nullptr) return (null, readNativeLastErrorMap(ffi));
        final str = resPtr.toDartString();
        ffi.coreFreeString(resPtr);
        return (jsonDecode(str) as Map<String, dynamic>, null);
      } catch (_) {
        return (null, null);
      } finally {
        if (reasonPtr != nullptr) malloc.free(reasonPtr);
        if (contactPtr != nullptr) malloc.free(contactPtr);
      }
    });
    _noteWorkerError(err);
    return result;
  }

  /// Poll the status of a deletion request. `status` transitions through
  /// pending → in_progress → completed (or failed). On success the `result`
  /// field carries per-layer purge stats from the server.
  Future<Map<String, dynamic>?> getDataDeletion(String requestId) async {
    if (_disposed) return null;
    final handleAddr = _handle.address;
    final (
      result,
      err,
    ) = await _runFfi<(Map<String, dynamic>?, Map<String, dynamic>?)>(() {
      final ffi = SynheartCoreFFI.load();
      if (ffi == null) return (null, null);
      final handle = Pointer<Void>.fromAddress(handleAddr);
      final idPtr = requestId.toNativeUtf8();
      try {
        final resPtr = ffi.getDataDeletion(handle, idPtr.cast());
        if (resPtr == nullptr) return (null, readNativeLastErrorMap(ffi));
        final str = resPtr.toDartString();
        ffi.coreFreeString(resPtr);
        return (jsonDecode(str) as Map<String, dynamic>, null);
      } catch (_) {
        return (null, null);
      } finally {
        malloc.free(idPtr);
      }
    });
    _noteWorkerError(err);
    return result;
  }

  // ── Baseline local bridge ──────────────────────────────────────────
  //
  // Cross-device baseline transport rides the existing sync engine
  // (`/v1/sync/`); there's no separate baseline cloud bridge here.

  /// Read the latest locally-persisted baseline envelope per kind
  /// (synchronous on-device SQLite read + decryption — no network).
  /// Returns `{snapshots: [...]}` so the Dart-side facade can parse
  /// envelopes uniformly. Null when the runtime binary doesn't ship
  /// the symbol.
  Future<Map<String, dynamic>?> baselineHydrateLocal() async {
    if (_disposed) return null;
    final handleAddr = _handle.address;
    final (
      result,
      err,
    ) = await _runFfi<(Map<String, dynamic>?, Map<String, dynamic>?)>(() {
      final ffi = SynheartCoreFFI.load();
      if (ffi == null) return (null, null);
      final fn = ffi.baselineHydrateLocal;
      if (fn == null) return (null, null);
      final handle = Pointer<Void>.fromAddress(handleAddr);
      try {
        final resPtr = fn(handle);
        if (resPtr == nullptr) return (null, readNativeLastErrorMap(ffi));
        final str = resPtr.toDartString();
        ffi.coreFreeString(resPtr);
        return (jsonDecode(str) as Map<String, dynamic>, null);
      } catch (_) {
        return (null, null);
      }
    });
    _noteWorkerError(err);
    return result;
  }

  /// Encrypt every cached baseline envelope into a passphrase-keyed
  /// offline blob (`.srm.synheart`). Returns the raw bytes ready for
  /// the OS share sheet, or null when the runtime binary doesn't
  /// ship the FFI / no envelopes are cached / the passphrase is
  /// empty.
  Future<Uint8List?> baselineExportOffline({required String passphrase}) async {
    if (_disposed) return null;
    final handleAddr = _handle.address;
    final (blob, err) = await _runFfi<(Uint8List?, Map<String, dynamic>?)>(() {
      final ffi = SynheartCoreFFI.load();
      if (ffi == null) return (null, null);
      final fn = ffi.baselineExportOffline;
      if (fn == null) return (null, null);
      final handle = Pointer<Void>.fromAddress(handleAddr);
      final passPtr = passphrase.toNativeUtf8();
      try {
        final resPtr = fn(handle, passPtr.cast());
        if (resPtr == nullptr) return (null, readNativeLastErrorMap(ffi));
        final str = resPtr.toDartString();
        ffi.coreFreeString(resPtr);
        final decoded = jsonDecode(str) as Map<String, dynamic>;
        if (decoded['error'] is String) return (null, null);
        final b64 = decoded['blob_b64'] as String?;
        if (b64 == null) return (null, null);
        return (base64Decode(b64), null);
      } catch (_) {
        return (null, null);
      } finally {
        malloc.free(passPtr);
      }
    });
    _noteWorkerError(err);
    return blob;
  }

  /// Decrypt + import a `.srm.synheart` blob into local storage.
  /// Returns `{imported, skipped, errors, kinds, exporter_device_id,
  /// created_at_ms}`. Null when the runtime binary doesn't ship the
  /// FFI; an `{"error": ...}` map for wrong passphrase / tampered blob.
  Future<Map<String, dynamic>?> baselineImportOffline({
    required String passphrase,
    required Uint8List blob,
  }) async {
    if (_disposed) return null;
    final handleAddr = _handle.address;
    final blobB64 = base64Encode(blob);
    final (
      result,
      err,
    ) = await _runFfi<(Map<String, dynamic>?, Map<String, dynamic>?)>(() {
      final ffi = SynheartCoreFFI.load();
      if (ffi == null) return (null, null);
      final fn = ffi.baselineImportOffline;
      if (fn == null) return (null, null);
      final handle = Pointer<Void>.fromAddress(handleAddr);
      final passPtr = passphrase.toNativeUtf8();
      final blobPtr = blobB64.toNativeUtf8();
      try {
        final resPtr = fn(handle, passPtr.cast(), blobPtr.cast());
        if (resPtr == nullptr) return (null, readNativeLastErrorMap(ffi));
        final str = resPtr.toDartString();
        ffi.coreFreeString(resPtr);
        return (jsonDecode(str) as Map<String, dynamic>, null);
      } catch (_) {
        return (null, null);
      } finally {
        malloc.free(passPtr);
        malloc.free(blobPtr);
      }
    });
    _noteWorkerError(err);
    return result;
  }

  /// List recent deletion requests for this caller's org. Mostly useful for
  /// dashboards / audit views; most apps will only call
  /// [requestDataDeletion] + [getDataDeletion].
  Future<Map<String, dynamic>?> listDataDeletions({
    int limit = 20,
    int offset = 0,
  }) async {
    if (_disposed) return null;
    final handleAddr = _handle.address;
    final (
      result,
      err,
    ) = await _runFfi<(Map<String, dynamic>?, Map<String, dynamic>?)>(() {
      final ffi = SynheartCoreFFI.load();
      if (ffi == null) return (null, null);
      final handle = Pointer<Void>.fromAddress(handleAddr);
      try {
        final resPtr = ffi.listDataDeletions(handle, limit, offset);
        if (resPtr == nullptr) return (null, readNativeLastErrorMap(ffi));
        final str = resPtr.toDartString();
        ffi.coreFreeString(resPtr);
        return (jsonDecode(str) as Map<String, dynamic>, null);
      } catch (_) {
        return (null, null);
      }
    });
    _noteWorkerError(err);
    return result;
  }

  // ── Stream (RAMEN vendor sync) ─────────────────────────────────────

  NativeCallable<Void Function(Pointer<Utf8>, Pointer<Void>)>? _streamCallable;

  /// Start the RAMEN streaming connection.
  ///
  /// [config] must include: `host`, `port`, `app_id`, `device_id`, `user_id`.
  /// Optional: `use_tls`, `providers`, `event_types`.
  ///
  /// On a device the stream authenticates with the registered device key, so
  /// start it only after device registration. Leave out `api_key`: with one
  /// set the runtime signs with the key instead, which needs a
  /// `signing_secret`, and the server refuses an unsigned key.
  int startStream(Map<String, dynamic> config) {
    final json = jsonEncode(config);
    return _withCString(json, (p) {
      final rc = _ffi.streamStart(_handle, p);
      return _checked(rc, failed: rc != 0);
    });
  }

  /// Stop the RAMEN streaming connection.
  int stopStream() {
    final rc = _ffi.streamStop(_handle);
    return _checked(rc, failed: rc != 0);
  }

  /// Register a callback for RAMEN stream events.
  ///
  /// The [onEvent] function receives raw event JSON for each vendor event.
  /// Uses the same NativeCallable.listener pattern as HSI callback.
  void setStreamCallback(void Function(String eventJson) onEvent) {
    clearStreamCallback();

    void nativeCallback(Pointer<Utf8> jsonPtr, Pointer<Void> _) {
      if (jsonPtr == nullptr) return;
      final text = _readFfiStringAndFree(jsonPtr, _ffi.coreFreeString);
      if (text != null) onEvent(text);
    }

    _streamCallable =
        NativeCallable<Void Function(Pointer<Utf8>, Pointer<Void>)>.listener(
          nativeCallback,
        );
    _ffi.setStreamCallback(_handle, _streamCallable!.nativeFunction, nullptr);
  }

  /// Unregister the stream callback.
  ///
  /// On a runtime ≥ 0.31.1 `synheart_core_clear_stream_callback` returns only
  /// once the callback can no longer be invoked, so the trampoline is closed
  /// on the spot. Older runtimes have no clear entrypoint (the listener holds
  /// the callback by value), so the trampoline is retired until `coreFree` —
  /// see [_retiredCallables]. Never call this from inside the stream callback
  /// itself: the runtime waits for the in-flight dispatch and deadlocks.
  void clearStreamCallback() {
    final callable = _streamCallable;
    if (callable == null) return;
    _streamCallable = null;
    final clear = _ffi.clearStreamCallback;
    if (clear != null) {
      try {
        clear(_handle);
        callable.close();
        return;
      } catch (_) {
        // Fall through to the retire path; closing later is always safe.
      }
    }
    _retiredCallables.add(callable);
  }

  /// Get the current stream connection state.
  String? streamState() => _readOrNote(_ffi.streamState(_handle));

  // ── HSI state callback ──────────────────────────────────────────────

  NativeCallable<Void Function(Pointer<Utf8>, Pointer<Void>)>? _hsiCallable;

  /// True while HSI reaches Dart through the runtime's ring buffer
  /// (`synheart_core_init_hsi_buffered` + `synheart_core_drain_hsi`, runtime
  /// ≥ 0.31.1) instead of a `NativeCallable`.
  ///
  /// Same crash class the buffered logging path removed: a Flutter hot restart
  /// destroys the isolate and its callables, while the native runtime, its
  /// tokio workers and the HSI listener survive in the same process. The next
  /// window to complete is dispatched through a pointer to a callable that no
  /// longer exists — `Callback invoked after it has been deleted`. Continuous
  /// background sensing keeps sessions active across the restart window, which
  /// is what made it reproducible on Android. In buffered mode no function
  /// pointer ever crosses FFI: the runtime buffers, this isolate polls.
  bool _hsiBufferedMode = false;
  Timer? _hsiDrainTimer;
  void Function(String hsiJson)? _hsiSink;
  int _lastReportedDroppedHsi = 0;

  /// Ring capacity handed to `init_hsi_buffered`. Frames arrive at ~1 Hz
  /// during an active session and the **oldest** is evicted when the ring is
  /// full, so size it for the worst gap between drains the host expects, not
  /// for typical operation. 64 covers a minute with nobody polling.
  static int hsiBufferCapacity = 64;

  /// Drain cadence in buffered mode. Frames are ~1 Hz, so polling faster buys
  /// nothing; slower adds that much latency to `onStateUpdate`. A host that
  /// ticks the engine itself gets its frames in the same turn regardless —
  /// see [drainHsi].
  static Duration hsiDrainInterval = const Duration(seconds: 1);

  /// Whether the loaded runtime exports the buffered HSI delivery symbols.
  bool get supportsBufferedHsi =>
      _ffi.initHsiBuffered != null && _ffi.drainHsi != null;

  /// Whether HSI is currently delivered by polling rather than by callback.
  bool get isHsiBuffered => _hsiBufferedMode;

  /// Register a callback for real-time HSI state updates.
  ///
  /// The [onHsi] function is called on each HSI frame (typically 1Hz during
  /// an active session) with the raw JSON string.
  ///
  /// Only one delivery path can be active. Call [clearHsiCallback] to
  /// unregister.
  ///
  /// Prefers **buffered (pull-based) delivery** when the runtime supports it
  /// (≥ 0.31.1): `init_hsi_buffered` retires any native callback, waits for an
  /// in-flight dispatch, and from then on the runtime queues frames in a ring
  /// this bridge drains on [hsiDrainInterval]. Falls back to the legacy push
  /// callback on an older runtime — same behaviour as before, including its
  /// hot-restart crash exposure, until the vendored library is updated.
  void setHsiCallback(
    void Function(String hsiJson) onHsi, {
    bool preferBuffered = true,
  }) {
    clearHsiCallback();
    if (preferBuffered && _initHsiBuffered(onHsi)) return;

    void nativeCallback(Pointer<Utf8> jsonPtr, Pointer<Void> _) {
      if (jsonPtr == nullptr) return;
      final text = _readFfiStringAndFree(jsonPtr, _ffi.coreFreeString);
      if (text != null) onHsi(text);
    }

    _hsiCallable =
        NativeCallable<Void Function(Pointer<Utf8>, Pointer<Void>)>.listener(
          nativeCallback,
        );
    _ffi.setHsiCallback(_handle, _hsiCallable!.nativeFunction, nullptr);
  }

  /// Unregister HSI delivery.
  ///
  /// Buffered mode: one final drain so a window completed since the last poll
  /// is not lost, then stop polling — nothing to join, no trampoline was ever
  /// registered. Push mode: tells the runtime to stop dispatching, then retires
  /// the trampoline rather than closing it — see [_retiredCallables].
  void clearHsiCallback() {
    if (_hsiBufferedMode) {
      try {
        drainHsi();
      } catch (_) {
        // Best-effort final flush.
      }
      _hsiDrainTimer?.cancel();
      _hsiDrainTimer = null;
      _hsiBufferedMode = false;
      _hsiSink = null;
    }
    if (_hsiCallable != null) {
      _ffi.clearHsiCallback(_handle);
      _retiredCallables.add(_hsiCallable!);
      _hsiCallable = null;
    }
  }

  /// Switch the runtime to buffered delivery and start the drain pump.
  /// Returns false — with nothing changed — when the runtime lacks the
  /// symbols or refuses, so the caller can fall back to the push path.
  bool _initHsiBuffered(void Function(String hsiJson) onHsi) {
    if (_disposed) return false;
    final init = _ffi.initHsiBuffered;
    if (init == null || _ffi.drainHsi == null) return false;
    final int rc;
    try {
      rc = init(_handle, hsiBufferCapacity);
    } catch (_) {
      return false;
    }
    if (rc != 0) {
      _noteFailure();
      return false;
    }
    _hsiBufferedMode = true;
    _hsiSink = onHsi;
    _lastReportedDroppedHsi = 0; // the runtime resets its counter on init
    _hsiDrainTimer?.cancel();
    _hsiDrainTimer = Timer.periodic(hsiDrainInterval, (_) => drainHsi());
    return true;
  }

  /// Deliver every frame pending in the runtime's ring to the registered
  /// sink, oldest first. No-op outside buffered mode.
  ///
  /// Safe — and cheap — to call from the host's own tick loop as well as from
  /// the periodic pump: an empty ring returns NULL (never an empty array) and
  /// costs one FFI call. Frames a host already received as a `tick` /
  /// `tick_all` return value are deduplicated downstream by `hsi_id`.
  void drainHsi() {
    if (!_hsiBufferedMode || _disposed) return;
    final sink = _hsiSink;
    final drain = _ffi.drainHsi;
    if (sink == null || drain == null) return;
    Pointer<Utf8> ptr;
    try {
      ptr = drain(_handle);
    } catch (_) {
      return;
    }
    if (ptr == nullptr) return; // nothing pending — the normal idle case
    final blob = _readFfiStringAndFree(ptr, _ffi.coreFreeString);
    if (blob == null || blob.isEmpty) return;
    final List<dynamic> frames;
    try {
      final decoded = jsonDecode(blob);
      if (decoded is! List) return;
      frames = decoded;
    } catch (_) {
      return;
    }
    for (final frame in frames) {
      // The delivery path is string-based end to end (the deduper reads
      // `meta.ids.hsi_id` off the raw text and `HSIState` keeps `rawJson`),
      // so hand each element on as its own JSON document.
      sink(jsonEncode(frame));
    }
    _reportDroppedHsiIfChanged();
  }

  /// Frames the runtime evicted from the ring (or lost to channel lag) since
  /// buffered mode was last initialised. Always `0` while something drains
  /// at least every [hsiBufferCapacity] frames; anything else is a gap in the
  /// host's drain loop, not back-pressure to tune.
  int droppedHsiFrames() {
    final f = _ffi.droppedHsiFrames;
    if (f == null || _disposed) return 0;
    try {
      return f(_handle);
    } catch (_) {
      return 0;
    }
  }

  void _reportDroppedHsiIfChanged() {
    final dropped = droppedHsiFrames();
    if (dropped == _lastReportedDroppedHsi) return;
    _lastReportedDroppedHsi = dropped;
    SynheartLogger.log(
      '[Synheart] HSI ring has dropped $dropped frame(s) in total — nothing '
      'drained for longer than hsiBufferCapacity ($hsiBufferCapacity) frames.',
    );
  }

  // ── Lab ──────────────────────────────────────────────────────────────

  /// Whether the lab C ABI symbols are available.
  bool get isLabAvailable => _ffi.labAvailable(_handle) != 0;

  /// Start a lab session. Returns `null` on success, or a short error
  /// string identifying the failure code from the runtime.
  ///
  /// The runtime FFI returns `c_int`: `0` on success, `1` on
  /// `"Lab session already active"`, and other small integers for other
  /// validation failures. We surface non-zero codes as
  /// `"lab_start: error code N"` so callers (e.g. Mirror's
  /// `MirrorLabSessionManager`) can distinguish success from failure
  /// without having to interpret the raw integer.
  String? labStart(String protocolJson, int startedAtMs) {
    return _withCString(protocolJson, (p) {
      final rc = _ffi.labStart(_handle, p, startedAtMs);
      if (rc == 0) return null;
      _noteFailure();
      return 'lab_start: error code $rc';
    });
  }

  /// Open a window in the active lab session. Returns the window ID.
  String? labOpenWindow(
    String? parentId,
    String windowType,
    String? label,
    int startedAtMs,
  ) {
    final pParent = (parentId ?? '').toNativeUtf8();
    final pType = windowType.toNativeUtf8();
    final pLabel = (label ?? '').toNativeUtf8();
    try {
      return _readOrNote(
        _ffi.labOpenWindow(
          _handle,
          pParent.cast(),
          pType.cast(),
          pLabel.cast(),
          startedAtMs,
        ),
      );
    } finally {
      malloc.free(pParent);
      malloc.free(pType);
      malloc.free(pLabel);
    }
  }

  /// Close a window in the active lab session.
  bool labCloseWindow(String windowId, int endedAtMs) {
    return _withCString(windowId, (p) {
      final rc = _ffi.labCloseWindow(_handle, p, endedAtMs);
      return _checked(rc == 0, failed: rc != 0);
    });
  }

  /// Set protocol-specific values on a lab window.
  bool labSetWindowValues(String windowId, String valuesJson) {
    final pId = windowId.toNativeUtf8();
    final pJson = valuesJson.toNativeUtf8();
    try {
      final rc = _ffi.labSetWindowValues(_handle, pId.cast(), pJson.cast());
      return _checked(rc == 0, failed: rc != 0);
    } finally {
      malloc.free(pId);
      malloc.free(pJson);
    }
  }

  /// Merge session-level metadata into extra_data. Returns null on success,
  /// or `'lab_merge_extra_data: error code N'` when the runtime rejected
  /// the patch (e.g. no active lab session, malformed JSON).
  String? labMergeExtraData(String patchJson) {
    return _withCString(patchJson, (p) {
      final rc = _ffi.labMergeExtraData(_handle, p);
      if (rc == 0) return null;
      _noteFailure();
      return 'lab_merge_extra_data: error code $rc';
    });
  }

  /// Set per-window state-data overrides.
  bool labSetStateOverrides(String windowId, String overridesJson) {
    final pId = windowId.toNativeUtf8();
    final pJson = overridesJson.toNativeUtf8();
    try {
      final rc = _ffi.labSetStateOverrides(_handle, pId.cast(), pJson.cast());
      return _checked(rc == 0, failed: rc != 0);
    } finally {
      malloc.free(pId);
      malloc.free(pJson);
    }
  }

  /// Finalize the lab session. Returns the complete payload JSON.
  String? labFinalize(int endedAtMs) {
    return _readOrNote(_ffi.labFinalize(_handle, endedAtMs));
  }

  /// Get the last lab export JSON (populated after session end in research mode).
  String? labExportJson() => _readOrNote(_ffi.labExportJson(_handle));

  /// Whether the runtime exports the lab re-enqueue symbol
  /// (`synheart_core_reenqueue_lab_session`, engine v0.8.1+). Older
  /// runtime binaries return false; callers can fall back to running
  /// a fresh session.
  bool get isLabReenqueueAvailable => _ffi.labReenqueueSession != null;

  /// Re-enqueue a previously-finalized lab session JSON for cloud upload.
  ///
  /// Used to retry sessions whose initial upload was dropped on a 4xx
  /// (typically a cloud schema mismatch — the runtime deletes those rows
  /// from the upload queue per `ingest/hsi/connector.rs`). Read the
  /// persisted payload from `lab_payloads` SQLite (or your host-side
  /// equivalent) and pass it back here.
  ///
  /// Return codes mirror the underlying FFI:
  ///   * [LabReenqueueResult.queued] — payload queued; HTTP happens async
  ///   * [LabReenqueueResult.researchNotAllowed] — research consent not granted
  ///   * [LabReenqueueResult.cloudNotConfigured] — no cloud connector
  ///   * [LabReenqueueResult.parseError] — supplied JSON did not parse
  ///   * [LabReenqueueResult.invalidArgument] — null handle / empty JSON
  ///   * [LabReenqueueResult.unsupported] — runtime binary doesn't export
  ///     the symbol; rebuild against engine v0.8.1+
  LabReenqueueResult labReenqueueSession(String sessionJson) {
    final fn = _ffi.labReenqueueSession;
    if (fn == null) return LabReenqueueResult.unsupported;
    final ptr = sessionJson.toNativeUtf8();
    try {
      final code = fn(_handle, ptr);
      return _checked(LabReenqueueResult.fromCode(code), failed: code != 0);
    } finally {
      malloc.free(ptr);
    }
  }

  // ── Lab metadata ───────────────────────────────────────────────────

  /// Whether the runtime exports the lab metadata symbols (older builds may not).
  bool get isLabMetadataAvailable => _ffi.labEnsureMetadata != null;

  /// Build the metadata payload from current config + caller-supplied device
  /// and user info, then upload it if the canonical hash differs from the
  /// cached copy or the dirty flag is set. Returns the active `meta_id`, or
  /// null on error.
  ///
  /// Blocks the calling thread; run this off the UI thread (the bootstrapper
  /// already does so during app start). Both `userInfoJson` and
  /// `deviceExtraJson` may be null.
  String? labEnsureMetadata({
    required String deviceId,
    required String platform,
    required String osVersion,
    String? userInfoJson,
    String? deviceExtraJson,
  }) {
    final fn = _ffi.labEnsureMetadata;
    if (fn == null) return null;
    final pDev = deviceId.toNativeUtf8();
    final pPlat = platform.toNativeUtf8();
    final pOs = osVersion.toNativeUtf8();
    final pUser = (userInfoJson ?? '').toNativeUtf8();
    final pExtra = (deviceExtraJson ?? '').toNativeUtf8();
    try {
      return _readOrNote(
        fn(
          _handle,
          pDev.cast(),
          pPlat.cast(),
          pOs.cast(),
          pUser.cast(),
          pExtra.cast(),
        ),
      );
    } finally {
      malloc.free(pDev);
      malloc.free(pPlat);
      malloc.free(pOs);
      malloc.free(pUser);
      malloc.free(pExtra);
    }
  }

  /// [labEnsureMetadata] on a helper isolate.
  ///
  /// The synchronous form runs the upload round-trip on the calling isolate.
  /// It short-circuits when the payload hash is unchanged, so most calls cost
  /// nothing — but the calls that do upload are bounded only by the client's
  /// own timeout and retries, which on a slow link is long enough for the
  /// platform to decide the app has stopped responding. A caller on the UI
  /// isolate cannot tell the two cases apart before making the call, so from
  /// UI code prefer this form.
  ///
  /// Returns null under the same conditions as [labEnsureMetadata], and also
  /// when the bridge is disposed or the shared library cannot be loaded.
  Future<String?> labEnsureMetadataAsync({
    required String deviceId,
    required String platform,
    required String osVersion,
    String? userInfoJson,
    String? deviceExtraJson,
  }) async {
    if (_disposed) return null;
    final handleAddr = _handle.address;
    final user = userInfoJson ?? '';
    final extra = deviceExtraJson ?? '';
    final (metaId, err) = await _runFfi<(String?, Map<String, dynamic>?)>(() {
      final ffi = SynheartCoreFFI.load();
      final fn = ffi?.labEnsureMetadata;
      if (ffi == null || fn == null) return (null, null);
      final handle = Pointer<Void>.fromAddress(handleAddr);
      final pDev = deviceId.toNativeUtf8();
      final pPlat = platform.toNativeUtf8();
      final pOs = osVersion.toNativeUtf8();
      final pUser = user.toNativeUtf8();
      final pExtra = extra.toNativeUtf8();
      try {
        final ptr = fn(
          handle,
          pDev.cast(),
          pPlat.cast(),
          pOs.cast(),
          pUser.cast(),
          pExtra.cast(),
        );
        if (ptr == nullptr) return (null, readNativeLastErrorMap(ffi));
        final raw = ptr.toDartString();
        ffi.coreFreeString(ptr);
        return (raw, null);
      } catch (_) {
        return (null, null);
      } finally {
        malloc.free(pDev);
        malloc.free(pPlat);
        malloc.free(pOs);
        malloc.free(pUser);
        malloc.free(pExtra);
      }
    });
    _noteWorkerError(err);
    return metaId;
  }

  /// Mark the cached lab metadata as needing re-upload (profile edit, device
  /// swap, app version bump, consent change). The next [labEnsureMetadata]
  /// call will POST regardless of hash.
  bool labMarkMetadataDirty(String reason) {
    final fn = _ffi.labMarkMetadataDirty;
    if (fn == null) return false;
    return _withCString(reason, (p) {
      final rc = fn(_handle, p);
      return _checked(rc == 0, failed: rc != 0);
    });
  }

  /// Cached `meta_id` to stamp on lab sessions, or null if nothing is cached.
  String? labCurrentMetadataId() {
    final fn = _ffi.labCurrentMetadataId;
    if (fn == null) return null;
    return _readOrNote(fn(_handle));
  }

  // ── Build info / Version ────────────────────────────────────────────

  /// All synheart crate versions, target, profile, and features as JSON.
  /// No handle needed — compile-time info.
  static Map<String, dynamic>? buildInfo() {
    final ffi = SynheartCoreFFI.load();
    if (ffi == null) return null;
    final ptr = ffi.buildInfo();
    if (ptr == nullptr) return null;
    final json = ptr.toDartString();
    ffi.coreFreeString(ptr);
    try {
      return jsonDecode(json) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  /// The native synheart-engine version string, or null.
  static String? version() {
    final ffi = SynheartCoreFFI.load();
    if (ffi == null || ffi.version == null) return null;
    final ptr = ffi.version!();
    if (ptr == nullptr) return null;
    final str = ptr.toDartString();
    ffi.coreFreeString(ptr);
    return str;
  }

  /// Number of HSI frames produced in the current session.
  int frameCount() => _ffi.frameCount(_handle);

  // ── Internal helpers ─────────────────────────────────────────────────

  /// Read a C string pointer, convert to Dart String, and free it.
  SynheartNativeError? _lastError;

  /// The structured error from the most recent runtime call made through
  /// this bridge, or null when that call succeeded. It describes the latest
  /// call, not the latest failure: a call that succeeds clears it, so a value
  /// here never belongs to an earlier, unrelated call. This mirrors the
  /// runtime, which clears its own per-thread slot on entry to every
  /// instrumented call. [SynheartNativeError.op] still names the call.
  SynheartNativeError? get lastError => _lastError;

  /// Record the runtime's last error after a synchronous call reported failure.
  /// Must run before any other FFI call on this isolate.
  ///
  /// Takes only the runtime's fresh error. A failure the runtime did not
  /// describe (an older runtime without `last_error_json`, or a getter whose
  /// null means "nothing to return") leaves null, never an older error.
  void _noteFailure() {
    _lastError = readNativeLastError(_ffi);
  }

  /// A call through this bridge succeeded: the last error no longer applies.
  void _noteSuccess() {
    _lastError = null;
  }

  /// Return [result], recording the outcome of the call.
  T _checked<T>(T result, {required bool failed}) {
    failed ? _noteFailure() : _noteSuccess();
    return result;
  }

  /// Record the outcome of an `Isolate.run` body: its error map, or success.
  void _noteWorkerError(Map<String, dynamic>? error) {
    _lastError = error == null ? null : SynheartNativeError.fromMap(error);
  }

  /// [_readAndFree], recording the outcome: the runtime's last error when the
  /// pointer is null, success otherwise.
  String? _readOrNote(Pointer<Utf8> ptr) {
    final str = _readAndFree(ptr);
    str == null ? _noteFailure() : _noteSuccess();
    return str;
  }

  String? _readAndFree(Pointer<Utf8> ptr) {
    if (ptr == nullptr) return null;
    final str = ptr.toDartString();
    _ffi.coreFreeString(ptr);
    return str;
  }

  /// Call a function that returns a JSON pointer, parse it as a Map.
  ///
  /// A null result also reads the runtime's last error: null is how most
  /// getters report failure, and also how some report "nothing to return",
  /// which the runtime tells apart by leaving no error behind.
  Map<String, dynamic>? _callJson(Pointer<Utf8> Function() fn) {
    final json = _readAndFree(fn());
    if (json == null) {
      _noteFailure();
      return null;
    }
    _noteSuccess();
    return jsonDecode(json) as Map<String, dynamic>;
  }

  /// Call a sync FFI function and unwrap the response envelope.
  ///
  /// See [unwrapSyncEnvelope] — success returns the `data` map, a failure
  /// envelope throws [SyncNativeException], and a legacy bare payload (from an
  /// older vendored native lib) is passed through unchanged.
  Map<String, dynamic>? _callSyncEnvelope(Pointer<Utf8> Function() fn) {
    try {
      return unwrapSyncEnvelope(_callJson(fn));
    } on SynheartNativeException catch (e) {
      _lastError = e.error;
      rethrow;
    }
  }

  /// Allocate a native UTF-8 string, call the function, then free it.
  T _withCString<T>(String s, T Function(Pointer<Utf8>) fn) {
    final ptr = s.toNativeUtf8();
    try {
      return fn(ptr.cast());
    } finally {
      malloc.free(ptr);
    }
  }
}

enum _SyniFfiOperation {
  chat,
  listSessions,
  getSession,
  getSessionMessages,
  closeSession,
}

const Map<String, dynamic> _syniUnsupportedEnvelope = {
  'error':
      'ERR_UNSUPPORTED: linked Synheart Core runtime does not expose the '
      'Syni service API (requires runtime 0.21.0+)',
};

/// Result of a [CoreRuntimeBridge.labReenqueueSession] call. Mirrors
/// the return codes from the underlying
/// `synheart_core_reenqueue_lab_session` FFI.
enum LabReenqueueResult {
  /// Payload queued for upload (HTTP happens async on the same flush
  /// cadence as HSI).
  queued,

  /// Research consent is not granted for this session — caller must
  /// re-prompt or upgrade the consent tier before retrying.
  researchNotAllowed,

  /// No cloud connector is configured (SDK not initialized with
  /// `cloudConfig`).
  cloudNotConfigured,

  /// The supplied JSON did not parse. Treat the row as unrecoverable
  /// without manual intervention.
  parseError,

  /// Null handle or empty `sessionJson` — caller bug.
  invalidArgument,

  /// The currently-linked runtime binary doesn't export the re-enqueue
  /// symbol. Rebuild against engine v0.8.1+ and re-link.
  unsupported;

  /// Decode the FFI return code from
  /// `synheart_core_reenqueue_lab_session`. Unknown codes map to
  /// [parseError] (caller-side defensive default).
  static LabReenqueueResult fromCode(int code) {
    switch (code) {
      case 0:
        return LabReenqueueResult.queued;
      case 1:
        return LabReenqueueResult.researchNotAllowed;
      case 2:
        return LabReenqueueResult.cloudNotConfigured;
      case 3:
        return LabReenqueueResult.parseError;
      case 4:
        return LabReenqueueResult.invalidArgument;
      default:
        return LabReenqueueResult.parseError;
    }
  }
}

/// Result of one `synheart_core_new` call: the handle address (0 on failure),
/// the runtime's last-error message and its structured error (ABI 2.0+).
/// Plain values, so it crosses isolates.
typedef _CoreNewResult = ({
  int address,
  String? error,
  Map<String, dynamic>? errorMap,
});

/// Calls `synheart_core_new` for [configJson]. Top-level and capture-free so
/// [CoreRuntimeBridge.createAsync] can run it on a background isolate; the
/// last-error read happens here too, on the thread that made the call.
_CoreNewResult _coreNewAt(String configJson) {
  final ffi = SynheartCoreFFI.load();
  if (ffi == null) {
    return (address: 0, error: 'native library unavailable', errorMap: null);
  }
  final cJson = configJson.toNativeUtf8();
  try {
    final handle = ffi.coreNew(cJson.cast());
    if (handle != nullptr) {
      return (address: handle.address, error: null, errorMap: null);
    }
    final errorMap = readNativeLastErrorMap(ffi);
    String? reason;
    final lastErr = ffi.coreLastError;
    if (lastErr != null) {
      final p = lastErr();
      if (p != nullptr) {
        reason = p.toDartString();
        ffi.coreFreeString(p);
      }
    }
    return (address: 0, error: reason, errorMap: errorMap);
  } finally {
    malloc.free(cJson);
  }
}
