import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:education_protocol/education_protocol.dart';
import 'package:test/test.dart';

import 'support.dart';

final packDir = '${repoRoot.path}/content/packs/algebra-linear-v1';
final Uint8List packBytes = File('$packDir/pack.json').readAsBytesSync();
final String packSha = File('$packDir/pack.sha256').readAsStringSync().trim();

/// A throwaway key made from a fixed seed; the real signing key never enters
/// the repo, and Ed25519 signatures are the same in Python and Dart.
Future<(String sig, List<int> pub)> signWithTestKey(List<int> bytes, {int seed = 7}) async {
  final pair = await Ed25519().newKeyPairFromSeed(List.filled(32, seed));
  final sig = await Ed25519().sign(bytes, keyPair: pair);
  final pub = (await pair.extractPublicKey()).bytes;
  return (base64.encode(sig.bytes), pub);
}

Future<ContentPack> loadRepoPack() async {
  final (sig, pub) = await signWithTestKey(packBytes);
  return ContentPack.load(packBytes, signatureBase64: sig, publicKey: pub, expectedSha256: packSha);
}

void main() {
  group('loader', () {
    test('loads the committed pack and reports its sha256', () async {
      final pack = await loadRepoPack();
      expect(pack.sha256, packSha);
      expect(pack.cardId, 'math.algebra.linear.inverse_ops');
    });

    test('Dart writes the same canonical bytes as tools/build_pack.py', () {
      expect(canonicalBytes(jsonDecode(utf8.decode(packBytes))), packBytes);
    });

    test('fails on one changed byte', () async {
      final (sig, pub) = await signWithTestKey(packBytes);
      final i = packBytes.indexOf(utf8.encode('k').first);
      final changed = Uint8List.fromList(packBytes)..[i] = utf8.encode('K').first;
      expect(ContentPack.load(changed, signatureBase64: sig, publicKey: pub), throwsA(isA<PackError>()));
    });

    test('fails on a wrong public key', () async {
      final (sig, _) = await signWithTestKey(packBytes);
      final (_, otherPub) = await signWithTestKey(packBytes, seed: 9);
      expect(ContentPack.load(packBytes, signatureBase64: sig, publicKey: otherPub), throwsA(isA<PackError>()));
    });

    test('fails on a sha256 that does not match', () async {
      final (sig, pub) = await signWithTestKey(packBytes);
      expect(ContentPack.load(packBytes, signatureBase64: sig, publicKey: pub, expectedSha256: '0' * 64),
          throwsA(isA<PackError>()));
    });

    test('fails on a signed pack that is not canonical', () async {
      final pretty = utf8.encode(const JsonEncoder.withIndent(' ').convert(jsonDecode(utf8.decode(packBytes))));
      final (sig, pub) = await signWithTestKey(pretty);
      expect(ContentPack.load(pretty, signatureBase64: sig, publicKey: pub),
          throwsA(isA<PackError>().having((e) => e.message, 'message', contains('canonical'))));
    });

    test('fails on a signed pack whose text has a digit', () async {
      final doc = jsonDecode(utf8.decode(packBytes)) as Map<String, Object?>;
      final slots = ((doc['cards'] as Map)['math.algebra.linear.inverse_ops'] as Map)['slots'] as Map;
      (slots['ack.correct_step'] as Map)['text'] = 'The answer is 5.';
      final bytes = canonicalBytes(doc);
      final (sig, pub) = await signWithTestKey(bytes);
      expect(ContentPack.load(bytes, signatureBase64: sig, publicKey: pub),
          throwsA(isA<PackError>().having((e) => e.message, 'message', contains('digit'))));
    });
  });

  group('render', () {
    late ContentPack pack;
    setUpAll(() async => pack = await loadRepoPack());

    final fixtures = loadFixtures('pack_render');
    test('there is a fixture for every slot', () {
      final slots = (pack.cardsContext()[pack.cardId] as Map)['slots'] as List;
      expect(fixtures.map((f) => f['name']).toSet(), slots.toSet());
    });
    for (final fx in fixtures) {
      test('${fx['name']} renders as Python does', () {
        expect(fx['pack_sha256'], pack.sha256);
        expect(pack.render(fx['ref'] as Map), fx['expect_text']);
      });
    }

    test('a missing, extra or mistyped param is refused, never shown raw', () {
      Map<String, Object?> ref(Map<String, Object?> params) =>
          {'id': pack.cardId, 'version': 1, 'slot': 'ack.complete', 'params': params};
      final bad = throwsA(isA<ContractError>().having((e) => e.code, 'code', 'card_params'));
      expect(() => pack.render(ref({})), bad);
      expect(() => pack.render(ref({'v': 'y', 'x': 5})), bad);
      expect(() => pack.render(ref({'v': 5})), bad);
      expect(() => pack.render(ref({'v': 'yy'})), bad);
      expect(() => pack.ref('example.step_subtract', {'b': '4'}), bad);
    });

    test('an unknown card, version or slot is refused', () {
      final bad = throwsA(isA<ContractError>().having((e) => e.code, 'code', 'unknown_card'));
      expect(
          () => pack.render({
                'id': 'other',
                'version': 1,
                'slot': 'ack.complete',
                'params': {'v': 'y'}
              }),
          bad);
      expect(
          () => pack.render({
                'id': pack.cardId,
                'version': 2,
                'slot': 'ack.complete',
                'params': {'v': 'y'}
              }),
          bad);
      expect(() => pack.render({'id': pack.cardId, 'version': 1, 'slot': 'nope', 'params': {}}), bad);
    });

    test('cardsContext feeds validateEnvelope', () {
      final fx = loadFixtures('envelope').firstWhere((f) => f['name'] == 'ok_hint');
      final ctx = Map<String, Object?>.from(fx['context'] as Map)
        ..['cards'] = pack.cardsContext()
        ..['pack_sha256'] = pack.sha256;
      final doc = Map<String, Object?>.from(fx['doc'] as Map)..['pack_sha256'] = pack.sha256;
      validateEnvelope(doc, ctx);
    });
  });
}
