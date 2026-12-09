import 'package:flutter_test/flutter_test.dart';
import 'package:synheart_core/src/core_runtime/runtime_compat.dart';
import 'package:synheart_core/src/core_runtime/runtime_exception.dart';
import 'package:synheart_core/src/version.dart';

void main() {
  group('RuntimeCompat.compare', () {
    test('orders dotted numeric versions', () {
      expect(RuntimeCompat.compare('0.31.1', '0.31.0'), greaterThan(0));
      expect(RuntimeCompat.compare('0.30.1', '0.31.0'), lessThan(0));
      expect(RuntimeCompat.compare('0.31.1', '0.31.1'), 0);
      expect(RuntimeCompat.compare('1.0.0', '0.99.99'), greaterThan(0));
    });
    test('treats a missing component as zero and ignores suffixes', () {
      expect(RuntimeCompat.compare('0.31', '0.31.0'), 0);
      expect(RuntimeCompat.compare('0.31.1-rc1', '0.31.1'), 0);
      expect(RuntimeCompat.compare('0.31.10', '0.31.9'), greaterThan(0));
    });
  });

  group('RuntimeCompat.check', () {
    test('ok at or above writtenAgainst', () {
      final r = RuntimeCompat.check({
        'core_runtime': RuntimeCompat.writtenAgainst,
      });
      expect(r.status, RuntimeCompatStatus.ok);
      expect(r.isAcceptable, isTrue);
    });
    test('tooOld below minimum is refused', () {
      // 0.44.0 is the last ABI 4.1 release.
      for (final v in ['0.43.0', '0.44.0']) {
        final r = RuntimeCompat.check({'core_runtime': v});
        expect(r.status, RuntimeCompatStatus.tooOld, reason: v);
        expect(r.isAcceptable, isFalse, reason: v);
      }
    });
    test('unknown when build_info has no version, still acceptable', () {
      expect(RuntimeCompat.check(null).status, RuntimeCompatStatus.unknown);
      expect(RuntimeCompat.check({}).isAcceptable, isTrue);
    });
  });

  group('RuntimeCompat.check ABI', () {
    test('ok when the ABI matches and the version is current', () {
      final r = RuntimeCompat.check({
        'core_runtime': RuntimeCompat.writtenAgainst,
        'abi': '4.2',
      });
      expect(r.status, RuntimeCompatStatus.ok);
      expect(r.abi, '4.2');
    });
    test('a newer minor than required is compatible', () {
      final r = RuntimeCompat.check({'core_runtime': '0.50.0', 'abi': '4.5'});
      expect(r.isAcceptable, isTrue);
    });
    test('0.49 is refused although it reports the same ABI as 0.50', () {
      // From 0.50 each day's score is its own snapshot and the upload queue
      // is kept per app; the ABI (4.5) does not tell the two apart.
      final r = RuntimeCompat.check({'core_runtime': '0.49.3', 'abi': '4.5'});
      expect(r.status, RuntimeCompatStatus.tooOld);
      expect(r.isAcceptable, isFalse);
    });
    test(
      'ABI 4.0 and 4.1 are refused: the daily score inputs changed in 4.2',
      () {
        for (final abi in ['4.0', '4.1']) {
          final r = RuntimeCompat.check({'core_runtime': '0.43.0', 'abi': abi});
          expect(r.status, RuntimeCompatStatus.incompatibleAbi, reason: abi);
          expect(r.isAcceptable, isFalse, reason: abi);
        }
      },
    );
    test('ABI 2.x and 3.x are refused: the pushes were re-signed in 4.0', () {
      for (final abi in ['2.1', '3.5']) {
        final r = RuntimeCompat.check({'core_runtime': '0.41.0', 'abi': abi});
        expect(r.status, RuntimeCompatStatus.incompatibleAbi, reason: abi);
        expect(r.isAcceptable, isFalse, reason: abi);
      }
    });
    test('a major above the accepted range is incompatible', () {
      final r = RuntimeCompat.check({'core_runtime': '0.50.0', 'abi': '5.0'});
      expect(r.status, RuntimeCompatStatus.incompatibleAbi);
      expect(r.isAcceptable, isFalse);
      expect(r.abi, '5.0');
      expect(
        r.message,
        'Core runtime 0.50.0 (ABI 5.0) is incompatible with synheart_core '
        '$synheartCoreVersion (needs ABI 4.x). Install runtime '
        '${RuntimeCompat.writtenAgainst}: synheart install runtime '
        '--version ${RuntimeCompat.writtenAgainst}',
      );
    });
    test('ABI mismatch wins over an otherwise acceptable version', () {
      final r = RuntimeCompat.check({
        'core_runtime': RuntimeCompat.writtenAgainst,
        'abi': '2.1',
      });
      expect(r.status, RuntimeCompatStatus.incompatibleAbi);
    });
    test('absent abi falls back to version checks', () {
      expect(
        RuntimeCompat.check({'core_runtime': '0.43.0'}).status,
        RuntimeCompatStatus.tooOld,
      );
      final ok = RuntimeCompat.check({
        'core_runtime': RuntimeCompat.writtenAgainst,
      });
      expect(ok.status, RuntimeCompatStatus.ok);
      expect(ok.abi, isNull);
    });
    test('a malformed abi is treated as absent', () {
      final r = RuntimeCompat.check({
        'core_runtime': RuntimeCompat.writtenAgainst,
        'abi': 'x',
      });
      expect(r.status, RuntimeCompatStatus.ok);
      expect(r.abi, isNull);
    });
    test('tooOld message names both versions and the exact command', () {
      final r = RuntimeCompat.check({'core_runtime': '0.41.0'});
      expect(r.message, contains('0.41.0'));
      expect(r.message, contains(synheartCoreVersion));
      expect(
        r.message,
        contains(
          'synheart install runtime --version ${RuntimeCompat.writtenAgainst}',
        ),
      );
    });
  });

  group('SynheartRuntimeException', () {
    test('incompatible carries the runtime facts and the fix', () {
      final e = SynheartRuntimeException.incompatible(
        RuntimeCompat.check({'core_runtime': '0.41.0', 'abi': '2.1'}),
      );
      expect(e.kind, SynheartRuntimeErrorKind.incompatible);
      expect(e.runtimeVersion, '0.41.0');
      expect(e.runtimeAbi, '2.1');
      expect(e.requiredAbi, RuntimeCompat.requiredAbi);
      expect(e.recommendedVersion, RuntimeCompat.writtenAgainst);
      expect(
        e.installCommand,
        contains('--version ${RuntimeCompat.writtenAgainst}'),
      );
      expect(e.toString(), contains('incompatible'));
    });
    test('a library without build info is an incompatible runtime', () {
      final e = SynheartRuntimeException.unidentified(cause: 'raw');
      expect(e.kind, SynheartRuntimeErrorKind.incompatible);
      expect(e.cause, 'raw');
      expect(e.message, contains(e.installCommand));
    });
    test('load failures name the fix and keep the raw cause', () {
      for (final kind in [
        SynheartRuntimeErrorKind.notInstalled,
        SynheartRuntimeErrorKind.wrongArchitecture,
        SynheartRuntimeErrorKind.loadFailed,
      ]) {
        final e = SynheartRuntimeException.loadFailure(kind, cause: 'raw');
        expect(e.kind, kind);
        expect(e.cause, 'raw');
        expect(e.message, contains(e.installCommand));
      }
    });
  });

  group('classifyRuntimeLoadFailure', () {
    SynheartRuntimeErrorKind c(String m, {bool missing = false}) =>
        classifyRuntimeLoadFailure(m, fileMissing: missing);

    test('wrong architecture across loaders', () {
      for (final m in [
        'dlopen failed: incompatible architecture (have x86_64, need arm64)',
        'x.so: wrong ELF class: ELFCLASS32',
        'mach-o, but wrong architecture',
      ]) {
        expect(c(m), SynheartRuntimeErrorKind.wrongArchitecture, reason: m);
      }
    });
    test('architecture wins even when the file is known missing', () {
      expect(
        c('incompatible architecture', missing: true),
        SynheartRuntimeErrorKind.wrongArchitecture,
      );
    });
    test('missing file', () {
      expect(
        c('libx.so: cannot open shared object file: No such file or directory'),
        SynheartRuntimeErrorKind.notInstalled,
      );
      expect(
        c('anything', missing: true),
        SynheartRuntimeErrorKind.notInstalled,
      );
    });
    test('Windows error 193 is loadFailed: it also means a corrupt file', () {
      expect(
        c(
          "Failed to load dynamic library 'a.dll': %1 is not a valid Win32 "
          'application. (error code: 193)',
        ),
        SynheartRuntimeErrorKind.loadFailed,
      );
    });
    test('anything else is loadFailed', () {
      expect(c('symbol lookup error'), SynheartRuntimeErrorKind.loadFailed);
    });
  });
}
