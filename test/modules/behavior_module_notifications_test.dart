import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:synheart_core/src/modules/behavior/behavior_module.dart';
import 'package:synheart_core/src/modules/interfaces/consent_provider.dart';

class _GrantedConsent implements ConsentProvider {
  @override
  ConsentSnapshot current() => ConsentSnapshot.all();

  @override
  Stream<ConsentSnapshot> observe() => const Stream.empty();

  @override
  Future<void> updateConsent(ConsentSnapshot newConsent) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('asks the behavior SDK to observe notifications on iOS', () async {
    const channel = MethodChannel('ai.synheart.behavior');
    final calls = <MethodCall>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    final module = BehaviorModule(consent: _GrantedConsent());
    await module.initialize();
    await module.start();
    addTearDown(module.dispose);

    final initialize = calls.singleWhere((c) => c.method == 'initialize');
    expect((initialize.arguments as Map)['installNotificationDelegate'], true);
  });
}
