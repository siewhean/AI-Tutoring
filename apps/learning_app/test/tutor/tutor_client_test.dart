import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:learning_app/tutor/tutor_client.dart';

import 'fake_server.dart';

final pack = 'a' * 64;

Map<String, Object?> fixtureResponse(String name) {
  final f = File('../../contracts/fixtures/verdict/$name.json');
  return (jsonDecode(f.readAsStringSync()) as Map<String, Object?>)['doc']! as Map<String, Object?>;
}

Map<String, Object?> markRequest({int epoch = 0, int revision = 3}) => {
      'protocol_version': '2.1',
      'idempotency_key': null, // filled by the client
      'session_id': 'placeholder',
      'page_id': 'page-1',
      'page_revision': revision,
      'cancel_epoch': epoch,
      'intent': 'mark',
      'crop': {
        'image_ref': 'inline',
        'scale': 2.0,
        'labels': {'L1': 'line-a', 'L2': 'line-b'},
      },
      'question': {'object_id': 'line-a', 'confirmed_text': null},
      'offered_regions': <Object?>[],
      'checkpoint_reply': null,
    }..remove('idempotency_key');

final png = Uint8List.fromList([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 1, 2, 3]);
final uuidPattern = RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$');

void main() {
  late FakeServer server;
  late RemoteTutorClient client;
  late List<Duration> slept;

  Future<RemoteTutorClient> started() async {
    server.script('/v1/access/redeem', [const TransportResponse(200, {'token': 'tok-1'})]);
    server.script('/v1/sessions', [
      TransportResponse(200, {'session_id': 's-1', 'pack_sha256': pack, 'idle_timeout_seconds': 2700}),
    ]);
    await client.redeem('INVITE-1', 'device-key-0001');
    await client.startSession(pageId: 'page-1', packSha256: pack);
    return client;
  }

  setUp(() {
    server = FakeServer(fallback: TransportResponse(200, fixtureResponse('ok_with_verdict')));
    slept = [];
    client = RemoteTutorClient(server, sleep: (d) async => slept.add(d));
    server.client = client;
  });

  group('redeem and start', () {
    test('redeem keeps the token and later calls send it', () async {
      await started();
      expect(client.token, 'tok-1');
      expect(client.sessionId, 's-1');
      expect(server.to('/redeem').single.bearer, isNull);
      expect(server.to('/v1/sessions').single.bearer, 'tok-1');
      expect(server.to('/v1/sessions').single.body, {'page_id': 'page-1', 'pack_sha256': pack});
    });

    test('a refused invite is forbidden', () async {
      server.script('/redeem', [err(403, 'forbidden')]);
      await expectLater(client.redeem('used', 'device-key-0001'),
          throwsA(isA<TutorException>().having((e) => e.code, 'code', TutorErrorCode.forbidden)));
      expect(client.token, isNull);
    });

    test('a short device key never reaches the server', () async {
      await expectLater(client.redeem('x', 'short'), throwsA(isA<TutorException>()));
      expect(server.calls, isEmpty);
    });

    test('a pack mismatch names the server pack', () async {
      server.script('/v1/sessions', [err(409, 'pack', {'server_pack_sha256': 'b' * 64})]);
      await expectLater(
          client.startSession(pageId: 'page-1', packSha256: pack),
          throwsA(isA<TutorException>()
              .having((e) => e.code, 'code', TutorErrorCode.pack)
              .having((e) => e.serverPackSha256, 'server pack', 'b' * 64)));
      expect(client.sessionId, isNull);
    });

    test('no network on start is offline', () async {
      server.script('/v1/sessions', [const TransportFailure()]);
      await expectLater(client.startSession(pageId: 'p', packSha256: pack),
          throwsA(isA<TutorException>().having((e) => e.code, 'code', TutorErrorCode.offline)));
    });
  });

  group('turn', () {
    test('a good turn returns the envelope and verdict', () async {
      await started();
      final out = await client.turn(markRequest(), cropPng: png);
      expect(out, isA<EnvelopeOutcome>());
      final e = out as EnvelopeOutcome;
      expect(e.envelope['cancel_epoch'], 0);
      expect(e.verdict?['assistance_source'], 'server_ledger');
      final sent = server.to('/turn').single;
      expect(sent.path, '/v1/sessions/s-1/turn');
      expect(sent.request['session_id'], 's-1');
      expect(sent.request['idempotency_key'], matches(uuidPattern));
      expect(base64Decode(sent.body['image_base64']! as String), png);
    });

    test('a timed out turn is retried with the same idempotency key and the same body', () async {
      await started();
      server.script('/turn', [const TransportTimeout(), const TransportFailure()]);
      final out = await client.turn(markRequest(), cropPng: png);
      expect(out, isA<EnvelopeOutcome>());
      final sent = server.to('/turn');
      expect(sent, hasLength(3));
      expect(sent.map((c) => c.request['idempotency_key']).toSet(), hasLength(1));
      expect(sent.map((c) => jsonEncode(c.body)).toSet(), hasLength(1));
      expect(slept, const [Duration(seconds: 1), Duration(seconds: 3)]);
    });

    test('busy from our own earlier attempt is retried with the same key', () async {
      await started();
      server.script('/turn', [const TransportTimeout(), err(409, 'busy')]);
      expect(await client.turn(markRequest(), cropPng: png), isA<EnvelopeOutcome>());
      expect(server.to('/turn').map((c) => c.request['idempotency_key']).toSet(), hasLength(1));
    });

    test('a turn that never gets through is offline after the last attempt', () async {
      await started();
      server.script('/turn', List.filled(3, const TransportTimeout()));
      final out = await client.turn(markRequest(), cropPng: png);
      expect((out as ErrorOutcome).code, TutorErrorCode.offline);
      expect(out.uiState, TutorUiState.offline);
      expect(server.to('/turn'), hasLength(3));
    });

    test('each logical turn has its own key', () async {
      await started();
      await client.turn(markRequest(), cropPng: png);
      await client.turn(markRequest(revision: 4), cropPng: png);
      final keys = server.to('/turn').map((c) => c.request['idempotency_key']).toSet();
      expect(keys, hasLength(2));
    });

    test('a caller that resends a logical turn can keep its key', () async {
      await started();
      const key = '0f8fad5b-d9cb-469f-a165-70867728950e';
      await client.turn({...markRequest(), 'idempotency_key': key}, cropPng: png);
      expect(server.to('/turn').single.request['idempotency_key'], key);
    });

    test('a second turn while one runs is busy and never sent', () async {
      await started();
      final first = client.turn(markRequest(), cropPng: png);
      final second = await client.turn(markRequest(revision: 4), cropPng: png);
      expect((second as ErrorOutcome).code, TutorErrorCode.busy);
      await first;
      expect(server.to('/turn'), hasLength(1));
    });

    test('a turn without a session is expired', () async {
      expect(((await client.turn(markRequest())) as ErrorOutcome).code, TutorErrorCode.expired);
      expect(server.calls, isEmpty);
    });

    test('a request that breaks the schema is never sent', () async {
      await started();
      final bad = {...markRequest(), 'answer': 4};
      expect(((await client.turn(bad)) as ErrorOutcome).code, TutorErrorCode.badRequest);
      expect(server.to('/turn'), isEmpty);
    });

    test('a label naming a dead line is never sent when live IDs are given', () async {
      await started();
      final out = await client.turn(markRequest(), cropPng: png, liveObjectIds: {'line-a'});
      expect((out as ErrorOutcome).code, TutorErrorCode.badRequest);
      expect(server.to('/turn'), isEmpty);
    });

    test('a response that breaks the contract is a protocol error', () async {
      await started();
      server.script('/turn', [TransportResponse(200, fixtureResponse('independent_but_assisted'))]);
      expect(((await client.turn(markRequest(), cropPng: png)) as ErrorOutcome).code, TutorErrorCode.protocol);
    });

    test('clarify lines come back typed; empty candidates mean type it', () async {
      await started();
      server.script('/turn', [
        const TransportResponse(422, {
          'error': 'clarify',
          'lines': [
            {'label': 'L2', 'candidates': ['2x = 8', '2x = 6'], 'problem': 'disagree'},
            {'label': 'L3', 'candidates': <String>[], 'problem': 'unreadable'},
          ],
        }),
      ]);
      final out = await client.turn(markRequest(), cropPng: png);
      final lines = (out as ClarifyOutcome).lines;
      expect(lines.first.label, 'L2');
      expect(lines.first.candidates, ['2x = 8', '2x = 6']);
      expect(lines.first.problem, 'disagree');
      expect(lines.last.candidates, isEmpty);
    });

    test('a malformed clarify body is a protocol error', () async {
      await started();
      server.script('/turn', [const TransportResponse(422, {'error': 'clarify', 'lines': 'L2'})]);
      expect(((await client.turn(markRequest(), cropPng: png)) as ErrorOutcome).code, TutorErrorCode.protocol);
    });
  });

  group('cancel', () {
    test('the local epoch rises before the cancel call goes out', () async {
      await started();
      await client.cancel(1);
      final c = server.to('/cancel').single;
      expect(c.clientEpoch, 1);
      expect(c.body, {'cancel_epoch': 1});
      expect(client.cancelEpoch, 1);
    });

    test('the epoch rises even when the cancel call fails', () async {
      await started();
      server.script('/cancel', List.filled(3, const TransportFailure()));
      await client.cancel(2);
      expect(client.cancelEpoch, 2);
    });

    test('the epoch never falls', () async {
      await started();
      await client.cancel(3);
      expect(() => client.cancel(3), throwsArgumentError);
      expect(() => client.cancel(1), throwsArgumentError);
      expect(client.cancelEpoch, 3);
    });

    test('a turn from before the cancel is never sent', () async {
      await started();
      await client.cancel(1);
      final out = await client.turn(markRequest(epoch: 0), cropPng: png);
      expect((out as ErrorOutcome).code, TutorErrorCode.epoch);
      expect(out.uiState, TutorUiState.none);
      expect(server.to('/turn'), isEmpty);
    });

    test('an answer that lands after a cancel is dropped', () async {
      await started();
      server.onCall = (c) {
        if (c.path.endsWith('/turn')) client.cancel(1);
      };
      final out = await client.turn(markRequest(), cropPng: png);
      expect((out as ErrorOutcome).code, TutorErrorCode.epoch);
      expect(server.to('/cancel').single.clientEpoch, 1);
    });

    test('a cancel during the retry pause stops the retries', () async {
      await started();
      server.script('/turn', [const TransportTimeout()]);
      client = RemoteTutorClient(server, token: 'tok-1', sleep: (d) async => client.cancel(5));
      server.client = client;
      server.script('/v1/sessions', [
        TransportResponse(200, {'session_id': 's-2', 'pack_sha256': pack}),
      ]);
      await client.startSession(pageId: 'page-1', packSha256: pack);
      final out = await client.turn(markRequest(), cropPng: png);
      expect((out as ErrorOutcome).code, TutorErrorCode.epoch);
      expect(server.to('/s-2/turn'), hasLength(1));
    });

    test('a turn at the new epoch goes through', () async {
      await started();
      await client.cancel(1);
      expect(await client.turn(markRequest(epoch: 1), cropPng: png), isA<EnvelopeOutcome>());
      expect(server.to('/turn').single.request['cancel_epoch'], 1);
    });
  });

  group('typed errors', () {
    const wire = {
      'stale': (409, TutorErrorCode.stale, TutorUiState.markAgain),
      'epoch': (409, TutorErrorCode.epoch, TutorUiState.none),
      'wrong_input': (409, TutorErrorCode.wrongInput, TutorUiState.chooseInput),
      'quota': (429, TutorErrorCode.quota, TutorUiState.restForToday),
      'offline': (503, TutorErrorCode.offline, TutorUiState.offline),
      'disabled': (503, TutorErrorCode.disabled, TutorUiState.paused),
      'expired': (410, TutorErrorCode.expired, TutorUiState.restartSession),
      'forbidden': (403, TutorErrorCode.forbidden, TutorUiState.signIn),
      'pack': (409, TutorErrorCode.pack, TutorUiState.updateContent),
      'bad_request': (422, TutorErrorCode.badRequest, TutorUiState.tryAgain),
      'too_large': (413, TutorErrorCode.badRequest, TutorUiState.tryAgain),
      'idempotency_mismatch': (422, TutorErrorCode.badRequest, TutorUiState.tryAgain),
    };

    for (final MapEntry(key: code, value: (status, typed, ui)) in wire.entries) {
      test('$code maps to ${typed.name} and ${ui.name}, without the server text', () async {
        await started();
        server.script('/turn', [err(status, code, {'accepted_inputs': ['ink']})]);
        final out = await client.turn(markRequest(), cropPng: png);
        expect(out, isA<ErrorOutcome>());
        final e = out as ErrorOutcome;
        expect(e.code, typed);
        expect(e.uiState, ui);
        expect(e.toString(), isNot(contains('raw server text')));
      });
    }

    test('wrong_input carries the accepted inputs', () async {
      await started();
      server.script('/turn', [err(409, 'wrong_input', {'accepted_inputs': ['ink']})]);
      final e = (await client.turn(markRequest(), cropPng: png)) as ErrorOutcome;
      expect(e.acceptedInputs, {'ink'});
    });

    test('expired forgets the session', () async {
      await started();
      server.script('/turn', [err(410, 'expired')]);
      await client.turn(markRequest(), cropPng: png);
      expect(client.sessionId, isNull);
    });

    test('an unknown code falls back on the status', () async {
      await started();
      server.script('/turn', [
        const TransportResponse(429, {'error': 'something_new'}),
        const TransportResponse(418, {'error': 'teapot'}),
      ]);
      expect(((await client.turn(markRequest(), cropPng: png)) as ErrorOutcome).code, TutorErrorCode.quota);
      expect(((await client.turn(markRequest(revision: 5), cropPng: png)) as ErrorOutcome).code,
          TutorErrorCode.protocol);
    });

    test('a gateway page with no JSON is retried, then offline', () async {
      await started();
      server.script('/turn', List.filled(3, const TransportResponse(502, null)));
      expect(((await client.turn(markRequest(), cropPng: png)) as ErrorOutcome).code, TutorErrorCode.offline);
      expect(server.to('/turn'), hasLength(3));
    });

    test('every code has a UI state', () {
      for (final c in TutorErrorCode.values) {
        expect(c.uiState, isA<TutorUiState>());
      }
    });
  });

  test('uuidV4 matches the schema pattern and does not repeat', () {
    final keys = List.generate(500, (_) => uuidV4());
    expect(keys.every(uuidPattern.hasMatch), isTrue);
    expect(keys.toSet(), hasLength(500));
  });
}
