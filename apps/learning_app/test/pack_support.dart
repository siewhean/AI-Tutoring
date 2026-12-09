import 'dart:convert';
import 'dart:io';

// education_protocol already depends on cryptography; the app has no other use for it, so the
// test key is made here rather than adding a package to the app's pubspec.
// ignore: depend_on_referenced_packages
import 'package:cryptography/cryptography.dart';
import 'package:education_protocol/education_protocol.dart';

import 'test_support.dart';

/// The committed algebra pack, signed with a throwaway key made from a fixed seed (the real signing
/// key never enters the repo). Same approach as packages/education_protocol/test/pack_test.dart.
Future<ContentPack> loadRepoPack() async {
  final dir = '${repoRoot.path}/content/packs/algebra-linear-v1';
  final bytes = File('$dir/pack.json').readAsBytesSync();
  final pair = await Ed25519().newKeyPairFromSeed(List.filled(32, 7));
  final sig = await Ed25519().sign(bytes, keyPair: pair);
  final pub = (await pair.extractPublicKey()).bytes;
  return ContentPack.load(
    bytes,
    signatureBase64: base64.encode(sig.bytes),
    publicKey: pub,
    expectedSha256: File('$dir/pack.sha256').readAsStringSync().trim(),
  );
}
