import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:learning_app/tutor_session/token_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('token_store_');
  });

  tearDown(() => tmp.deleteSync(recursive: true));

  test('FileTokenStore reads, writes, and deletes token', () async {
    final file = File('${tmp.path}/tutor/token');
    final store = FileTokenStore(file);
    expect(await store.read(), isNull);
    await store.write('tok-abc');
    expect(await store.read(), 'tok-abc');
    await store.delete();
    expect(await store.read(), isNull);
  });

  test('KeychainTokenStore migrates legacy plaintext file into Keychain and deletes it', () async {
    final keychain = <String, String>{};
    const channel = MethodChannel('com.siewhean.ainotebook/keychain_test_mig');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      (call) async {
        final args = (call.arguments as Map).cast<String, Object?>();
        final k = args['key']! as String;
        switch (call.method) {
          case 'read':
            return keychain[k];
          case 'write':
            keychain[k] = args['value']! as String;
            return null;
          case 'delete':
            keychain.remove(k);
            return null;
          default:
            return null;
        }
      },
    );

    final legacy = File('${tmp.path}/token')..writeAsStringSync('legacy-tok-123\n');
    final store = KeychainTokenStore(channel: channel, legacyFile: legacy);

    // First read migrates from legacy file and removes it.
    expect(await store.read(), 'legacy-tok-123');
    expect(keychain['tutor_bearer_token'], 'legacy-tok-123');
    expect(legacy.existsSync(), isFalse);

    // Subsequent writes and deletes go through Keychain.
    await store.write('new-tok-456');
    expect(await store.read(), 'new-tok-456');
    await store.delete();
    expect(await store.read(), isNull);

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
  });
}
